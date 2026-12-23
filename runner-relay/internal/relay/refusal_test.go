package relay

import (
	"encoding/json"
	"io"
	"net/http"
	"reflect"
	"strings"
	"testing"
)

func TestARefusalsCodeGoesInCodeFromRunner080On(t *testing.T) {
	for version, want := range map[string]bool{
		"0.8.0": true, "0.8.0+build.1": true, "0.8.1-rc.1": true, "0.10.0": true, "1.0.0": true,
		"99999999999999999999999.0.0": true,
		"0.7.2":                       false, "0.8.0-rc.1": false, "0.0.0-dev": false, "latest": false, "": false,
	} {
		if got := readsRefusalCode(version); got != want {
			t.Errorf("readsRefusalCode(%q) = %v, want %v", version, got, want)
		}
	}
}

func TestTheRelaysOwnRefusalsAreShapedByTheRunnersVersion(t *testing.T) {
	upgrade := newHarness(t, nil)
	proxy, gw, _ := proxyHarness(t, http.HandlerFunc(func(http.ResponseWriter, *http.Request) {}), 0)
	gw.err = io.ErrUnexpectedEOF
	ops := newOpsHarness(t, scripted(idle()), nil)
	ops.server.Drain()

	refusal := func(t *testing.T, req *http.Request, status int) map[string]string {
		t.Helper()
		resp, err := http.DefaultClient.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		defer resp.Body.Close()
		var body map[string]string
		if err := json.NewDecoder(resp.Body).Decode(&body); err != nil || resp.StatusCode != status {
			t.Fatalf("status %d, want %d, decoding: %v", resp.StatusCode, status, err)
		}
		return body
	}

	for version, key := range map[string]string{"0.7.2": "error", "0.8.0": "code"} {
		for _, c := range []struct {
			name, method, url string
			status            int
			code, message     string
		}{
			{"upgrade", http.MethodGet, upgrade.http.URL + Path, http.StatusUnauthorized, "invalid_ticket",
				"The ticket is missing, malformed, forged or expired."},
			{"proxy", http.MethodPost, proxy.http.URL + "/runner/v1/proxy/mcp", http.StatusBadGateway, "upstream_unavailable",
				"The platform's gateway did not answer the authorization."},
			{"ops", http.MethodGet, ops.http.URL + OpsPath, http.StatusServiceUnavailable, "unavailable",
				"The relay is restarting. Try again."},
		} {
			t.Run(c.name+" "+version, func(t *testing.T) {
				req, err := http.NewRequest(c.method, c.url, strings.NewReader(""))
				if err != nil {
					t.Fatal(err)
				}
				req.Header = upgrade.headers("")
				req.Header.Set(versionHeader, version)
				if c.name == "upgrade" {
					req.Header.Set("Sec-WebSocket-Protocol", Subprotocol)
				}
				want := map[string]string{key: c.code, "message": c.message}
				if got := refusal(t, req, c.status); !reflect.DeepEqual(got, want) {
					t.Errorf("body %v, want %v", got, want)
				}
			})
		}
	}
}
