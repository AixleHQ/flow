package admin

import (
	"context"
	"errors"
	"net/http/httptest"
	"testing"
)

type service struct{ err error }

func (s service) Ready(context.Context) error { return s.err }

func TestRoutes(t *testing.T) {
	for name, tc := range map[string]struct {
		svc    service
		method string
		path   string
		status int
	}{
		"healthz":         {service{}, "GET", "/healthz", 200},
		"ready":           {service{}, "GET", "/readyz", 200},
		"not ready":       {service{errors.New("redis down")}, "GET", "/readyz", 503},
		"unknown route":   {service{}, "GET", "/metrics", 404},
		"no state change": {service{}, "POST", "/readyz", 405},
	} {
		t.Run(name, func(t *testing.T) {
			rec := httptest.NewRecorder()
			Handler(tc.svc).ServeHTTP(rec, httptest.NewRequest(tc.method, tc.path, nil))
			if rec.Code != tc.status {
				t.Fatalf("%d", rec.Code)
			}
			if rec.Code == 503 && rec.Body.String() != "not ready\n" {
				t.Fatalf("body %q", rec.Body.String())
			}
		})
	}
}
