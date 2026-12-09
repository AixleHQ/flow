package server

import (
	"bufio"
	"context"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"
)

// stream opens /_flow/events over real HTTP and returns its lines.
func (h *harness) stream(t *testing.T) (<-chan string, func()) {
	t.Helper()
	front := httptest.NewServer(h.s)
	ctx, cancel := context.WithCancel(context.Background())
	r, _ := http.NewRequestWithContext(ctx, http.MethodGet, front.URL+"/_flow/events", nil)
	r.Host = pageID + ".aixle.page"
	r.Header.Set("X-Flow-Page", "1")
	r.Header.Set("Sec-Fetch-Site", "same-origin")
	r.AddCookie(h.accessCookie())
	res, err := http.DefaultClient.Do(r)
	if err != nil {
		t.Fatal(err)
	}
	if res.StatusCode != http.StatusOK || res.Header.Get("Content-Type") != "text/event-stream; charset=utf-8" ||
		res.Header.Get("Cache-Control") != "no-store" {
		t.Fatalf("%d %v", res.StatusCode, res.Header)
	}
	lines := make(chan string, 64)
	go func() {
		defer close(lines)
		sc := bufio.NewScanner(res.Body)
		for sc.Scan() {
			lines <- sc.Text()
		}
	}()
	return lines, func() { cancel(); res.Body.Close(); front.Close() }
}

func next(t *testing.T, lines <-chan string, want string) {
	t.Helper()
	timeout := time.After(5 * time.Second)
	for {
		select {
		case l, ok := <-lines:
			if !ok {
				t.Fatalf("the stream ended before %q", want)
			}
			if l == want {
				return
			}
		case <-timeout:
			t.Fatalf("no %q", want)
		}
	}
}

func TestTheEventStreamDeliversAPublishedEvent(t *testing.T) {
	h := newHarness(t, func(o *Options) { o.PingInterval = 50 * time.Millisecond })
	lines, stop := h.stream(t)
	defer stop()
	channel := "aixle_test:pages:events:" + pageID
	eventually(t, "the subscription", func() bool { return h.mr.PubSubNumSub(channel)[channel] == 1 })

	h.mr.Publish(channel, `{"type":"message","n":7,"body":"hi"}`)
	next(t, lines, "event: message")
	next(t, lines, `data: {"type":"message","n":7,"body":"hi"}`)
	h.mr.Publish(channel, "{\n \"type\": \"version\",\n \"latest_version\": 3\n}")
	next(t, lines, "event: version")
	next(t, lines, `data: {"type":"version","latest_version":3}`)
	h.mr.Publish("aixle_test:pages:events:klmnopqrst", `{"type":"message","n":1}`)
	h.mr.Publish(channel, `{"type":"run","run_id":5}`)
	next(t, lines, ": ping")

	stop()
	eventually(t, "leaving the channel", func() bool { return h.mr.PubSubNumSub(channel)[channel] == 0 })
}

func TestAnEventDropsThePageFromTheCache(t *testing.T) {
	h := newHarness(t)
	lines, stop := h.stream(t)
	defer stop()
	channel := "aixle_test:pages:events:" + pageID
	eventually(t, "the subscription", func() bool { return h.mr.PubSubNumSub(channel)[channel] == 1 })
	h.api("GET", "/", "")
	before := h.rails.count("GET", "/api/v1/internal/pages/"+pageID)
	h.mr.Publish(channel, `{"type":"state","state":"paused"}`)
	next(t, lines, "event: state")
	eventually(t, "the state to be read again", func() bool {
		h.do(req{url: shellURL + "/", cookies: []*http.Cookie{h.accessCookie()}})
		return h.rails.count("GET", "/api/v1/internal/pages/"+pageID) == before+1
	})
}

func TestStreamsEndOnShutdownAndAfterTheirLifetime(t *testing.T) {
	h := newHarness(t, func(o *Options) { o.StreamLifetime = 200 * time.Millisecond })
	lines, stop := h.stream(t)
	defer stop()
	ended := func(lines <-chan string) bool {
		for {
			select {
			case _, ok := <-lines:
				if !ok {
					return true
				}
			default:
				return false
			}
		}
	}
	eventually(t, "the stream's end", func() bool { return ended(lines) })

	h2 := newHarness(t)
	lines2, stop2 := h2.stream(t)
	defer stop2()
	h2.s.Drain()
	eventually(t, "the stream's end on shutdown", func() bool { return ended(lines2) })
	if err := h2.s.Ready(context.Background()); err == nil {
		t.Fatal("ready while draining")
	}
}

func TestEventsNeedAccess(t *testing.T) {
	h := newHarness(t)
	rec := h.do(req{url: shellURL + "/_flow/events", headers: map[string]string{"X-Flow-Page": "1"}})
	if rec.Code != http.StatusUnauthorized {
		t.Fatalf("%d", rec.Code)
	}
	if rec := h.do(req{url: shellURL + "/_flow/events", cookies: []*http.Cookie{h.accessCookie()}}); rec.Code != http.StatusForbidden {
		t.Fatalf("without the custom header: %d", rec.Code)
	}
}

func TestReadiness(t *testing.T) {
	h := newHarness(t)
	if err := h.s.Ready(context.Background()); err != nil {
		t.Fatal(err)
	}
	h.mr.Close()
	if err := h.s.Ready(context.Background()); err == nil {
		t.Fatal("ready without Redis")
	}
}
