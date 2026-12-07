package rails

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"net/http/httptest"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

func serve(t *testing.T, handler http.HandlerFunc) *Client {
	t.Helper()
	srv := httptest.NewServer(handler)
	t.Cleanup(srv.Close)
	return New(srv.URL, "internal-token")
}

func TestPageReadsTheStateWithTheBearer(t *testing.T) {
	var path, auth string
	c := serve(t, func(w http.ResponseWriter, r *http.Request) {
		path, auth = r.URL.Path, r.Header.Get("Authorization")
		io.WriteString(w, `{"public_id":"abcdefghij","title":"Plan","state":"enabled","password_version":2,"chat":true,
			"latest_version":3,"versions":[{"number":1,"created_at":"x"},{"number":3,"created_at":"y"}],"status":"ready",
			"waiting":1,"review":{"id":9,"note":"look","page_version":3},"app":true,"app_generation":3,"app_available":false,"future":1}`)
	})
	p, err := c.Page(context.Background(), "abcdefghij")
	if err != nil {
		t.Fatal(err)
	}
	if path != "/api/v1/internal/pages/abcdefghij" || auth != "Bearer internal-token" {
		t.Fatalf("%s %s", path, auth)
	}
	if p.Title != "Plan" || p.PasswordVersion != 2 || !p.Chat || p.Review == nil || p.Review.ID != 9 || !p.App || p.AppGeneration != 3 || p.AppAvailable {
		t.Fatalf("%+v", p)
	}
	if !p.HasVersion(3) || p.HasVersion(2) || p.HasVersion(0) {
		t.Fatal("versions")
	}
}

func TestStatusesBecomeErrors(t *testing.T) {
	for name, tc := range map[string]struct {
		status int
		body   string
		is     error
		code   int
	}{
		"unknown":      {404, ``, ErrNotFound, 0},
		"gone":         {410, `{"error":"taken down by x"}`, ErrGone, 0},
		"server error": {500, `stack trace`, ErrUnavailable, 0},
		"conflict":     {409, `{"error":"secret detail"}`, nil, 409},
		"wrong type":   {200, `{"public_id":"abcdefghij","password_version":"2"}`, nil, 0},
		"another page": {200, `{"public_id":"klmnopqrst"}`, nil, 0},
		"not json":     {200, `<html>`, nil, 0},
		"rate limited": {429, ``, nil, 429},
		"bad gateway":  {502, ``, ErrUnavailable, 0},
	} {
		t.Run(name, func(t *testing.T) {
			c := serve(t, func(w http.ResponseWriter, r *http.Request) {
				w.WriteHeader(tc.status)
				io.WriteString(w, tc.body)
			})
			_, err := c.Page(context.Background(), "abcdefghij")
			if err == nil {
				t.Fatal("want an error")
			}
			if tc.is != nil && !errors.Is(err, tc.is) {
				t.Fatalf("got %v, want %v", err, tc.is)
			}
			if Status(err) != tc.code {
				t.Fatalf("status %d, want %d", Status(err), tc.code)
			}
		})
	}
}

func TestNoAnswerIsUnavailable(t *testing.T) {
	c := New("http://127.0.0.1:1", "t")
	if _, err := c.Page(context.Background(), "abcdefghij"); !errors.Is(err, ErrUnavailable) {
		t.Fatal(err)
	}
}

func TestPostsSendTheirBodies(t *testing.T) {
	var mu sync.Mutex
	got := map[string]map[string]any{}
	c := serve(t, func(w http.ResponseWriter, r *http.Request) {
		var body map[string]any
		json.NewDecoder(r.Body).Decode(&body)
		mu.Lock()
		got[r.Method+" "+r.URL.RequestURI()] = body
		mu.Unlock()
		switch r.URL.Path {
		case "/api/v1/internal/pages/abcdefghij/unlock":
			io.WriteString(w, `{"password_version":4}`)
		case "/api/v1/internal/pages/abcdefghij/messages":
			if r.Method == http.MethodGet {
				io.WriteString(w, `{"messages":[{"n":5,"role":"agent","author":"Agent","body":"hi","via":"page","canvas_version":2,"at":"t"}]}`)
				return
			}
			w.WriteHeader(http.StatusAccepted)
			io.WriteString(w, `{"n":6}`)
		case "/api/v1/internal/pages/abcdefghij/wake":
			w.WriteHeader(http.StatusAccepted)
		case "/api/v1/internal/pages/abcdefghij/reviews":
			w.WriteHeader(http.StatusCreated)
		case "/api/v1/internal/pages/abcdefghij/app_target":
			io.WriteString(w, `{"url":"http://10.0.0.5:3000","headers":{"X-Ticket":"t"}}`)
		}
	})
	ctx := context.Background()
	if v, err := c.Unlock(ctx, "abcdefghij", "pw", "1.2.3.4"); err != nil || v != 4 {
		t.Fatalf("unlock %d %v", v, err)
	}
	msgs, err := c.Messages(ctx, "abcdefghij", 4)
	if err != nil || len(msgs) != 1 || msgs[0].N != 5 || msgs[0].CanvasVersion == nil || *msgs[0].CanvasVersion != 2 {
		t.Fatalf("messages %+v %v", msgs, err)
	}
	if n, err := c.PostMessage(ctx, "abcdefghij", NewMessage{Name: "Ivan", Text: "hello", Via: "page", IP: "1.2.3.4"}); err != nil || n != 6 {
		t.Fatalf("post %d %v", n, err)
	}
	if err := c.Wake(ctx, "abcdefghij", "1.2.3.4"); err != nil {
		t.Fatal(err)
	}
	flowID := "hero"
	if err := c.SubmitReview(ctx, "abcdefghij", NewReview{ReviewID: 9, Name: "Ann", Verdict: "looks_good",
		Notes: []ReviewNote{{Anchor: &Anchor{Selector: "#a", FlowID: &flowID, Quote: "q"}, Label: "like"}, {Label: "change", Text: "Chose: B"}}}); err != nil {
		t.Fatal(err)
	}
	target, err := c.AppTarget(ctx, "abcdefghij")
	if err != nil || target.URL != "http://10.0.0.5:3000" || target.Headers["X-Ticket"] != "t" {
		t.Fatalf("target %+v %v", target, err)
	}

	if b := got["POST /api/v1/internal/pages/abcdefghij/unlock"]; b["password"] != "pw" || b["ip"] != "1.2.3.4" {
		t.Fatalf("unlock body %v", b)
	}
	if _, ok := got["GET /api/v1/internal/pages/abcdefghij/messages?after=4"]; !ok {
		t.Fatalf("messages query: %v", got)
	}
	if b := got["POST /api/v1/internal/pages/abcdefghij/messages"]; b["name"] != "Ivan" || b["via"] != "page" || b["ip"] != "1.2.3.4" {
		t.Fatalf("message body %v", b)
	}
	notes := got["POST /api/v1/internal/pages/abcdefghij/reviews"]["notes"].([]any)
	first, second := notes[0].(map[string]any), notes[1].(map[string]any)
	if first["anchor"].(map[string]any)["flow_id"] != "hero" || first["label"] != "like" || second["anchor"] != nil {
		t.Fatalf("review notes %v", notes)
	}
}

func TestUnlockRefusals(t *testing.T) {
	for _, status := range []int{401, 429} {
		c := serve(t, func(w http.ResponseWriter, r *http.Request) { w.WriteHeader(status) })
		if _, err := c.Unlock(context.Background(), "abcdefghij", "pw", ""); Status(err) != status {
			t.Fatalf("%d: %v", status, err)
		}
	}
}

func TestAppTargetRefusesANonHTTPURL(t *testing.T) {
	c := serve(t, func(w http.ResponseWriter, r *http.Request) { io.WriteString(w, `{"url":"file:///etc/passwd"}`) })
	if _, err := c.AppTarget(context.Background(), "abcdefghij"); err == nil {
		t.Fatal("want an error")
	}
}

func TestPageCacheReusesAndShares(t *testing.T) {
	var calls atomic.Int32
	release := make(chan struct{})
	cache := NewPageCache(func(ctx context.Context, id string) (Page, error) {
		calls.Add(1)
		<-release
		if id == "gonegonego" {
			return Page{}, ErrGone
		}
		return Page{PublicID: id}, nil
	})
	clock := time.Unix(1000, 0)
	var clockMu sync.Mutex
	cache.Now = func() time.Time { clockMu.Lock(); defer clockMu.Unlock(); return clock }

	var wg sync.WaitGroup
	for range 5 {
		wg.Go(func() {
			if p, err := cache.Get(context.Background(), "abcdefghij", PageTTL); err != nil || p.PublicID != "abcdefghij" {
				t.Errorf("%+v %v", p, err)
			}
		})
	}
	time.Sleep(20 * time.Millisecond)
	close(release)
	wg.Wait()
	if calls.Load() != 1 {
		t.Fatalf("%d calls for five concurrent gets", calls.Load())
	}
	cache.Get(context.Background(), "abcdefghij", PageTTL)
	if calls.Load() != 1 {
		t.Fatal("a fresh entry was fetched again")
	}
	if _, err := cache.Get(context.Background(), "gonegonego", PageTTL); !errors.Is(err, ErrGone) {
		t.Fatal(err)
	}
	cache.Get(context.Background(), "gonegonego", PageTTL)
	if calls.Load() != 2 {
		t.Fatalf("a gone page was not kept: %d calls", calls.Load())
	}

	clockMu.Lock()
	clock = clock.Add(PageTTL)
	clockMu.Unlock()
	cache.Get(context.Background(), "abcdefghij", PageTTL)
	if calls.Load() != 3 {
		t.Fatal("an expired entry was reused")
	}
	cache.Invalidate("abcdefghij")
	cache.Get(context.Background(), "abcdefghij", PageTTL)
	if calls.Load() != 4 {
		t.Fatal("an invalidated entry was reused")
	}
}

func TestPageCacheDoesNotKeepFailures(t *testing.T) {
	var calls atomic.Int32
	cache := NewPageCache(func(ctx context.Context, id string) (Page, error) {
		calls.Add(1)
		return Page{}, ErrUnavailable
	})
	cache.Get(context.Background(), "abcdefghij", PageTTL)
	cache.Get(context.Background(), "abcdefghij", PageTTL)
	if calls.Load() != 2 {
		t.Fatalf("%d calls", calls.Load())
	}
}
