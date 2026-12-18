package proxy

import (
	"errors"
	"net/url"
	"strings"
	"time"
)

// The defaults of the MCP_PROXY_* variables.
const (
	DefaultListen      = ":8080"
	DefaultAdminListen = ":9090"
	DefaultReadIdle    = 900 * time.Second
	DefaultAuthCache   = 15 * time.Second
)

// Config is the service's configuration, read from MCP_PROXY_* once at start. It holds a
// secret (InternalToken): log its fields one by one, never the struct.
type Config struct {
	Listen      string
	AdminListen string

	// RailsURL and InternalToken are for the authorization of each request
	// (AuthorizationPath). Both are required.
	RailsURL      string
	InternalToken string

	// AllowPrivateUpstreams lets the proxy dial private and loopback addresses. Only a
	// development stack sets it, where a test server may run beside the app.
	AllowPrivateUpstreams bool

	// ReadIdle is how long an upstream may send nothing before the request is cut.
	ReadIdle time.Duration

	// AuthCache is how long Rails' answer for a session key and a server is kept
	// (CachingAuthorizer). Zero asks Rails on every request.
	AuthCache time.Duration
}

// ConfigFromEnv builds the configuration from getenv (os.Getenv in the service). Every
// problem is reported at once.
func ConfigFromEnv(getenv func(string) string) (Config, error) {
	var errs []error
	get := func(name string) string { return strings.TrimSpace(getenv(name)) }
	text := func(name, fallback string) string {
		if v := get(name); v != "" {
			return v
		}
		return fallback
	}

	c := Config{
		Listen:        text("MCP_PROXY_LISTEN", DefaultListen),
		AdminListen:   text("MCP_PROXY_ADMIN_LISTEN", DefaultAdminListen),
		RailsURL:      strings.TrimRight(get("MCP_PROXY_RAILS_URL"), "/"),
		InternalToken: get("MCP_PROXY_INTERNAL_TOKEN"),
		ReadIdle:      DefaultReadIdle,
		AuthCache:     DefaultAuthCache,
	}
	switch strings.ToLower(get("MCP_PROXY_ALLOW_PRIVATE_UPSTREAMS")) {
	case "", "0", "false":
	case "1", "true":
		c.AllowPrivateUpstreams = true
	default:
		errs = append(errs, errors.New("MCP_PROXY_ALLOW_PRIVATE_UPSTREAMS must be true or false"))
	}
	if v := get("MCP_PROXY_READ_IDLE"); v != "" {
		d, err := time.ParseDuration(v)
		if err != nil || d <= 0 {
			errs = append(errs, errors.New("MCP_PROXY_READ_IDLE must be a positive duration such as 900s"))
		} else {
			c.ReadIdle = d
		}
	}
	if v := get("MCP_PROXY_AUTH_CACHE_TTL"); v != "" {
		d, err := time.ParseDuration(v)
		if err != nil || d < 0 || d > 5*time.Minute {
			errs = append(errs, errors.New("MCP_PROXY_AUTH_CACHE_TTL must be a duration from 0s to 5m"))
		} else {
			c.AuthCache = d
		}
	}
	if c.RailsURL == "" {
		errs = append(errs, errors.New("MCP_PROXY_RAILS_URL is required"))
	} else if u, err := url.Parse(c.RailsURL); err != nil || (u.Scheme != "http" && u.Scheme != "https") || u.Host == "" {
		errs = append(errs, errors.New("MCP_PROXY_RAILS_URL must be an http:// or https:// URL"))
	}
	if c.InternalToken == "" {
		errs = append(errs, errors.New("MCP_PROXY_INTERNAL_TOKEN is required"))
	}
	return c, errors.Join(errs...)
}
