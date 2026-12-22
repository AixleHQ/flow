package server

import (
	"bufio"
	"errors"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"strings"
	"sync"
	"testing"
	"time"
)

const appURL = "https://" + pageID + "-app.aixle.page"

type seen struct {
	mu      sync.Mutex
	path    string
	cookie  string
	ticket  string
	host    string
	xff     string
	upgrade string
}

func backend(t *testing.T, s *seen) *httptest.Server {
	t.Helper()
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		s.mu.Lock()
		s.path, s.cookie, s.ticket, s.host, s.xff, s.upgrade = r.URL.RequestURI(), r.Header.Get("Cookie"), r.Header.Get("X-Flow-Ticket"), r.Host,
			r.Header.Get("X-Forwarded-For"), r.Header.Get("Upgrade")
		s.mu.Unlock()
		if r.Header.Get("Upgrade") == "websocket" {
			conn, rw, err := w.(http.Hijacker).Hijack()
			if err != nil {
				return
			}
			defer conn.Close()
			rw.WriteString("HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nX-Frame-Options: DENY\r\n\r\n")
			rw.Flush()
			line, _ := rw.ReadString('\n')
			rw.WriteString("echo " + line)
			rw.Flush()
			return
		}
		h := w.Header()
		h.Set("X-Frame-Options", "DENY")
		h.Set("Content-Security-Policy", "default-src 'self'; frame-ancestors 'none'; img-src *")
		h.Add("Content-Security-Policy", "frame-ancestors 'self'")
		h.Set("X-Robots-Tag", "all")
		h.Add("Set-Cookie", "__Host-flow_app=forged; Path=/; Secure")
		h.Add("Set-Cookie", "session=app; Path=/")
		h.Add("Set-Cookie", "wide=1; Path=/; Domain=aixle.page")
		h.Add("Set-Cookie", "wider=1; Secure; domain = .aixle.page")
		h.Set("Clear-Site-Data", `"cookies", "storage"`)
		io.WriteString(w, "app says hi")
	}))
	t.Cleanup(srv.Close)
	return srv
}

func (h *harness) appCookie() *http.Cookie {
	return &http.Cookie{Name: "__Host-flow_app", Value: h.signer.AppCookie(pageID, 1, h.clock().Add(time.Hour))}
}

func TestEnteringTheApp(t *testing.T) {
	h := newHarness(t)
	entry := h.signer.VisitorAppEntry(pageID, 1, h.clock().Add(2*time.Minute))
	rec := h.do(req{url: appURL + "/_flow/enter/" + entry})
	res := rec.Result()
	csp := res.Header.Get("Content-Security-Policy")
	if res.StatusCode != http.StatusOK || !strings.Contains(rec.Body.String(), `<script>location.replace("/")</script>`) ||
		!strings.Contains(csp, "script-src 'sha256-") || !strings.Contains(csp, "frame-ancestors https://abcdefghij.aixle.page") {
		t.Fatalf("%d %s %s", res.StatusCode, csp, rec.Body.String())
	}
	c := res.Cookies()[0]
	if c.Name != "__Host-flow_app" || !c.Secure || !c.HttpOnly || !c.Partitioned || c.SameSite != http.SameSiteNoneMode || c.Path != "/" || c.MaxAge != 12*3600 {
		t.Fatalf("cookie %+v", c)
	}
	if h.signer.VerifyAppCookie(pageID, c.Value, 1) != nil {
		t.Fatal("the cookie does not verify")
	}
	member := h.do(req{url: appURL + "/_flow/enter/" + h.signer.AppEntry(pageID, h.clock().Add(2*time.Minute))}).Result()
	if len(member.Cookies()) != 1 || member.Cookies()[0].MaxAge != 3600 {
		t.Fatalf("a member's entry from Flow: %d %+v", member.StatusCode, member.Cookies())
	}
	for name, path := range map[string]string{
		"expired":            "/_flow/enter/" + h.signer.VisitorAppEntry(pageID, 1, h.clock().Add(-time.Second)),
		"other page":         "/_flow/enter/" + h.signer.VisitorAppEntry("klmnopqrst", 1, h.clock().Add(time.Minute)),
		"an old password":    "/_flow/enter/" + h.signer.VisitorAppEntry(pageID, 0, h.clock().Add(time.Minute)),
		"Flow's, expired":    "/_flow/enter/" + h.signer.AppEntry(pageID, h.clock().Add(-time.Second)),
		"Flow's, other page": "/_flow/enter/" + h.signer.AppEntry("klmnopqrst", h.clock().Add(time.Minute)),
		"a cookie":           "/_flow/enter/" + h.signer.AppCookie(pageID, 1, h.clock().Add(time.Minute)),
	} {
		res := h.do(req{url: appURL + path}).Result()
		if res.StatusCode != http.StatusForbidden || len(res.Cookies()) != 0 {
			t.Errorf("%s: %d", name, res.StatusCode)
		}
	}
}

func TestTheAppProxy(t *testing.T) {
	h := newHarness(t)
	var s seen
	up := backend(t, &s)
	h.rails.set(func(f *fakeRails) {
		f.target = up.URL
		f.headers = map[string]string{"X-Flow-Ticket": "ticket-1"}
	})

	if rec := h.do(req{url: appURL + "/"}); rec.Code != http.StatusForbidden || strings.Contains(rec.Body.String(), "app says hi") {
		t.Fatalf("without the cookie: %d", rec.Code)
	}
	stale := &http.Cookie{Name: "__Host-flow_app", Value: h.signer.AppCookie(pageID, 1, h.clock().Add(-time.Second))}
	if rec := h.do(req{url: appURL + "/", cookies: []*http.Cookie{stale}}); rec.Code != http.StatusForbidden {
		t.Fatalf("an expired cookie: %d", rec.Code)
	}

	rec := h.do(req{url: appURL + "/plan/view?x=1", cookies: []*http.Cookie{{Name: "theme", Value: "dark"}, h.appCookie(), {Name: "lang", Value: "en"}},
		headers: map[string]string{"X-Forwarded-For": "6.6.6.6"}})
	if rec.Code != http.StatusOK || rec.Body.String() != "app says hi" {
		t.Fatalf("%d %s", rec.Code, rec.Body.String())
	}
	s.mu.Lock()
	if s.path != "/plan/view?x=1" || s.cookie != "theme=dark; lang=en" || s.ticket != "ticket-1" || s.xff != "" ||
		s.host != strings.TrimPrefix(up.URL, "http://") {
		t.Fatalf("the app saw path=%q cookie=%q ticket=%q host=%q xff=%q upgrade=%q", s.path, s.cookie, s.ticket, s.host, s.xff, s.upgrade)
	}
	s.mu.Unlock()

	hdr := rec.Header()
	if hdr.Get("X-Frame-Options") != "" {
		t.Fatal("X-Frame-Options was kept")
	}
	if got := hdr.Values("Content-Security-Policy"); len(got) != 2 || got[0] != "default-src 'self'; img-src *" ||
		got[1] != "frame-ancestors https://abcdefghij.aixle.page https://flow.aixle.com" {
		t.Fatalf("CSP %q", got)
	}
	if got := hdr.Values("X-Robots-Tag"); len(got) != 1 || got[0] != "noindex" {
		t.Fatalf("X-Robots-Tag %q", got)
	}
	if got := hdr.Values("Set-Cookie"); len(got) != 1 || got[0] != "session=app; Path=/" {
		t.Fatalf("Set-Cookie %q", got)
	}
	if got := hdr.Get("Clear-Site-Data"); got != "" {
		t.Fatalf("Clear-Site-Data %q", got)
	}
	if hdr.Get("Cross-Origin-Opener-Policy") != "" {
		t.Fatal("COOP on a framed origin")
	}

	h.do(req{url: appURL + "/again", cookies: []*http.Cookie{h.appCookie()}})
	if n := h.rails.count("GET", "/api/v1/internal/pages/"+pageID+"/app_target"); n != 1 {
		t.Fatalf("%d app_target calls for two requests", n)
	}
}

func TestTheAppAnswersOnlyItsOwnOrigin(t *testing.T) {
	h := newHarness(t)
	var s seen
	up := backend(t, &s)
	h.rails.set(func(f *fakeRails) { f.target = up.URL })
	for name, tc := range map[string]struct {
		method  string
		headers map[string]string
		ok      bool
	}{
		"the app's own fetch":             {"GET", map[string]string{"Sec-Fetch-Site": "same-origin", "Sec-Fetch-Mode": "cors", "Origin": appURL}, true},
		"the app's own post":              {"POST", map[string]string{"Sec-Fetch-Site": "same-origin", "Sec-Fetch-Mode": "cors", "Origin": appURL}, true},
		"the app's own document":          {"GET", map[string]string{"Sec-Fetch-Site": "same-origin", "Sec-Fetch-Mode": "navigate"}, true},
		"a person reloading the frame":    {"GET", map[string]string{"Sec-Fetch-Site": "none", "Sec-Fetch-Mode": "navigate"}, true},
		"a client without fetch metadata": {"GET", nil, true},
		"another page's canvas, fetching": {"GET", map[string]string{"Sec-Fetch-Site": "same-site", "Sec-Fetch-Mode": "cors", "Origin": "https://klmnopqrst-c.aixle.page"}, false},
		"another page's shell, posting":   {"POST", map[string]string{"Sec-Fetch-Site": "same-site", "Sec-Fetch-Mode": "cors", "Origin": "https://klmnopqrst.aixle.page"}, false},
		"its own page's shell, posting":   {"POST", map[string]string{"Sec-Fetch-Site": "same-site", "Sec-Fetch-Mode": "cors", "Origin": "https://abcdefghij.aixle.page"}, false},
		"a form from another page":        {"POST", map[string]string{"Sec-Fetch-Site": "same-site", "Sec-Fetch-Mode": "navigate", "Origin": "https://klmnopqrst-c.aixle.page"}, false},
		"another site, an image":          {"GET", map[string]string{"Sec-Fetch-Site": "cross-site", "Sec-Fetch-Mode": "no-cors"}, false},
		"another site, framing the app":   {"GET", map[string]string{"Sec-Fetch-Site": "cross-site", "Sec-Fetch-Mode": "navigate"}, false},
		"a WebSocket from another origin": {"GET", map[string]string{"Origin": "https://klmnopqrst-c.aixle.page", "Sec-Fetch-Mode": "websocket"}, false},
		"an opaque origin":                {"POST", map[string]string{"Origin": "null"}, false},
		"no initiator, not a navigation":  {"GET", map[string]string{"Sec-Fetch-Site": "none", "Sec-Fetch-Mode": "cors"}, false},
	} {
		t.Run(name, func(t *testing.T) {
			rec := h.do(req{method: tc.method, url: appURL + "/", cookies: []*http.Cookie{h.appCookie()}, headers: tc.headers})
			if got := rec.Code == http.StatusOK && rec.Body.String() == "app says hi"; got != tc.ok {
				t.Fatalf("%d %q", rec.Code, rec.Body.String())
			}
		})
	}
}

func TestTheAppProxyCarriesWebSockets(t *testing.T) {
	h := newHarness(t)
	var s seen
	up := backend(t, &s)
	h.rails.set(func(f *fakeRails) { f.target = up.URL })
	front := httptest.NewServer(h.s)
	defer front.Close()

	conn, err := net.Dial("tcp", strings.TrimPrefix(front.URL, "http://"))
	if err != nil {
		t.Fatal(err)
	}
	defer conn.Close()
	conn.SetDeadline(time.Now().Add(5 * time.Second))
	io.WriteString(conn, "GET /ws HTTP/1.1\r\nHost: "+pageID+"-app.aixle.page\r\nConnection: Upgrade\r\nUpgrade: websocket\r\n"+
		"Sec-WebSocket-Version: 13\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nCookie: "+h.appCookie().String()+"\r\n\r\n")
	r := bufio.NewReader(conn)
	res, err := http.ReadResponse(r, nil)
	if err != nil {
		t.Fatal(err)
	}
	if res.StatusCode != http.StatusSwitchingProtocols || res.Header.Get("X-Frame-Options") != "" ||
		!strings.Contains(strings.Join(res.Header.Values("Content-Security-Policy"), ","), "frame-ancestors https://abcdefghij.aixle.page") {
		t.Fatalf("%d %v", res.StatusCode, res.Header)
	}
	io.WriteString(conn, "ping\n")
	line, err := r.ReadString('\n')
	if err != nil || line != "echo ping\n" {
		t.Fatalf("%q %v", line, err)
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.upgrade != "websocket" || s.cookie != "" {
		t.Fatalf("the app saw path=%q cookie=%q ticket=%q host=%q xff=%q upgrade=%q", s.path, s.cookie, s.ticket, s.host, s.xff, s.upgrade)
	}
}

// An entry link the shell gave a visitor under the old password must not be traded for a
// cookie of the new one.
func TestAVisitorsEntryLinkDiesWithThePassword(t *testing.T) {
	h := newHarness(t)
	entry := h.signer.VisitorAppEntry(pageID, 1, h.clock().Add(2*time.Minute))
	h.rails.set(func(f *fakeRails) { f.page.PasswordVersion = 2 })
	h.pages.Invalidate(pageID)

	res := h.do(req{url: appURL + "/_flow/enter/" + entry}).Result()
	if res.StatusCode != http.StatusForbidden || len(res.Cookies()) != 0 {
		t.Fatalf("%d %+v", res.StatusCode, res.Cookies())
	}
}

func TestAnOpenWebSocketEndsWithItsAccess(t *testing.T) {
	h := newHarness(t)
	var s seen
	up := backend(t, &s)
	h.rails.set(func(f *fakeRails) { f.target = up.URL })
	front := httptest.NewServer(h.s)
	defer front.Close()

	conn, err := net.Dial("tcp", strings.TrimPrefix(front.URL, "http://"))
	if err != nil {
		t.Fatal(err)
	}
	defer conn.Close()
	conn.SetDeadline(time.Now().Add(5 * time.Second))
	io.WriteString(conn, "GET /ws HTTP/1.1\r\nHost: "+pageID+"-app.aixle.page\r\nConnection: Upgrade\r\nUpgrade: websocket\r\n"+
		"Sec-WebSocket-Version: 13\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nCookie: "+h.appCookie().String()+"\r\n\r\n")
	r := bufio.NewReader(conn)
	if res, err := http.ReadResponse(r, nil); err != nil || res.StatusCode != http.StatusSwitchingProtocols {
		t.Fatalf("%v %v", res, err)
	}
	io.WriteString(conn, "ping\n")
	if line, err := r.ReadString('\n'); err != nil || line != "echo ping\n" {
		t.Fatalf("%q %v", line, err)
	}

	h.rails.set(func(f *fakeRails) { f.page.PasswordVersion = 2 })
	h.pages.Invalidate(pageID)

	if _, err := r.ReadString('\n'); err == nil || errors.Is(err, os.ErrDeadlineExceeded) {
		t.Fatalf("the connection stayed open after the password changed: %v", err)
	}
}

func TestTheAppWhenItCannotBeReached(t *testing.T) {
	for name, tc := range map[string]struct {
		set  func(f *fakeRails)
		code int
		text string
	}{
		"asleep":        {func(f *fakeRails) { f.targetStatus = http.StatusConflict }, http.StatusConflict, "Open the page and press Wake."},
		"no app":        {func(f *fakeRails) { f.targetStatus = http.StatusNotFound }, http.StatusNotFound, "There is no app to show here."},
		"page has none": {func(f *fakeRails) { f.page.App = false }, http.StatusNotFound, "There is no app to show here."},
		"gone":          {func(f *fakeRails) { f.pageStatus = http.StatusGone }, http.StatusGone, "no longer available"},
		"app down":      {func(f *fakeRails) { f.target = "http://127.0.0.1:1" }, http.StatusBadGateway, "The app is not answering"},
	} {
		t.Run(name, func(t *testing.T) {
			h := newHarness(t)
			h.rails.set(tc.set)
			rec := h.do(req{url: appURL + "/", cookies: []*http.Cookie{h.appCookie()}})
			if rec.Code != tc.code || !strings.Contains(rec.Body.String(), tc.text) {
				t.Fatalf("%d %s", rec.Code, rec.Body.String())
			}
			if !strings.Contains(rec.Header().Get("Content-Security-Policy"), "frame-ancestors https://abcdefghij.aixle.page https://flow.aixle.com") {
				t.Fatalf("CSP %q", rec.Header().Get("Content-Security-Policy"))
			}
		})
	}
}

func TestAnAsleepAnswerIsReusedBriefly(t *testing.T) {
	h := newHarness(t)
	h.rails.set(func(f *fakeRails) { f.targetStatus = http.StatusConflict })
	h.do(req{url: appURL + "/", cookies: []*http.Cookie{h.appCookie()}})
	h.do(req{url: appURL + "/", cookies: []*http.Cookie{h.appCookie()}})
	if n := h.rails.count("GET", "/api/v1/internal/pages/"+pageID+"/app_target"); n != 1 {
		t.Fatalf("%d calls", n)
	}
	h.advance(5 * time.Second)
	h.do(req{url: appURL + "/", cookies: []*http.Cookie{h.appCookie()}})
	if n := h.rails.count("GET", "/api/v1/internal/pages/"+pageID+"/app_target"); n != 2 {
		t.Fatalf("%d calls after the cache", n)
	}
}

func TestStripCookies(t *testing.T) {
	for in, want := range map[string]string{
		"__Host-flow_app=x":                          "",
		"a=1; __Host-flow_app=x; b=2":                "a=1; b=2",
		"a=1;__Host-flow_app=x":                      "a=1",
		"__Host-flow_app_other=1; a=__Host-flow_app": "__Host-flow_app_other=1; a=__Host-flow_app",
	} {
		h := http.Header{"Cookie": {in}}
		stripCookies(h, "__Host-flow_app")
		if got := h.Get("Cookie"); got != want {
			t.Errorf("%q: %q", in, got)
		}
	}
}
