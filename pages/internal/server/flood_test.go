package server

import (
	"net/http"
	"strings"
	"testing"

	"github.com/aixlehq/aixle-pages/internal/ratelimit"
)

func TestTheFloodGuard(t *testing.T) {
	h := newHarness(t)
	limiter := ratelimit.New(h.rdb, 3)
	limiter.Now = h.clock
	h.s.opt.Limiter = limiter
	h.advance(-h.clock().Sub(h.clock().Truncate(60e9))) // the start of a window

	from := func(remote, path string, headers map[string]string) int {
		return h.do(req{url: shellURL + path, remote: remote, headers: headers}).Code
	}
	for i := range 3 {
		if code := from("198.51.100.1:1000", "/_flow/static/shell.css", nil); code != http.StatusOK {
			t.Fatalf("request %d: %d", i+1, code)
		}
	}
	rec := h.do(req{url: shellURL + "/_flow/state", remote: "198.51.100.1:2000", headers: map[string]string{"X-Flow-Page": "1"}})
	if rec.Code != http.StatusTooManyRequests || rec.Header().Get("Retry-After") != "60" {
		t.Fatalf("the fourth: %d Retry-After=%q", rec.Code, rec.Header().Get("Retry-After"))
	}
	if code := from("198.51.100.1:1000", "/", nil); code != http.StatusTooManyRequests {
		t.Fatalf("the page itself: %d", code)
	}
	if code := from("198.51.100.2:1000", "/_flow/static/shell.css", nil); code != http.StatusOK {
		t.Fatalf("another address: %d", code)
	}
	// The canvas and the app are counted apart from the shell, each against the limit.
	for i := range 3 {
		if code := h.do(req{url: canvasURL + "/_flow/canvas.js", remote: "198.51.100.1:1000"}).Code; code != http.StatusOK {
			t.Fatalf("canvas request %d: %d", i+1, code)
		}
	}
	if code := h.do(req{url: canvasURL + "/_flow/canvas.js", remote: "198.51.100.1:1000"}).Code; code != http.StatusTooManyRequests {
		t.Fatalf("the fourth canvas request: %d", code)
	}
	for range 3 {
		h.do(req{url: appURL + "/", remote: "198.51.100.1:1000"})
	}
	app := h.do(req{url: appURL + "/", remote: "198.51.100.1:1000"})
	if app.Code != http.StatusTooManyRequests || !strings.Contains(app.Header().Get("Content-Security-Policy"), "frame-ancestors https://abcdefghij.aixle.page") {
		t.Fatalf("the fourth app request: %d %q", app.Code, app.Header().Get("Content-Security-Policy"))
	}

	// Behind a proxy the address comes from X-Forwarded-For, and only then.
	xff := map[string]string{"X-Forwarded-For": "203.0.113.7, 10.0.0.1"}
	if code := from("10.0.0.1:1", "/_flow/static/shell.css", xff); code != http.StatusOK {
		t.Fatalf("an untrusted XFF still counted as 10.0.0.1's first: %d", code)
	}
	h.s.opt.TrustProxy = true
	for range 3 {
		from("10.0.0.2:1", "/_flow/static/shell.css", xff)
	}
	if code := from("10.0.0.3:1", "/_flow/static/shell.css", xff); code != http.StatusTooManyRequests {
		t.Fatalf("the forwarded client is not counted: %d", code)
	}
	// A client that writes its own X-Forwarded-For still has the address the load
	// balancer appended after it.
	spoofed := func(fake string) map[string]string {
		return map[string]string{"X-Forwarded-For": fake + ", 198.51.100.9, 10.10.101.5"}
	}
	for _, fake := range []string{"192.0.2.1", "192.0.2.2", "192.0.2.3"} {
		from("10.0.0.4:1", "/_flow/static/shell.css", spoofed(fake))
	}
	if code := from("10.0.0.4:1", "/_flow/static/shell.css", spoofed("192.0.2.4")); code != http.StatusTooManyRequests {
		t.Fatalf("a written X-Forwarded-For escaped the guard: %d", code)
	}
	if code := from("10.0.0.3:1", "/_flow/static/shell.css", map[string]string{"X-Forwarded-For": "not an address"}); code != http.StatusOK {
		t.Fatalf("a malformed XFF: %d", code)
	}
}

func TestTheFloodGuardLetsRequestsThroughWithoutRedis(t *testing.T) {
	h := newHarness(t)
	h.mr.Close()
	if code := h.do(req{url: shellURL + "/_flow/static/shell.css"}).Code; code != http.StatusOK {
		t.Fatalf("%d", code)
	}
}

func TestTheForwardedClient(t *testing.T) {
	for _, tc := range []struct {
		name    string
		headers []string
		want    string
	}{
		{"the load balancer's hop", []string{"203.0.113.7, 10.10.101.5"}, "203.0.113.7"},
		{"what the client wrote is ignored", []string{"192.0.2.1, 203.0.113.7, 10.10.101.5"}, "203.0.113.7"},
		{"a client that names a private address", []string{"10.0.0.9, 203.0.113.7, 10.10.101.5"}, "203.0.113.7"},
		{"headers in order", []string{"192.0.2.1", "203.0.113.7, 10.10.101.5"}, "203.0.113.7"},
		{"an IPv6 client", []string{"2001:db8::1, 10.10.101.5"}, "2001:db8::1"},
		{"an IPv4-mapped hop", []string{"::ffff:203.0.113.7, 10.10.101.5"}, "203.0.113.7"},
		{"a malformed hop is skipped", []string{"203.0.113.7, junk, 10.10.101.5"}, "203.0.113.7"},
		{"only private hops: the leftmost", []string{"10.0.0.9, 10.10.101.5"}, "10.0.0.9"},
		{"no address", []string{"junk"}, ""},
		{"no header", nil, ""},
	} {
		t.Run(tc.name, func(t *testing.T) {
			addr, ok := forwardedClient(tc.headers)
			if got := map[bool]string{true: addr.String(), false: ""}[ok]; got != tc.want {
				t.Fatalf("got %q, want %q", got, tc.want)
			}
		})
	}
}
