// Package config reads the service's configuration from PAGES_* environment variables,
// once, at start (docs/design/interactive-pages.md §6.2). The service never reads the
// Rails app's config/ or Settings.
package config

import (
	"errors"
	"fmt"
	"net"
	"net/mail"
	"net/url"
	"regexp"
	"strconv"
	"strings"
)

const (
	DefaultListen      = ":8080"
	DefaultAdminListen = ":9090"
	DefaultRatePerMin  = 300
	// MinSigningKeyLength is the shortest PAGES_SIGNING_KEY the service accepts.
	MinSigningKeyLength = 16
)

// Storage kinds.
const (
	StorageDir = "dir"
	StorageS3  = "s3"
)

// Config is the service's configuration. It holds secrets (InternalToken, SigningKey):
// log its fields one by one, never the struct.
type Config struct {
	Listen      string
	AdminListen string

	// Domain is the pages domain, lower case, with a port when it has one
	// (`aixle.page`, `pages.localhost:4006`).
	Domain string
	// AppOrigin is the Flow app's origin, the one allowed to frame pages
	// (`https://flow.aixle.com`). Empty: no Flow screen frames them.
	AppOrigin string

	RailsURL      string
	InternalToken string
	SigningKey    []byte

	RedisURL string
	// RedisChannelPrefix is Action Cable's channel prefix (`aixle_<env>`, without the
	// colon), as runner-relay's RUNNER_RELAY_REDIS_CHANNEL_PREFIX is.
	RedisChannelPrefix string

	// Insecure is local development: http, and cookies without Secure or the __Host- prefix.
	Insecure bool
	// TrustProxy takes the client's address from X-Forwarded-For: its rightmost public hop.
	TrustProxy bool
	AbuseEmail string
	RatePerMin int

	Storage    string
	StorageDir string
	S3Bucket   string
	S3Region   string
	S3Prefix   string
	S3Endpoint string
}

// Scheme is the scheme of every pages URL.
func (c Config) Scheme() string {
	if c.Insecure {
		return "http"
	}
	return "https"
}

var domainLabel = regexp.MustCompile(`^[a-z0-9]([a-z0-9-]*[a-z0-9])?$`)

// FromEnv builds the configuration from getenv (os.Getenv in the service). Every problem
// is reported at once, so an operator fixes a deployment in one pass.
func FromEnv(getenv func(string) string) (Config, error) {
	var errs []error
	get := func(name string) string { return strings.TrimSpace(getenv(name)) }
	text := func(name, fallback string) string {
		if v := get(name); v != "" {
			return v
		}
		return fallback
	}
	flag := func(name string) bool {
		switch strings.ToLower(get(name)) {
		case "", "0", "false", "no":
			return false
		case "1", "true", "yes":
			return true
		default:
			errs = append(errs, fmt.Errorf("%s must be 1 or 0", name))
			return false
		}
	}

	c := Config{
		Listen:             text("PAGES_LISTEN", DefaultListen),
		AdminListen:        text("PAGES_ADMIN_LISTEN", DefaultAdminListen),
		Domain:             strings.ToLower(get("PAGES_DOMAIN")),
		AppOrigin:          strings.TrimRight(get("PAGES_APP_ORIGIN"), "/"),
		RailsURL:           strings.TrimRight(get("PAGES_RAILS_URL"), "/"),
		InternalToken:      get("PAGES_INTERNAL_TOKEN"),
		SigningKey:         []byte(get("PAGES_SIGNING_KEY")),
		RedisURL:           get("PAGES_REDIS_URL"),
		RedisChannelPrefix: get("PAGES_REDIS_CHANNEL_PREFIX"),
		Insecure:           flag("PAGES_INSECURE"),
		TrustProxy:         flag("PAGES_TRUST_PROXY"),
		AbuseEmail:         get("PAGES_ABUSE_EMAIL"),
		RatePerMin:         DefaultRatePerMin,
		Storage:            strings.ToLower(get("PAGES_STORAGE")),
		StorageDir:         get("PAGES_STORAGE_DIR"),
		S3Bucket:           get("PAGES_S3_BUCKET"),
		S3Region:           get("PAGES_S3_REGION"),
		S3Prefix:           strings.Trim(get("PAGES_S3_PREFIX"), "/"),
		S3Endpoint:         strings.TrimRight(get("PAGES_S3_ENDPOINT"), "/"),
	}
	if v := get("PAGES_RATE_PER_MIN"); v != "" {
		n, err := strconv.Atoi(v)
		if err != nil || n <= 0 {
			errs = append(errs, errors.New("PAGES_RATE_PER_MIN must be a positive integer"))
		} else {
			c.RatePerMin = n
		}
	}

	if c.Domain == "" {
		errs = append(errs, errors.New("PAGES_DOMAIN is required"))
	} else if !validDomain(c.Domain) {
		errs = append(errs, errors.New("PAGES_DOMAIN must be a host name with an optional port, such as aixle.page or pages.localhost:4006"))
	}
	if c.AppOrigin != "" && !validOrigin(c.AppOrigin) {
		errs = append(errs, errors.New("PAGES_APP_ORIGIN must be an origin such as https://flow.aixle.com"))
	}
	if c.RailsURL == "" {
		errs = append(errs, errors.New("PAGES_RAILS_URL is required"))
	} else if u, err := url.Parse(c.RailsURL); err != nil || (u.Scheme != "http" && u.Scheme != "https") || u.Host == "" {
		errs = append(errs, errors.New("PAGES_RAILS_URL must be an http:// or https:// URL"))
	}
	if c.InternalToken == "" {
		errs = append(errs, errors.New("PAGES_INTERNAL_TOKEN is required"))
	}
	if len(c.SigningKey) < MinSigningKeyLength {
		errs = append(errs, fmt.Errorf("PAGES_SIGNING_KEY is required and must be at least %d characters", MinSigningKeyLength))
	}
	if c.RedisURL == "" {
		errs = append(errs, errors.New("PAGES_REDIS_URL is required"))
	} else if u, err := url.Parse(c.RedisURL); err != nil || (u.Scheme != "redis" && u.Scheme != "rediss") || u.Host == "" {
		// The value is not echoed: a Redis URL may carry a password.
		errs = append(errs, errors.New("PAGES_REDIS_URL must be a redis:// or rediss:// URL"))
	}
	if c.AbuseEmail != "" {
		if a, err := mail.ParseAddress(c.AbuseEmail); err != nil || a.Address != c.AbuseEmail {
			errs = append(errs, errors.New("PAGES_ABUSE_EMAIL must be a bare email address"))
		}
	}
	switch c.Storage {
	case StorageDir:
		if c.StorageDir == "" {
			errs = append(errs, errors.New("PAGES_STORAGE_DIR is required with PAGES_STORAGE=dir"))
		}
	case StorageS3:
		if c.S3Bucket == "" {
			errs = append(errs, errors.New("PAGES_S3_BUCKET is required with PAGES_STORAGE=s3"))
		}
		if c.S3Region == "" {
			errs = append(errs, errors.New("PAGES_S3_REGION is required with PAGES_STORAGE=s3"))
		}
		if c.S3Endpoint != "" {
			if u, err := url.Parse(c.S3Endpoint); err != nil || (u.Scheme != "http" && u.Scheme != "https") || u.Host == "" {
				errs = append(errs, errors.New("PAGES_S3_ENDPOINT must be an http:// or https:// URL"))
			}
		}
	default:
		errs = append(errs, errors.New("PAGES_STORAGE must be dir or s3"))
	}
	return c, errors.Join(errs...)
}

func validDomain(d string) bool {
	name := d
	if h, port, err := net.SplitHostPort(d); err == nil {
		if n, err := strconv.Atoi(port); err != nil || n <= 0 || n > 65535 {
			return false
		}
		name = h
	}
	labels := strings.Split(name, ".")
	if len(labels) < 2 {
		return false
	}
	for _, l := range labels {
		if len(l) > 63 || !domainLabel.MatchString(l) {
			return false
		}
	}
	return true
}

func validOrigin(o string) bool {
	u, err := url.Parse(o)
	return err == nil && (u.Scheme == "http" || u.Scheme == "https") && u.Host != "" &&
		u.Path == "" && u.RawQuery == "" && u.Fragment == "" && u.User == nil
}
