package proxy

import (
	"strings"
	"testing"
	"time"
)

func env(values map[string]string) func(string) string {
	return func(name string) string { return values[name] }
}

func TestConfigFromEnv(t *testing.T) {
	c, err := ConfigFromEnv(env(map[string]string{
		"MCP_PROXY_RAILS_URL": "http://web:4000/", "MCP_PROXY_INTERNAL_TOKEN": "t",
		"MCP_PROXY_ALLOW_PRIVATE_UPSTREAMS": "true", "MCP_PROXY_READ_IDLE": "30s",
	}))
	if err != nil {
		t.Fatal(err)
	}
	if c.RailsURL != "http://web:4000" || !c.AllowPrivateUpstreams || c.ReadIdle != 30*time.Second || c.Listen != DefaultListen {
		t.Fatalf("config %+v", c)
	}
}

func TestConfigFromEnvReportsEveryProblem(t *testing.T) {
	_, err := ConfigFromEnv(env(map[string]string{"MCP_PROXY_ALLOW_PRIVATE_UPSTREAMS": "maybe", "MCP_PROXY_READ_IDLE": "x"}))
	for _, want := range []string{"MCP_PROXY_RAILS_URL", "MCP_PROXY_INTERNAL_TOKEN", "MCP_PROXY_ALLOW_PRIVATE_UPSTREAMS", "MCP_PROXY_READ_IDLE"} {
		if err == nil || !strings.Contains(err.Error(), want) {
			t.Errorf("error %v does not name %s", err, want)
		}
	}
}
