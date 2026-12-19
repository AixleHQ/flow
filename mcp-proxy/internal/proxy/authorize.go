package proxy

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"strconv"
	"time"
)

// AuthorizationPath is the Rails endpoint asked before every request.
const AuthorizationPath = "/api/v1/internal/mcp_proxy/authorizations"

// maxAuthorizationBody caps the answer read from Rails.
const maxAuthorizationBody = 1 << 20

// Authorization is what Rails answers for a session key and a server: where the server
// is, the headers that carry its credential, and the session's tool limit on it.
type Authorization struct {
	Upstream  string            `json:"upstream"`
	Transport string            `json:"transport"`
	Headers   map[string]string `json:"headers"`
	// Limited says whether a tool limit applies. AllowedTools is that limit; an empty
	// list allows no tool.
	Limited      bool     `json:"limited"`
	AllowedTools []string `json:"allowed_tools"`
	ServerName   string   `json:"server_name"`
	SessionID    int64    `json:"session_id"`
	ServerID     int64    `json:"server_id"`
}

// The transports a remote server speaks.
const (
	TransportHTTP = "http" // streamable HTTP
	TransportSSE  = "sse"  // the legacy HTTP+SSE transport
)

// Refusal is Rails' answer when the request may not pass: its status and a message the
// agent may read.
type Refusal struct {
	Status  int
	Message string
}

func (r *Refusal) Error() string { return fmt.Sprintf("refused (%d): %s", r.Status, r.Message) }

// Authorizer is what the proxy asks of Rails.
type Authorizer interface {
	Authorize(ctx context.Context, sessionKey, serverID string) (Authorization, error)
}

// RailsAuthorizer asks AuthorizationPath, with the service's internal token.
type RailsAuthorizer struct {
	BaseURL string
	Token   string
	HTTP    *http.Client
	// Observe, when set, is told each call's status ("error" when none came) and time.
	Observe func(status string, d time.Duration)
}

// NewRailsAuthorizer is a RailsAuthorizer with a bounded client: an OAuth refresh in
// Rails takes a few seconds at most.
func NewRailsAuthorizer(baseURL, token string) *RailsAuthorizer {
	return &RailsAuthorizer{BaseURL: baseURL, Token: token, HTTP: &http.Client{Timeout: 20 * time.Second}}
}

func (a *RailsAuthorizer) Authorize(ctx context.Context, sessionKey, serverID string) (Authorization, error) {
	var out Authorization
	start := time.Now()
	status := "error"
	defer func() {
		if a.Observe != nil {
			a.Observe(status, time.Since(start))
		}
	}()

	payload, err := json.Marshal(map[string]string{"session_key": sessionKey, "server_id": serverID})
	if err != nil {
		return out, err
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, a.BaseURL+AuthorizationPath, bytes.NewReader(payload))
	if err != nil {
		return out, err
	}
	req.Header.Set("Authorization", "Bearer "+a.Token)
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("Accept", "application/json")

	resp, err := a.HTTP.Do(req)
	if err != nil {
		var uerr *url.Error
		if errors.As(err, &uerr) {
			return out, fmt.Errorf("rails: POST %s: %w", AuthorizationPath, uerr.Err)
		}
		return out, err
	}
	defer resp.Body.Close()
	status = strconv.Itoa(resp.StatusCode)
	data, err := io.ReadAll(io.LimitReader(resp.Body, maxAuthorizationBody))
	if err != nil {
		return out, fmt.Errorf("rails: reading the authorization: %w", err)
	}
	if resp.StatusCode != http.StatusOK {
		var body struct {
			Message string `json:"message"`
		}
		if json.Unmarshal(data, &body) != nil || body.Message == "" || resp.StatusCode < 400 || resp.StatusCode > 599 {
			return out, fmt.Errorf("rails: authorization answered %d", resp.StatusCode)
		}
		return out, &Refusal{Status: resp.StatusCode, Message: body.Message}
	}
	if err := json.Unmarshal(data, &out); err != nil {
		return out, fmt.Errorf("rails: authorization answer: %w", err)
	}
	if u, err := url.Parse(out.Upstream); err != nil || (u.Scheme != "http" && u.Scheme != "https") || u.Host == "" {
		return out, errors.New("rails: authorization answer has no usable upstream")
	}
	if out.Transport != TransportHTTP && out.Transport != TransportSSE {
		return out, errors.New("rails: authorization answer has an unknown transport")
	}
	return out, nil
}
