// Package rails is the service's client of the app's internal pages API
// (`/api/v1/internal/pages/<public_id>`, docs/design/interactive-pages.md §6.2). Every
// call carries PAGES_INTERNAL_TOKEN as a bearer, which the client never logs.
package rails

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

var (
	// ErrNotFound is the 404 of a page the app does not know.
	ErrNotFound = errors.New("rails: no such page")
	// ErrGone is the 410 of a page that is off, expired or taken down.
	ErrGone = errors.New("rails: the page is no longer available")
	// ErrUnavailable is no answer, or a 5xx: the app is down or failing.
	ErrUnavailable = errors.New("rails: the app did not answer")
)

// StatusError is an answer the browser is told about by its status. The app's body is
// never passed on: the caller turns the status into its own short text.
type StatusError struct {
	Endpoint string
	Status   int
}

func (e *StatusError) Error() string {
	return fmt.Sprintf("rails: %s answered %d", e.Endpoint, e.Status)
}

// Status is the status of err when it is a StatusError, else 0.
func Status(err error) int {
	var se *StatusError
	if errors.As(err, &se) {
		return se.Status
	}
	return 0
}

// maxBody bounds what is read of an answer: a transcript of many 8 KiB messages fits.
const maxBody = 16 << 20

// Version is one canvas version of a page.
type Version struct {
	Number    int    `json:"number"`
	CreatedAt string `json:"created_at"`
	// Documents are the version's files under documents/ that the viewer shows.
	Documents []string `json:"documents,omitempty"`
}

// Review is a page's open review. Mode "interactive" means the first verdict, anyone's,
// closes it; on a "gated" one a visitor's verdict waits for a member.
type Review struct {
	ID          int64  `json:"id"`
	Note        string `json:"note"`
	PageVersion int    `json:"page_version"`
	Mode        string `json:"mode"`
}

// Page is the answer of `GET /api/v1/internal/pages/<id>`. Fields the struct does not
// name are ignored, so a newer app is not refused by an older service.
type Page struct {
	PublicID        string `json:"public_id"`
	Title           string `json:"title"`
	State           string `json:"state"`
	PasswordVersion int    `json:"password_version"`
	// FlowURL is set on a page that takes no password: where it opens in Flow.
	FlowURL       string    `json:"flow_url"`
	Chat          bool      `json:"chat"`
	LatestVersion int       `json:"latest_version"`
	Versions      []Version `json:"versions"`
	Status        string    `json:"status"`
	Waiting       int       `json:"waiting"`
	Review        *Review   `json:"review"`
	App           bool      `json:"app"`
	AppGeneration int       `json:"app_generation"`
	AppAvailable  bool      `json:"app_available"`
}

// HasVersion says whether n is one of the page's canvas versions.
func (p Page) HasVersion(n int) bool {
	if len(p.Versions) == 0 {
		return n >= 1 && n <= p.LatestVersion
	}
	for _, v := range p.Versions {
		if v.Number == n {
			return true
		}
	}
	return false
}

// HasDocument says whether file is one of the documents of any of the page's versions.
func (p Page) HasDocument(file string) bool {
	for _, v := range p.Versions {
		for _, d := range v.Documents {
			if d == file {
				return true
			}
		}
	}
	return false
}

// Message is one entry of a page's transcript.
type Message struct {
	N      int64  `json:"n"`
	Role   string `json:"role"`
	Author string `json:"author"`
	Body   string `json:"body"`
	// Text is the body without the comments, which Notes holds; ReplyTo is the message
	// whose thread this one belongs to.
	Text          *string      `json:"text,omitempty"`
	Notes         []ReviewNote `json:"notes,omitempty"`
	ReplyTo       *int64       `json:"reply_to,omitempty"`
	Via           string       `json:"via"`
	CanvasVersion *int         `json:"canvas_version"`
	At            string       `json:"at"`
}

// NewMessage is a visitor's message.
type NewMessage struct {
	Name          string       `json:"name"`
	Text          string       `json:"text"`
	Via           string       `json:"via"`
	Notes         []ReviewNote `json:"notes,omitempty"`
	ReplyTo       int64        `json:"reply_to,omitempty"`
	CanvasVersion int          `json:"canvas_version,omitempty"`
	IP            string       `json:"ip"`
}

// Anchor is where on the canvas a review note points.
type Anchor struct {
	Selector string  `json:"selector"`
	FlowID   *string `json:"flow_id"`
	Quote    string  `json:"quote"`
	Prefix   string  `json:"prefix"`
	Suffix   string  `json:"suffix"`
	Node     *string `json:"node"`
	// File is the document under documents/ the note is on; empty on the page itself.
	File string `json:"file,omitempty"`
}

// ReviewNote is one note of a review, or one comment sent with a chat message: an anchor
// on the canvas (nil for a note that came from the canvas toolkit's send, choose or set),
// a reaction label and the text.
type ReviewNote struct {
	Anchor *Anchor `json:"anchor"`
	Label  string  `json:"label"`
	Text   string  `json:"text"`
}

// NewReview is a reviewer's submission. PageVersion is the version the reviewer had
// open; zero leaves it to the app (the version live when it records the submission).
// ConfirmOlder says that the reviewer knows PageVersion is not the latest.
type NewReview struct {
	ReviewID     int64        `json:"review_id"`
	Name         string       `json:"name"`
	Verdict      string       `json:"verdict"`
	Note         string       `json:"note"`
	Notes        []ReviewNote `json:"notes"`
	PageVersion  int          `json:"page_version,omitempty"`
	ConfirmOlder bool         `json:"confirm_older_version,omitempty"`
	IP           string       `json:"ip"`
}

// AppTarget is where a page's live app answers now.
type AppTarget struct {
	URL     string            `json:"url"`
	Headers map[string]string `json:"headers"`
}

// Client calls the app.
type Client struct {
	BaseURL string
	Token   string
	HTTP    *http.Client
}

// New returns a Client with a short timeout: every call answers in milliseconds.
func New(baseURL, token string) *Client {
	return &Client{BaseURL: baseURL, Token: token, HTTP: &http.Client{Timeout: 10 * time.Second}}
}

func (c *Client) pagePath(id string) string {
	return "/api/v1/internal/pages/" + url.PathEscape(id)
}

// Page reads a page's state.
func (c *Client) Page(ctx context.Context, id string) (Page, error) {
	var p Page
	status, body, err := c.do(ctx, "page", http.MethodGet, c.pagePath(id), nil)
	if err != nil {
		return p, err
	}
	if err := expect(status, "page", http.StatusOK); err != nil {
		return p, err
	}
	if err := json.Unmarshal(body, &p); err != nil {
		return p, fmt.Errorf("rails: page answer: %w", err)
	}
	if p.PublicID != id {
		return p, errors.New("rails: page answer names another page")
	}
	return p, nil
}

// Unlock checks a password and answers the page's password version.
func (c *Client) Unlock(ctx context.Context, id, password, ip string) (int, error) {
	payload, _ := json.Marshal(map[string]string{"password": password, "ip": ip})
	status, body, err := c.do(ctx, "unlock", http.MethodPost, c.pagePath(id)+"/unlock", payload)
	if err != nil {
		return 0, err
	}
	if err := expect(status, "unlock", http.StatusOK); err != nil {
		return 0, err
	}
	var out struct {
		PasswordVersion *int `json:"password_version"`
	}
	if err := json.Unmarshal(body, &out); err != nil || out.PasswordVersion == nil {
		return 0, errors.New("rails: unlock answer has no password_version")
	}
	return *out.PasswordVersion, nil
}

// Messages reads the transcript after message n.
func (c *Client) Messages(ctx context.Context, id string, after int64) ([]Message, error) {
	status, body, err := c.do(ctx, "messages", http.MethodGet, c.pagePath(id)+"/messages?after="+strconv.FormatInt(after, 10), nil)
	if err != nil {
		return nil, err
	}
	if err := expect(status, "messages", http.StatusOK); err != nil {
		return nil, err
	}
	var out struct {
		Messages []Message `json:"messages"`
	}
	if err := json.Unmarshal(body, &out); err != nil {
		return nil, fmt.Errorf("rails: messages answer: %w", err)
	}
	if out.Messages == nil {
		out.Messages = []Message{}
	}
	return out.Messages, nil
}

// PostMessage queues a visitor's message and answers its number.
func (c *Client) PostMessage(ctx context.Context, id string, m NewMessage) (int64, error) {
	payload, _ := json.Marshal(m)
	status, body, err := c.do(ctx, "post_message", http.MethodPost, c.pagePath(id)+"/messages", payload)
	if err != nil {
		return 0, err
	}
	if err := expect(status, "post_message", http.StatusAccepted); err != nil {
		return 0, err
	}
	var out struct {
		N int64 `json:"n"`
	}
	if err := json.Unmarshal(body, &out); err != nil {
		return 0, fmt.Errorf("rails: post message answer: %w", err)
	}
	return out.N, nil
}

// Wake asks the app to restore a suspended page session.
func (c *Client) Wake(ctx context.Context, id, ip string) error {
	payload, _ := json.Marshal(map[string]string{"ip": ip})
	status, _, err := c.do(ctx, "wake", http.MethodPost, c.pagePath(id)+"/wake", payload)
	if err != nil {
		return err
	}
	return expect(status, "wake", http.StatusAccepted)
}

// SubmitReview records a reviewer's submission.
func (c *Client) SubmitReview(ctx context.Context, id string, r NewReview) error {
	payload, _ := json.Marshal(r)
	status, _, err := c.do(ctx, "reviews", http.MethodPost, c.pagePath(id)+"/reviews", payload)
	if err != nil {
		return err
	}
	return expect(status, "reviews", http.StatusCreated)
}

// AppTarget asks where the page's live app answers.
func (c *Client) AppTarget(ctx context.Context, id string) (AppTarget, error) {
	var t AppTarget
	status, body, err := c.do(ctx, "app_target", http.MethodGet, c.pagePath(id)+"/app_target", nil)
	if err != nil {
		return t, err
	}
	if err := expect(status, "app_target", http.StatusOK); err != nil {
		return t, err
	}
	if err := json.Unmarshal(body, &t); err != nil {
		return t, fmt.Errorf("rails: app_target answer: %w", err)
	}
	u, err := url.Parse(t.URL)
	if err != nil || (u.Scheme != "http" && u.Scheme != "https") || u.Host == "" {
		return t, errors.New("rails: app_target answer has no http URL")
	}
	return t, nil
}

func expect(status int, endpoint string, want int) error {
	switch {
	case status == want:
		return nil
	case status == http.StatusNotFound:
		return ErrNotFound
	case status == http.StatusGone:
		return ErrGone
	case status >= 500:
		return fmt.Errorf("%w (%s answered %d)", ErrUnavailable, endpoint, status)
	default:
		return &StatusError{Endpoint: endpoint, Status: status}
	}
}

func (c *Client) do(ctx context.Context, endpoint, method, path string, payload []byte) (int, []byte, error) {
	var body io.Reader
	if payload != nil {
		body = bytes.NewReader(payload)
	}
	req, err := http.NewRequestWithContext(ctx, method, c.BaseURL+path, body)
	if err != nil {
		return 0, nil, err
	}
	req.Header.Set("Authorization", "Bearer "+c.Token)
	req.Header.Set("Accept", "application/json")
	if payload != nil {
		req.Header.Set("Content-Type", "application/json")
	}
	resp, err := c.HTTP.Do(req)
	if err != nil {
		var uerr *url.Error
		if errors.As(err, &uerr) {
			err = uerr.Err
		}
		return 0, nil, fmt.Errorf("%w (%s: %v)", ErrUnavailable, endpoint, err)
	}
	defer resp.Body.Close()
	data, err := io.ReadAll(io.LimitReader(resp.Body, maxBody))
	if err != nil {
		return 0, nil, fmt.Errorf("%w (reading the %s answer: %v)", ErrUnavailable, endpoint, err)
	}
	return resp.StatusCode, data, nil
}
