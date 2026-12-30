package relay

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"net"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"sync/atomic"
	"time"

	"github.com/aixlehq/aixle-runner-relay/internal/rails"
)

// The callback proxy (docs/design/agent-runtimes/runner-relay.md §10.3; runner/protocol/PROTOCOL.md
// §5.8): `ANY /runner/v1/proxy/:route/*`. The relay asks the gateway whether the request may
// pass and where it goes, then streams the request to that address and the answer back, so
// the gateway holds no thread while the answer streams.
const (
	// ProxyPrefix is the path the callback proxy is served under.
	ProxyPrefix = "/runner/v1/proxy/"

	// MaxProxyBody is the request body cap of PROTOCOL.md §2. The ingress or the relay
	// caps the body, so the relay answers the `413` for these requests.
	MaxProxyBody = 2 * 1024 * 1024

	// DefaultProxyReadIdle is how long the upstream may send no data before the request
	// is cut: MCP's streamable HTTP holds an answer until a tool ends, and the limit
	// stays finite so a silent upstream does not hold a connection for good.
	DefaultProxyReadIdle = 900 * time.Second

	// DefaultProxyWriteTimeout is how long one write of the answer to the runner may take.
	// A runner that stops reading mid-stream would otherwise hold the relay's goroutine, the
	// upstream connection and the upstream's thread until TCP gives up.
	DefaultProxyWriteTimeout = 60 * time.Second

	proxyOpenTimeout = 5 * time.Second

	refusalHeader     = "X-Aixle-Runner-Refusal"
	proxyUpstreamCode = "upstream_unavailable"
)

// ProxyAuthorizer is what the relay asks of the gateway for a callback request;
// rails.Gateway is it.
type ProxyAuthorizer interface {
	AuthorizeProxy(ctx context.Context, in rails.ProxyRequest) (rails.ProxyAuthorization, error)
}

// Not forwarded either way, as ProxiesController drops them: hop-by-hop headers, the
// gateway's own and the bearer the runner presented, which is the environment's token.
// `expect` is the relay's own: the 100-continue is answered on the connection that
// carried it.
var (
	droppedRequestHeaders = map[string]bool{
		"authorization": true, "host": true, "connection": true, "keep-alive": true, "proxy-authorization": true,
		"proxy-connection": true, "te": true, "trailer": true, "transfer-encoding": true, "upgrade": true,
		"content-length": true, "version": true, "accept-encoding": true, "expect": true,
	}
	droppedResponseHeaders = map[string]bool{
		"connection": true, "keep-alive": true, "proxy-authenticate": true, "proxy-connection": true, "te": true,
		"trailer": true, "transfer-encoding": true, "upgrade": true, "content-length": true,
	}
)

var errBodyTooLarge = errors.New("the request body is over the cap")

// connectionTokens are the field names a `Connection` header nominates, lowercased: they
// are hop-by-hop, as the fixed ones are, and never forwarded (RFC 9110 §7.6.1).
func connectionTokens(values []string) map[string]bool {
	tokens := map[string]bool{}
	for _, v := range values {
		for _, t := range strings.Split(v, ",") {
			if t = strings.ToLower(strings.TrimSpace(t)); t != "" {
				tokens[t] = true
			}
		}
	}
	return tokens
}

// newProxyTransport is the forward's transport: the open timeout, no decompression (the
// bytes are the agent's and the upstream's), and no proxy from the environment.
func newProxyTransport() *http.Transport {
	return &http.Transport{
		DialContext:         (&net.Dialer{Timeout: proxyOpenTimeout, KeepAlive: 30 * time.Second}).DialContext,
		TLSHandshakeTimeout: proxyOpenTimeout,
		DisableCompression:  true,
		MaxIdleConns:        100,
		MaxIdleConnsPerHost: 10,
		IdleConnTimeout:     30 * time.Second,
	}
}

// proxyOutcome is what one proxied request ended as, for the log and the metric.
type proxyOutcome struct {
	result string
	status int
}

func (s *Server) proxy(w http.ResponseWriter, r *http.Request) {
	start := time.Now()
	s.proxyWG.Add(1)
	defer s.proxyWG.Done() // runs last: the result is counted and the gauge is down by then
	s.metrics.ProxyInFlight.Inc()
	defer s.metrics.ProxyInFlight.Dec()

	rest := strings.TrimPrefix(r.URL.EscapedPath(), ProxyPrefix)
	rawRoute, below, _ := strings.Cut(rest, "/")
	route, err := url.PathUnescape(rawRoute)
	if err != nil {
		route = rawRoute
	}
	out := s.serveProxy(w, r, route, below)
	if s.cutting.Load() {
		out.result = ProxyCut
	}
	s.metrics.ProxyRequests.WithLabelValues(out.result).Inc()
	// The path and the query are the agent's and may carry a token: only the route is logged.
	s.log.Info("callback proxy request", "route", truncate(route, 64), "method", r.Method, "status", out.status,
		"result", out.result, "duration_ms", time.Since(start).Milliseconds())
}

func truncate(v string, n int) string {
	if len(v) > n {
		return v[:n]
	}
	return v
}

func (s *Server) serveProxy(w http.ResponseWriter, r *http.Request, route, below string) proxyOutcome {
	// A body that says it is over the cap is refused before anything else, as the ingress does.
	if r.ContentLength > MaxProxyBody {
		return proxyTooLarge(w)
	}

	auth, err := s.opts.Gateway.AuthorizeProxy(r.Context(), rails.ProxyRequest{
		Header: r.Header, Route: route, Method: r.Method, Path: below, ForwardedFor: forwardedFor(r),
	})
	if err != nil {
		var refusal *rails.Refusal
		if errors.As(err, &refusal) {
			// Exactly as the gateway gave it.
			for name, values := range refusal.Header {
				w.Header()[name] = values
			}
			w.WriteHeader(refusal.Status)
			w.Write(refusal.Body)
			return proxyOutcome{ProxyRefused, refusal.Status}
		}
		if r.Context().Err() == nil {
			s.log.Warn("the gateway did not authorize a callback request", "error", err.Error())
		}
		return proxyUnavailable(w, r, "The platform's gateway did not answer the authorization.")
	}

	// The forward may stream for as long as the upstream keeps sending: it is cut when
	// neither side has moved for the read-idle time.
	idle := s.opts.ProxyReadIdle
	ctx, cancel := context.WithCancel(r.Context())
	defer cancel()
	timer := time.AfterFunc(idle, cancel)
	defer timer.Stop()
	touch := func() { timer.Reset(idle) }

	upstream, err := url.Parse(auth.Upstream)
	if err != nil { // rails.Gateway has checked it; a stub in a test may not have
		return proxyUnavailable(w, r, "The platform's endpoint for this route did not answer.")
	}
	upstream.RawQuery = r.URL.RawQuery

	var exceeded atomic.Bool
	body := io.Reader(http.NoBody)
	if r.ContentLength != 0 {
		body = &capReader{r: r.Body, left: MaxProxyBody, touch: touch, exceeded: &exceeded}
	}
	outbound, err := http.NewRequestWithContext(ctx, r.Method, upstream.String(), body)
	if err != nil {
		return proxyUnavailable(w, r, "The platform's endpoint for this route did not answer.")
	}
	if r.ContentLength != 0 {
		outbound.ContentLength = r.ContentLength
	}
	outbound.Header = forwardedHeaders(r.Header)
	for name, value := range auth.Headers {
		outbound.Header.Set(name, value)
	}
	// The agent's own encoding, or none: the transport would otherwise ask for gzip and
	// decode it, which changes the answer.
	if v := r.Header.Get("Accept-Encoding"); v != "" {
		outbound.Header.Set("Accept-Encoding", v)
	} else {
		outbound.Header.Set("Accept-Encoding", "identity")
	}
	if _, ok := outbound.Header["User-Agent"]; !ok {
		outbound.Header["User-Agent"] = []string{""} // none, rather than Go's own
	}

	resp, err := s.proxyTransport.RoundTrip(outbound)
	if err != nil {
		if exceeded.Load() {
			return proxyTooLarge(w)
		}
		if r.Context().Err() != nil {
			s.log.Info("the runner disconnected before the answer")
			return proxyOutcome{ProxyUnavailable, 0}
		}
		// The error names the upstream's address, which is the platform's own.
		s.log.Warn("the platform's endpoint did not answer a callback request", "error", err.Error())
		return proxyUnavailable(w, r, "The platform's endpoint for this route did not answer.")
	}
	defer resp.Body.Close()

	dropped := connectionTokens(resp.Header.Values("Connection"))
	for name, values := range resp.Header {
		if !droppedResponseHeaders[strings.ToLower(name)] && !dropped[strings.ToLower(name)] {
			w.Header()[name] = values
		}
	}
	controller := http.NewResponseController(w)
	// An upstream may answer before it has read the whole request: without full duplex, Go's
	// HTTP/1 server stops reading the request body once the header is written and the
	// forward is cut. Not supported on every protocol; the error then changes nothing.
	_ = controller.EnableFullDuplex()
	writeTimeout := s.opts.ProxyWriteTimeout
	// Each write has its own deadline, so a runner that stops reading ends the request.
	armWrite := func() { _ = controller.SetWriteDeadline(time.Now().Add(writeTimeout)) }
	armWrite()
	w.WriteHeader(resp.StatusCode)
	controller.Flush()

	buf := make([]byte, 32*1024)
	for {
		n, readErr := resp.Body.Read(buf)
		if n > 0 {
			touch()
			armWrite()
			if _, err := w.Write(buf[:n]); err != nil {
				s.log.Info("the runner disconnected or stopped reading during the answer")
				return proxyOutcome{ProxyForwarded, resp.StatusCode}
			}
			if err := controller.Flush(); err != nil {
				s.log.Info("the runner disconnected or stopped reading during the answer")
				return proxyOutcome{ProxyForwarded, resp.StatusCode}
			}
		}
		if readErr != nil {
			if !errors.Is(readErr, io.EOF) && r.Context().Err() == nil {
				// The upstream went silent or broke: the stream ends, as it does at the gateway.
				s.log.Warn("the answer of a callback request broke", "error", readErr.Error())
			}
			return proxyOutcome{ProxyForwarded, resp.StatusCode}
		}
	}
}

// forwardedFor is the request's X-Forwarded-For with the address it came from added, so the
// gateway's throttle counts the runner's address: the ingress has put the runner's own
// first, and a private hop is skipped by the gateway.
func forwardedFor(r *http.Request) string {
	chain := strings.Join(r.Header.Values("X-Forwarded-For"), ", ")
	host, _, err := net.SplitHostPort(r.RemoteAddr)
	if err != nil {
		host = r.RemoteAddr
	}
	switch {
	case host == "":
		return chain
	case chain == "":
		return host
	default:
		return chain + ", " + host
	}
}

// forwardedHeaders is the request's headers as the agent sent them, less the dropped ones,
// the ones its `Connection` header nominates and the gateway's own `X-Aixle-Runner-*`.
func forwardedHeaders(in http.Header) http.Header {
	nominated := connectionTokens(in.Values("Connection"))
	out := http.Header{}
	for name, values := range in {
		lower := strings.ToLower(name)
		if droppedRequestHeaders[lower] || nominated[lower] || strings.HasPrefix(lower, "x-aixle-runner-") {
			continue
		}
		out[name] = append([]string(nil), values...)
	}
	return out
}

// capReader reads the request's body up to the cap and fails the read after it, so the
// forward is cut and the runner gets the `413`.
type capReader struct {
	r        io.Reader
	left     int64
	touch    func()
	exceeded *atomic.Bool
}

func (c *capReader) Read(p []byte) (int, error) {
	if c.exceeded.Load() {
		return 0, errBodyTooLarge
	}
	if int64(len(p)) > c.left+1 {
		p = p[:c.left+1]
	}
	n, err := c.r.Read(p)
	c.left -= int64(n)
	if c.left < 0 {
		c.exceeded.Store(true)
		return 0, errBodyTooLarge
	}
	if n > 0 {
		c.touch()
	}
	return n, err
}

// proxyTooLarge is the `413` of PROTOCOL.md §2: not the JSON refusal shape.
func proxyTooLarge(w http.ResponseWriter) proxyOutcome {
	w.Header().Set("Content-Type", "text/plain; charset=utf-8")
	w.Header().Set("Connection", "close")
	w.WriteHeader(http.StatusRequestEntityTooLarge)
	io.WriteString(w, "Payload Too Large")
	return proxyOutcome{ProxyTooLarge, http.StatusRequestEntityTooLarge}
}

// proxyUnavailable is `502 upstream_unavailable`, the gateway's own answer for an endpoint
// that does not answer, with the refusal header that tells it from the endpoint's.
func proxyUnavailable(w http.ResponseWriter, r *http.Request, message string) proxyOutcome {
	body, _ := json.Marshal(refusalBody(r, proxyUpstreamCode, message))
	w.Header().Set("Content-Type", "application/json")
	w.Header().Set(refusalHeader, proxyUpstreamCode)
	w.Header().Set("Content-Length", strconv.Itoa(len(body)))
	w.WriteHeader(http.StatusBadGateway)
	w.Write(body)
	return proxyOutcome{ProxyUnavailable, http.StatusBadGateway}
}
