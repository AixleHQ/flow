package rails

import (
	"context"
	"errors"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"
)

func TestAuthorizeProxySendsTheRequestAndReadsTheAnswer(t *testing.T) {
	var got *http.Request
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		got = r
		w.Write([]byte(`{"upstream":"http://mcp:4001/action_mcp","headers":{"X-Aixle-Runner-Environment":"7"}}`))
	}))
	defer srv.Close()

	header := http.Header{}
	header.Set("Authorization", "Bearer aracc_x")
	header.Set("X-Session-Key", "k")
	header.Set("X-Aixle-Runner-Protocol", "1")
	header.Set("Content-Type", "application/json") // not sent
	out, err := NewGateway(srv.URL).AuthorizeProxy(context.Background(), ProxyRequest{
		Header: header, Route: "assets", Method: "GET", Path: "store/a b%2Fc", ForwardedFor: "203.0.113.9",
	})
	if err != nil {
		t.Fatal(err)
	}
	if out.Upstream != "http://mcp:4001/action_mcp" || out.Headers["X-Aixle-Runner-Environment"] != "7" {
		t.Fatalf("answer = %+v", out)
	}
	q := got.URL.Query()
	if got.Method != http.MethodPost || got.URL.Path != ProxyAuthorizationPath || q.Get("route") != "assets" ||
		q.Get("method") != "GET" || q.Get("path") != "store/a b%2Fc" {
		t.Fatalf("request = %s %s", got.Method, got.URL)
	}
	if got.Header.Get("Authorization") != "Bearer aracc_x" || got.Header.Get("X-Session-Key") != "k" ||
		got.Header.Get("X-Forwarded-For") != "203.0.113.9" || got.Header.Get("Content-Type") != "" || got.ContentLength != 0 {
		t.Fatalf("headers = %v", got.Header)
	}
}

func TestAuthorizeProxyReturnsAnythingButOKAsARefusal(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("X-Aixle-Runner-Refusal", "route_not_allowed")
		w.Header().Set("Content-Type", "application/json")
		w.Header().Set("X-Other", "dropped")
		w.WriteHeader(http.StatusNotFound)
		w.Write([]byte(`{"error":"route_not_allowed"}`))
	}))
	defer srv.Close()

	_, err := NewGateway(srv.URL).AuthorizeProxy(context.Background(), ProxyRequest{Header: http.Header{}, Route: "x", Method: "GET"})

	var refusal *Refusal
	if !errors.As(err, &refusal) || refusal.Status != 404 || string(refusal.Body) != `{"error":"route_not_allowed"}` ||
		refusal.Header.Get("X-Aixle-Runner-Refusal") != "route_not_allowed" || refusal.Header.Get("X-Other") != "" {
		t.Fatalf("err = %#v", err)
	}
}

func TestAuthorizeProxyRefusesAnAnswerWithoutAnUpstream(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { w.Write([]byte(`{"upstream":""}`)) }))
	defer srv.Close()

	_, err := NewGateway(srv.URL).AuthorizeProxy(context.Background(), ProxyRequest{Header: http.Header{}, Route: "x", Method: "GET"})

	var refusal *Refusal
	if err == nil || errors.As(err, &refusal) {
		t.Fatalf("err = %v", err)
	}
}

func TestReadOpsSendsTheRunnersHeadersAndQueryAndReturnsEveryAnswer(t *testing.T) {
	var got *http.Request
	status := http.StatusOK
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		got = r
		w.Header().Set("X-Aixle-Runner-Wake", "runner_env_7")
		w.Header().Set("Cache-Control", "no-store")
		w.Header().Set("Content-Type", "application/json")
		w.Header().Set("X-Other", "dropped")
		w.WriteHeader(status)
		w.Write([]byte(`{"ops":[]}`))
	}))
	defer srv.Close()

	header := http.Header{}
	header.Set("Authorization", "Bearer aracc_x")
	header.Set("X-Aixle-Runner-Protocol", "1")
	header.Set("Cookie", "not sent")
	var observed []string
	g := NewGateway(srv.URL)
	g.Observe = func(endpoint, status string, _ time.Duration) { observed = append(observed, endpoint+" "+status) }

	out, err := g.ReadOps(context.Background(), OpsRequest{Header: header, RawQuery: "after=3&wait=0", ForwardedFor: "203.0.113.9"})
	if err != nil {
		t.Fatal(err)
	}
	if out.Status != 200 || out.Wake != "runner_env_7" || string(out.Body) != `{"ops":[]}` ||
		out.Header.Get("Cache-Control") != "no-store" || out.Header.Get("X-Other") != "" || out.Header.Get(WakeHeader) != "" {
		t.Fatalf("answer = %+v", out)
	}
	if got.Method != http.MethodGet || got.URL.Path != OpsPath || got.URL.RawQuery != "after=3&wait=0" ||
		got.Header.Get("Authorization") != "Bearer aracc_x" || got.Header.Get("X-Forwarded-For") != "203.0.113.9" ||
		got.Header.Get("Cookie") != "" {
		t.Fatalf("request = %s %s %v", got.Method, got.URL, got.Header)
	}
	if len(observed) != 1 || observed[0] != "ops 200" {
		t.Fatalf("observed = %v", observed)
	}

	status = http.StatusTooManyRequests
	out, err = g.ReadOps(context.Background(), OpsRequest{Header: header})
	if err != nil || out.Status != 429 {
		t.Fatalf("a 429 is an answer: %+v %v", out, err)
	}
}

func TestReadOpsFailsWhenTheGatewayDoesNotAnswer(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {}))
	url := srv.URL
	srv.Close()

	if _, err := NewGateway(url).ReadOps(context.Background(), OpsRequest{Header: http.Header{}}); err == nil {
		t.Fatal("want an error")
	}
}
