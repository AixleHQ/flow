package server

import (
	"context"
	"crypto/sha256"
	"encoding/base64"
	"errors"
	"net"
	"net/http"
	"net/http/httputil"
	"net/url"
	"strings"
	"time"

	"github.com/aixlehq/aixle-pages/internal/host"
	"github.com/aixlehq/aixle-pages/internal/rails"
)

type appTargetResult struct {
	target rails.AppTarget
	err    error
}

// serveApp answers a page's live app origin (§6.5): the entry link, which trades a
// short signed token from the shell for this origin's own cookie, and a reverse proxy,
// WebSockets included, to the port the app names for the page's running session.
func (s *Server) serveApp(w http.ResponseWriter, r *http.Request, id string) {
	if s.flooded(w, r, host.Target{ID: id, Kind: host.App}) {
		return
	}
	if token, ok := strings.CutPrefix(r.URL.Path, "/_flow/enter/"); ok {
		s.enterApp(w, r, id, token)
		return
	}
	refuse := func() {
		w.Header().Set("Content-Security-Policy", s.appPageCSP(id))
		s.message(w, http.StatusForbidden, "Open this app from its page", "The app opens in the App tab of the page it belongs to.")
	}
	if s.fromElsewhere(r, id) || !s.sentAppCookie(r) {
		refuse()
		return
	}
	page, err := s.opt.Pages.Get(r.Context(), id, rails.PageTTL)
	if err != nil {
		w.Header().Set("Content-Security-Policy", s.appPageCSP(id))
		s.pageErrorHTML(w, id, err)
		return
	}
	if !s.hasAppCookie(r, page) {
		refuse()
		return
	}
	if !page.App {
		w.Header().Set("Content-Security-Policy", s.appPageCSP(id))
		s.message(w, http.StatusNotFound, "This page has no app", "There is no app to show here.")
		return
	}
	target, err := s.appTarget(r, id)
	if err != nil {
		w.Header().Set("Content-Security-Policy", s.appPageCSP(id))
		switch {
		case rails.Status(err) == http.StatusConflict:
			s.message(w, http.StatusConflict, "The session is asleep", "Open the page and press Wake.")
		case errors.Is(err, rails.ErrNotFound):
			s.message(w, http.StatusNotFound, "This page has no app", "There is no app to show here.")
		case errors.Is(err, rails.ErrGone):
			s.message(w, http.StatusGone, "This page is no longer available", "It was turned off, expired or taken down.")
		default:
			s.upstreamFailed(id, "app_target", err)
			s.message(w, http.StatusBadGateway, "Flow is not answering", "Try again in a moment.")
		}
		return
	}
	s.proxy(w, r, id, target)
}

func (s *Server) enterApp(w http.ResponseWriter, r *http.Request, id, token string) {
	w.Header().Set("Content-Security-Policy", s.appPageCSP(id))
	if r.Method != http.MethodGet {
		w.Header().Set("Allow", "GET")
		plain(w, http.StatusMethodNotAllowed, "Method not allowed")
		return
	}
	fromFlow := s.opt.Signer.VerifyAppEntry(id, token) == nil
	if !fromFlow && strings.Count(token, ".") != 2 {
		s.message(w, http.StatusForbidden, "This link has expired", "Open the app again from its page.")
		return
	}
	page, err := s.opt.Pages.Get(r.Context(), id, stateMaxAge)
	if err != nil {
		s.pageErrorHTML(w, id, err)
		return
	}
	lifetime := MemberAppCookieLifetime
	if !fromFlow {
		if s.opt.Signer.VerifyVisitorAppEntry(id, token, page.PasswordVersion) != nil {
			s.message(w, http.StatusForbidden, "This link has expired", "Open the app again from its page.")
			return
		}
		lifetime = AppCookieLifetime
	}
	cookie := &http.Cookie{
		Name:     s.appCookieName(),
		Value:    s.opt.Signer.AppCookie(id, page.PasswordVersion, s.now().Add(lifetime)),
		Path:     "/",
		MaxAge:   int(lifetime / time.Second),
		HttpOnly: true,
		SameSite: http.SameSiteLaxMode,
	}
	if !s.opt.Insecure || isLocalhost(r.Host) {
		// The app origin is always framed by another site: the page's shell once the
		// pages domain is on the Public Suffix List, or Flow. A Lax cookie would not be
		// sent in the frame, and a plain third-party cookie is blocked by more and more
		// browsers; a partitioned one is kept for the framing site alone. Plain http on a
		// localhost name is a secure context, where browsers keep it too.
		cookie.Secure = true
		cookie.SameSite = http.SameSiteNoneMode
		cookie.Partitioned = true
	}
	http.SetCookie(w, cookie)
	h := w.Header()
	h.Set("Cache-Control", "no-store")
	h.Set("Content-Security-Policy", "default-src 'none'; script-src "+appEnterScriptHash+"; frame-ancestors "+
		s.framedAncestors(id)+"; base-uri 'none'")
	h.Set("Content-Type", "text/html; charset=utf-8")
	w.WriteHeader(http.StatusOK)
	w.Write([]byte(`<!doctype html><meta charset="utf-8"><title>Opening the app…</title><script>` + appEnterScript + `</script>`))
}

// The entry page moves the frame on to the app itself instead of a redirect: a redirect
// keeps the framing site as the request's initiator, while this navigation is the app
// origin's own, so the app's first document passes fromElsewhere like every later request.
const appEnterScript = `location.replace("/")`

var appEnterScriptHash = func() string {
	sum := sha256.Sum256([]byte(appEnterScript))
	return "'sha256-" + base64.StdEncoding.EncodeToString(sum[:]) + "'"
}()

// fromElsewhere reports a request to the app that another origin made. The app cookie
// is SameSite=None, and every page framed in Flow shares Flow's cookie partition: without
// this, a page's canvas could call another page's app with that page's cookie, over a
// WebSocket too, which no CORS rule stops. The app's own documents make same-origin
// requests and a person reloading the frame makes one of their own (`none`); the entry
// link is the only way in from anywhere else.
func (s *Server) fromElsewhere(r *http.Request, id string) bool {
	if o := r.Header.Get("Origin"); o != "" && o != s.origin(id, host.App) {
		return true
	}
	switch r.Header.Get("Sec-Fetch-Site") {
	case "", "same-origin":
		return false
	case "none":
		return r.Header.Get("Sec-Fetch-Mode") != "navigate"
	default:
		return true
	}
}

func isLocalhost(hostport string) bool {
	host := hostport
	if h, _, err := net.SplitHostPort(hostport); err == nil {
		host = h
	}
	host = strings.ToLower(host)
	return host == "localhost" || strings.HasSuffix(host, ".localhost")
}

// sentAppCookie spares the app a call for a request that carries no app cookie at all.
func (s *Server) sentAppCookie(r *http.Request) bool {
	_, err := r.Cookie(s.appCookieName())
	return err == nil
}

func (s *Server) hasAppCookie(r *http.Request, page rails.Page) bool {
	for _, c := range r.Cookies() {
		if c.Name == s.appCookieName() && s.opt.Signer.VerifyAppCookie(page.PublicID, c.Value, page.PasswordVersion) == nil {
			return true
		}
	}
	return false
}

// appTarget asks the app where the page's app answers, reusing an answer for a few
// seconds: an app's page loads many files.
func (s *Server) appTarget(r *http.Request, id string) (rails.AppTarget, error) {
	if res, ok := s.appTargets.get(id); ok {
		return res.target, res.err
	}
	target, err := s.opt.Rails.AppTarget(r.Context(), id)
	if err == nil || rails.Status(err) != 0 || errors.Is(err, rails.ErrNotFound) || errors.Is(err, rails.ErrGone) {
		s.appTargets.put(id, appTargetResult{target: target, err: err})
	}
	return target, err
}

// appAccessEnded says whether the request's app cookie stopped opening the page's app
// since the connection began: the page is gone, has no app, or the cookie no longer
// verifies (a new password, or its own expiry).
func (s *Server) appAccessEnded(r *http.Request, id string) bool {
	page, err := s.opt.Pages.Get(r.Context(), id, stateMaxAge)
	if errors.Is(err, rails.ErrGone) || errors.Is(err, rails.ErrNotFound) {
		return true
	}
	return err == nil && (!page.App || !s.hasAppCookie(r, page))
}

// whileAccessLasts gives a request that asks for an upgrade a context that ends when its
// access does. A WebSocket is authorized once, when it opens, and would otherwise stay
// open after a new password or the page being switched off; the proxy closes the
// connection when the context ends.
func (s *Server) whileAccessLasts(r *http.Request, id string) (*http.Request, context.CancelFunc) {
	if !strings.EqualFold(r.Header.Get("Upgrade"), "websocket") {
		return r, func() {}
	}
	ctx, cancel := context.WithCancel(r.Context())
	go func() {
		tick := time.NewTicker(s.opt.AppAccessCheck)
		defer tick.Stop()
		for {
			select {
			case <-ctx.Done():
				return
			case <-tick.C:
				if s.appAccessEnded(r, id) {
					cancel()
					return
				}
			}
		}
	}()
	return r.WithContext(ctx), cancel
}

func (s *Server) proxy(w http.ResponseWriter, r *http.Request, id string, t rails.AppTarget) {
	upstream, err := url.Parse(t.URL)
	if err != nil {
		s.message(w, http.StatusBadGateway, "The app is not answering", "Try again in a moment.")
		return
	}
	r, done := s.whileAccessLasts(r, id)
	defer done()
	rp := &httputil.ReverseProxy{
		Rewrite: func(pr *httputil.ProxyRequest) {
			pr.SetURL(upstream)
			stripCookies(pr.Out.Header, s.appCookieName())
			for k, v := range t.Headers {
				if strings.EqualFold(k, "Host") {
					pr.Out.Host = v
					continue
				}
				pr.Out.Header.Set(k, v)
			}
		},
		Transport: s.transport,
		ModifyResponse: func(resp *http.Response) error {
			h := resp.Header
			// The service's own headers are already on the response; the app's copies
			// would send them twice.
			for k := range baseHeaders {
				h.Del(k)
			}
			h.Del("X-Frame-Options")
			h.Del("Cross-Origin-Opener-Policy")
			var policies []string
			for _, v := range h.Values("Content-Security-Policy") {
				if p := withoutFrameAncestors(v); p != "" {
					policies = append(policies, p)
				}
			}
			h.Del("Content-Security-Policy")
			for _, p := range policies {
				h.Add("Content-Security-Policy", p)
			}
			h.Add("Content-Security-Policy", "frame-ancestors "+s.framedAncestors(id))
			// Until the pages domain is on the Public Suffix List every page is one site:
			// either header would reach the cookies of every page, the access cookies too.
			h.Del("Clear-Site-Data")
			dropSetCookies(h, s.appCookieName())
			return nil
		},
		ErrorHandler: func(w http.ResponseWriter, r *http.Request, err error) {
			s.appTargets.del(id)
			s.log.Warn("the live app did not answer", "page", id, "error", err.Error())
			w.Header().Set("Content-Security-Policy", s.appPageCSP(id))
			s.message(w, http.StatusBadGateway, "The app is not answering", "It may be starting. Try again in a moment.")
		},
	}
	rp.ServeHTTP(w, r)
}

// stripCookies takes the cookies named name out of the Cookie headers: the app cookie
// is the service's, never the proxied app's.
func stripCookies(h http.Header, name string) {
	lines := h.Values("Cookie")
	if len(lines) == 0 {
		return
	}
	var kept []string
	for _, line := range lines {
		for _, part := range strings.Split(line, ";") {
			part = strings.TrimSpace(part)
			if part == "" {
				continue
			}
			n, _, _ := strings.Cut(part, "=")
			if strings.TrimSpace(n) == name {
				continue
			}
			kept = append(kept, part)
		}
	}
	h.Del("Cookie")
	if len(kept) > 0 {
		h.Set("Cookie", strings.Join(kept, "; "))
	}
}

// dropSetCookies keeps the app's cookies to the app's own host: it removes those that
// would replace the service's cookie and those with a Domain, which would reach every
// page's hosts.
func dropSetCookies(h http.Header, name string) {
	lines := h.Values("Set-Cookie")
	if len(lines) == 0 {
		return
	}
	h.Del("Set-Cookie")
	for _, line := range lines {
		n, attrs, _ := strings.Cut(line, ";")
		n, _, _ = strings.Cut(n, "=")
		if strings.TrimSpace(n) != name && !hasDomain(attrs) {
			h.Add("Set-Cookie", line)
		}
	}
}

func hasDomain(attrs string) bool {
	for _, a := range strings.Split(attrs, ";") {
		k, _, _ := strings.Cut(a, "=")
		if strings.EqualFold(strings.TrimSpace(k), "domain") {
			return true
		}
	}
	return false
}

// withoutFrameAncestors drops the frame-ancestors directive of a policy: the app's own
// would keep the page from framing it, and policies only add up.
func withoutFrameAncestors(policy string) string {
	var kept []string
	for _, d := range strings.Split(policy, ";") {
		d = strings.TrimSpace(d)
		if d == "" {
			continue
		}
		name, _, _ := strings.Cut(d, " ")
		if strings.EqualFold(name, "frame-ancestors") {
			continue
		}
		kept = append(kept, d)
	}
	return strings.Join(kept, "; ")
}
