package proxy

import "github.com/prometheus/client_golang/prometheus"

// The results of mcp_proxy_requests_total.
const (
	ResultForwarded   = "forwarded"   // the server answered, whatever its status
	ResultLimited     = "limited"     // the tool limit refused the request; the server was not asked
	ResultRefused     = "refused"     // Rails refused the authorization
	ResultBadRequest  = "bad_request" // the path, method, key or body was wrong
	ResultCredential  = "credential"  // the server refused the credential
	ResultUnavailable = "unavailable" // Rails or the server did not answer
	ResultCut         = "cut"         // the stream ended early: idle, shutdown, or a rewrite refused it
)

// Metrics are the service's Prometheus metrics.
type Metrics struct {
	Registry             *prometheus.Registry
	Requests             *prometheus.CounterVec
	InFlight             prometheus.Gauge
	AuthorizationSeconds *prometheus.HistogramVec
	UpstreamSeconds      prometheus.Histogram
}

// NewMetrics registers the metrics on a registry of their own.
func NewMetrics() *Metrics {
	m := &Metrics{
		Registry: prometheus.NewRegistry(),
		Requests: prometheus.NewCounterVec(prometheus.CounterOpts{
			Name: "mcp_proxy_requests_total", Help: "Requests to the MCP proxy, by result.",
		}, []string{"result"}),
		InFlight: prometheus.NewGauge(prometheus.GaugeOpts{
			Name: "mcp_proxy_in_flight", Help: "Requests the MCP proxy is serving, open streams included.",
		}),
		AuthorizationSeconds: prometheus.NewHistogramVec(prometheus.HistogramOpts{
			Name: "mcp_proxy_authorization_seconds", Help: "Time Rails took to authorize a request, by HTTP status.",
			Buckets: prometheus.DefBuckets,
		}, []string{"status"}),
		UpstreamSeconds: prometheus.NewHistogram(prometheus.HistogramOpts{
			Name: "mcp_proxy_upstream_header_seconds", Help: "Time an MCP server took to start its answer.",
			Buckets: []float64{.05, .1, .25, .5, 1, 2.5, 5, 10, 30, 60, 300},
		}),
	}
	m.Registry.MustRegister(m.Requests, m.InFlight, m.AuthorizationSeconds, m.UpstreamSeconds)
	return m
}
