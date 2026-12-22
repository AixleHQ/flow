package server

import (
	"context"
	"encoding/json"
	"io"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/alicebob/miniredis/v2"
	"github.com/redis/go-redis/v9"

	"github.com/aixlehq/aixle-pages/internal/events"
	"github.com/aixlehq/aixle-pages/internal/host"
	"github.com/aixlehq/aixle-pages/internal/rails"
	"github.com/aixlehq/aixle-pages/internal/ratelimit"
	"github.com/aixlehq/aixle-pages/internal/signing"
	"github.com/aixlehq/aixle-pages/internal/storage"
)

const (
	pageID    = "abcdefghij"
	token     = "internal-token"
	password  = "correct horse battery"
	appOrigin = "https://flow.aixle.com"
)

type call struct {
	method, path string
	body         map[string]any
}

// fakeRails is the app's internal pages API, as the service sees it.
type fakeRails struct {
	mu           sync.Mutex
	page         rails.Page
	pageStatus   int
	unlockStatus int
	postStatus   int
	messages     []rails.Message
	target       string
	targetStatus int
	headers      map[string]string
	calls        []call
}

func newFakeRails() *fakeRails {
	return &fakeRails{page: rails.Page{
		PublicID: pageID, Title: "Launch plan", State: "enabled", PasswordVersion: 1, Chat: true, LatestVersion: 2,
		Versions: []rails.Version{{Number: 1, CreatedAt: "a"}, {Number: 2, CreatedAt: "b", Documents: []string{"documents/report.docx"}}}, Status: "ready", App: true, AppAvailable: true,
	}}
}

func (f *fakeRails) set(fn func(f *fakeRails)) {
	f.mu.Lock()
	defer f.mu.Unlock()
	fn(f)
}

func (f *fakeRails) count(method, path string) int {
	f.mu.Lock()
	defer f.mu.Unlock()
	n := 0
	for _, c := range f.calls {
		if c.method == method && c.path == path {
			n++
		}
	}
	return n
}

func (f *fakeRails) last(method, path string) map[string]any {
	f.mu.Lock()
	defer f.mu.Unlock()
	for i := len(f.calls) - 1; i >= 0; i-- {
		if f.calls[i].method == method && f.calls[i].path == path {
			return f.calls[i].body
		}
	}
	return nil
}

func (f *fakeRails) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	if r.Header.Get("Authorization") != "Bearer "+token {
		w.WriteHeader(http.StatusUnauthorized)
		return
	}
	var body map[string]any
	json.NewDecoder(r.Body).Decode(&body)
	f.mu.Lock()
	defer f.mu.Unlock()
	f.calls = append(f.calls, call{r.Method, r.URL.RequestURI(), body})
	base := "/api/v1/internal/pages/" + pageID
	reply := func(status int, v any) {
		w.WriteHeader(status)
		if v != nil {
			json.NewEncoder(w).Encode(v)
		}
	}
	switch {
	case r.URL.Path == base && r.Method == http.MethodGet:
		if f.pageStatus != 0 {
			reply(f.pageStatus, map[string]string{"error": "upstream secret detail"})
			return
		}
		reply(http.StatusOK, f.page)
	case !strings.HasPrefix(r.URL.Path, base):
		reply(http.StatusNotFound, nil)
	case r.URL.Path == base+"/unlock":
		switch {
		case f.unlockStatus != 0:
			reply(f.unlockStatus, nil)
		case body["password"] == password:
			reply(http.StatusOK, map[string]int{"password_version": f.page.PasswordVersion})
		default:
			reply(http.StatusUnauthorized, map[string]string{"error": "wrong"})
		}
	case r.URL.Path == base+"/messages" && r.Method == http.MethodGet:
		reply(http.StatusOK, map[string]any{"messages": f.messages})
	case r.URL.Path == base+"/messages":
		if f.postStatus != 0 {
			reply(f.postStatus, map[string]string{"error": "upstream secret detail"})
			return
		}
		reply(http.StatusAccepted, map[string]int{"n": 42})
	case r.URL.Path == base+"/wake":
		if f.postStatus != 0 {
			reply(f.postStatus, nil)
			return
		}
		reply(http.StatusAccepted, nil)
	case r.URL.Path == base+"/reviews":
		if f.postStatus != 0 {
			reply(f.postStatus, map[string]string{"error": "upstream secret detail"})
			return
		}
		reply(http.StatusCreated, map[string]any{})
	case r.URL.Path == base+"/app_target":
		if f.targetStatus != 0 {
			reply(f.targetStatus, nil)
			return
		}
		reply(http.StatusOK, map[string]any{"url": f.target, "headers": f.headers})
	default:
		reply(http.StatusNotFound, nil)
	}
}

type harness struct {
	t      *testing.T
	s      *Server
	rails  *fakeRails
	mr     *miniredis.Miniredis
	rdb    *redis.Client
	hub    *events.Hub
	signer *signing.Signer
	pages  *rails.PageCache
	store  string
	now    time.Time
	nowMu  sync.Mutex
}

type harnessOption func(o *Options)

func newHarness(t *testing.T, opts ...harnessOption) *harness {
	t.Helper()
	h := &harness{t: t, rails: newFakeRails(), now: time.Unix(1_800_000_000, 0)}
	railsSrv := httptest.NewServer(h.rails)
	t.Cleanup(railsSrv.Close)
	h.mr = miniredis.RunT(t)
	h.rdb = redis.NewClient(&redis.Options{Addr: h.mr.Addr()})
	t.Cleanup(func() { h.rdb.Close() })
	logger := slog.New(slog.NewTextHandler(io.Discard, nil))

	h.signer = signing.New([]byte("pages signing key for tests"))
	h.signer.Now = h.clock
	client := rails.New(railsSrv.URL, token)
	h.pages = rails.NewPageCache(client.Page)
	h.pages.Now = h.clock
	h.hub = events.NewHub(h.rdb, "aixle_test", logger)
	h.hub.OnEvent = h.pages.Invalidate
	ctx, cancel := context.WithCancel(context.Background())
	done := make(chan struct{})
	go func() { h.hub.Run(ctx); close(done) }()
	t.Cleanup(func() { cancel(); <-done })

	h.store = t.TempDir()
	limiter := ratelimit.New(h.rdb, 1000)
	limiter.Now = h.clock
	opt := Options{
		Domain:    host.NewDomain("aixle.page"),
		AppOrigin: appOrigin,
		Rails:     client,
		Pages:     h.pages,
		Signer:    h.signer,
		Store:     storage.NewDir(h.store),
		Limiter:   limiter,
		Hub:       h.hub,
		Ping:      func(ctx context.Context) error { return h.rdb.Ping(ctx).Err() },
		Logger:    logger,
		Now:       h.clock,

		AppAccessCheck: 20 * time.Millisecond,
	}
	for _, o := range opts {
		o(&opt)
	}
	h.s = New(opt)
	return h
}

func (h *harness) clock() time.Time {
	h.nowMu.Lock()
	defer h.nowMu.Unlock()
	return h.now
}

func (h *harness) advance(d time.Duration) {
	h.nowMu.Lock()
	h.now = h.now.Add(d)
	h.nowMu.Unlock()
}

// file writes a file of a page version into the store.
func (h *harness) file(version int, name, content string) {
	h.t.Helper()
	p := filepath.Join(h.store, "pages", pageID, "v", strconv.Itoa(version), filepath.FromSlash(name))
	if err := os.MkdirAll(filepath.Dir(p), 0o755); err != nil {
		h.t.Fatal(err)
	}
	if err := os.WriteFile(p, []byte(content), 0o644); err != nil {
		h.t.Fatal(err)
	}
}

func (h *harness) accessCookie() *http.Cookie {
	return &http.Cookie{Name: "__Host-flow_page", Value: h.signer.AccessCookie(pageID, 1, h.clock().Add(time.Hour))}
}

type req struct {
	method  string
	url     string
	body    string
	headers map[string]string
	cookies []*http.Cookie
	remote  string
}

func (h *harness) do(r req) *httptest.ResponseRecorder {
	h.t.Helper()
	if r.method == "" {
		r.method = http.MethodGet
	}
	request := httptest.NewRequest(r.method, r.url, strings.NewReader(r.body))
	for k, v := range r.headers {
		request.Header.Set(k, v)
	}
	for _, c := range r.cookies {
		request.AddCookie(c)
	}
	if r.remote != "" {
		request.RemoteAddr = r.remote
	}
	rec := httptest.NewRecorder()
	h.s.ServeHTTP(rec, request)
	return rec
}

// api calls the shell's API as the shell's own script does, with access.
func (h *harness) api(method, path, body string) *httptest.ResponseRecorder {
	h.t.Helper()
	return h.do(req{method: method, url: "https://" + pageID + ".aixle.page" + path, body: body, cookies: []*http.Cookie{h.accessCookie()},
		headers: map[string]string{"X-Flow-Page": "1", "Sec-Fetch-Site": "same-origin", "Content-Type": "application/json"}})
}

func decodeJSON(t *testing.T, rec *httptest.ResponseRecorder) map[string]any {
	t.Helper()
	var v map[string]any
	if err := json.Unmarshal(rec.Body.Bytes(), &v); err != nil {
		t.Fatalf("not JSON (%d): %q", rec.Code, rec.Body.String())
	}
	return v
}

func eventually(t *testing.T, what string, cond func() bool) {
	t.Helper()
	deadline := time.Now().Add(5 * time.Second)
	for !cond() {
		if time.Now().After(deadline) {
			t.Fatalf("timed out waiting for %s", what)
		}
		time.Sleep(5 * time.Millisecond)
	}
}
