// Package server answers every host of the pages domain (docs/design/interactive-pages.md
// §6.1–§6.5, §6.9): a page's shell (Flow's chat and review code, the unlock page and the
// API it calls), its canvas (published files behind signed URLs, with the canvas
// toolkit), and its live app (a reverse proxy to the page session's port).
package server

import (
	"context"
	"encoding/json"
	"log/slog"
	"math"
	"net"
	"net/http"
	"net/netip"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"github.com/aixlehq/aixle-pages/internal/assets"
	"github.com/aixlehq/aixle-pages/internal/events"
	"github.com/aixlehq/aixle-pages/internal/host"
	"github.com/aixlehq/aixle-pages/internal/rails"
	"github.com/aixlehq/aixle-pages/internal/ratelimit"
	"github.com/aixlehq/aixle-pages/internal/signing"
	"github.com/aixlehq/aixle-pages/internal/storage"
)

// Lifetimes of what the service signs.
const (
	CanvasURLLifetime    = 4 * time.Hour
	AccessCookieLifetime = 30 * 24 * time.Hour
	AppEntryLifetime     = 2 * time.Minute
	AppCookieLifetime    = 12 * time.Hour
	// MemberAppCookieLifetime is the app cookie of a member who entered from Flow. The
	// cookie does not name the member, so nothing ends it when they are removed from the
	// project: it is kept short.
	MemberAppCookieLifetime = time.Hour
	// canvasRounding makes the canvas URLs of one version alike for a while, so the
	// browser's cache serves a reload.
	canvasRounding = 10 * time.Minute
)

// Options configure a Server.
type Options struct {
	Domain    host.Domain
	Insecure  bool
	AppOrigin string // the Flow app's origin, allowed to frame pages; may be empty
	// TrustProxy takes the client's address from X-Forwarded-For (forwardedClient).
	TrustProxy bool
	AbuseEmail string

	Rails   *rails.Client
	Pages   *rails.PageCache
	Signer  *signing.Signer
	Store   storage.Store
	Limiter *ratelimit.Limiter // nil: no flood guard
	Hub     *events.Hub
	// Ping says whether Redis answers, for /readyz.
	Ping func(ctx context.Context) error

	Logger *slog.Logger
	Now    func() time.Time

	// PingInterval is the event stream's keep-alive; StreamLifetime ends a stream so
	// the browser reconnects and is authorized again.
	PingInterval   time.Duration
	StreamLifetime time.Duration
	// AppTransport carries the live app proxy's requests; nil builds one.
	AppTransport http.RoundTripper
	// AppAccessCheck is how often an open connection to the live app (a WebSocket) is
	// checked against the access it was opened with.
	AppAccessCheck time.Duration
}

// Server is the pages service's public handler.
type Server struct {
	opt    Options
	scheme string
	log    *slog.Logger
	now    func() time.Time

	basic      *ttlCache[int]
	appTargets *ttlCache[appTargetResult]
	transport  http.RoundTripper
	htmlReads  chan struct{}

	draining     atomic.Bool
	shutdown     chan struct{}
	shutdownOnce sync.Once
	lastRedisLog atomic.Int64
}

// New returns a Server.
func New(opt Options) *Server {
	if opt.Logger == nil {
		opt.Logger = slog.Default()
	}
	if opt.Now == nil {
		opt.Now = time.Now
	}
	if opt.PingInterval <= 0 {
		opt.PingInterval = 20 * time.Second
	}
	if opt.StreamLifetime <= 0 {
		opt.StreamLifetime = 15 * time.Minute
	}
	if opt.AppAccessCheck <= 0 {
		opt.AppAccessCheck = 15 * time.Second
	}
	scheme := "https"
	if opt.Insecure {
		scheme = "http"
	}
	transport := opt.AppTransport
	if transport == nil {
		transport = &http.Transport{
			DialContext:           (&net.Dialer{Timeout: 10 * time.Second, KeepAlive: 30 * time.Second}).DialContext,
			MaxIdleConnsPerHost:   16,
			IdleConnTimeout:       90 * time.Second,
			TLSHandshakeTimeout:   10 * time.Second,
			ExpectContinueTimeout: time.Second,
		}
	}
	return &Server{
		opt:        opt,
		scheme:     scheme,
		log:        opt.Logger,
		now:        opt.Now,
		basic:      newTTLCache[int](60*time.Second, opt.Now),
		appTargets: newTTLCache[appTargetResult](5*time.Second, opt.Now),
		transport:  transport,
		htmlReads:  make(chan struct{}, htmlReadSlots),
		shutdown:   make(chan struct{}),
	}
}

// Ready implements admin.Service.
func (s *Server) Ready(ctx context.Context) error {
	if s.draining.Load() {
		return errDraining
	}
	if s.opt.Ping == nil {
		return nil
	}
	return s.opt.Ping(ctx)
}

type serverError string

func (e serverError) Error() string { return string(e) }

const errDraining = serverError("shutting down")

// Drain fails /readyz and ends the event streams, so a shutdown does not wait on them.
func (s *Server) Drain() {
	s.draining.Store(true)
	s.shutdownOnce.Do(func() { close(s.shutdown) })
}

var permissionsPolicy = "camera=(), microphone=(), geolocation=(), payment=(), usb=(), serial=(), bluetooth=(), hid=()"

// baseHeaders go on every response of every origin.
var baseHeaders = map[string]string{
	"X-Content-Type-Options": "nosniff",
	"Referrer-Policy":        "no-referrer",
	"Permissions-Policy":     permissionsPolicy,
	"X-Robots-Tag":           "noindex",
}

func (s *Server) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	h := w.Header()
	for k, v := range baseHeaders {
		h.Set(k, v)
	}
	t, ok := s.opt.Domain.Parse(r.Host)
	if !ok {
		h.Set("Cross-Origin-Opener-Policy", "same-origin")
		plain(w, http.StatusNotFound, "Not found")
		return
	}
	switch t.Kind {
	case host.Shell:
		s.serveShell(w, r, t.ID)
	case host.Canvas:
		s.serveCanvas(w, r, t.ID)
	case host.App:
		s.serveApp(w, r, t.ID)
	}
}

// ---- origins and policies --------------------------------------------------------------

func (s *Server) origin(id string, kind host.Kind) string {
	return s.opt.Domain.Origin(s.scheme, host.Target{ID: id, Kind: kind})
}

func (s *Server) shellAncestors() string {
	if s.opt.AppOrigin == "" {
		return "'none'"
	}
	return s.opt.AppOrigin
}

// framedAncestors is who may frame a canvas or a live app: the page's shell and the
// Flow app.
func (s *Server) framedAncestors(id string) string {
	a := s.origin(id, host.Shell)
	if s.opt.AppOrigin != "" {
		a += " " + s.opt.AppOrigin
	}
	return a
}

func (s *Server) shellCSP(id string) string {
	return "default-src 'none'; script-src 'self'; style-src 'self' 'unsafe-inline'; img-src 'self' data:; font-src 'self' data:; " +
		"connect-src 'self'; frame-src " + s.origin(id, host.Canvas) + " " + s.origin(id, host.App) + "; form-action 'none'; " +
		"frame-ancestors " + s.shellAncestors() + "; base-uri 'none'"
}

func (s *Server) canvasCSP(id string) string {
	return "default-src 'none'; script-src 'self' 'unsafe-inline'; style-src 'self' 'unsafe-inline'; img-src 'self' data: blob:; " +
		"font-src 'self' data: blob:; media-src 'self' data: blob:; connect-src 'none'; frame-src 'none'; form-action 'none'; " +
		"frame-ancestors " + s.framedAncestors(id) + "; base-uri 'none'"
}

// viewerCSP is the document viewer's policy: the canvas's, with the viewer's own
// scripts only, fetches from its own origin (the file it shows) and pdf.js's worker.
func (s *Server) viewerCSP(id string) string {
	return "default-src 'none'; script-src 'self'; style-src 'self' 'unsafe-inline'; img-src 'self' data: blob:; " +
		"font-src 'self' data: blob:; connect-src 'self'; worker-src 'self'; frame-src 'none'; form-action 'none'; " +
		"frame-ancestors " + s.framedAncestors(id) + "; base-uri 'none'"
}

// appPageCSP is the policy of the app origin's own pages (the asleep page, errors).
func (s *Server) appPageCSP(id string) string {
	return "default-src 'none'; style-src 'unsafe-inline'; img-src data:; form-action 'none'; frame-ancestors " +
		s.framedAncestors(id) + "; base-uri 'none'"
}

func (s *Server) reportHref(id string) string {
	if s.opt.AbuseEmail == "" {
		return ""
	}
	subject := "Report page " + s.origin(id, host.Shell)
	return "mailto:" + s.opt.AbuseEmail + "?subject=" + strings.ReplaceAll(subject, " ", "%20")
}

// ---- client address and the flood guard -------------------------------------------------

func (s *Server) clientIP(r *http.Request) string {
	if s.opt.TrustProxy {
		if addr, ok := forwardedClient(r.Header.Values("X-Forwarded-For")); ok {
			return addr.String()
		}
	}
	h, _, err := net.SplitHostPort(r.RemoteAddr)
	if err != nil {
		return r.RemoteAddr
	}
	return h
}

// forwardedClient is the rightmost X-Forwarded-For hop outside the private ranges. A
// load balancer appends the address it saw to what the client sent, so the hops to the
// left of it are whatever the client wrote; the proxies behind it have private addresses.
// With no public hop it is the leftmost one, as with Rails' remote_ip.
func forwardedClient(headers []string) (netip.Addr, bool) {
	var hops []netip.Addr
	for _, header := range headers {
		for _, part := range strings.Split(header, ",") {
			if addr, err := netip.ParseAddr(strings.TrimSpace(part)); err == nil {
				hops = append(hops, addr.Unmap())
			}
		}
	}
	for i := len(hops) - 1; i >= 0; i-- {
		if hop := hops[i]; !hop.IsPrivate() && !hop.IsLoopback() && !hop.IsLinkLocalUnicast() {
			return hop, true
		}
	}
	if len(hops) > 0 {
		return hops[0], true
	}
	return netip.Addr{}, false
}

// flooded counts the request and answers 429 when its address is over the limit of the
// origin's kind. The canvas and the app are counted too, apart from the shell: a page's
// owner signs canvas URLs and opens the app at will. A Redis failure lets the request
// through: the guard protects, it does not gate.
func (s *Server) flooded(w http.ResponseWriter, r *http.Request, t host.Target) bool {
	if s.opt.Limiter == nil {
		return false
	}
	key := s.clientIP(r)
	if t.Kind != host.Shell {
		key = t.Kind.String() + ":" + key
	}
	ok, retry, err := s.opt.Limiter.Allow(r.Context(), key)
	if err != nil {
		if now := time.Now().Unix(); s.lastRedisLog.Swap(now) != now {
			s.log.Warn("the flood guard could not count a request", "error", err.Error())
		}
		return false
	}
	if ok {
		return false
	}
	w.Header().Set("Retry-After", strconv.Itoa(int(math.Ceil(retry.Seconds()))))
	if t.Kind == host.App {
		w.Header().Set("Content-Security-Policy", s.appPageCSP(t.ID))
	}
	if t.Kind == host.Shell && strings.HasPrefix(r.URL.Path, "/_flow/") {
		jsonError(w, http.StatusTooManyRequests, "Too many requests. Try again in a minute.")
	} else {
		s.message(w, http.StatusTooManyRequests, "Too many requests", "Try again in a minute.")
	}
	return true
}

// ---- writing --------------------------------------------------------------------------

func plain(w http.ResponseWriter, status int, text string) {
	w.Header().Set("Content-Type", "text/plain; charset=utf-8")
	w.Header().Set("Cache-Control", "no-store")
	w.WriteHeader(status)
	w.Write([]byte(text + "\n"))
}

func writeJSON(w http.ResponseWriter, status int, v any) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.Header().Set("Cache-Control", "no-store")
	w.WriteHeader(status)
	json.NewEncoder(w).Encode(v)
}

func jsonError(w http.ResponseWriter, status int, text string) {
	writeJSON(w, status, map[string]string{"error": text})
}

func (s *Server) render(w http.ResponseWriter, status int, name string, data any) {
	w.Header().Set("Content-Type", "text/html; charset=utf-8")
	w.Header().Set("Cache-Control", "no-store")
	w.WriteHeader(status)
	if err := assets.Templates.ExecuteTemplate(w, name, data); err != nil {
		s.log.Error("rendering a page failed", "template", name, "error", err.Error())
	}
}

// message is a small HTML page with a heading and a line of text.
func (s *Server) message(w http.ResponseWriter, status int, heading, text string) {
	s.render(w, status, "message.html", struct{ Heading, Text string }{heading, text})
}

// ---- small caches ---------------------------------------------------------------------

type ttlEntry[V any] struct {
	v  V
	at time.Time
}

// ttlCache keeps values for a fixed time. Past maxCacheEntries it drops what expired,
// then everything.
type ttlCache[V any] struct {
	ttl time.Duration
	now func() time.Time
	mu  sync.Mutex
	m   map[string]ttlEntry[V]
}

const maxCacheEntries = 10000

func newTTLCache[V any](ttl time.Duration, now func() time.Time) *ttlCache[V] {
	return &ttlCache[V]{ttl: ttl, now: now, m: map[string]ttlEntry[V]{}}
}

func (c *ttlCache[V]) get(key string) (V, bool) {
	c.mu.Lock()
	defer c.mu.Unlock()
	e, ok := c.m[key]
	if !ok || c.now().Sub(e.at) >= c.ttl {
		var zero V
		return zero, false
	}
	return e.v, true
}

func (c *ttlCache[V]) put(key string, v V) {
	c.mu.Lock()
	defer c.mu.Unlock()
	if len(c.m) >= maxCacheEntries {
		now := c.now()
		for k, e := range c.m {
			if now.Sub(e.at) >= c.ttl {
				delete(c.m, k)
			}
		}
		if len(c.m) >= maxCacheEntries {
			clear(c.m)
		}
	}
	c.m[key] = ttlEntry[V]{v: v, at: c.now()}
}

func (c *ttlCache[V]) del(key string) {
	c.mu.Lock()
	defer c.mu.Unlock()
	delete(c.m, key)
}
