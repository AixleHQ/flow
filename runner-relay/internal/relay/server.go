// Package relay is the service: the `GET /runner/v1/tunnel` upgrade, the registry of
// connected machines, the drain, the browser's edge handler (`/t/<token>/<surface>/…`),
// the signals from the platform and the reconcile pass
// (docs/design/agent-runtimes/runner-relay.md §3.1, §5.3, §5.4, §7, §8).
package relay

import (
	"context"
	"encoding/json"
	"errors"
	"log/slog"
	"net/http"
	"regexp"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"github.com/coder/websocket"

	"github.com/aixlehq/aixle-runner-relay/internal/config"
	"github.com/aixlehq/aixle-runner-relay/internal/rails"
	"github.com/aixlehq/aixle-runner-relay/internal/ticket"
	"github.com/aixlehq/aixle-runner/protocol/tunnel"
)

const (
	// Path is the runner's entry point.
	Path = "/runner/v1/tunnel"
	// Subprotocol is the WebSocket subprotocol of relay protocol 1.
	Subprotocol = "aixle-runner-relay.v1"

	protocolHeader = "X-Aixle-Runner-Protocol"
	versionHeader  = "X-Aixle-Runner-Version"
	// closeInternal is the WebSocket code for a failure of the relay's own.
	closeInternal  = 1011
	closeGoingAway = 1001
)

// semver is Semantic Versioning 2.0's own expression, the check the gateway makes of
// X-Aixle-Runner-Version.
var semver = regexp.MustCompile(`^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)` +
	`(?:-((?:0|[1-9]\d*|\d*[a-zA-Z-][0-9a-zA-Z-]*)(?:\.(?:0|[1-9]\d*|\d*[a-zA-Z-][0-9a-zA-Z-]*))*))?` +
	`(?:\+([0-9a-zA-Z-]+(?:\.[0-9a-zA-Z-]+)*))?$`)

// Options configure a Server.
type Options struct {
	// Role is config.RoleFull (the default) or config.RoleStateless, which serves the ops
	// long-poll and the callback proxy only (§10.2.6).
	Role     string
	Verifier *ticket.Verifier
	Guard    ticket.Guard
	Metrics  *Metrics
	Logger   *slog.Logger
	// Registry is the table of machines; nil is the in-memory one.
	Registry Registry
	// Rails answers the short calls of §8.2; nil leaves the browser path with the
	// registry alone, and the reconcile pass off.
	Rails RailsAPI
	// Gateway authorizes the callback proxy's requests (§10.3); nil leaves
	// `/runner/v1/proxy/` unserved.
	Gateway ProxyAuthorizer
	// OpsReader makes the ops long-poll's short reads, and OpsHub holds its subscription;
	// without both `/runner/v1/ops` is not served. OpsMaxWaiting caps the requests held at
	// once; zero is DefaultOpsMaxWaiting.
	OpsReader     OpsReader
	OpsHub        *OpsHub
	OpsMaxWaiting int
	// ProxyReadIdle is how long a proxied request may go without data; zero is 900 s.
	ProxyReadIdle time.Duration
	// ProxyWriteTimeout is how long one write of a proxied answer to the runner may take;
	// zero is 60 s.
	ProxyWriteTimeout time.Duration
	// CheckInterval is the reconcile pass's period; zero is 60 s.
	CheckInterval time.Duration
	// SignalIdle is how long the subscription may be quiet before it is pinged; zero is 15 s.
	SignalIdle time.Duration

	// The limits offered in HELLO (§5.3); zero takes the package's defaults.
	MaxFrame     int
	MaxStreams   int
	Window       int
	PingInterval time.Duration
	// HandshakeTimeout bounds the HELLO exchange; zero is 10 s.
	HandshakeTimeout time.Duration
	// GuardTimeout bounds the call to Redis that records a ticket id; zero is 3 s.
	GuardTimeout time.Duration
	// Clock is passed to the tunnel sessions; nil is the real one.
	Clock tunnel.Clock
}

// RailsAPI is what the relay asks of the platform (§8.2); internal/rails.Client is it.
type RailsAPI interface {
	Holders(ctx context.Context, routeToken string) (rails.Holder, error)
	Checks(ctx context.Context, machines []rails.Machine) ([]bool, error)
}

// Server is the relay: the tunnel endpoint and the browser's edge.
type Server struct {
	opts     Options
	log      *slog.Logger
	registry Registry
	metrics  *Metrics

	// routeGen counts the changes of a session's route that signals and the reconcile
	// pass made, under routeMu with the registry write itself: a `holders` answer is
	// newer than the registry only if the count did not move during its call.
	routeMu  sync.Mutex
	routeGen uint64

	ops *opsService
	// cutting is set when the shutdown gives up waiting for proxy requests and closes them.
	cutting atomic.Bool
	// proxyWG counts the proxy handlers that are running, so that the shutdown can wait for
	// the ones it cut to record their result before the process ends.
	proxyWG sync.WaitGroup

	// proxyTransport carries the callback proxy's forwards.
	proxyTransport *http.Transport

	mu       sync.Mutex
	draining bool
	wg       sync.WaitGroup // one per connected machine, until its session ended

	// The signal subscription and the reconcile loop, for /readyz (§2.4). A part that
	// was never started is not asked about.
	signalsExpected   atomic.Bool
	subscribed        atomic.Bool
	reconcileExpected atomic.Bool
	lastPass          atomic.Int64 // unix nanoseconds of the last pass that ended
	reconcileNow      chan struct{}
}

// New returns a Server.
func New(opts Options) *Server {
	if opts.Logger == nil {
		opts.Logger = slog.New(slog.NewJSONHandler(discard{}, nil))
	}
	if opts.Metrics == nil {
		opts.Metrics = NewMetrics()
	}
	if opts.HandshakeTimeout == 0 {
		opts.HandshakeTimeout = 10 * time.Second
	}
	if opts.GuardTimeout == 0 {
		opts.GuardTimeout = 3 * time.Second
	}
	if opts.Registry == nil {
		opts.Registry = NewRegistry()
	}
	if opts.ProxyWriteTimeout == 0 {
		opts.ProxyWriteTimeout = DefaultProxyWriteTimeout
	}
	if opts.ProxyReadIdle == 0 {
		opts.ProxyReadIdle = DefaultProxyReadIdle
	}
	s := &Server{proxyTransport: newProxyTransport(), opts: opts, log: opts.Logger, registry: opts.Registry, metrics: opts.Metrics, reconcileNow: make(chan struct{}, 1)}
	if opts.OpsReader != nil && opts.OpsHub != nil {
		s.ops = newOpsService(s)
	}
	return s
}

func (s *Server) stateless() bool { return s.opts.Role == config.RoleStateless }

type discard struct{}

func (discard) Write(p []byte) (int, error) { return len(p), nil }

// Registry is the connected machines.
func (s *Server) Registry() Registry { return s.registry }

// Handler serves the tunnel upgrade, the browser's edge, the callback proxy and the ops
// long-poll. The `stateless` role serves the last two only and answers `404` to the rest.
func (s *Server) Handler() http.Handler {
	mux := http.NewServeMux()
	if !s.stateless() {
		mux.HandleFunc("GET "+Path, s.upgrade)
		mux.HandleFunc(EdgePrefix, s.edge)
	}
	if s.ops != nil {
		mux.HandleFunc("GET "+OpsPath, s.ops.serve)
	}
	if s.opts.Gateway == nil {
		return mux
	}
	// Ahead of the mux, which would redirect a path with `..` or `//` to its cleaned
	// form: the path is the agent's, and the gateway decides whether it passes.
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if strings.HasPrefix(r.URL.EscapedPath(), ProxyPrefix) {
			s.proxy(w, r)
			return
		}
		mux.ServeHTTP(w, r)
	})
}

// Ready says whether the service takes new connections. The `stateless` role is ready
// unless it is draining: Redis is shared by every pod, so a check of it would take all of
// them out of the Service at once, when a Redis outage only turns the waits into short polls
// and the proxy does not use Redis (§10.2.6). The `full` role: Redis answers (a ticket
// cannot be accepted without it), the signal subscription is live, the last
// reconcile pass is not older than three intervals, and no drain is under way. It does
// not depend on Rails being up: a pass that Rails did not answer still counts, so a
// Rails outage does not take down the connections that are open (§2.4).
func (s *Server) Ready(ctx context.Context) error {
	if s.Draining() {
		return errors.New("draining")
	}
	if s.stateless() {
		return nil
	}
	if err := s.opts.Guard.Ping(ctx); err != nil {
		return err
	}
	if s.signalsExpected.Load() && !s.subscribed.Load() {
		return errors.New("the signal subscription is not live")
	}
	if s.reconcileExpected.Load() {
		last := s.lastPass.Load()
		if last == 0 || time.Since(time.Unix(0, last)) > 3*s.checkInterval() {
			return errors.New("the last reconcile pass is too old")
		}
	}
	return nil
}

// Draining says whether Drain was called.
func (s *Server) Draining() bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.draining
}

// Drain stops taking connections and sends GOAWAY on every open one: the runners
// reconnect, and each connection closes when its last stream ended (§5.4). It is
// called on shutdown and from the admin port.
func (s *Server) Drain() {
	s.mu.Lock()
	s.draining = true
	s.mu.Unlock()
	if s.ops != nil {
		s.ops.drain()
	}
	for _, m := range s.registry.All() {
		if err := m.sess.GoAway(); err != nil {
			s.log.Debug("GOAWAY not sent", "environment_id", m.EnvironmentID, "error", err.Error())
		}
	}
}

// ShutdownStateless ends a `stateless` process: it drains (every ops wait answers at once, new
// ops requests get `503`, `/readyz` fails), stops accepting, and gives the requests that are
// open, the callback proxy's long ones, up to grace to finish. What is left is closed and
// counted as `cut` (§10.2.6).
func (s *Server) ShutdownStateless(srv *http.Server, grace time.Duration) error {
	s.Drain()
	ctx, cancel := context.WithTimeout(context.Background(), grace)
	defer cancel()
	err := srv.Shutdown(ctx)
	if err != nil {
		s.cutting.Store(true)
		srv.Close()
		// Close does not wait for the handlers: the cut ones count `cut` as they unwind.
		s.proxyWG.Wait()
	}
	return err
}

// Wait returns when every connection has ended, or with ctx's error.
func (s *Server) Wait(ctx context.Context) error {
	done := make(chan struct{})
	go func() { s.wg.Wait(); close(done) }()
	select {
	case <-done:
		return nil
	case <-ctx.Done():
		return ctx.Err()
	}
}

// CloseAll closes the connections that are left, with 1001 going away, and waits for
// their goroutines.
func (s *Server) CloseAll() {
	for _, m := range s.registry.All() {
		m.CloseWith(closeGoingAway, "relay shutting down")
	}
	s.wg.Wait()
}

func (s *Server) upgrade(w http.ResponseWriter, r *http.Request) {
	// The same order as the gateway's (PROTOCOL.md §3): the version headers, then the
	// credential. The subprotocol is part of the version.
	if r.Header.Get(protocolHeader) != "1" || !offers(r, Subprotocol) {
		s.refuse(w, ResultVersion, http.StatusBadRequest, "unsupported_protocol",
			"This relay speaks runner protocol 1 and the WebSocket subprotocol "+Subprotocol+". Update aixle-runner.")
		return
	}
	runnerVersion := r.Header.Get(versionHeader)
	if len(runnerVersion) > 255 || !semver.MatchString(runnerVersion) {
		s.refuse(w, ResultVersion, http.StatusBadRequest, "invalid_runner_version",
			"X-Aixle-Runner-Version must be a semantic version (SemVer 2.0).")
		return
	}
	token, ok := bearer(r)
	if !ok {
		s.refuse(w, ResultBadTicket, http.StatusUnauthorized, "invalid_ticket", "The ticket is missing, malformed, forged or expired.")
		return
	}
	claims, err := s.opts.Verifier.Verify(token)
	if err != nil {
		s.refuse(w, ResultBadTicket, http.StatusUnauthorized, "invalid_ticket", "The ticket is missing, malformed, forged or expired.")
		return
	}
	if s.Draining() {
		w.Header().Set("Retry-After", "2")
		s.refuse(w, ResultUnavailable, http.StatusServiceUnavailable, "unavailable", "The relay is restarting. Try again.")
		return
	}
	// Single use. Redis down is no refusal of the ticket: no connection is accepted
	// without the record (§3.1), and the runner backs off and mints a new ticket.
	gctx, cancel := context.WithTimeout(r.Context(), s.opts.GuardTimeout)
	fresh, err := s.opts.Guard.Claim(gctx, claims.ID)
	cancel()
	if err != nil {
		s.log.Error("recording a ticket id failed", "environment_id", claims.EnvironmentID, "error", err.Error())
		w.Header().Set("Retry-After", "2")
		s.refuse(w, ResultUnavailable, http.StatusServiceUnavailable, "unavailable", "The relay cannot take connections now. Try again.")
		return
	}
	if !fresh {
		s.refuse(w, ResultReplayed, http.StatusForbidden, "ticket_replayed", "The ticket was used already.")
		return
	}

	c, err := websocket.Accept(w, r, &websocket.AcceptOptions{Subprotocols: []string{Subprotocol}})
	if err != nil {
		// Accept answered the request itself.
		s.metrics.TunnelConnects.WithLabelValues(ResultHandshake).Inc()
		s.log.Warn("the WebSocket upgrade failed", "environment_id", claims.EnvironmentID, "error", err.Error())
		return
	}
	s.serve(r.Context(), c, claims, runnerVersion)
}

// serve runs one machine's connection until its session ends.
func (s *Server) serve(ctx context.Context, c *websocket.Conn, claims ticket.Claims, runnerVersion string) {
	conn := tunnel.NewWSConn(c)
	cfg := tunnel.Config{
		MaxFrame: s.opts.MaxFrame, MaxStreams: s.opts.MaxStreams, Window: s.opts.Window,
		PingInterval: s.opts.PingInterval, Clock: s.opts.Clock, Logger: s.log,
	}
	m := &Machine{
		EnvironmentID: claims.EnvironmentID, RunnerID: claims.RunnerID, RunnerVersion: runnerVersion,
		ConnectedAt: time.Now(), conn: conn,
	}
	if claims.SessionID != nil {
		m.SessionID = *claims.SessionID
		cfg.SessionID = *claims.SessionID
	}
	m.sess = tunnel.NewRelay(conn, cfg)
	s.newProxy(m)
	log := s.log.With("environment_id", m.EnvironmentID, "runner_id", m.RunnerID, "session_id", m.SessionID,
		"runner_version", runnerVersion)

	// A panic below closes this machine's connection, not the process.
	defer func() {
		if p := recover(); p != nil {
			log.Error("a panic in a tunnel connection", "panic", p)
			conn.Close(closeInternal, "internal error")
			m.sess.Close()
		}
	}()

	hctx, cancel := context.WithTimeout(ctx, s.opts.HandshakeTimeout)
	err := m.sess.Handshake(hctx)
	cancel()
	if err != nil {
		s.metrics.TunnelConnects.WithLabelValues(ResultHandshake).Inc()
		log.Warn("the tunnel handshake failed", "error", err.Error())
		return
	}

	// The registry holds a machine only once it is up, so a connection that fails its
	// HELLO never takes the place of a working one.
	s.wg.Add(1)
	defer s.wg.Done()
	if old := s.registry.Add(m); old != nil {
		s.metrics.Replaced.Inc()
		log.Info("a newer connection replaces the machine's older one")
		// Not waited for: the old runner may be gone, and its close handshake takes seconds.
		go old.CloseWith(tunnel.CloseReplaced, "replaced")
	}
	s.metrics.TunnelConnects.WithLabelValues(ResultOK).Inc()
	s.metrics.MachinesConnected.Set(float64(s.registry.Len()))
	log.Info("a machine connected")
	// A drain that began while this connection was completing its HELLO has not seen it in the
	// registry: Drain sets the flag first and then reads the registry, and this adds first and
	// then reads the flag, so one of the two sees the other.
	if s.Draining() {
		m.sess.GoAway()
	}

	<-m.sess.Done()
	m.transport.CloseIdleConnections()
	s.registry.Remove(m)
	s.metrics.MachinesConnected.Set(float64(s.registry.Len()))
	log.Info("a machine disconnected", "reason", errString(m.sess.Err()), "seconds", int(time.Since(m.ConnectedAt).Seconds()))
}

func errString(err error) string {
	if err == nil {
		return ""
	}
	return err.Error()
}

// refuse answers with the gateway's JSON refusal shape (PROTOCOL.md §3).
func (s *Server) refuse(w http.ResponseWriter, result string, status int, code, message string) {
	s.metrics.TunnelConnects.WithLabelValues(result).Inc()
	w.Header().Set("Content-Type", "application/json")
	w.Header().Set("Cache-Control", "no-store")
	w.WriteHeader(status)
	json.NewEncoder(w).Encode(map[string]string{"error": code, "message": message})
}

// bearer is the credential of `Authorization: Bearer <token>`.
func bearer(r *http.Request) (string, bool) {
	scheme, token, ok := strings.Cut(r.Header.Get("Authorization"), " ")
	if !ok || scheme != "Bearer" || token == "" || strings.ContainsAny(token, " \t") {
		return "", false
	}
	return token, true
}

// offers says whether the request lists a WebSocket subprotocol.
func offers(r *http.Request, want string) bool {
	for _, line := range r.Header.Values("Sec-WebSocket-Protocol") {
		for _, p := range strings.Split(line, ",") {
			if strings.TrimSpace(p) == want {
				return true
			}
		}
	}
	return false
}
