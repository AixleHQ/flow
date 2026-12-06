package main

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"io"
	"log"
	"net/http"
	"net/url"
	"os"
	"strings"
	"time"

	collectorlogs "go.opentelemetry.io/proto/otlp/collector/logs/v1"
	collectormetrics "go.opentelemetry.io/proto/otlp/collector/metrics/v1"
	collectortrace "go.opentelemetry.io/proto/otlp/collector/trace/v1"
	commonpb "go.opentelemetry.io/proto/otlp/common/v1"
	resourcepb "go.opentelemetry.io/proto/otlp/resource/v1"
	"google.golang.org/protobuf/encoding/protojson"
	"google.golang.org/protobuf/proto"
)

type server struct {
	webBaseURL string
	client     *http.Client
}

func main() {
	port := envOrDefault("OTLP_INGEST_PORT", "4318")

	webBaseURL := envOrDefault("OTLP_INGEST_WEB_BASE_URL", "http://web:4000")

	if _, err := url.ParseRequestURI(webBaseURL); err != nil {
		log.Fatalf("invalid OTLP_INGEST_WEB_BASE_URL: %v", err)
	}

	srv := &server{
		webBaseURL: strings.TrimRight(webBaseURL, "/"),
		client: &http.Client{
			Timeout: 5 * time.Second,
		},
	}
	mux := http.NewServeMux()
	signals := map[string]func() proto.Message{
		"metrics": func() proto.Message { return &collectormetrics.ExportMetricsServiceRequest{} },
		"logs":    func() proto.Message { return &collectorlogs.ExportLogsServiceRequest{} },
		"traces":  func() proto.Message { return &collectortrace.ExportTraceServiceRequest{} },
	}
	for signal, newRequest := range signals {
		handler := srv.exportHandler(signal, newRequest)
		mux.HandleFunc("/v1/"+signal, handler)
		mux.HandleFunc("/v1/"+signal+"/", handler)
	}
	mux.HandleFunc("/healthz", func(w http.ResponseWriter, _ *http.Request) {
		w.WriteHeader(http.StatusOK)
		_, _ = w.Write([]byte("ok"))
	})

	log.Printf("otlp-ingest listening on :%s", port)
	if err := http.ListenAndServe(":"+port, mux); err != nil {
		log.Fatalf("server error: %v", err)
	}
}

// exportHandler accepts one OTLP/HTTP signal, in JSON or protobuf, and forwards it to
// the web app as JSON. Every signal goes to the same endpoint: the app tells them apart
// by their top-level key (resourceMetrics, resourceLogs, resourceSpans).
func (s *server) exportHandler(signal string, newRequest func() proto.Message) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodPost {
			w.WriteHeader(http.StatusMethodNotAllowed)
			return
		}

		body, err := io.ReadAll(io.LimitReader(r.Body, 10<<20))
		if err != nil {
			http.Error(w, "failed to read request body", http.StatusBadRequest)
			return
		}
		if len(body) == 0 {
			http.Error(w, "empty request body", http.StatusBadRequest)
			return
		}

		req := newRequest()
		if strings.Contains(r.Header.Get("Content-Type"), "application/json") {
			if err := (protojson.UnmarshalOptions{DiscardUnknown: true}).Unmarshal(body, req); err != nil {
				log.Printf("%s json parse error: %v", signal, err)
				http.Error(w, "invalid json payload", http.StatusBadRequest)
				return
			}
		} else {
			if err := proto.Unmarshal(body, req); err != nil {
				log.Printf("%s protobuf parse error: %v", signal, err)
				http.Error(w, "invalid protobuf payload", http.StatusBadRequest)
				return
			}
		}

		stampSession(req, r.Header)

		jsonBody, err := protojson.Marshal(req)
		if err != nil {
			log.Printf("%s json marshal error: %v", signal, err)
			http.Error(w, "failed to marshal payload", http.StatusInternalServerError)
			return
		}

		if err := s.postUsage(r.Context(), jsonBody); err != nil {
			log.Printf("forward error: %v", err)
			http.Error(w, "failed to forward "+signal, forwardStatus(err))
			return
		}

		w.WriteHeader(http.StatusOK)
	}
}

// webError is a refusal the web app answered with a status.
type webError struct {
	status int
	body   string
}

func (e *webError) Error() string {
	return fmt.Sprintf("web api error: status=%d body=%s", e.status, e.body)
}

// forwardStatus is what the agent's exporter is told when the batch did not reach the web
// app. OTLP/HTTP exporters retry 429, 502, 503 and 504 and drop everything else, so a web
// app that is down or overloaded answers 503, and one that refused the batch itself (an
// unknown session, a wrong key) answers 400, which no retry would change.
func forwardStatus(err error) int {
	var refused *webError
	if errors.As(err, &refused) && refused.status < 500 && refused.status != http.StatusTooManyRequests {
		return http.StatusBadRequest
	}
	return http.StatusServiceUnavailable
}

// sessionHeaders name a batch's session for CLIs that ignore OTEL_RESOURCE_ATTRIBUTES
// but send OTEL_EXPORTER_OTLP_HEADERS (Grok). Each becomes the resource attribute the
// web app checks; a resource that already names its session keeps its own.
var sessionHeaders = []struct{ header, attribute string }{
	{"X-Aixle-Session-Token", "terminal_session_token"},
	{"X-Aixle-Session-Key", "terminal_session_key"},
}

func stampSession(req proto.Message, header http.Header) {
	var stamped []*commonpb.KeyValue
	for _, h := range sessionHeaders {
		if value := header.Get(h.header); value != "" {
			stamped = append(stamped, &commonpb.KeyValue{
				Key:   h.attribute,
				Value: &commonpb.AnyValue{Value: &commonpb.AnyValue_StringValue{StringValue: value}},
			})
		}
	}
	if len(stamped) == 0 {
		return
	}
	for _, resource := range resources(req) {
		if !hasAttribute(resource, sessionHeaders[0].attribute) {
			resource.Attributes = append(resource.Attributes, stamped...)
		}
	}
}

func resources(req proto.Message) []*resourcepb.Resource {
	var out []*resourcepb.Resource
	add := func(resource **resourcepb.Resource) {
		if *resource == nil {
			*resource = &resourcepb.Resource{}
		}
		out = append(out, *resource)
	}
	switch m := req.(type) {
	case *collectorlogs.ExportLogsServiceRequest:
		for _, rl := range m.ResourceLogs {
			add(&rl.Resource)
		}
	case *collectormetrics.ExportMetricsServiceRequest:
		for _, rm := range m.ResourceMetrics {
			add(&rm.Resource)
		}
	case *collectortrace.ExportTraceServiceRequest:
		for _, rs := range m.ResourceSpans {
			add(&rs.Resource)
		}
	}
	return out
}

func hasAttribute(resource *resourcepb.Resource, key string) bool {
	for _, kv := range resource.Attributes {
		if kv.Key == key {
			return true
		}
	}
	return false
}

func (s *server) postUsage(ctx context.Context, body []byte) error {
	ctx, cancel := context.WithTimeout(ctx, 5*time.Second)
	defer cancel()

	endpoint := s.webBaseURL + "/api/v1/internal/usage_statistics"
	request, err := http.NewRequestWithContext(ctx, http.MethodPost, endpoint, bytes.NewReader(body))
	if err != nil {
		return err
	}

	request.Header.Set("Content-Type", "application/json")

	response, err := s.client.Do(request)
	if err != nil {
		return err
	}
	defer response.Body.Close()

	if response.StatusCode >= 300 {
		snippet, _ := io.ReadAll(io.LimitReader(response.Body, 4096))
		return &webError{status: response.StatusCode, body: strings.TrimSpace(string(snippet))}
	}

	return nil
}

func envOrDefault(key, fallback string) string {
	value := strings.TrimSpace(os.Getenv(key))
	if value == "" {
		return fallback
	}
	return value
}
