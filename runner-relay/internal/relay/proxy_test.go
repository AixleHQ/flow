package relay

import (
	"bytes"
	"context"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/prometheus/client_golang/prometheus/testutil"

	"github.com/aixlehq/aixle-runner-relay/internal/rails"
)

// fakeGateway answers the authorization with what a test sets, and records the requests.
type fakeGateway struct {
	mu       sync.Mutex
	seen     []rails.ProxyRequest
	upstream string
	headers  map[string]string
	err      error
}

func (f *fakeGateway) AuthorizeProxy(_ context.Context, in rails.ProxyRequest) (rails.ProxyAuthorization, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.seen = append(f.seen, in)
	if f.err != nil {
		return rails.ProxyAuthorization{}, f.err
	}
	return rails.ProxyAuthorization{Upstream: f.upstream, Headers: f.headers}, nil
}

func (f *fakeGateway) last() rails.ProxyRequest {
	f.mu.Lock()
	defer f.mu.Unlock()
	return f.seen[len(f.seen)-1]
}

func (f *fakeGateway) count() int {
	f.mu.Lock()
	defer f.mu.Unlock()
	return len(f.seen)
}

func proxyHarness(t *testing.T, upstream http.Handler, idle time.Duration) (*harness, *fakeGateway, *httptest.Server) {
	t.Helper()
	up := httptest.NewServer(upstream)
	t.Cleanup(up.Close)
	gw := &fakeGateway{upstream: up.URL + "/action_mcp", headers: map[string]string{"X-Aixle-Runner-Environment": "42"}}
	h := newHarness(t, func(o *Options) {
		o.Gateway = gw
		o.ProxyReadIdle = idle
	})
	return h, gw, up
}

func proxyDo(t *testing.T, h *harness, method, path string, body io.Reader, header map[string]string) *http.Response {
	t.Helper()
	req, err := http.NewRequest(method, h.http.URL+path, body)
	if err != nil {
		t.Fatal(err)
	}
	for k, v := range header {
		req.Header.Set(k, v)
	}
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { resp.Body.Close() })
	return resp
}

func TestProxyForwardsTheRequestAndTheAnswerWithTheGatewaysHeaders(t *testing.T) {
	var got *http.Request
	var gotBody []byte
	h, gw, _ := proxyHarness(t, http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		got = r
		gotBody, _ = io.ReadAll(r.Body)
		w.Header().Set("Mcp-Session-Id", "mcp-1")
		w.Header().Set("Connection", "X-Hop")
		w.Header().Set("X-Hop", "upstream-only")
		w.Header().Set("Content-Type", "application/json")
		w.WriteHeader(http.StatusCreated)
		io.WriteString(w, `{"ok":true}`)
	}), 0)

	resp := proxyDo(t, h, http.MethodPost, "/runner/v1/proxy/mcp?a=1&b=%20x", strings.NewReader(`{"id":1}`), map[string]string{
		"Authorization": "Bearer aracc_secret", "X-Aixle-Runner-Protocol": "1", "X-Aixle-Runner-Version": "1.4.0",
		"X-Session-Key": "key-1", "Content-Type": "application/json", "Accept": "application/json, text/event-stream",
		"Connection": "keep-alive, X-Hop2", "X-Hop2": "runner-only", "X-Kept": "kept", "X-Aixle-Runner-Environment": "999",
		"X-Forwarded-For": "203.0.113.9",
	})
	body, _ := io.ReadAll(resp.Body)

	if resp.StatusCode != http.StatusCreated || string(body) != `{"ok":true}` {
		t.Fatalf("answer = %d %q", resp.StatusCode, body)
	}
	if resp.Header.Get("Mcp-Session-Id") != "mcp-1" || resp.Header.Get("X-Hop") != "" || resp.Header.Get("X-Aixle-Runner-Refusal") != "" {
		t.Fatalf("answer headers = %v", resp.Header)
	}
	if string(gotBody) != `{"id":1}` || got.URL.Path != "/action_mcp" || got.URL.RawQuery != "a=1&b=%20x" || got.Method != http.MethodPost {
		t.Fatalf("upstream got %s %s?%s %q", got.Method, got.URL.Path, got.URL.RawQuery, gotBody)
	}
	for name, want := range map[string]string{
		"X-Aixle-Runner-Environment": "42", "X-Session-Key": "key-1", "Content-Type": "application/json",
		"Accept": "application/json, text/event-stream", "X-Kept": "kept",
	} {
		if v := got.Header.Get(name); v != want {
			t.Errorf("upstream %s = %q, want %q", name, v, want)
		}
	}
	for _, name := range []string{"Authorization", "X-Aixle-Runner-Protocol", "X-Aixle-Runner-Version", "X-Hop2"} {
		if v := got.Header.Get(name); v != "" {
			t.Errorf("upstream got %s = %q", name, v)
		}
	}

	asked := gw.last()
	if asked.Route != "mcp" || asked.Method != http.MethodPost || asked.Path != "" {
		t.Fatalf("asked %+v", asked)
	}
	if asked.Header.Get("Authorization") != "Bearer aracc_secret" || asked.Header.Get("X-Session-Key") != "key-1" ||
		!strings.HasPrefix(asked.ForwardedFor, "203.0.113.9, ") {
		t.Fatalf("authorization request %+v", asked)
	}
	if v := testutil.ToFloat64(h.metrics.ProxyRequests.WithLabelValues(ProxyForwarded)); v != 1 {
		t.Fatalf("forwarded = %v", v)
	}
}

func TestProxyAsksForIdentityWhenTheAgentAsksForNoEncoding(t *testing.T) {
	var got string
	h, _, _ := proxyHarness(t, http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { got = r.Header.Get("Accept-Encoding") }), 0)

	// Not through http.Client, which adds `Accept-Encoding: gzip` of its own.
	rec := httptest.NewRecorder()
	h.server.Handler().ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/runner/v1/proxy/mcp", nil))

	if rec.Code != http.StatusOK || got != "identity" {
		t.Fatalf("status %d, Accept-Encoding = %q", rec.Code, got)
	}
}

func TestProxyKeepsTheAgentsAcceptEncodingAndSendsThePathBelowTheRoute(t *testing.T) {
	var got *http.Request
	h, gw, _ := proxyHarness(t, http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { got = r }), 0)

	proxyDo(t, h, http.MethodGet, "/runner/v1/proxy/assets/store/ab/report%20one.pdf", nil, map[string]string{"Accept-Encoding": "gzip"})

	if got.Header.Get("Accept-Encoding") != "gzip" {
		t.Fatalf("Accept-Encoding = %q", got.Header.Get("Accept-Encoding"))
	}
	if a := gw.last(); a.Route != "assets" || a.Path != "store/ab/report%20one.pdf" {
		t.Fatalf("asked %+v", a)
	}
}

func TestProxyDoesNotCleanThePathBeforeTheGatewayDecides(t *testing.T) {
	h, gw, _ := proxyHarness(t, http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {}), 0)
	gw.err = &rails.Refusal{Status: http.StatusNotFound, Header: http.Header{"X-Aixle-Runner-Refusal": {"route_not_allowed"}}}

	resp := proxyDo(t, h, http.MethodGet, "/runner/v1/proxy/assets/store/../x//y", nil, nil)

	if resp.StatusCode != http.StatusNotFound || resp.Header.Get("X-Aixle-Runner-Refusal") != "route_not_allowed" {
		t.Fatalf("answer = %d %v", resp.StatusCode, resp.Header)
	}
	if a := gw.last(); a.Route != "assets" || a.Path != "store/../x//y" {
		t.Fatalf("asked %+v", a)
	}
}

func TestProxyPassesARefusalOnExactly(t *testing.T) {
	var reached bool
	h, gw, _ := proxyHarness(t, http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { reached = true }), 0)
	gw.err = &rails.Refusal{
		Status: http.StatusForbidden, Body: []byte(`{"error":"session_not_on_environment","message":"m"}`),
		Header: http.Header{"Content-Type": {"application/json; charset=utf-8"}, "X-Aixle-Runner-Refusal": {"session_not_on_environment"}},
	}

	resp := proxyDo(t, h, http.MethodPost, "/runner/v1/proxy/mcp", strings.NewReader("{}"), nil)
	body, _ := io.ReadAll(resp.Body)

	if resp.StatusCode != http.StatusForbidden || string(body) != `{"error":"session_not_on_environment","message":"m"}` ||
		resp.Header.Get("X-Aixle-Runner-Refusal") != "session_not_on_environment" ||
		resp.Header.Get("Content-Type") != "application/json; charset=utf-8" {
		t.Fatalf("answer = %d %q %v", resp.StatusCode, body, resp.Header)
	}
	if reached {
		t.Fatal("the upstream was reached")
	}
	if v := testutil.ToFloat64(h.metrics.ProxyRequests.WithLabelValues(ProxyRefused)); v != 1 {
		t.Fatalf("refused = %v", v)
	}
}

func TestProxyAnswers502WhenTheGatewayOrTheUpstreamDoesNotAnswer(t *testing.T) {
	h, gw, up := proxyHarness(t, http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {}), 0)

	gw.err = io.ErrUnexpectedEOF
	resp := proxyDo(t, h, http.MethodPost, "/runner/v1/proxy/mcp", strings.NewReader("{}"), nil)
	if resp.StatusCode != http.StatusBadGateway || resp.Header.Get("X-Aixle-Runner-Refusal") != "upstream_unavailable" {
		t.Fatalf("gateway down: %d %v", resp.StatusCode, resp.Header)
	}

	gw.err = nil
	up.Close()
	resp = proxyDo(t, h, http.MethodPost, "/runner/v1/proxy/mcp", strings.NewReader("{}"), nil)
	if resp.StatusCode != http.StatusBadGateway || resp.Header.Get("X-Aixle-Runner-Refusal") != "upstream_unavailable" {
		t.Fatalf("upstream down: %d %v", resp.StatusCode, resp.Header)
	}
}

func TestProxyRefusesABodyOverTheCapWith413AndPassesOneAtTheCap(t *testing.T) {
	var size atomic.Int64
	h, gw, _ := proxyHarness(t, http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		b, _ := io.ReadAll(r.Body)
		size.Store(int64(len(b)))
	}), 0)

	// Declared over the cap: refused before the gateway is asked.
	resp := proxyDo(t, h, http.MethodPost, "/runner/v1/proxy/mcp", bytes.NewReader(make([]byte, MaxProxyBody+1)), nil)
	if resp.StatusCode != http.StatusRequestEntityTooLarge || resp.Header.Get("X-Aixle-Runner-Refusal") != "" ||
		strings.Contains(resp.Header.Get("Content-Type"), "json") {
		t.Fatalf("declared: %d %v", resp.StatusCode, resp.Header)
	}
	if gw.count() != 0 {
		t.Fatal("the gateway was asked about a body over the cap")
	}

	// Chunked, so its length is not declared: cut while it streams.
	req, _ := http.NewRequest(http.MethodPost, h.http.URL+"/runner/v1/proxy/mcp", io.NopCloser(bytes.NewReader(make([]byte, MaxProxyBody+10))))
	resp2, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	defer resp2.Body.Close()
	if resp2.StatusCode != http.StatusRequestEntityTooLarge {
		t.Fatalf("chunked: %d", resp2.StatusCode)
	}

	resp = proxyDo(t, h, http.MethodPost, "/runner/v1/proxy/mcp", bytes.NewReader(make([]byte, MaxProxyBody)), nil)
	if resp.StatusCode != http.StatusOK || size.Load() != MaxProxyBody {
		t.Fatalf("at the cap: %d, upstream read %d", resp.StatusCode, size.Load())
	}
	if v := testutil.ToFloat64(h.metrics.ProxyRequests.WithLabelValues(ProxyTooLarge)); v != 2 {
		t.Fatalf("too_large = %v", v)
	}
}

func TestProxyStreamsTheAnswerAsItComes(t *testing.T) {
	release := make(chan struct{})
	h, _, _ := proxyHarness(t, http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "text/event-stream")
		io.WriteString(w, "event: message\ndata: one\n\n")
		w.(http.Flusher).Flush()
		<-release
		io.WriteString(w, "event: message\ndata: two\n\n")
	}), 0)

	resp := proxyDo(t, h, http.MethodGet, "/runner/v1/proxy/mcp", nil, nil)
	first := make([]byte, len("event: message\ndata: one\n\n"))
	if _, err := io.ReadFull(resp.Body, first); err != nil || string(first) != "event: message\ndata: one\n\n" {
		t.Fatalf("first chunk = %q, %v", first, err)
	}
	close(release)
	rest, _ := io.ReadAll(resp.Body)
	if string(rest) != "event: message\ndata: two\n\n" {
		t.Fatalf("rest = %q", rest)
	}
}

func TestProxyCutsAnAnswerThatSendsNoDataForTheIdleTime(t *testing.T) {
	h, _, _ := proxyHarness(t, http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		select {
		case <-r.Context().Done():
		case <-time.After(5 * time.Second):
		}
	}), 200*time.Millisecond)

	start := time.Now()
	resp := proxyDo(t, h, http.MethodPost, "/runner/v1/proxy/mcp", strings.NewReader("{}"), nil)
	if resp.StatusCode != http.StatusBadGateway || resp.Header.Get("X-Aixle-Runner-Refusal") != "upstream_unavailable" {
		t.Fatalf("answer = %d %v", resp.StatusCode, resp.Header)
	}
	if time.Since(start) > 3*time.Second {
		t.Fatalf("took %v", time.Since(start))
	}
}

func TestProxyEndsAStreamThatGoesSilentAfterItStarted(t *testing.T) {
	h, _, _ := proxyHarness(t, http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		io.WriteString(w, "data: one\n\n")
		w.(http.Flusher).Flush()
		select {
		case <-r.Context().Done():
		case <-time.After(5 * time.Second):
		}
	}), 200*time.Millisecond)

	start := time.Now()
	resp := proxyDo(t, h, http.MethodGet, "/runner/v1/proxy/mcp", nil, nil)
	body, _ := io.ReadAll(resp.Body)
	if resp.StatusCode != http.StatusOK || string(body) != "data: one\n\n" || time.Since(start) > 3*time.Second {
		t.Fatalf("answer = %d %q after %v", resp.StatusCode, body, time.Since(start))
	}
}

func TestProxyIsNotServedWithoutAGateway(t *testing.T) {
	h := newHarness(t, nil)

	resp := proxyDo(t, h, http.MethodGet, "/runner/v1/proxy/mcp", nil, nil)

	if resp.StatusCode != http.StatusNotFound {
		t.Fatalf("status = %d", resp.StatusCode)
	}
}

func TestForwardedForAddsTheAddressItCameFrom(t *testing.T) {
	r := httptest.NewRequest(http.MethodGet, "/", nil)
	r.RemoteAddr = "10.1.2.3:5555"
	if got := forwardedFor(r); got != "10.1.2.3" {
		t.Fatalf("no header: %q", got)
	}
	r.Header.Set("X-Forwarded-For", "203.0.113.9")
	if got := forwardedFor(r); got != "203.0.113.9, 10.1.2.3" {
		t.Fatalf("with header: %q", got)
	}
}

func TestProxyKeepsForwardingTheBodyWhenTheUpstreamAnswersEarly(t *testing.T) {
	const total = 1 << 20
	var got atomic.Int64
	h, _, _ := proxyHarness(t, http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		// The answer starts before the request is read (the upstream's own server needs full
		// duplex for that as well).
		_ = http.NewResponseController(w).EnableFullDuplex()
		io.WriteString(w, "early;")
		w.(http.Flusher).Flush()
		n, _ := io.Copy(io.Discard, r.Body)
		got.Store(n)
		io.WriteString(w, "done")
	}), 0)

	pr, pw := io.Pipe()
	req, _ := http.NewRequest(http.MethodPost, h.http.URL+"/runner/v1/proxy/mcp", pr) // chunked
	type result struct {
		resp *http.Response
		err  error
	}
	resCh := make(chan result, 1)
	go func() {
		resp, err := http.DefaultClient.Do(req)
		resCh <- result{resp, err}
	}()
	go func() {
		defer pw.Close()
		chunk := make([]byte, 64*1024)
		pw.Write(chunk)
		// Hold the rest back until the answer has begun, so the relay has written its header.
		time.Sleep(300 * time.Millisecond)
		for sent := len(chunk); sent < total; sent += len(chunk) {
			if _, err := pw.Write(chunk); err != nil {
				return
			}
		}
	}()

	res := <-resCh
	if res.err != nil {
		t.Fatal(res.err)
	}
	defer res.resp.Body.Close()
	body, _ := io.ReadAll(res.resp.Body)
	if string(body) != "early;done" || got.Load() != total {
		t.Fatalf("answer = %q, upstream read %d of %d", body, got.Load(), total)
	}
}

func TestProxyEndsARequestWhoseRunnerStopsReading(t *testing.T) {
	finished := make(chan struct{})
	h, _, _ := proxyHarness(t, http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		defer close(finished)
		chunk := make([]byte, 64*1024)
		for r.Context().Err() == nil {
			if _, err := w.Write(chunk); err != nil {
				return
			}
			w.(http.Flusher).Flush()
		}
	}), 0)
	h.server.opts.ProxyWriteTimeout = 200 * time.Millisecond

	// A client that sends the request and never reads the answer.
	conn, err := net.Dial("tcp", strings.TrimPrefix(h.http.URL, "http://"))
	if err != nil {
		t.Fatal(err)
	}
	defer conn.Close()
	io.WriteString(conn, "GET /runner/v1/proxy/mcp HTTP/1.1\r\nHost: relay\r\n\r\n")

	select {
	case <-finished:
	case <-time.After(10 * time.Second):
		t.Fatal("the upstream request was still running: the relay held it for a runner that does not read")
	}
}
