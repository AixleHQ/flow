package rails

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"strconv"
	"time"
)

// EndpointProxyAuthorizations is the label of runner_relay_rails_request_seconds for the
// callback proxy's authorization (docs/design/agent-runtimes/runner-relay.md §10.3).
const EndpointProxyAuthorizations = "proxy_authorizations"

// ProxyAuthorizationPath is the gateway endpoint the relay asks.
const ProxyAuthorizationPath = "/runner/v1/proxy-authorizations"

// authorizationHeaders are the headers of the proxied request that the authorization
// carries: the runner's bearer and version headers, and the session and key headers
// `Runners::Interface.proxy_holder` reads.
var authorizationHeaders = []string{
	"Authorization", "X-Aixle-Runner-Protocol", "X-Aixle-Runner-Version",
	"X-Session-Id", "X-Session-Key", "X-Agent-Key", "X-Git-Key", "X-Azure-Git-Key", "X-Cloud-Key",
}

// refusalHeaders are the headers of a refusal that are passed on with it.
var refusalHeaders = []string{"Content-Type", "X-Aixle-Runner-Refusal", "Cache-Control", "Retry-After", "WWW-Authenticate"}

// ProxyRequest is a callback request to authorize: what the runner sent, less its body.
type ProxyRequest struct {
	// Header is the proxied request's header: the ones in authorizationHeaders are sent.
	Header http.Header
	// Route, Method and Path are the route, the method and the path below the route, as
	// the runner sent it (percent-encoded).
	Route, Method, Path string
	// ForwardedFor is the X-Forwarded-For value to send, so that the gateway's
	// throttle counts the runner's address.
	ForwardedFor string
}

// ProxyAuthorization is the answer that lets a request through.
type ProxyAuthorization struct {
	// Upstream is the address to forward to, without the request's query.
	Upstream string `json:"upstream"`
	// Headers are the headers to add to the forwarded request.
	Headers map[string]string `json:"headers"`
}

// Refusal is any answer of the gateway other than 200: a refusal of its own
// (`route_not_allowed`, `session_not_on_environment`, the common ones), a throttle, or an
// error. The relay passes it on exactly as it came.
type Refusal struct {
	Status int
	Header http.Header
	Body   []byte
}

func (r *Refusal) Error() string {
	return fmt.Sprintf("rails: the gateway refused the authorization with %d", r.Status)
}

// Gateway calls the runner gateway: its calls carry the runner's own bearer, not the
// internal token.
type Gateway struct {
	BaseURL string
	HTTP    *http.Client
	// Observe, when set, is told of every call, as Client.Observe is.
	Observe func(endpoint, status string, d time.Duration)
}

// NewGateway returns a Gateway with a short timeout: the call holds nothing.
func NewGateway(baseURL string) *Gateway {
	return &Gateway{BaseURL: baseURL, HTTP: &http.Client{Timeout: 10 * time.Second}}
}

// AuthorizeProxy asks the gateway whether the request may be forwarded. A *Refusal is the
// error for every answer but 200; another error means the gateway did not answer or
// answered what this client cannot read.
func (g *Gateway) AuthorizeProxy(ctx context.Context, in ProxyRequest) (ProxyAuthorization, error) {
	var out ProxyAuthorization
	start := time.Now()
	status := "error"
	defer func() {
		if g.Observe != nil {
			g.Observe(EndpointProxyAuthorizations, status, time.Since(start))
		}
	}()

	query := url.Values{"route": {in.Route}, "method": {in.Method}, "path": {in.Path}}
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, g.BaseURL+ProxyAuthorizationPath+"?"+query.Encode(), nil)
	if err != nil {
		return out, err
	}
	for _, name := range authorizationHeaders {
		for _, v := range in.Header.Values(name) {
			req.Header.Add(name, v)
		}
	}
	if in.ForwardedFor != "" {
		req.Header.Set("X-Forwarded-For", in.ForwardedFor)
	}
	req.Header.Set("Accept", "application/json")

	resp, err := g.HTTP.Do(req)
	if err != nil {
		// The library's error names the URL, which holds the path: not logged whole.
		var uerr *url.Error
		if errors.As(err, &uerr) {
			return out, fmt.Errorf("rails: POST proxy-authorizations: %w", uerr.Err)
		}
		return out, err
	}
	defer resp.Body.Close()
	status = strconv.Itoa(resp.StatusCode)
	data, err := io.ReadAll(io.LimitReader(resp.Body, maxBody))
	if err != nil {
		return out, fmt.Errorf("rails: reading the proxy-authorizations answer: %w", err)
	}
	if resp.StatusCode != http.StatusOK {
		refusal := &Refusal{Status: resp.StatusCode, Header: http.Header{}, Body: data}
		for _, name := range refusalHeaders {
			for _, v := range resp.Header.Values(name) {
				refusal.Header.Add(name, v)
			}
		}
		return out, refusal
	}
	if err := json.Unmarshal(data, &out); err != nil {
		return out, fmt.Errorf("rails: proxy-authorizations answer: %w", err)
	}
	if u, err := url.Parse(out.Upstream); err != nil || (u.Scheme != "http" && u.Scheme != "https") || u.Host == "" {
		return out, errors.New("rails: proxy-authorizations answer has no usable upstream")
	}
	return out, nil
}

// EndpointOps is the label of runner_relay_rails_request_seconds for the ops long-poll's
// short reads (docs/design/agent-runtimes/runner-relay.md §10.2).
const EndpointOps = "ops"

// OpsPath is the gateway endpoint of the ops reads, and the relay's own for the long-poll.
const OpsPath = "/runner/v1/ops"

// WakeHeader names the channel a waiting poll listens on. The platform sets it on the
// answer of a `wait=0` read that has no ops and no `update`; the relay strips it.
const WakeHeader = "X-Aixle-Runner-Wake"

// OpsRequest is a runner's ops request as the relay forwards it.
type OpsRequest struct {
	// Header is the runner's header: the ones in authorizationHeaders are sent.
	Header http.Header
	// RawQuery is the query to send, already with `wait=0` where the relay holds the wait.
	RawQuery string
	// ForwardedFor is the X-Forwarded-For value to send.
	ForwardedFor string
}

// OpsAnswer is the gateway's answer to a read, whatever its status.
type OpsAnswer struct {
	Status int
	// Header holds the headers that are passed on (refusalHeaders), not the wake header.
	Header http.Header
	Body   []byte
	// Wake is the value of the wake header, empty when the answer has none.
	Wake string
}

// ReadOps makes one short read of the runner's ops. Every answer of the gateway is
// returned as it is; an error means the gateway did not answer, or answered what this
// client cannot read.
func (g *Gateway) ReadOps(ctx context.Context, in OpsRequest) (OpsAnswer, error) {
	var out OpsAnswer
	start := time.Now()
	status := "error"
	defer func() {
		if g.Observe != nil {
			g.Observe(EndpointOps, status, time.Since(start))
		}
	}()

	target := g.BaseURL + OpsPath
	if in.RawQuery != "" {
		target += "?" + in.RawQuery
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, target, nil)
	if err != nil {
		return out, err
	}
	for _, name := range authorizationHeaders {
		for _, v := range in.Header.Values(name) {
			req.Header.Add(name, v)
		}
	}
	if in.ForwardedFor != "" {
		req.Header.Set("X-Forwarded-For", in.ForwardedFor)
	}
	req.Header.Set("Accept", "application/json")

	resp, err := g.HTTP.Do(req)
	if err != nil {
		var uerr *url.Error
		if errors.As(err, &uerr) {
			return out, fmt.Errorf("rails: GET ops: %w", uerr.Err)
		}
		return out, err
	}
	defer resp.Body.Close()
	status = strconv.Itoa(resp.StatusCode)
	data, err := io.ReadAll(io.LimitReader(resp.Body, maxBody))
	if err != nil {
		return out, fmt.Errorf("rails: reading the ops answer: %w", err)
	}
	out = OpsAnswer{Status: resp.StatusCode, Header: http.Header{}, Body: data, Wake: resp.Header.Get(WakeHeader)}
	for _, name := range refusalHeaders {
		for _, v := range resp.Header.Values(name) {
			out.Header.Add(name, v)
		}
	}
	return out, nil
}
