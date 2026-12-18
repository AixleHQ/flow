package admin

import (
	"context"
	"errors"
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/prometheus/client_golang/prometheus"
)

type service struct{ err error }

func (s service) Ready(context.Context) error { return s.err }

func TestReadyz(t *testing.T) {
	for name, c := range map[string]struct {
		err  error
		want int
	}{"ready": {nil, http.StatusOK}, "draining": {errors.New("draining"), http.StatusServiceUnavailable}} {
		t.Run(name, func(t *testing.T) {
			rec := httptest.NewRecorder()
			Handler(service{c.err}, prometheus.NewRegistry()).ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/readyz", nil))
			if rec.Code != c.want {
				t.Fatalf("status %d, want %d", rec.Code, c.want)
			}
		})
	}
}
