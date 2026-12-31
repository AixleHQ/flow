package server

import (
	"encoding/json"
	"errors"
	"net/http"
	"regexp"
	"strconv"
	"strings"
	"time"

	"github.com/aixlehq/aixle-pages/internal/assets"
	"github.com/aixlehq/aixle-pages/internal/host"
	"github.com/aixlehq/aixle-pages/internal/rails"
)

// Body limits of the API. The app enforces its own (8 KiB a message, 64 KiB a review);
// these only stop a request from being read without end.
const (
	unlockBodyLimit  = 4 << 10
	messageBodyLimit = 32 << 10
	reviewBodyLimit  = 256 << 10
	stateMaxAge      = time.Second
)

func (s *Server) serveShell(w http.ResponseWriter, r *http.Request, id string) {
	h := w.Header()
	h.Set("Cross-Origin-Opener-Policy", "same-origin")
	h.Set("Content-Security-Policy", s.shellCSP(id))
	p := r.URL.Path
	if p != "/" && !strings.HasPrefix(p, "/_flow/") {
		s.message(w, http.StatusNotFound, "Not found", "There is nothing at this address.")
		return
	}
	if s.flooded(w, r, host.Target{ID: id, Kind: host.Shell}) {
		return
	}
	switch {
	case p == "/":
		if r.Method != http.MethodGet && r.Method != http.MethodHead {
			methodNotAllowed(w, "GET, HEAD")
			return
		}
		s.shellIndex(w, r, id)
	case strings.HasPrefix(p, "/_flow/static/"):
		s.static(w, r, strings.TrimPrefix(p, "/_flow/static/"))
	default:
		s.shellAPI(w, r, id, strings.TrimPrefix(p, "/_flow/"))
	}
}

func methodNotAllowed(w http.ResponseWriter, allow string) {
	w.Header().Set("Allow", allow)
	jsonError(w, http.StatusMethodNotAllowed, "Method not allowed")
}

func (s *Server) static(w http.ResponseWriter, r *http.Request, name string) {
	if r.Method != http.MethodGet && r.Method != http.MethodHead {
		methodNotAllowed(w, "GET, HEAD")
		return
	}
	f, ok := assets.Static(name)
	if !ok {
		plain(w, http.StatusNotFound, "Not found")
		return
	}
	w.Header().Set("Content-Type", f.ContentType)
	w.Header().Set("Cache-Control", "public, max-age=300")
	w.Header().Set("Content-Length", strconv.Itoa(len(f.Body)))
	w.Write(f.Body)
}

// ---- the page ---------------------------------------------------------------------------

type shellData struct {
	ID, Title, CanvasOrigin, AppOrigin, FlowOrigin, ReportHref, Version string
}

type unlockData struct {
	Error, ReportHref string
}

type membersData struct {
	FlowURL, ReportHref string
}

func (s *Server) shellIndex(w http.ResponseWriter, r *http.Request, id string) {
	page, err := s.opt.Pages.Get(r.Context(), id, rails.PageTTL)
	if err != nil {
		s.pageErrorHTML(w, id, err)
		return
	}
	ok, err := s.authorized(r.Context(), r, page)
	switch {
	case errors.Is(err, errLockedOut):
		s.render(w, http.StatusTooManyRequests, "unlock.html", unlockData{Error: "Too many attempts, try later.", ReportHref: s.reportHref(id)})
		return
	case err != nil:
		s.upstreamFailed(id, "unlock", err)
		s.message(w, http.StatusBadGateway, "Flow is not answering", "Try again in a moment.")
		return
	case !ok && page.FlowURL != "":
		s.render(w, http.StatusForbidden, "members.html", membersData{FlowURL: page.FlowURL, ReportHref: s.reportHref(id)})
		return
	case !ok:
		status := http.StatusOK
		if _, _, basic := r.BasicAuth(); basic {
			status = http.StatusUnauthorized
		}
		s.render(w, status, "unlock.html", unlockData{ReportHref: s.reportHref(id)})
		return
	}
	title := page.Title
	if title == "" {
		title = "Untitled page"
	}
	s.render(w, http.StatusOK, "shell.html", shellData{
		ID:           id,
		Title:        title,
		CanvasOrigin: s.origin(id, host.Canvas),
		AppOrigin:    s.origin(id, host.App),
		FlowOrigin:   s.opt.AppOrigin,
		ReportHref:   s.reportHref(id),
		Version:      assets.StaticVersion(),
	})
}

func (s *Server) pageErrorHTML(w http.ResponseWriter, id string, err error) {
	switch {
	case errors.Is(err, rails.ErrNotFound):
		s.message(w, http.StatusNotFound, "Page not found", "There is no page at this address.")
	case errors.Is(err, rails.ErrGone):
		s.message(w, http.StatusGone, "This page is no longer available", "It was turned off, expired or taken down.")
	default:
		s.upstreamFailed(id, "page", err)
		s.message(w, http.StatusBadGateway, "Flow is not answering", "Try again in a moment.")
	}
}

func (s *Server) upstreamFailed(id, what string, err error) {
	s.log.Warn("the app's internal API failed", "page", id, "call", what, "error", err.Error())
}

// ---- the API ----------------------------------------------------------------------------

// apiAllowed is the API's guard against other sites (§6.5): the custom header, which a
// cross-origin page can send only after a CORS preflight the service never answers, and
// Sec-Fetch-Site where the browser sends it.
func apiAllowed(r *http.Request) bool {
	if r.Header.Get("X-Flow-Page") != "1" {
		return false
	}
	if site := r.Header.Get("Sec-Fetch-Site"); site != "" && site != "same-origin" {
		return false
	}
	return true
}

func (s *Server) shellAPI(w http.ResponseWriter, r *http.Request, id, route string) {
	if !apiAllowed(r) {
		jsonError(w, http.StatusForbidden, "Forbidden")
		return
	}
	method := func(m string) bool {
		if r.Method == m {
			return true
		}
		methodNotAllowed(w, m)
		return false
	}
	if route == "unlock" {
		if method(http.MethodPost) {
			s.unlock(w, r, id)
		}
		return
	}

	var handle func(rails.Page)
	maxAge := rails.PageTTL
	switch {
	case route == "state":
		if !method(http.MethodGet) {
			return
		}
		maxAge = stateMaxAge
		handle = func(p rails.Page) { writeJSON(w, http.StatusOK, stateOf(p)) }
	case route == "events":
		if !method(http.MethodGet) {
			return
		}
		handle = func(p rails.Page) { s.events(w, r, p) }
	case route == "wake":
		if !method(http.MethodPost) {
			return
		}
		handle = func(p rails.Page) { s.wake(w, r, p) }
	case route == "messages":
		switch r.Method {
		case http.MethodGet:
			handle = func(p rails.Page) { s.messages(w, r, p) }
		case http.MethodPost:
			handle = func(p rails.Page) { s.postMessage(w, r, p) }
		default:
			methodNotAllowed(w, "GET, POST")
			return
		}
	case strings.HasPrefix(route, "canvas/"):
		if !method(http.MethodGet) {
			return
		}
		handle = func(p rails.Page) { s.canvasURL(w, p, strings.TrimPrefix(route, "canvas/")) }
	case route == "reviews":
		if !method(http.MethodPost) {
			return
		}
		handle = func(p rails.Page) { s.review(w, r, p) }
	case route == "app":
		if !method(http.MethodGet) {
			return
		}
		handle = func(p rails.Page) { s.appURL(w, p) }
	default:
		jsonError(w, http.StatusNotFound, "Not found")
		return
	}

	page, err := s.opt.Pages.Get(r.Context(), id, maxAge)
	if err != nil {
		s.pageErrorJSON(w, id, err)
		return
	}
	ok, err := s.authorized(r.Context(), r, page)
	switch {
	case errors.Is(err, errLockedOut):
		jsonError(w, http.StatusTooManyRequests, "Too many attempts, try later.")
		return
	case err != nil:
		s.upstreamFailed(id, "unlock", err)
		jsonError(w, http.StatusBadGateway, "Flow is not answering. Try again in a moment.")
		return
	case !ok:
		jsonError(w, http.StatusUnauthorized, "This page is locked.")
		return
	}
	handle(page)
}

func (s *Server) pageErrorJSON(w http.ResponseWriter, id string, err error) {
	switch {
	case errors.Is(err, rails.ErrNotFound):
		jsonError(w, http.StatusNotFound, "There is no such page.")
	case errors.Is(err, rails.ErrGone):
		jsonError(w, http.StatusGone, "This page is no longer available.")
	default:
		s.upstreamFailed(id, "page", err)
		jsonError(w, http.StatusBadGateway, "Flow is not answering. Try again in a moment.")
	}
}

// callFailed answers an error of an app call. The browser gets the app's status and a
// text of the service's own for it, never the app's body.
func (s *Server) callFailed(w http.ResponseWriter, id, call string, err error, texts map[int]string) {
	switch status := rails.Status(err); {
	case status != 0:
		text, ok := texts[status]
		if !ok {
			text = "The request was refused."
		}
		jsonError(w, status, text)
	case errors.Is(err, rails.ErrNotFound):
		jsonError(w, http.StatusNotFound, "There is no such page.")
	case errors.Is(err, rails.ErrGone):
		jsonError(w, http.StatusGone, "This page is no longer available.")
	default:
		s.upstreamFailed(id, call, err)
		jsonError(w, http.StatusBadGateway, "Flow is not answering. Try again in a moment.")
	}
}

// decode reads a JSON body of at most limit bytes. It answers the error itself.
func decode(w http.ResponseWriter, r *http.Request, limit int64, v any) bool {
	err := json.NewDecoder(http.MaxBytesReader(w, r.Body, limit)).Decode(v)
	if err == nil {
		return true
	}
	var tooBig *http.MaxBytesError
	if errors.As(err, &tooBig) {
		jsonError(w, http.StatusRequestEntityTooLarge, "The request is too large.")
	} else {
		jsonError(w, http.StatusUnprocessableEntity, "The request is not valid JSON.")
	}
	return false
}

func (s *Server) unlock(w http.ResponseWriter, r *http.Request, id string) {
	var in struct {
		Key string `json:"key"`
	}
	if !decode(w, r, unlockBodyLimit, &in) {
		return
	}
	if in.Key == "" || len(in.Key) > maxPasswordLength {
		jsonError(w, http.StatusUnauthorized, "That password is not right.")
		return
	}
	version, err := s.opt.Rails.Unlock(r.Context(), id, in.Key, s.clientIP(r))
	if err != nil {
		s.callFailed(w, id, "unlock", err, map[int]string{
			http.StatusUnauthorized:    "That password is not right.",
			http.StatusForbidden:       "This page opens in Flow only. Reload it.",
			http.StatusTooManyRequests: "Too many attempts, try later.",
		})
		return
	}
	// The password may have changed since the page's state was cached.
	s.opt.Pages.Invalidate(id)
	http.SetCookie(w, &http.Cookie{
		Name:     s.accessCookieName(),
		Value:    s.opt.Signer.AccessCookie(id, version, s.now().Add(AccessCookieLifetime)),
		Path:     "/",
		MaxAge:   int(AccessCookieLifetime / time.Second),
		HttpOnly: true,
		Secure:   !s.opt.Insecure,
		SameSite: http.SameSiteLaxMode,
	})
	w.Header().Set("Cache-Control", "no-store")
	w.WriteHeader(http.StatusNoContent)
}

// stateView is what the browser learns of a page: no password version, run or session.
type stateView struct {
	PublicID      string          `json:"public_id"`
	Title         string          `json:"title"`
	State         string          `json:"state"`
	Chat          bool            `json:"chat"`
	Status        string          `json:"status"`
	Waiting       int             `json:"waiting"`
	LatestVersion int             `json:"latest_version"`
	Versions      []rails.Version `json:"versions"`
	Review        *rails.Review   `json:"review"`
	App           bool            `json:"app"`
	AppGeneration int             `json:"app_generation"`
	AppAvailable  bool            `json:"app_available"`
}

func stateOf(p rails.Page) stateView {
	versions := p.Versions
	if versions == nil {
		versions = []rails.Version{}
	}
	return stateView{
		PublicID: p.PublicID, Title: p.Title, State: p.State, Chat: p.Chat, Status: p.Status, Waiting: p.Waiting,
		LatestVersion: p.LatestVersion, Versions: versions, Review: p.Review, App: p.App, AppGeneration: p.AppGeneration,
		AppAvailable: p.AppAvailable,
	}
}

func (s *Server) wake(w http.ResponseWriter, r *http.Request, p rails.Page) {
	if err := s.opt.Rails.Wake(r.Context(), p.PublicID, s.clientIP(r)); err != nil {
		s.callFailed(w, p.PublicID, "wake", err, map[int]string{
			http.StatusConflict:        "The page cannot be woken now.",
			http.StatusTooManyRequests: "The page is already waking up.",
		})
		return
	}
	s.opt.Pages.Invalidate(p.PublicID)
	writeJSON(w, http.StatusAccepted, struct{}{})
}

func (s *Server) messages(w http.ResponseWriter, r *http.Request, p rails.Page) {
	after := int64(0)
	if v := r.URL.Query().Get("after"); v != "" {
		n, err := strconv.ParseInt(v, 10, 64)
		if err != nil || n < 0 {
			jsonError(w, http.StatusUnprocessableEntity, "after must be a message number.")
			return
		}
		after = n
	}
	msgs, err := s.opt.Rails.Messages(r.Context(), p.PublicID, after)
	if err != nil {
		s.callFailed(w, p.PublicID, "messages", err, nil)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"messages": msgs})
}

var messageTexts = map[int]string{
	http.StatusConflict:              "Chat is off on this page.",
	http.StatusRequestEntityTooLarge: "The message is too long.",
	http.StatusTooManyRequests:       "Too many messages are waiting. Try again in a moment.",
	http.StatusUnprocessableEntity:   "The message was not accepted.",
}

func (s *Server) postMessage(w http.ResponseWriter, r *http.Request, p rails.Page) {
	var in struct {
		Name          string             `json:"name"`
		Text          string             `json:"text"`
		Via           string             `json:"via"`
		Notes         []rails.ReviewNote `json:"notes"`
		ReplyTo       int64              `json:"reply_to"`
		CanvasVersion int                `json:"canvas_version"`
	}
	if !decode(w, r, messageBodyLimit, &in) {
		return
	}
	if in.Via == "" {
		in.Via = "page"
	}
	if in.Via != "page" && in.Via != "canvas" {
		jsonError(w, http.StatusUnprocessableEntity, "via must be page or canvas.")
		return
	}
	if strings.TrimSpace(in.Text) == "" && len(in.Notes) == 0 {
		jsonError(w, http.StatusUnprocessableEntity, "Write a message first.")
		return
	}
	for _, n := range in.Notes {
		if !noteAllowed(p, n) {
			jsonError(w, http.StatusUnprocessableEntity, "A comment was not understood.")
			return
		}
	}
	if in.CanvasVersion < 0 || (in.CanvasVersion > 0 && !p.HasVersion(in.CanvasVersion)) {
		in.CanvasVersion = 0
	}
	n, err := s.opt.Rails.PostMessage(r.Context(), p.PublicID, rails.NewMessage{
		Name: in.Name, Text: in.Text, Via: in.Via, Notes: in.Notes, ReplyTo: in.ReplyTo, CanvasVersion: in.CanvasVersion, IP: s.clientIP(r),
	})
	if err != nil {
		s.callFailed(w, p.PublicID, "post_message", err, messageTexts)
		return
	}
	writeJSON(w, http.StatusAccepted, map[string]int64{"n": n})
}

var versionNumber = regexp.MustCompile(`^[1-9][0-9]{0,8}$`)

func (s *Server) canvasURL(w http.ResponseWriter, p rails.Page, v string) {
	if !versionNumber.MatchString(v) {
		jsonError(w, http.StatusNotFound, "There is no such version.")
		return
	}
	n, _ := strconv.Atoi(v)
	if !p.HasVersion(n) {
		jsonError(w, http.StatusNotFound, "There is no such version.")
		return
	}
	exp := s.now().Add(CanvasURLLifetime).Truncate(canvasRounding).Add(canvasRounding)
	url := s.origin(p.PublicID, host.Canvas) + "/v/" + v + "/" + s.opt.Signer.CanvasToken(p.PublicID, n, exp) + "/index.html"
	writeJSON(w, http.StatusOK, map[string]string{"url": url})
}

// noteAllowed is a note with a known label, on the page or on one of its documents.
func noteAllowed(p rails.Page, n rails.ReviewNote) bool {
	return labels[n.Label] && (n.Anchor == nil || n.Anchor.File == "" || p.HasDocument(n.Anchor.File))
}

var (
	verdicts = map[string]bool{"looks_good": true, "needs_changes": true, "none": true}
	labels   = map[string]bool{"like": true, "change": true, "question": true, "remove": true}
)

var reviewTexts = map[int]string{
	http.StatusConflict:              "This review is closed.",
	http.StatusPreconditionFailed:    "A newer version of this page is out. Look at it, or submit again to confirm your verdict on this one.",
	http.StatusRequestEntityTooLarge: "The review is too long.",
	http.StatusTooManyRequests:       "Too many reviews are waiting. Try again in a moment.",
	http.StatusUnprocessableEntity:   "The review was not accepted.",
}

func (s *Server) review(w http.ResponseWriter, r *http.Request, p rails.Page) {
	var in struct {
		ReviewID     int64              `json:"review_id"`
		Name         string             `json:"name"`
		Verdict      string             `json:"verdict"`
		Note         string             `json:"note"`
		Notes        []rails.ReviewNote `json:"notes"`
		PageVersion  int                `json:"page_version"`
		ConfirmOlder bool               `json:"confirm_older_version"`
	}
	if !decode(w, r, reviewBodyLimit, &in) {
		return
	}
	if in.Verdict == "" {
		in.Verdict = "none"
	}
	if in.ReviewID <= 0 || in.PageVersion < 0 || !verdicts[in.Verdict] {
		jsonError(w, http.StatusUnprocessableEntity, "The review was not accepted.")
		return
	}
	for _, n := range in.Notes {
		if !noteAllowed(p, n) {
			jsonError(w, http.StatusUnprocessableEntity, "The review was not accepted.")
			return
		}
	}
	if in.Notes == nil {
		in.Notes = []rails.ReviewNote{}
	}
	err := s.opt.Rails.SubmitReview(r.Context(), p.PublicID, rails.NewReview{
		ReviewID: in.ReviewID, Name: in.Name, Verdict: in.Verdict, Note: in.Note, Notes: in.Notes,
		PageVersion: in.PageVersion, ConfirmOlder: in.ConfirmOlder, IP: s.clientIP(r),
	})
	if err != nil {
		s.callFailed(w, p.PublicID, "reviews", err, reviewTexts)
		return
	}
	writeJSON(w, http.StatusCreated, struct{}{})
}

func (s *Server) appURL(w http.ResponseWriter, p rails.Page) {
	if !p.App {
		jsonError(w, http.StatusNotFound, "This page has no app.")
		return
	}
	token := s.opt.Signer.VisitorAppEntry(p.PublicID, p.PasswordVersion, s.now().Add(AppEntryLifetime))
	writeJSON(w, http.StatusOK, map[string]string{"url": s.origin(p.PublicID, host.App) + "/_flow/enter/" + token})
}
