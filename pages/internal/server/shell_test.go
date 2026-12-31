package server

import (
	"encoding/base64"
	"net/http"
	"strings"
	"testing"
	"time"

	"github.com/aixlehq/aixle-pages/internal/assets"
	"github.com/aixlehq/aixle-pages/internal/host"
	"github.com/aixlehq/aixle-pages/internal/rails"
)

const shellURL = "https://" + pageID + ".aixle.page"

func TestUnknownHostsAreNotFound(t *testing.T) {
	h := newHarness(t)
	for _, u := range []string{"https://aixle.page/", "https://abc.aixle.page/", "https://abcdefghij.other.page/", "https://x.abcdefghij.aixle.page/",
		"https://abcdefghij-z.aixle.page/"} {
		rec := h.do(req{url: u})
		if rec.Code != http.StatusNotFound || rec.Header().Get("Content-Type") != "text/plain; charset=utf-8" {
			t.Errorf("%s: %d %s", u, rec.Code, rec.Header().Get("Content-Type"))
		}
		if rec.Header().Get("X-Content-Type-Options") != "nosniff" || rec.Header().Get("Cross-Origin-Opener-Policy") != "same-origin" {
			t.Errorf("%s: headers %v", u, rec.Header())
		}
	}
	if h.rails.count("GET", "/api/v1/internal/pages/"+pageID) != 0 {
		t.Fatal("an unknown host reached the app")
	}
}

func TestHeadersAndPoliciesPerOrigin(t *testing.T) {
	h := newHarness(t)
	h.file(1, "index.html", "<p>hi</p>")
	canvasPath := "/v/1/" + h.signer.CanvasToken(pageID, 1, h.clock().Add(time.Hour)) + "/index.html"
	for name, tc := range map[string]struct {
		url  string
		csp  string
		coop bool
	}{
		"shell": {shellURL + "/",
			"default-src 'none'; script-src 'self'; style-src 'self' 'unsafe-inline'; img-src 'self' data:; font-src 'self' data:; connect-src 'self'; " +
				"frame-src https://abcdefghij-c.aixle.page https://abcdefghij-app.aixle.page; form-action 'none'; frame-ancestors https://flow.aixle.com; base-uri 'none'",
			true},
		"canvas": {"https://" + pageID + "-c.aixle.page" + canvasPath,
			"default-src 'none'; script-src 'self' 'unsafe-inline'; style-src 'self' 'unsafe-inline'; img-src 'self' data: blob:; font-src 'self' data: blob:; " +
				"media-src 'self' data: blob:; connect-src 'none'; frame-src 'none'; form-action 'none'; " +
				"frame-ancestors https://abcdefghij.aixle.page https://flow.aixle.com; base-uri 'none'",
			false},
		"app page": {"https://" + pageID + "-app.aixle.page/",
			"default-src 'none'; style-src 'unsafe-inline'; img-src data:; form-action 'none'; frame-ancestors https://abcdefghij.aixle.page https://flow.aixle.com; base-uri 'none'",
			false},
	} {
		t.Run(name, func(t *testing.T) {
			rec := h.do(req{url: tc.url})
			hdr := rec.Header()
			if got := hdr.Get("Content-Security-Policy"); got != tc.csp {
				t.Fatalf("CSP\n got %s\nwant %s", got, tc.csp)
			}
			if (hdr.Get("Cross-Origin-Opener-Policy") == "same-origin") != tc.coop {
				t.Fatalf("COOP %q", hdr.Get("Cross-Origin-Opener-Policy"))
			}
			for k, v := range map[string]string{
				"X-Content-Type-Options": "nosniff", "Referrer-Policy": "no-referrer", "X-Robots-Tag": "noindex",
				"Permissions-Policy": "camera=(), microphone=(), geolocation=(), payment=(), usb=(), serial=(), bluetooth=(), hid=()",
			} {
				if hdr.Get(k) != v {
					t.Errorf("%s = %q", k, hdr.Get(k))
				}
			}
			if hdr.Get("X-Frame-Options") != "" || hdr.Get("Access-Control-Allow-Origin") != "" {
				t.Fatalf("framing or CORS header: %v", hdr)
			}
		})
	}
}

func TestWithoutAnAppOriginNothingElseFramesTheShell(t *testing.T) {
	h := newHarness(t, func(o *Options) { o.AppOrigin = "" })
	csp := h.do(req{url: shellURL + "/"}).Header().Get("Content-Security-Policy")
	if !strings.Contains(csp, "frame-ancestors 'none'") {
		t.Fatal(csp)
	}
	canvas := h.do(req{url: "https://" + pageID + "-c.aixle.page/_flow/canvas.js"}).Header().Get("Content-Security-Policy")
	if !strings.Contains(canvas, "frame-ancestors https://abcdefghij.aixle.page; ") {
		t.Fatal(canvas)
	}
}

func TestTheShellKnowsFlowsOrigin(t *testing.T) {
	h := newHarness(t)
	body := h.do(req{url: shellURL + "/", cookies: []*http.Cookie{h.accessCookie()}}).Body.String()
	if !strings.Contains(body, `data-flow-origin="https://flow.aixle.com"`) {
		t.Fatal("a link to Flow cannot be told from a link to another site")
	}
	if want := "/_flow/static/shell.js?v=" + assets.StaticVersion() + `"`; !strings.Contains(body, want) {
		t.Fatal("a browser keeps an old shell.js after a deploy")
	}
}

func TestTheUnlockFlow(t *testing.T) {
	h := newHarness(t)

	locked := h.do(req{url: shellURL + "/"})
	body := locked.Body.String()
	if locked.Code != http.StatusOK || !strings.Contains(body, "This page is protected") || strings.Contains(body, "Launch plan") {
		t.Fatalf("locked page: %d %s", locked.Code, body)
	}
	if !strings.Contains(body, `src="/_flow/static/unlock.js"`) || strings.Contains(body, "<script>") {
		t.Fatal("the unlock page must load its script from a file")
	}
	if locked.Header().Get("Cache-Control") != "no-store" {
		t.Fatal("the unlock page is cached")
	}

	unlock := func(key string, headers map[string]string) *http.Response {
		if headers == nil {
			headers = map[string]string{"X-Flow-Page": "1", "Sec-Fetch-Site": "same-origin"}
		}
		return h.do(req{method: "POST", url: shellURL + "/_flow/unlock", body: `{"key":"` + key + `"}`, headers: headers,
			remote: "203.0.113.9:5555"}).Result()
	}
	if res := unlock("wrong", nil); res.StatusCode != http.StatusUnauthorized || len(res.Cookies()) != 0 {
		t.Fatalf("wrong password: %d %v", res.StatusCode, res.Cookies())
	}
	res := unlock(password, nil)
	if res.StatusCode != http.StatusNoContent {
		t.Fatalf("unlock: %d", res.StatusCode)
	}
	if b := h.rails.last("POST", "/api/v1/internal/pages/"+pageID+"/unlock"); b["password"] != password || b["ip"] != "203.0.113.9" {
		t.Fatalf("the unlock call: %v", b)
	}
	cookies := res.Cookies()
	if len(cookies) != 1 {
		t.Fatalf("cookies %v", cookies)
	}
	c := cookies[0]
	if c.Name != "__Host-flow_page" || !c.HttpOnly || !c.Secure || c.SameSite != http.SameSiteLaxMode || c.Path != "/" ||
		c.MaxAge != 30*24*3600 || c.Domain != "" || !strings.HasPrefix(c.Value, "1.") {
		t.Fatalf("cookie %+v", c)
	}
	if err := h.signer.VerifyAccessCookie(pageID, c.Value, 1); err != nil {
		t.Fatal(err)
	}

	open := h.do(req{url: shellURL + "/", cookies: []*http.Cookie{c}})
	if open.Code != http.StatusOK || !strings.Contains(open.Body.String(), "<title>Launch plan</title>") ||
		!strings.Contains(open.Body.String(), `data-canvas-origin="https://abcdefghij-c.aixle.page"`) {
		t.Fatalf("shell: %d %s", open.Code, open.Body.String())
	}

	// A new password kills the cookie, once the page's state is read again.
	h.rails.set(func(f *fakeRails) { f.page.PasswordVersion = 2 })
	h.advance(rails.PageTTL)
	if again := h.do(req{url: shellURL + "/", cookies: []*http.Cookie{c}}); !strings.Contains(again.Body.String(), "This page is protected") {
		t.Fatal("an old password's cookie still opens the page")
	}

	h.rails.set(func(f *fakeRails) { f.unlockStatus = http.StatusTooManyRequests })
	if res := unlock(password, nil); res.StatusCode != http.StatusTooManyRequests {
		t.Fatalf("lockout: %d", res.StatusCode)
	}
	rec := h.do(req{method: "POST", url: shellURL + "/_flow/unlock", body: `{"key":"x"}`, headers: map[string]string{"X-Flow-Page": "1"}})
	if decodeJSON(t, rec)["error"] != "Too many attempts, try later." {
		t.Fatal(rec.Body.String())
	}
}

func TestUnlockRefusesAPasswordAfterTheAppChangedIt(t *testing.T) {
	h := newHarness(t)
	// The cached state says version 1; the unlock answers 3 and the cache is dropped.
	h.do(req{url: shellURL + "/"})
	h.rails.set(func(f *fakeRails) { f.page.PasswordVersion = 3 })
	res := h.do(req{method: "POST", url: shellURL + "/_flow/unlock", body: `{"key":"` + password + `"}`,
		headers: map[string]string{"X-Flow-Page": "1"}}).Result()
	open := h.do(req{url: shellURL + "/", cookies: res.Cookies()})
	if !strings.Contains(open.Body.String(), "<title>Launch plan</title>") {
		t.Fatal("a fresh unlock did not open the page")
	}
}

func basic(user, pw string) string {
	return "Basic " + base64.StdEncoding.EncodeToString([]byte(user+":"+pw))
}

func TestBasicAuthentication(t *testing.T) {
	h := newHarness(t)
	state := func(auth string) int {
		return h.do(req{url: shellURL + "/_flow/state", headers: map[string]string{"X-Flow-Page": "1", "Authorization": auth}}).Code
	}
	unlockPath := "/api/v1/internal/pages/" + pageID + "/unlock"
	if code := state(basic("user", password)); code != http.StatusOK {
		t.Fatalf("basic: %d", code)
	}
	state(basic("user", password))
	if n := h.rails.count("POST", unlockPath); n != 1 {
		t.Fatalf("%d unlock calls for two requests", n)
	}
	if code := state(basic("admin", password)); code != http.StatusUnauthorized || h.rails.count("POST", unlockPath) != 1 {
		t.Fatalf("another login: %d", code)
	}
	if code := state(basic("user", "wrong")); code != http.StatusUnauthorized {
		t.Fatalf("wrong password: %d", code)
	}
	h.advance(61 * time.Second)
	state(basic("user", password))
	if n := h.rails.count("POST", unlockPath); n != 3 {
		t.Fatalf("the remembered success outlived its minute: %d calls", n)
	}
	page := h.do(req{url: shellURL + "/", headers: map[string]string{"Authorization": basic("user", password)}})
	if !strings.Contains(page.Body.String(), "<title>Launch plan</title>") {
		t.Fatal("Basic does not open the page")
	}
	if wrong := h.do(req{url: shellURL + "/", headers: map[string]string{"Authorization": basic("user", "nope")}}); wrong.Code != http.StatusUnauthorized ||
		wrong.Header().Get("WWW-Authenticate") != "" {
		t.Fatalf("a wrong Basic password: %d %v", wrong.Code, wrong.Header())
	}
	h.rails.set(func(f *fakeRails) { f.unlockStatus = http.StatusTooManyRequests })
	if code := state(basic("user", "another")); code != http.StatusTooManyRequests {
		t.Fatalf("lockout: %d", code)
	}
}

func TestTheAPIGuard(t *testing.T) {
	h := newHarness(t)
	cookie := []*http.Cookie{h.accessCookie()}
	for name, tc := range map[string]struct {
		headers map[string]string
		code    int
	}{
		"no custom header":  {map[string]string{"Sec-Fetch-Site": "same-origin"}, http.StatusForbidden},
		"wrong value":       {map[string]string{"X-Flow-Page": "yes"}, http.StatusForbidden},
		"cross-site":        {map[string]string{"X-Flow-Page": "1", "Sec-Fetch-Site": "cross-site"}, http.StatusForbidden},
		"same-site sibling": {map[string]string{"X-Flow-Page": "1", "Sec-Fetch-Site": "same-site"}, http.StatusForbidden},
		"same origin":       {map[string]string{"X-Flow-Page": "1", "Sec-Fetch-Site": "same-origin"}, http.StatusOK},
		"no fetch metadata": {map[string]string{"X-Flow-Page": "1"}, http.StatusOK},
	} {
		t.Run(name, func(t *testing.T) {
			for _, path := range []string{"/_flow/state", "/_flow/messages"} {
				rec := h.do(req{url: shellURL + path, headers: tc.headers, cookies: cookie})
				if rec.Code != tc.code {
					t.Fatalf("%s: %d", path, rec.Code)
				}
				if rec.Header().Get("Access-Control-Allow-Origin") != "" {
					t.Fatal("a CORS header")
				}
			}
			rec := h.do(req{method: "POST", url: shellURL + "/_flow/messages", body: `{"text":"hi"}`, headers: tc.headers, cookies: cookie})
			want := tc.code
			if want == http.StatusOK {
				want = http.StatusAccepted
			}
			if rec.Code != want {
				t.Fatalf("POST: %d", rec.Code)
			}
		})
	}
	if rec := h.do(req{url: shellURL + "/_flow/state", headers: map[string]string{"X-Flow-Page": "1"}}); rec.Code != http.StatusUnauthorized {
		t.Fatalf("without access: %d", rec.Code)
	}
	if rec := h.do(req{method: "DELETE", url: shellURL + "/_flow/state", headers: map[string]string{"X-Flow-Page": "1"}, cookies: cookie}); rec.Code != http.StatusMethodNotAllowed {
		t.Fatalf("DELETE: %d", rec.Code)
	}
}

func TestStateShowsWhatTheShellNeedsAndNoSecrets(t *testing.T) {
	h := newHarness(t)
	h.rails.set(func(f *fakeRails) {
		f.page.Review = &rails.Review{ID: 9, Note: "look at the header", PageVersion: 2, Mode: "interactive"}
		f.page.AppGeneration = 4
	})
	rec := h.api("GET", "/_flow/state", "")
	v := decodeJSON(t, rec)
	review := v["review"].(map[string]any)
	if v["title"] != "Launch plan" || v["status"] != "ready" || v["latest_version"] != float64(2) || v["chat"] != true ||
		review["id"] != float64(9) || review["mode"] != "interactive" || v["app"] != true || v["app_generation"] != float64(4) {
		t.Fatalf("%v", v)
	}
	if _, ok := v["password_version"]; ok {
		t.Fatal("the password version is shown")
	}
	if rec.Header().Get("Cache-Control") != "no-store" {
		t.Fatal("the state is cacheable")
	}
}

func TestStateAndPagesThatAreGone(t *testing.T) {
	h := newHarness(t)
	h.rails.set(func(f *fakeRails) { f.pageStatus = http.StatusGone })
	page := h.do(req{url: shellURL + "/"})
	if page.Code != http.StatusGone || !strings.Contains(page.Body.String(), "This page is no longer available") ||
		strings.Contains(page.Body.String(), "upstream secret detail") {
		t.Fatalf("%d %s", page.Code, page.Body.String())
	}
	if rec := h.api("GET", "/_flow/state", ""); rec.Code != http.StatusGone {
		t.Fatalf("API: %d", rec.Code)
	}
	h.rails.set(func(f *fakeRails) { f.pageStatus = http.StatusNotFound })
	h.pages.Invalidate(pageID)
	if rec := h.do(req{url: shellURL + "/"}); rec.Code != http.StatusNotFound {
		t.Fatalf("unknown: %d", rec.Code)
	}
	h.rails.set(func(f *fakeRails) { f.pageStatus = http.StatusInternalServerError })
	h.pages.Invalidate(pageID)
	if rec := h.do(req{url: shellURL + "/"}); rec.Code != http.StatusBadGateway || strings.Contains(rec.Body.String(), "secret") {
		t.Fatalf("failing app: %d %s", rec.Code, rec.Body.String())
	}
}

func TestMessages(t *testing.T) {
	h := newHarness(t)
	cv, under := 2, int64(3)
	h.rails.set(func(f *fakeRails) {
		f.messages = []rails.Message{{N: 4, Role: "agent", Author: "Agent", Body: "**Hi**", Via: "page", CanvasVersion: &cv, At: "t", ReplyTo: &under,
			Notes: []rails.ReviewNote{{Label: "question", Text: "Why?"}}}}
	})
	rec := h.api("GET", "/_flow/messages?after=3", "")
	msgs := decodeJSON(t, rec)["messages"].([]any)
	if len(msgs) != 1 || msgs[0].(map[string]any)["canvas_version"] != float64(2) ||
		msgs[0].(map[string]any)["reply_to"] != float64(3) || len(msgs[0].(map[string]any)["notes"].([]any)) != 1 {
		t.Fatalf("%s", rec.Body.String())
	}
	if h.rails.count("GET", "/api/v1/internal/pages/"+pageID+"/messages?after=3") != 1 {
		t.Fatal("after was not passed on")
	}
	if rec := h.api("GET", "/_flow/messages?after=x", ""); rec.Code != http.StatusUnprocessableEntity {
		t.Fatalf("bad after: %d", rec.Code)
	}

	rec = h.api("POST", "/_flow/messages", `{"name":"Ivan","text":"Make it blue","via":"canvas"}`)
	if rec.Code != http.StatusAccepted || decodeJSON(t, rec)["n"] != float64(42) {
		t.Fatalf("post: %d %s", rec.Code, rec.Body.String())
	}
	b := h.rails.last("POST", "/api/v1/internal/pages/"+pageID+"/messages")
	if b["name"] != "Ivan" || b["text"] != "Make it blue" || b["via"] != "canvas" || b["ip"] != "192.0.2.1" {
		t.Fatalf("the message call: %v", b)
	}
	h.api("POST", "/_flow/messages", `{"text":"plain"}`)
	if b := h.rails.last("POST", "/api/v1/internal/pages/"+pageID+"/messages"); b["via"] != "page" {
		t.Fatalf("default via: %v", b)
	}
	comments := `{"notes":[{"label":"change","text":"Bigger","anchor":{"flow_id":"price"}}],"canvas_version":2}`
	if rec := h.api("POST", "/_flow/messages", comments); rec.Code != http.StatusAccepted {
		t.Fatalf("comments without text: %d %s", rec.Code, rec.Body.String())
	}
	b = h.rails.last("POST", "/api/v1/internal/pages/"+pageID+"/messages")
	if notes, _ := b["notes"].([]any); len(notes) != 1 || b["canvas_version"] != float64(2) {
		t.Fatalf("the comments call: %v", b)
	}
	h.api("POST", "/_flow/messages", `{"text":"And the footer?","reply_to":4}`)
	if b := h.rails.last("POST", "/api/v1/internal/pages/"+pageID+"/messages"); b["reply_to"] != float64(4) {
		t.Fatalf("the message it is under was not passed on: %v", b)
	}
	h.api("POST", "/_flow/messages", `{"text":"x","canvas_version":99}`)
	if b := h.rails.last("POST", "/api/v1/internal/pages/"+pageID+"/messages"); b["canvas_version"] != nil || b["notes"] != nil {
		t.Fatalf("a version the page lacks was passed on: %v", b)
	}
	for body, code := range map[string]int{
		`{"text":"x","via":"flow"}`:      http.StatusUnprocessableEntity,
		`{"text":"   "}`:                 http.StatusUnprocessableEntity,
		`{"notes":[{"label":"shout"}]}`:  http.StatusUnprocessableEntity,
		`not json`:                       http.StatusUnprocessableEntity,
		`{"text":"` + huge(40000) + `"}`: http.StatusRequestEntityTooLarge,
	} {
		if rec := h.api("POST", "/_flow/messages", body); rec.Code != code {
			t.Errorf("%.30s: %d", body, rec.Code)
		}
	}
	for status, text := range map[int]string{
		http.StatusConflict:              "Chat is off on this page.",
		http.StatusRequestEntityTooLarge: "The message is too long.",
		http.StatusTooManyRequests:       "Too many messages are waiting. Try again in a moment.",
		http.StatusUnprocessableEntity:   "The message was not accepted.",
	} {
		h.rails.set(func(f *fakeRails) { f.postStatus = status })
		rec := h.api("POST", "/_flow/messages", `{"text":"hi"}`)
		if rec.Code != status || decodeJSON(t, rec)["error"] != text || strings.Contains(rec.Body.String(), "secret") {
			t.Errorf("%d: %d %s", status, rec.Code, rec.Body.String())
		}
	}
}

func huge(n int) string { return strings.Repeat("a", n) }

func TestWake(t *testing.T) {
	h := newHarness(t)
	if rec := h.api("POST", "/_flow/wake", `{}`); rec.Code != http.StatusAccepted {
		t.Fatalf("%d", rec.Code)
	}
	if b := h.rails.last("POST", "/api/v1/internal/pages/"+pageID+"/wake"); b["ip"] != "192.0.2.1" {
		t.Fatalf("%v", b)
	}
	if rec := h.api("GET", "/_flow/wake", ""); rec.Code != http.StatusMethodNotAllowed {
		t.Fatalf("GET: %d", rec.Code)
	}
}

func TestCanvasURLs(t *testing.T) {
	h := newHarness(t)
	rec := h.api("GET", "/_flow/canvas/2", "")
	url := decodeJSON(t, rec)["url"].(string)
	prefix := "https://abcdefghij-c.aixle.page/v/2/"
	if !strings.HasPrefix(url, prefix) || !strings.HasSuffix(url, "/index.html") {
		t.Fatal(url)
	}
	tok := strings.TrimSuffix(strings.TrimPrefix(url, prefix), "/index.html")
	if err := h.signer.VerifyCanvas(pageID, 2, tok); err != nil {
		t.Fatal(err)
	}
	h.advance(4*time.Hour + 11*time.Minute)
	if h.signer.VerifyCanvas(pageID, 2, tok) == nil {
		t.Fatal("the URL outlives its four hours")
	}
	for _, v := range []string{"3", "0", "01", "x", "1/2"} {
		if rec := h.api("GET", "/_flow/canvas/"+v, ""); rec.Code != http.StatusNotFound {
			t.Errorf("%s: %d", v, rec.Code)
		}
	}
}

func TestReviews(t *testing.T) {
	h := newHarness(t)
	rec := h.api("POST", "/_flow/reviews", `{"review_id":9,"name":"Ann","verdict":"needs_changes","note":"close","page_version":2,
		"notes":[{"anchor":{"selector":"#hero","flow_id":"hero","quote":"Big title","prefix":"","suffix":"","node":null},"label":"change","text":"smaller"},
		{"anchor":null,"label":"like","text":"Chose: B"}]}`)
	if rec.Code != http.StatusCreated {
		t.Fatalf("%d %s", rec.Code, rec.Body.String())
	}
	b := h.rails.last("POST", "/api/v1/internal/pages/"+pageID+"/reviews")
	notes := b["notes"].([]any)
	first := notes[0].(map[string]any)
	if b["review_id"] != float64(9) || b["verdict"] != "needs_changes" || b["ip"] != "192.0.2.1" || b["page_version"] != float64(2) ||
		first["anchor"].(map[string]any)["flow_id"] != "hero" || first["label"] != "change" || notes[1].(map[string]any)["anchor"] != nil {
		t.Fatalf("the review call: %v", b)
	}
	rec = h.api("POST", "/_flow/reviews", `{"review_id":9,"notes":[{"anchor":{"quote":"12 weeks","file":"documents/report.docx"},"label":"question","text":"why"}]}`)
	b = h.rails.last("POST", "/api/v1/internal/pages/"+pageID+"/reviews")
	if rec.Code != http.StatusCreated || b["notes"].([]any)[0].(map[string]any)["anchor"].(map[string]any)["file"] != "documents/report.docx" {
		t.Fatalf("a note on a document: %d %v", rec.Code, b)
	}
	h.api("POST", "/_flow/reviews", `{"review_id":9,"note":"ok"}`)
	if b := h.rails.last("POST", "/api/v1/internal/pages/"+pageID+"/reviews"); b["verdict"] != "none" || len(b["notes"].([]any)) != 0 || b["page_version"] != nil || b["confirm_older_version"] != nil {
		t.Fatalf("defaults: %v", b)
	}
	h.api("POST", "/_flow/reviews", `{"review_id":9,"verdict":"looks_good","page_version":1,"confirm_older_version":true}`)
	if b := h.rails.last("POST", "/api/v1/internal/pages/"+pageID+"/reviews"); b["page_version"] != float64(1) || b["confirm_older_version"] != true {
		t.Fatalf("a confirmed verdict on an older version: %v", b)
	}
	for _, body := range []string{`{"review_id":9,"verdict":"maybe"}`, `{"verdict":"none"}`, `{"review_id":9,"notes":[{"label":"love","text":"x"}]}`, `{"review_id":9,"page_version":-1}`,
		`{"review_id":9,"notes":[{"anchor":{"quote":"x","file":"documents/other.docx"},"label":"change","text":"x"}]}`,
		`{"review_id":9,"notes":[{"anchor":{"quote":"x","file":"documents/../report.docx"},"label":"change","text":"x"}]}`} {
		if rec := h.api("POST", "/_flow/reviews", body); rec.Code != http.StatusUnprocessableEntity {
			t.Errorf("%s: %d", body, rec.Code)
		}
	}
	h.rails.set(func(f *fakeRails) { f.postStatus = http.StatusConflict })
	if rec := h.api("POST", "/_flow/reviews", `{"review_id":9}`); rec.Code != http.StatusConflict || decodeJSON(t, rec)["error"] != "This review is closed." {
		t.Fatalf("closed: %d %s", rec.Code, rec.Body.String())
	}
	h.rails.set(func(f *fakeRails) { f.postStatus = http.StatusPreconditionFailed })
	rec = h.api("POST", "/_flow/reviews", `{"review_id":9,"verdict":"looks_good","page_version":1}`)
	if text, _ := decodeJSON(t, rec)["error"].(string); rec.Code != http.StatusPreconditionFailed || !strings.Contains(text, "newer version") {
		t.Fatalf("an older version: %d %s", rec.Code, rec.Body.String())
	}
}

func TestAppEntryURL(t *testing.T) {
	h := newHarness(t)
	url := decodeJSON(t, h.api("GET", "/_flow/app", ""))["url"].(string)
	tok, ok := strings.CutPrefix(url, "https://abcdefghij-app.aixle.page/_flow/enter/")
	if !ok || h.signer.VerifyVisitorAppEntry(pageID, tok, 1) != nil {
		t.Fatal(url)
	}
	h.advance(2*time.Minute + time.Second)
	if h.signer.VerifyVisitorAppEntry(pageID, tok, 1) == nil {
		t.Fatal("the entry link outlives two minutes")
	}
	h.rails.set(func(f *fakeRails) { f.page.App = false })
	h.pages.Invalidate(pageID)
	if rec := h.api("GET", "/_flow/app", ""); rec.Code != http.StatusNotFound {
		t.Fatalf("no app: %d", rec.Code)
	}
}

func TestStaticAssets(t *testing.T) {
	h := newHarness(t)
	for name, ct := range map[string]string{"shell.js": "text/javascript; charset=utf-8", "shell.css": "text/css; charset=utf-8", "unlock.js": "text/javascript; charset=utf-8"} {
		rec := h.do(req{url: shellURL + "/_flow/static/" + name})
		if rec.Code != http.StatusOK || rec.Header().Get("Content-Type") != ct || rec.Body.Len() == 0 {
			t.Errorf("%s: %d %s", name, rec.Code, rec.Header().Get("Content-Type"))
		}
	}
	for _, name := range []string{"missing.js", "../assets.go", "canvas.js", ""} {
		if rec := h.do(req{url: shellURL + "/_flow/static/" + name}); rec.Code != http.StatusNotFound {
			t.Errorf("%q: %d", name, rec.Code)
		}
	}
	if rec := h.do(req{url: shellURL + "/index.html"}); rec.Code != http.StatusNotFound {
		t.Fatalf("other paths: %d", rec.Code)
	}
}

func TestInsecureDevelopmentCookies(t *testing.T) {
	h := newHarness(t, func(o *Options) { o.Insecure = true })
	res := h.do(req{method: "POST", url: shellURL + "/_flow/unlock", body: `{"key":"` + password + `"}`, headers: map[string]string{"X-Flow-Page": "1"}}).Result()
	c := res.Cookies()[0]
	if c.Name != "flow_page" || c.Secure {
		t.Fatalf("%+v", c)
	}
	if csp := h.do(req{url: shellURL + "/"}).Header().Get("Content-Security-Policy"); !strings.Contains(csp, "frame-src http://abcdefghij-c.aixle.page") {
		t.Fatal(csp)
	}
}

func TestInsecureDevelopmentAppCookieOnLocalhost(t *testing.T) {
	for domain, partitioned := range map[string]bool{"pages.localhost:4006": true, "aixle.page": false} {
		t.Run(domain, func(t *testing.T) {
			h := newHarness(t, func(o *Options) {
				o.Insecure = true
				o.Domain = host.NewDomain(domain)
			})
			entry := h.signer.AppEntry(pageID, h.clock().Add(2*time.Minute))
			res := h.do(req{url: "http://" + pageID + "-app." + domain + "/_flow/enter/" + entry}).Result()
			if len(res.Cookies()) == 0 {
				t.Fatalf("no cookie: %d", res.StatusCode)
			}
			c := res.Cookies()[0]
			if c.Name != "flow_app" || c.Secure != partitioned || c.Partitioned != partitioned {
				t.Fatalf("%+v", c)
			}
		})
	}
}
