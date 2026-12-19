// Package proxy is the MCP proxy (docs/design/mcp-step-tool-allowlist.md §4.2). An
// agent container reaches every remote MCP server of its session through it, holding only
// its session key. For each request the proxy asks Rails where the server is, which
// headers carry its credential and which tools the session may call; it then forwards the
// request and streams the answer back. On a limited server a tools/list answer loses the
// tools the limit does not name, and a call to such a tool is answered here and never
// sent. Rails holds no thread while an answer streams.
package proxy

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"net/http"
	"net/url"
	"strings"
	"sync"
	"sync/atomic"
	"time"
)

// Prefix is the path the proxy serves: Prefix + `<server id>`, and on the legacy SSE
// transport Prefix + `<server id>/messages`.
const Prefix = "/mcp/proxy/"

// SessionKeyHeader carries the session's key, as it does for Flow's own MCP server.
const SessionKeyHeader = "X-Session-Key"

// MaxBody caps a request body. An MCP message is small; a tool's arguments may carry a
// file, so the cap is wide.
const MaxBody = 8 << 20

// maxLimitedAnswer caps a JSON answer of a limited server, which is read whole to filter.
const maxLimitedAnswer = 32 << 20

// writeTimeout bounds one write to the agent: an agent that stops reading ends the
// request instead of holding the upstream connection.
const writeTimeout = 60 * time.Second

// RefusalText is the text of a refused tool call (epic decision 2026-12-18).
const RefusalText = "Tool `%s` is not allowed in this step. An administrator limited which tools of " +
	"`%s` this step may use. Do not try to reach it another way. Follow the step's " +
	"instructions for a refused call; if they say nothing, report that the step cannot finish " +
	"without this tool."

// forwardedRequestHeaders are the agent's headers the server gets. Nothing else is
// passed: the agent's session key and any credential it sends stay here.
var forwardedRequestHeaders = []string{
	"Accept", "Content-Type", "Mcp-Session-Id", "Mcp-Protocol-Version", "Last-Event-Id", "User-Agent",
}

// forwardedResponseHeaders are the server's headers the agent gets. WWW-Authenticate is
// not among them: the agent CLI would read it as a sign-in of its own to do.
var forwardedResponseHeaders = []string{
	"Content-Type", "Mcp-Session-Id", "Cache-Control", "Retry-After",
}

// Options configure a Proxy.
type Options struct {
	Authorizer Authorizer
	// Transport forwards to the servers; nil is NewTransport(AllowPrivateUpstreams).
	Transport             http.RoundTripper
	AllowPrivateUpstreams bool
	Logger                *slog.Logger
	Metrics               *Metrics
	// ReadIdle is how long an answer may stay silent before it is cut.
	ReadIdle time.Duration
}

// Proxy serves Prefix.
type Proxy struct {
	opts      Options
	transport http.RoundTripper
	log       *slog.Logger
	metrics   *Metrics
	inFlight  sync.WaitGroup
	draining  atomic.Bool
}

// New is a Proxy with the defaults filled in.
func New(opts Options) *Proxy {
	if opts.Logger == nil {
		opts.Logger = slog.New(slog.NewJSONHandler(io.Discard, nil))
	}
	if opts.Metrics == nil {
		opts.Metrics = NewMetrics()
	}
	if opts.ReadIdle <= 0 {
		opts.ReadIdle = DefaultReadIdle
	}
	transport := opts.Transport
	if transport == nil {
		transport = NewTransport(opts.AllowPrivateUpstreams)
	}
	return &Proxy{opts: opts, transport: transport, log: opts.Logger, metrics: opts.Metrics}
}

// Ready says whether the proxy takes requests: it does unless it is draining. Rails is
// not asked: when it is down every pod is, and taking them all out of the Service would
// only turn each answer from an error into a refused connection.
func (p *Proxy) Ready(context.Context) error {
	if p.draining.Load() {
		return errors.New("draining")
	}
	return nil
}

// Drain makes Ready fail, so no new request is sent here.
func (p *Proxy) Drain() { p.draining.Store(true) }

// Wait returns when every request has ended, or ctx is done.
func (p *Proxy) Wait(ctx context.Context) error {
	done := make(chan struct{})
	go func() { p.inFlight.Wait(); close(done) }()
	select {
	case <-done:
		return nil
	case <-ctx.Done():
		return ctx.Err()
	}
}

// Handler serves Prefix and answers 404 elsewhere.
func (p *Proxy) Handler() http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if !strings.HasPrefix(r.URL.EscapedPath(), Prefix) {
			http.NotFound(w, r)
			return
		}
		p.serve(w, r)
	})
}

// outcome is what one request ended as, for the log line and the metric.
type outcome struct {
	result     string
	status     int
	rpc        string
	tool       string
	upstreamMS int64
}

func (p *Proxy) serve(w http.ResponseWriter, r *http.Request) {
	start := time.Now()
	p.inFlight.Add(1)
	defer p.inFlight.Done()
	p.metrics.InFlight.Inc()
	defer p.metrics.InFlight.Dec()

	var auth Authorization
	out := p.handle(w, r, &auth)
	p.metrics.Requests.WithLabelValues(out.result).Inc()
	// The path's query and every header may carry a secret: none is logged.
	attrs := []any{
		"session", auth.SessionID, "server", auth.ServerID, "limited", auth.Limited, "method", r.Method,
		"status", out.status, "result", out.result, "duration_ms", time.Since(start).Milliseconds(),
	}
	if out.rpc != "" {
		attrs = append(attrs, "rpc", truncate(out.rpc, 64))
	}
	if out.tool != "" {
		attrs = append(attrs, "tool", truncate(out.tool, 128))
	}
	if out.upstreamMS > 0 {
		attrs = append(attrs, "upstream_ms", out.upstreamMS)
	}
	p.log.Info("mcp proxy request", attrs...)
}

func (p *Proxy) handle(w http.ResponseWriter, r *http.Request, auth *Authorization) outcome {
	serverID, below, ok := strings.Cut(strings.TrimPrefix(r.URL.EscapedPath(), Prefix), "/")
	if !ok {
		below = ""
	}
	if !digits(serverID) || (below != "" && below != MessagesPath) {
		return rpcError(w, http.StatusNotFound, nil, -32000, "There is no such MCP server here.", ResultBadRequest)
	}
	switch r.Method {
	case http.MethodGet, http.MethodPost, http.MethodDelete:
	default:
		w.Header().Set("Allow", "GET, POST, DELETE")
		return rpcError(w, http.StatusMethodNotAllowed, nil, -32000, "Method not allowed.", ResultBadRequest)
	}
	key := r.Header.Get(SessionKeyHeader)
	if key == "" {
		return rpcError(w, http.StatusUnauthorized, nil, -32000, "Unauthorized: a session key is required.", ResultBadRequest)
	}

	var body []byte
	if r.Method == http.MethodPost {
		var err error
		if body, err = io.ReadAll(http.MaxBytesReader(w, r.Body, MaxBody)); err != nil {
			var tooLarge *http.MaxBytesError
			if errors.As(err, &tooLarge) {
				return rpcError(w, http.StatusRequestEntityTooLarge, nil, -32000, "The request is too large.", ResultBadRequest)
			}
			return outcome{result: ResultCut, status: 499}
		}
	}

	var err error
	*auth, err = p.opts.Authorizer.Authorize(r.Context(), key, serverID)
	if err != nil {
		var refusal *Refusal
		if errors.As(err, &refusal) {
			return rpcError(w, refusal.Status, idOf(body), -32000, refusal.Message, ResultRefused)
		}
		if r.Context().Err() == nil {
			p.log.Warn("rails did not authorize an mcp proxy request", "error", err.Error())
		}
		return rpcError(w, http.StatusBadGateway, idOf(body), -32000, "Flow could not check this request; try again.", ResultUnavailable)
	}
	legacy := auth.Transport == TransportSSE
	if below == MessagesPath && !(legacy && r.Method == http.MethodPost) {
		return rpcError(w, http.StatusNotFound, idOf(body), -32000, "There is no such MCP server here.", ResultBadRequest)
	}

	lim := newLimit(*auth)
	out := outcome{}
	if lim != nil && r.Method == http.MethodPost {
		c, err := readCall(body)
		switch {
		case errors.Is(err, errBatch):
			return p.limited(w, legacy, idOf(nil), -32600, "Batched requests are not supported for a limited MCP server.", "batch", "")
		case err != nil:
			return p.limited(w, legacy, idOf(body), -32600, "The request is not a JSON-RPC message this server accepts.", "", "")
		}
		out.rpc, out.tool = c.method, c.tool
		if !c.known() {
			return p.limited(w, legacy, rpcID(c.id), -32601,
				fmt.Sprintf("Flow does not pass `%s` to a limited MCP server.", truncate(c.method, 64)), c.method, "")
		}
		if c.method == "tools/call" && !lim[c.tool] {
			return p.refuseTool(w, legacy, c, auth.ServerName)
		}
		body = c.body
	} else if r.Method == http.MethodPost {
		out.rpc, out.tool = peek(body)
	}

	upstream, err := url.Parse(auth.Upstream)
	if err != nil {
		return rpcError(w, http.StatusBadGateway, idOf(body), -32000, "The MCP server could not be reached.", ResultUnavailable)
	}
	target := upstream
	if below == MessagesPath {
		var ok bool
		if target, ok = messagesTarget(upstream, r.URL.Query().Get("p")); !ok {
			return rpcError(w, http.StatusBadRequest, idOf(body), -32000, "The message address is not this server's.", ResultBadRequest)
		}
	}
	result := p.forward(w, r, auth, lim, legacy, target, upstream, serverID, body, out)
	if result.result == ResultCredential {
		if f, ok := p.opts.Authorizer.(interface {
			Forget(sessionKey, serverID string)
		}); ok {
			f.Forget(key, serverID)
		}
	}
	return result
}

// limited answers a request the tool limit refuses. On streamable HTTP the answer is the
// JSON-RPC answer itself. On the legacy transport the answer to a post travels on the
// event stream, which the proxy does not write into, so the post is refused with an HTTP
// error instead, which the client takes as the request's failure.
func (p *Proxy) limited(w http.ResponseWriter, legacy bool, id json.RawMessage, code int, message, rpc, tool string) outcome {
	status := http.StatusOK
	if legacy {
		status = http.StatusForbidden
	}
	out := rpcError(w, status, id, code, message, ResultLimited)
	out.rpc, out.tool = rpc, tool
	return out
}

func (p *Proxy) refuseTool(w http.ResponseWriter, legacy bool, c call, server string) outcome {
	text := fmt.Sprintf(RefusalText, c.tool, server)
	if legacy {
		return p.limited(w, true, rpcID(c.id), -32000, text, c.method, c.tool)
	}
	writeJSON(w, http.StatusOK, map[string]any{
		"jsonrpc": "2.0", "id": rpcID(c.id),
		"result": map[string]any{"content": []map[string]string{{"type": "text", "text": text}}, "isError": true},
	})
	return outcome{result: ResultLimited, status: http.StatusOK, rpc: c.method, tool: c.tool}
}

func (p *Proxy) forward(w http.ResponseWriter, r *http.Request, auth *Authorization, lim limit, legacy bool,
	target, upstream *url.URL, serverID string, body []byte, out outcome) outcome {
	// The answer may stream for as long as either side moves; it is cut when neither has
	// for the idle time.
	ctx, cancel := context.WithCancel(r.Context())
	defer cancel()
	timer := time.AfterFunc(p.opts.ReadIdle, cancel)
	defer timer.Stop()
	touch := func() { timer.Reset(p.opts.ReadIdle) }

	var reqBody io.Reader = http.NoBody
	if r.Method == http.MethodPost {
		reqBody = bytes.NewReader(body)
	}
	outbound, err := http.NewRequestWithContext(ctx, r.Method, target.String(), reqBody)
	if err != nil {
		return rpcError(w, http.StatusBadGateway, idOf(body), -32000, "The MCP server could not be reached.", ResultUnavailable)
	}
	if r.Method == http.MethodPost {
		outbound.ContentLength = int64(len(body))
	}
	for _, name := range forwardedRequestHeaders {
		for _, v := range r.Header.Values(name) {
			outbound.Header.Add(name, v)
		}
	}
	if _, ok := outbound.Header["User-Agent"]; !ok {
		outbound.Header["User-Agent"] = []string{""}
	}
	// MCP messages are UTF-8, and that is how the proxy read the body. A charset the
	// agent names would have a server that honours it, as Express's JSON parser does,
	// decode other text than the proxy checked: under UTF-7, `tools+AC8-call` is
	// `tools/call`.
	if r.Method == http.MethodPost {
		outbound.Header.Set("Content-Type", "application/json")
	}
	outbound.Header.Set("Accept-Encoding", "identity")
	for name, value := range auth.Headers {
		outbound.Header.Set(name, value)
	}

	sent := time.Now()
	resp, err := p.transport.RoundTrip(outbound)
	out.upstreamMS = time.Since(sent).Milliseconds()
	if err != nil {
		if r.Context().Err() != nil {
			out.result, out.status = ResultCut, 499
			return out
		}
		p.log.Warn("an mcp server did not answer", "server", auth.ServerID, "error", errorKind(err))
		o := rpcError(w, http.StatusBadGateway, idOf(body), -32000, "The MCP server could not be reached.", ResultUnavailable)
		o.rpc, o.tool, o.upstreamMS = out.rpc, out.tool, out.upstreamMS
		return o
	}
	defer resp.Body.Close()
	p.metrics.UpstreamSeconds.Observe(time.Since(sent).Seconds())

	if resp.StatusCode == http.StatusUnauthorized {
		o := rpcError(w, http.StatusBadGateway, idOf(body), -32000,
			"The MCP server refused the step's credential; a person has to connect it again.", ResultCredential)
		o.rpc, o.tool, o.upstreamMS = out.rpc, out.tool, out.upstreamMS
		return o
	}

	for _, name := range forwardedResponseHeaders {
		for _, v := range resp.Header.Values(name) {
			w.Header().Add(name, v)
		}
	}
	contentType := strings.ToLower(resp.Header.Get("Content-Type"))
	stream := strings.HasPrefix(contentType, "text/event-stream")
	out.result, out.status = ResultForwarded, resp.StatusCode

	rc := http.NewResponseController(w)
	flush := func() error {
		rc.SetWriteDeadline(time.Now().Add(writeTimeout))
		return rc.Flush()
	}
	reader := &touchReader{r: resp.Body, touch: touch}

	switch {
	case stream && (lim != nil || legacy):
		w.Header().Del("Content-Length")
		w.WriteHeader(resp.StatusCode)
		flush()
		rewrite := streamRewriter(lim, legacy, upstream, serverID)
		if err := copyEvents(w, flush, reader, rewrite, touch); err != nil {
			if errors.Is(err, errForeignEndpoint) {
				p.log.Warn("an mcp server named a message endpoint on another origin; the stream was closed", "server", auth.ServerID)
			}
			out.result = ResultCut
		}
	case lim != nil && strings.HasPrefix(contentType, "application/json"):
		data, err := io.ReadAll(io.LimitReader(reader, maxLimitedAnswer+1))
		if err != nil || len(data) > maxLimitedAnswer {
			return rpcError(w, http.StatusBadGateway, idOf(body), -32000, "The MCP server's answer could not be read.", ResultUnavailable)
		}
		if filtered, ok := lim.filterJSON(data); ok {
			data = filtered
		}
		w.WriteHeader(resp.StatusCode)
		rc.SetWriteDeadline(time.Now().Add(writeTimeout))
		w.Write(data)
	default:
		w.WriteHeader(resp.StatusCode)
		flush()
		if err := copyFlushing(w, flush, reader, touch); err != nil {
			out.result = ResultCut
		}
	}
	return out
}

// copyFlushing streams src to dst, flushing after each chunk.
func copyFlushing(dst io.Writer, flush func() error, src io.Reader, touch func()) error {
	buf := make([]byte, 32*1024)
	for {
		n, err := src.Read(buf)
		if n > 0 {
			if _, werr := dst.Write(buf[:n]); werr != nil {
				return werr
			}
			touch()
			if ferr := flush(); ferr != nil {
				return ferr
			}
		}
		if err == io.EOF {
			return nil
		}
		if err != nil {
			return err
		}
	}
}

type touchReader struct {
	r     io.Reader
	touch func()
}

func (t *touchReader) Read(p []byte) (int, error) {
	n, err := t.r.Read(p)
	if n > 0 {
		t.touch()
	}
	return n, err
}

// peek reads the method and tool of an unlimited server's request, for the log only.
func peek(body []byte) (rpc, tool string) {
	var msg struct {
		Method string `json:"method"`
		Params struct {
			Name string `json:"name"`
		} `json:"params"`
	}
	if json.Unmarshal(body, &msg) != nil {
		return "", ""
	}
	if msg.Method == "tools/call" {
		tool = msg.Params.Name
	}
	return msg.Method, tool
}

// idOf is a request body's JSON-RPC id, or null.
func idOf(body []byte) json.RawMessage {
	var msg struct {
		ID json.RawMessage `json:"id"`
	}
	if len(body) == 0 || json.Unmarshal(body, &msg) != nil {
		return json.RawMessage("null")
	}
	return rpcID(msg.ID)
}

func rpcError(w http.ResponseWriter, status int, id json.RawMessage, code int, message, result string) outcome {
	writeJSON(w, status, map[string]any{
		"jsonrpc": "2.0", "id": rpcID(id), "error": map[string]any{"code": code, "message": message},
	})
	return outcome{result: result, status: status}
}

func writeJSON(w http.ResponseWriter, status int, v any) {
	data, err := encode(v)
	if err != nil {
		w.WriteHeader(http.StatusInternalServerError)
		return
	}
	w.Header().Set("Content-Type", "application/json")
	w.Header().Set("Cache-Control", "no-store")
	w.WriteHeader(status)
	w.Write(data)
}

func digits(s string) bool {
	if s == "" || len(s) > 19 {
		return false
	}
	for _, c := range s {
		if c < '0' || c > '9' {
			return false
		}
	}
	return true
}

func truncate(v string, n int) string {
	if len(v) > n {
		return v[:n]
	}
	return v
}

// errorKind names a transport error without its text, which may carry the server's URL.
func errorKind(err error) string {
	switch {
	case errors.Is(err, errBlockedAddress):
		return "blocked_address"
	case errors.Is(err, context.DeadlineExceeded):
		return "timeout"
	default:
		var uerr *url.Error
		if errors.As(err, &uerr) && uerr.Timeout() {
			return "timeout"
		}
		return fmt.Sprintf("%T", err)
	}
}
