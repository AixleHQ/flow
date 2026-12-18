package proxy

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"net/http/httptest"
	"testing"
)

func TestRailsAuthorizerSendsTheKeyAndReadsTheAnswer(t *testing.T) {
	var got map[string]string
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != AuthorizationPath || r.Header.Get("Authorization") != "Bearer internal" {
			t.Errorf("asked %s with %q", r.URL.Path, r.Header.Get("Authorization"))
		}
		json.NewDecoder(r.Body).Decode(&got)
		io.WriteString(w, `{"upstream":"https://mcp.example.test/mcp","transport":"http","headers":{"Authorization":"Bearer x"},`+
			`"limited":true,"allowed_tools":[],"server_name":"S","session_id":5,"server_id":7}`)
	}))
	defer server.Close()

	auth, err := NewRailsAuthorizer(server.URL, "internal").Authorize(context.Background(), "key", "7")

	if err != nil {
		t.Fatal(err)
	}
	if got["session_key"] != "key" || got["server_id"] != "7" {
		t.Errorf("sent %v", got)
	}
	if !auth.Limited || auth.AllowedTools == nil || len(newLimit(auth)) != 0 || auth.Headers["Authorization"] != "Bearer x" {
		t.Errorf("read %+v", auth)
	}
}

func TestRailsAuthorizerRefusals(t *testing.T) {
	for name, c := range map[string]struct {
		status  int
		body    string
		refusal bool
	}{
		"refusal":           {http.StatusUnauthorized, `{"message":"Unauthorized"}`, true},
		"no message":        {http.StatusInternalServerError, `oops`, false},
		"unknown upstream":  {http.StatusOK, `{"upstream":"file:///etc/passwd","transport":"http"}`, false},
		"unknown transport": {http.StatusOK, `{"upstream":"https://x.test","transport":"stdio"}`, false},
	} {
		t.Run(name, func(t *testing.T) {
			server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
				w.WriteHeader(c.status)
				io.WriteString(w, c.body)
			}))
			defer server.Close()

			_, err := NewRailsAuthorizer(server.URL, "internal").Authorize(context.Background(), "key", "7")

			var refusal *Refusal
			if err == nil || errors.As(err, &refusal) != c.refusal {
				t.Fatalf("error %v", err)
			}
		})
	}
}
