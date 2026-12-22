package server

import (
	"net/http"
	"strings"
	"testing"

	"github.com/aixlehq/aixle-pages/internal/rails"
)

const flowURL = "https://flow.aixle.com/pages/" + pageID

// closePassword is what the app does when a member turns password access off.
func (h *harness) closePassword() {
	h.rails.set(func(f *fakeRails) {
		f.page.FlowURL = flowURL
		f.page.PasswordVersion = 2
		f.unlockStatus = http.StatusForbidden
	})
	h.advance(rails.PageTTL)
}

func TestAPageWithoutAPasswordSendsVisitorsToFlow(t *testing.T) {
	h := newHarness(t)
	h.closePassword()
	current := &http.Cookie{Name: "__Host-flow_page", Value: h.signer.AccessCookie(pageID, 2, h.clock().Add(rails.PageTTL))}

	for name, r := range map[string]req{
		"no cookie":               {url: shellURL + "/"},
		"an old cookie":           {url: shellURL + "/", cookies: []*http.Cookie{h.accessCookie()}},
		"a current cookie":        {url: shellURL + "/", cookies: []*http.Cookie{current}},
		"Basic with the password": {url: shellURL + "/", headers: map[string]string{"Authorization": basic("user", password)}},
	} {
		rec := h.do(r)
		body := rec.Body.String()
		if rec.Code != http.StatusForbidden || !strings.Contains(body, `href="`+flowURL+`"`) ||
			strings.Contains(body, "Launch plan") || strings.Contains(body, "unlock-form") {
			t.Errorf("%s: %d %s", name, rec.Code, body)
		}
	}
	if rec := h.api("GET", "/_flow/messages", ""); rec.Code != http.StatusUnauthorized {
		t.Errorf("the chat: %d", rec.Code)
	}
	rec := h.do(req{method: "POST", url: shellURL + "/_flow/unlock", body: `{"key":"` + password + `"}`,
		headers: map[string]string{"X-Flow-Page": "1"}})
	if rec.Code != http.StatusForbidden || len(rec.Result().Cookies()) != 0 {
		t.Errorf("unlock: %d", rec.Code)
	}
}

func TestANewPasswordEndsTheAppCookie(t *testing.T) {
	h := newHarness(t)
	var s seen
	up := backend(t, &s)
	h.rails.set(func(f *fakeRails) { f.target = up.URL })
	old := h.appCookie()
	if rec := h.do(req{url: appURL + "/", cookies: []*http.Cookie{old}}); rec.Code != http.StatusOK {
		t.Fatalf("before: %d", rec.Code)
	}

	h.closePassword()

	if rec := h.do(req{url: appURL + "/", cookies: []*http.Cookie{old}}); rec.Code != http.StatusForbidden {
		t.Fatalf("an old app cookie: %d", rec.Code)
	}
	// A member opens the App tab in Flow with an entry link the app signed.
	entry := h.do(req{url: appURL + "/_flow/enter/" + h.signer.AppEntry(pageID, h.clock().Add(AppEntryLifetime))}).Result()
	if len(entry.Cookies()) != 1 {
		t.Fatalf("a member's entry: %d", entry.StatusCode)
	}
	if rec := h.do(req{url: appURL + "/", cookies: entry.Cookies()}); rec.Code != http.StatusOK {
		t.Fatalf("a member's app: %d", rec.Code)
	}
}

func TestANewPasswordEndsAnOpenEventStream(t *testing.T) {
	h := newHarness(t)
	lines, stop := h.stream(t)
	defer stop()
	channel := "aixle_test:pages:events:" + pageID
	eventually(t, "the subscription", func() bool { return h.mr.PubSubNumSub(channel)[channel] == 1 })
	h.mr.Publish(channel, `{"type":"state"}`)
	next(t, lines, "event: state")

	h.closePassword()
	h.mr.Publish(channel, `{"type":"state"}`)
	h.mr.Publish(channel, `{"type":"message","n":8,"body":"for members"}`)

	for l := range lines {
		if strings.Contains(l, "for members") {
			t.Fatal("a stream opened with the old password still hears the chat")
		}
	}
}
