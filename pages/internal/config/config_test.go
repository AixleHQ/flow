package config

import (
	"strings"
	"testing"
)

func env(m map[string]string) func(string) string { return func(k string) string { return m[k] } }

func base() map[string]string {
	return map[string]string{
		"PAGES_DOMAIN":         "aixle.page",
		"PAGES_RAILS_URL":      "http://web:4000/",
		"PAGES_INTERNAL_TOKEN": "tok",
		"PAGES_SIGNING_KEY":    "0123456789abcdef0123",
		"PAGES_REDIS_URL":      "redis://redis:6379/1",
		"PAGES_STORAGE":        "dir",
		"PAGES_STORAGE_DIR":    "/data/store",
	}
}

func TestFromEnvDefaults(t *testing.T) {
	c, err := FromEnv(env(base()))
	if err != nil {
		t.Fatal(err)
	}
	if c.Listen != ":8080" || c.AdminListen != ":9090" || c.RatePerMin != 300 || c.RailsURL != "http://web:4000" ||
		c.Insecure || c.TrustProxy || c.Scheme() != "https" || c.AppOrigin != "" || c.RedisChannelPrefix != "" {
		t.Fatalf("defaults: listen=%q admin=%q rate=%d rails=%q insecure=%v", c.Listen, c.AdminListen, c.RatePerMin, c.RailsURL, c.Insecure)
	}
}

func TestFromEnvValues(t *testing.T) {
	m := base()
	for k, v := range map[string]string{
		"PAGES_DOMAIN":               "Pages.Localhost:4006",
		"PAGES_LISTEN":               "127.0.0.1:1",
		"PAGES_APP_ORIGIN":           "http://localhost:4000/",
		"PAGES_INSECURE":             "1",
		"PAGES_TRUST_PROXY":          "true",
		"PAGES_RATE_PER_MIN":         "20",
		"PAGES_ABUSE_EMAIL":          "abuse@aixle.com",
		"PAGES_REDIS_CHANNEL_PREFIX": "aixle_development",
		"PAGES_STORAGE":              "s3",
		"PAGES_S3_BUCKET":            "b",
		"PAGES_S3_REGION":            "eu-west-1",
		"PAGES_S3_PREFIX":            "/store/",
		"PAGES_S3_ENDPOINT":          "http://minio:9000",
	} {
		m[k] = v
	}
	c, err := FromEnv(env(m))
	if err != nil {
		t.Fatal(err)
	}
	if c.Domain != "pages.localhost:4006" || c.AppOrigin != "http://localhost:4000" || !c.Insecure || !c.TrustProxy ||
		c.Scheme() != "http" || c.RatePerMin != 20 || c.AbuseEmail != "abuse@aixle.com" || c.Storage != "s3" ||
		c.S3Prefix != "store" || c.S3Endpoint != "http://minio:9000" || c.RedisChannelPrefix != "aixle_development" {
		t.Fatalf("values: domain=%q origin=%q prefix=%q", c.Domain, c.AppOrigin, c.S3Prefix)
	}
}

func TestFromEnvRequiresTheEssentials(t *testing.T) {
	_, err := FromEnv(env(nil))
	if err == nil {
		t.Fatal("want an error")
	}
	for _, want := range []string{"PAGES_DOMAIN is required", "PAGES_RAILS_URL is required", "PAGES_INTERNAL_TOKEN is required",
		"PAGES_SIGNING_KEY", "PAGES_REDIS_URL is required", "PAGES_STORAGE must be"} {
		if !strings.Contains(err.Error(), want) {
			t.Errorf("the error does not say %q: %v", want, err)
		}
	}
}

func TestFromEnvReportsEveryProblemWithoutEchoingSecrets(t *testing.T) {
	for name, tc := range map[string]struct {
		set  map[string]string
		want string
	}{
		"domain with a scheme":  {map[string]string{"PAGES_DOMAIN": "https://aixle.page"}, "PAGES_DOMAIN must be"},
		"single label domain":   {map[string]string{"PAGES_DOMAIN": "localhost"}, "PAGES_DOMAIN must be"},
		"bad port":              {map[string]string{"PAGES_DOMAIN": "a.b:99999"}, "PAGES_DOMAIN must be"},
		"origin with a path":    {map[string]string{"PAGES_APP_ORIGIN": "https://flow.aixle.com/app"}, "PAGES_APP_ORIGIN"},
		"rails not http":        {map[string]string{"PAGES_RAILS_URL": "ftp://x"}, "PAGES_RAILS_URL must be"},
		"short key":             {map[string]string{"PAGES_SIGNING_KEY": "short"}, "PAGES_SIGNING_KEY"},
		"redis with a password": {map[string]string{"PAGES_REDIS_URL": "http://:s3cret@redis"}, "PAGES_REDIS_URL must be"},
		"rate":                  {map[string]string{"PAGES_RATE_PER_MIN": "lots"}, "PAGES_RATE_PER_MIN"},
		"insecure":              {map[string]string{"PAGES_INSECURE": "maybe"}, "PAGES_INSECURE"},
		"abuse email":           {map[string]string{"PAGES_ABUSE_EMAIL": "Abuse <a@b.c>"}, "PAGES_ABUSE_EMAIL"},
		"dir without a dir":     {map[string]string{"PAGES_STORAGE_DIR": ""}, "PAGES_STORAGE_DIR is required"},
		"s3 without a bucket":   {map[string]string{"PAGES_STORAGE": "s3"}, "PAGES_S3_BUCKET is required"},
		"unknown storage":       {map[string]string{"PAGES_STORAGE": "ftp"}, "PAGES_STORAGE must be"},
	} {
		t.Run(name, func(t *testing.T) {
			m := base()
			for k, v := range tc.set {
				m[k] = v
			}
			_, err := FromEnv(env(m))
			if err == nil || !strings.Contains(err.Error(), tc.want) {
				t.Fatalf("want %q, got %v", tc.want, err)
			}
			if strings.Contains(err.Error(), "s3cret") || strings.Contains(err.Error(), "short") {
				t.Fatalf("the error echoes a secret: %v", err)
			}
		})
	}
}
