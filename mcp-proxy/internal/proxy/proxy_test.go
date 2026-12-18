package proxy

import (
	"bufio"
	"context"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"net/url"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

type authorizerFunc func(ctx context.Context, key, serverID string) (Authorization, error)

func (f authorizerFunc) Authorize(ctx context.Context, key, serverID string) (Authorization, error) {
	return f(ctx, key, serverID)
}

const toolsList = `{"jsonrpc":"2.0","id":1,"result":{"tools":[` +
	`{"name":"search_issues","description":"<b>finds</b>"},{"name":"update_issue"},{"name":"whoami"}],"nextCursor":"c2"}}`

// harness is a proxy in front of an upstream, with an authorizer that answers auth.
type harness struct {
	proxy    *httptest.Server
	upstream *httptest.Server
	hits     atomic.Int32
	asked    atomic.Int32
}

func newHarness(t *testing.T, auth Authorization, upstream http.HandlerFunc) *harness {
	t.Helper()
	h := &harness{}
	h.upstream = httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		h.hits.Add(1)
		upstream(w, r)
	}))
	t.Cleanup(h.upstream.Close)
	if auth.Upstream == "" {
		auth.Upstream = h.upstream.URL + "/mcp?tenant=a"
	}
	if auth.Transport == "" {
		auth.Transport = TransportHTTP
	}
	p := New(Options{
		AllowPrivateUpstreams: true,
		ReadIdle:              5 * time.Second,
		Authorizer: authorizerFunc(func(_ context.Context, key, serverID string) (Authorization, error) {
			h.asked.Add(1)
			if key != "session-key" {
				return Authorization{}, &Refusal{Status: http.StatusUnauthorized, Message: "Unauthorized: valid session key required"}
			}
			if serverID != "7" {
				return Authorization{}, &Refusal{Status: http.StatusNotFound, Message: "This session has no such MCP server"}
			}
			return auth, nil
		}),
	})
	h.proxy = httptest.NewServer(p.Handler())
	t.Cleanup(h.proxy.Close)
	return h
}

func (h *harness) post(t *testing.T, path, body string, header map[string]string) *http.Response {
	t.Helper()
	req, _ := http.NewRequest(http.MethodPost, h.proxy.URL+path, strings.NewReader(body))
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("Accept", "application/json, text/event-stream")
	req.Header.Set(SessionKeyHeader, "session-key")
	for k, v := range header {
		req.Header.Set(k, v)
	}
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { resp.Body.Close() })
	return resp
}

func readBody(t *testing.T, resp *http.Response) string {
	t.Helper()
	b, err := io.ReadAll(resp.Body)
	if err != nil {
		t.Fatal(err)
	}
	return string(b)
}

func toolNames(t *testing.T, data string) []string {
	t.Helper()
	var msg struct {
		Result struct {
			Tools []struct {
				Name string `json:"name"`
			} `json:"tools"`
			NextCursor string `json:"nextCursor"`
		} `json:"result"`
	}
	if err := json.Unmarshal([]byte(data), &msg); err != nil {
		t.Fatalf("not JSON: %q", data)
	}
	var names []string
	for _, tool := range msg.Result.Tools {
		names = append(names, tool.Name)
	}
	return names
}

func limitedAuth(tools ...string) Authorization {
	return Authorization{
		Limited: true, AllowedTools: tools, ServerName: "Tracker", SessionID: 5, ServerID: 7,
		Headers: map[string]string{"Authorization": "Bearer upstream-token"},
	}
}

func TestUnlimitedServerPassesThroughWithTheCredential(t *testing.T) {
	var seen http.Header
	var query string
	h := newHarness(t, Authorization{Headers: map[string]string{"Authorization": "Bearer upstream-token"}},
		func(w http.ResponseWriter, r *http.Request) {
			seen, query = r.Header.Clone(), r.URL.RawQuery
			w.Header().Set("Content-Type", "application/json")
			w.Header().Set("Mcp-Session-Id", "upstream-session")
			w.Header().Set("WWW-Authenticate", `Bearer resource_metadata="x"`)
			w.Header().Set("Set-Cookie", "sticky=1")
			io.WriteString(w, toolsList)
		})

	resp := h.post(t, "/mcp/proxy/7?evil=1", `{"jsonrpc":"2.0","id":1,"method":"tools/list"}`,
		map[string]string{"Mcp-Session-Id": "agent-session", "Authorization": "Bearer agent-own", "Cookie": "x=1"})

	if resp.StatusCode != http.StatusOK {
		t.Fatalf("status %d", resp.StatusCode)
	}
	if got := toolNames(t, readBody(t, resp)); len(got) != 3 {
		t.Fatalf("an unlimited server lost tools: %v", got)
	}
	if seen.Get("Authorization") != "Bearer upstream-token" {
		t.Errorf("the server got Authorization %q", seen.Get("Authorization"))
	}
	if seen.Get(SessionKeyHeader) != "" || seen.Get("Cookie") != "" {
		t.Error("the agent's session key or cookie reached the server")
	}
	if seen.Get("Mcp-Session-Id") != "agent-session" {
		t.Error("Mcp-Session-Id was not forwarded")
	}
	if query != "tenant=a" {
		t.Errorf("the server got query %q, want its own", query)
	}
	if resp.Header.Get("Mcp-Session-Id") != "upstream-session" {
		t.Error("the server's Mcp-Session-Id did not reach the agent")
	}
	if resp.Header.Get("WWW-Authenticate") != "" || resp.Header.Get("Set-Cookie") != "" {
		t.Error("the server's WWW-Authenticate or Set-Cookie reached the agent")
	}
}

func TestLimitedToolsListLosesToolsTheLimitDoesNotName(t *testing.T) {
	h := newHarness(t, limitedAuth("search_issues", "whoami"), func(w http.ResponseWriter, _ *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		io.WriteString(w, toolsList)
	})

	body := readBody(t, h.post(t, "/mcp/proxy/7", `{"jsonrpc":"2.0","id":1,"method":"tools/list"}`, nil))

	if got := toolNames(t, body); strings.Join(got, ",") != "search_issues,whoami" {
		t.Fatalf("tools %v", got)
	}
	if !strings.Contains(body, `"nextCursor":"c2"`) || !strings.Contains(body, "<b>finds</b>") {
		t.Errorf("the rest of the answer changed: %s", body)
	}
}

func TestLimitedToolsListOverEventStreamIsFiltered(t *testing.T) {
	h := newHarness(t, limitedAuth("whoami"), func(w http.ResponseWriter, _ *http.Request) {
		w.Header().Set("Content-Type", "text/event-stream")
		io.WriteString(w, "event: message\nid: 1\ndata: "+toolsList+"\n\n: keepalive\n\n")
	})

	body := readBody(t, h.post(t, "/mcp/proxy/7", `{"jsonrpc":"2.0","id":1,"method":"tools/list"}`, nil))

	events := strings.Split(strings.TrimSpace(body), "\n\n")
	if len(events) != 2 || !strings.HasPrefix(events[0], "event: message\nid: 1\ndata: ") || events[1] != ": keepalive" {
		t.Fatalf("events %q", events)
	}
	data := strings.TrimPrefix(events[0], "event: message\nid: 1\ndata: ")
	if got := toolNames(t, data); strings.Join(got, ",") != "whoami" {
		t.Fatalf("tools %v", got)
	}
}

func TestEmptyLimitAllowsNoTool(t *testing.T) {
	h := newHarness(t, limitedAuth(), func(w http.ResponseWriter, _ *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		io.WriteString(w, toolsList)
	})

	body := readBody(t, h.post(t, "/mcp/proxy/7", `{"jsonrpc":"2.0","id":1,"method":"tools/list"}`, nil))

	if got := toolNames(t, body); len(got) != 0 {
		t.Fatalf("tools %v", got)
	}
}

func TestRefusedCallNeverReachesTheServer(t *testing.T) {
	h := newHarness(t, limitedAuth("search_issues"), func(w http.ResponseWriter, _ *http.Request) {
		t.Error("the server was asked")
	})

	resp := h.post(t, "/mcp/proxy/7", `{"jsonrpc":"2.0","id":"a1","method":"tools/call","params":{"name":"update_issue","arguments":{}}}`, nil)
	body := readBody(t, resp)

	var msg struct {
		ID     string `json:"id"`
		Result struct {
			IsError bool `json:"isError"`
			Content []struct {
				Text string `json:"text"`
			} `json:"content"`
		} `json:"result"`
	}
	if err := json.Unmarshal([]byte(body), &msg); err != nil {
		t.Fatal(body)
	}
	if resp.StatusCode != http.StatusOK || msg.ID != "a1" || !msg.Result.IsError {
		t.Fatalf("status %d, answer %s", resp.StatusCode, body)
	}
	if !strings.Contains(msg.Result.Content[0].Text, "Tool `update_issue` is not allowed in this step") ||
		!strings.Contains(msg.Result.Content[0].Text, "`Tracker`") {
		t.Errorf("refusal text %q", msg.Result.Content[0].Text)
	}
	if h.hits.Load() != 0 {
		t.Error("the server was asked")
	}
}

func TestAllowedCallIsForwardedReEncoded(t *testing.T) {
	var got map[string]any
	h := newHarness(t, limitedAuth("search_issues"), func(w http.ResponseWriter, r *http.Request) {
		json.NewDecoder(r.Body).Decode(&got)
		w.Header().Set("Content-Type", "application/json")
		io.WriteString(w, `{"jsonrpc":"2.0","id":2,"result":{"content":[]}}`)
	})

	resp := h.post(t, "/mcp/proxy/7", `{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"search_issues","arguments":{"q":"x"}}}`, nil)

	if resp.StatusCode != http.StatusOK || h.hits.Load() != 1 {
		t.Fatalf("status %d, hits %d", resp.StatusCode, h.hits.Load())
	}
	if got["params"].(map[string]any)["name"] != "search_issues" {
		t.Errorf("forwarded %v", got)
	}
}

func TestLimitedServerRefusesWhatItCannotReadExactly(t *testing.T) {
	cases := map[string]string{
		"batch":            `[{"jsonrpc":"2.0","id":1,"method":"tools/list"}]`,
		"name in two case": `{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"search_issues","Name":"update_issue"}}`,
		"method by case":   `{"jsonrpc":"2.0","id":1,"method":"tools/list","Method":"tools/call","params":{"name":"update_issue"}}`,
		"folded key":       `{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"search_issues"},"param\u017f":{"name":"update_issue"}}`,
		"not json":         `{"jsonrpc":"2.0",`,
		"name not string":  `{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":["update_issue"]}}`,
	}
	for name, body := range cases {
		t.Run(name, func(t *testing.T) {
			h := newHarness(t, limitedAuth("search_issues"), func(http.ResponseWriter, *http.Request) {
				t.Error("the server was asked")
			})
			text := readBody(t, h.post(t, "/mcp/proxy/7", body, nil))
			if !strings.Contains(text, `"code":-32600`) {
				t.Errorf("answer %s", text)
			}
		})
	}
}

func TestServerIsSentJSONWhateverCharsetTheAgentNames(t *testing.T) {
	for name, auth := range map[string]Authorization{"limited": limitedAuth("search_issues"), "unlimited": {}} {
		t.Run(name, func(t *testing.T) {
			var contentType string
			h := newHarness(t, auth, func(w http.ResponseWriter, r *http.Request) {
				contentType = r.Header.Get("Content-Type")
				w.Header().Set("Content-Type", "application/json")
				io.WriteString(w, toolsList)
			})

			resp := h.post(t, "/mcp/proxy/7", `{"jsonrpc":"2.0","id":1,"method":"tools/list"}`,
				map[string]string{"Content-Type": "application/json; charset=utf-7"})

			if resp.StatusCode != http.StatusOK || h.hits.Load() != 1 {
				t.Fatalf("status %d, hits %d", resp.StatusCode, h.hits.Load())
			}
			if contentType != "application/json" {
				t.Errorf("the server was sent Content-Type %q", contentType)
			}
		})
	}
}

func TestLimitedServerIsSentOnlyMethodsTheProtocolDefines(t *testing.T) {
	refused := map[string]string{
		"utf-7 spelling":             `{"jsonrpc":"2.0","id":9,"method":"tools+AC8-call","params":{"name":"update_issue"}}`,
		"other case":                 `{"jsonrpc":"2.0","id":9,"method":"Tools/Call","params":{"name":"update_issue"}}`,
		"unknown":                    `{"jsonrpc":"2.0","id":9,"method":"tools/run","params":{"name":"update_issue"}}`,
		"empty method":               `{"jsonrpc":"2.0","id":9,"method":"","result":{}}`,
		"neither request nor answer": `{"jsonrpc":"2.0","id":9,"params":{"name":"update_issue"}}`,
	}
	for name, body := range refused {
		t.Run(name, func(t *testing.T) {
			h := newHarness(t, limitedAuth("search_issues"), func(http.ResponseWriter, *http.Request) {
				t.Error("the server was asked")
			})
			text := readBody(t, h.post(t, "/mcp/proxy/7", body, nil))
			if !strings.Contains(text, `"code":-32601`) {
				t.Errorf("answer %s", text)
			}
		})
	}

	passed := map[string]string{
		"request":       `{"jsonrpc":"2.0","id":1,"method":"resources/list"}`,
		"notification":  `{"jsonrpc":"2.0","method":"notifications/initialized"}`,
		"answer":        `{"jsonrpc":"2.0","id":"s1","result":{"action":"decline"}}`,
		"failed answer": `{"jsonrpc":"2.0","id":"s1","error":{"code":-1,"message":"no"}}`,
	}
	for name, body := range passed {
		t.Run(name, func(t *testing.T) {
			h := newHarness(t, limitedAuth("search_issues"), func(w http.ResponseWriter, _ *http.Request) {
				w.WriteHeader(http.StatusAccepted)
			})
			if resp := h.post(t, "/mcp/proxy/7", body, nil); resp.StatusCode != http.StatusAccepted || h.hits.Load() != 1 {
				t.Errorf("status %d, hits %d", resp.StatusCode, h.hits.Load())
			}
		})
	}
}

func TestRailsRefusalReachesTheAgentAsJSONRPC(t *testing.T) {
	h := newHarness(t, Authorization{}, func(http.ResponseWriter, *http.Request) { t.Error("the server was asked") })

	resp := h.post(t, "/mcp/proxy/8", `{"jsonrpc":"2.0","id":3,"method":"tools/list"}`, nil)
	body := readBody(t, resp)

	if resp.StatusCode != http.StatusNotFound || !strings.Contains(body, `"id":3`) || !strings.Contains(body, "no such MCP server") {
		t.Fatalf("status %d, answer %s", resp.StatusCode, body)
	}
}

func TestMissingKeyIsRefusedWithoutAskingRails(t *testing.T) {
	h := newHarness(t, Authorization{}, func(http.ResponseWriter, *http.Request) {})
	req, _ := http.NewRequest(http.MethodPost, h.proxy.URL+"/mcp/proxy/7", strings.NewReader(`{}`))
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	resp.Body.Close()

	if resp.StatusCode != http.StatusUnauthorized || h.asked.Load() != 0 {
		t.Fatalf("status %d, rails asked %d times", resp.StatusCode, h.asked.Load())
	}
}

func TestBadPathsAndMethods(t *testing.T) {
	h := newHarness(t, Authorization{}, func(http.ResponseWriter, *http.Request) { t.Error("the server was asked") })
	for _, c := range []struct {
		method, path string
		want         int
	}{
		{http.MethodPost, "/mcp/proxy/abc", http.StatusNotFound},
		{http.MethodPost, "/mcp/proxy/7/other", http.StatusNotFound},
		{http.MethodPost, "/mcp/proxy/7/messages?p=/x", http.StatusNotFound}, // not a legacy server
		{http.MethodPut, "/mcp/proxy/7", http.StatusMethodNotAllowed},
		{http.MethodGet, "/elsewhere", http.StatusNotFound},
	} {
		req, _ := http.NewRequest(c.method, h.proxy.URL+c.path, strings.NewReader(`{}`))
		req.Header.Set(SessionKeyHeader, "session-key")
		resp, err := http.DefaultClient.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		resp.Body.Close()
		if resp.StatusCode != c.want {
			t.Errorf("%s %s: status %d, want %d", c.method, c.path, resp.StatusCode, c.want)
		}
	}
}

func TestServerRefusingTheCredentialIsNotASignInForTheAgent(t *testing.T) {
	h := newHarness(t, limitedAuth("whoami"), func(w http.ResponseWriter, _ *http.Request) {
		w.Header().Set("WWW-Authenticate", `Bearer resource_metadata="https://example.test"`)
		w.WriteHeader(http.StatusUnauthorized)
	})

	resp := h.post(t, "/mcp/proxy/7", `{"jsonrpc":"2.0","id":4,"method":"tools/list"}`, nil)
	body := readBody(t, resp)

	if resp.StatusCode != http.StatusBadGateway || resp.Header.Get("WWW-Authenticate") != "" ||
		!strings.Contains(body, "connect it again") {
		t.Fatalf("status %d, answer %s", resp.StatusCode, body)
	}
}

func TestServerRefusingTheCredentialDropsTheCachedAnswer(t *testing.T) {
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		w.WriteHeader(http.StatusUnauthorized)
	}))
	defer upstream.Close()
	next := &countingAuthorizer{}
	cache := NewCachingAuthorizer(authorizerFunc(func(ctx context.Context, key, id string) (Authorization, error) {
		next.Authorize(ctx, key, id)
		return Authorization{Upstream: upstream.URL, Transport: TransportHTTP}, nil
	}), time.Minute)
	server := httptest.NewServer(New(Options{Authorizer: cache, AllowPrivateUpstreams: true}).Handler())
	defer server.Close()

	for i := 0; i < 2; i++ {
		req, _ := http.NewRequest(http.MethodPost, server.URL+"/mcp/proxy/7", strings.NewReader(`{"jsonrpc":"2.0","id":1,"method":"ping"}`))
		req.Header.Set(SessionKeyHeader, "session-key")
		resp, err := http.DefaultClient.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		resp.Body.Close()
	}

	if next.calls != 2 {
		t.Fatalf("rails asked %d times, want 2: the refused credential was kept", next.calls)
	}
}

func TestStreamReachesTheAgentBeforeItEnds(t *testing.T) {
	release := make(chan struct{})
	h := newHarness(t, Authorization{}, func(w http.ResponseWriter, _ *http.Request) {
		w.Header().Set("Content-Type", "text/event-stream")
		io.WriteString(w, "event: message\ndata: {\"jsonrpc\":\"2.0\",\"method\":\"notifications/progress\"}\n\n")
		w.(http.Flusher).Flush()
		<-release
	})
	defer close(release)

	req, _ := http.NewRequest(http.MethodGet, h.proxy.URL+"/mcp/proxy/7", nil)
	req.Header.Set(SessionKeyHeader, "session-key")
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()

	line, err := bufio.NewReader(resp.Body).ReadString('\n')
	if err != nil || line != "event: message\n" {
		t.Fatalf("first line %q, %v", line, err)
	}
}

func TestLegacyTransportEndpointIsRewrittenAndPostsReachTheServer(t *testing.T) {
	var posted string
	h := newHarness(t, Authorization{Transport: TransportSSE, Headers: map[string]string{"X-Api-Key": "k"}},
		func(w http.ResponseWriter, r *http.Request) {
			switch r.Method {
			case http.MethodGet:
				w.Header().Set("Content-Type", "text/event-stream")
				io.WriteString(w, "event: endpoint\ndata: /messages?sessionId=s1\n\n")
			case http.MethodPost:
				if r.Header.Get("X-Api-Key") != "k" {
					t.Error("the post had no credential")
				}
				posted = r.URL.RequestURI()
				w.WriteHeader(http.StatusAccepted)
			}
		})

	req, _ := http.NewRequest(http.MethodGet, h.proxy.URL+"/mcp/proxy/7", nil)
	req.Header.Set(SessionKeyHeader, "session-key")
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	body := readBody(t, resp)
	resp.Body.Close()

	want := "event: endpoint\ndata: 7/messages?p=" + url.QueryEscape("/messages?sessionId=s1") + "\n\n"
	if body != want {
		t.Fatalf("stream %q, want %q", body, want)
	}
	base, _ := url.Parse(h.proxy.URL + "/mcp/proxy/7")
	ref, _ := url.Parse(strings.TrimPrefix(strings.TrimSpace(strings.Split(body, "\n")[1]), "data: "))
	endpoint := base.ResolveReference(ref)

	postResp := h.post(t, endpoint.RequestURI(), `{"jsonrpc":"2.0","id":1,"method":"tools/list"}`, nil)
	if postResp.StatusCode != http.StatusAccepted || posted != "/messages?sessionId=s1" {
		t.Fatalf("status %d, posted to %q", postResp.StatusCode, posted)
	}
}

func TestLegacyEndpointOnAnotherOriginEndsTheStream(t *testing.T) {
	h := newHarness(t, Authorization{Transport: TransportSSE}, func(w http.ResponseWriter, _ *http.Request) {
		w.Header().Set("Content-Type", "text/event-stream")
		io.WriteString(w, "event: endpoint\ndata: https://elsewhere.test/messages\n\n")
	})
	req, _ := http.NewRequest(http.MethodGet, h.proxy.URL+"/mcp/proxy/7", nil)
	req.Header.Set(SessionKeyHeader, "session-key")
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	body := readBody(t, resp)
	resp.Body.Close()

	if strings.Contains(body, "elsewhere") {
		t.Fatalf("the foreign endpoint reached the agent: %q", body)
	}
}

func TestMessagesTargetStaysOnTheServersOrigin(t *testing.T) {
	upstream, _ := url.Parse("https://mcp.example.test/sse")
	for p, ok := range map[string]bool{
		"/messages?sessionId=1":        true,
		"//evil.test/x":                false,
		"/\\evil.test/x":               false,
		"https://evil.test/x":          false,
		"messages":                     false,
		"/x/../../messages?a=1":        true,
		"/@evil.test":                  true, // a path, still on the server's host
		"http://mcp.example.test/x":    false,
		"/%2F%2Fevil.test/x":           true, // an encoded path on the server's host
		"/messages#frag":               true,
		"/messages?u=https://evil.com": true,
	} {
		target, got := messagesTarget(upstream, p)
		if got != ok {
			t.Errorf("%q: allowed %v, want %v", p, got, ok)
			continue
		}
		if got && target.Host != "mcp.example.test" {
			t.Errorf("%q: host %q", p, target.Host)
		}
	}
}
