package server

import (
	"errors"
	"fmt"
	"io"
	"net/http"
	"time"

	"github.com/aixlehq/aixle-pages/internal/rails"
)

// writeWait bounds one write to a stream, so a client that stopped reading does not
// hold the handler.
const writeWait = 30 * time.Second

// accessEnded says whether the page stopped being served, or changed its password, since
// the stream p was authorized for began. The browser then reconnects and is refused.
func (s *Server) accessEnded(r *http.Request, p rails.Page) bool {
	now, err := s.opt.Pages.Get(r.Context(), p.PublicID, stateMaxAge)
	if errors.Is(err, rails.ErrGone) || errors.Is(err, rails.ErrNotFound) {
		return true
	}
	return err == nil && now.PasswordVersion != p.PasswordVersion
}

// events is the page's server-sent event stream (§6.2): each event the app broadcasts
// on the page's channel as `event: <type>` and `data: <json>`, and a comment every
// PingInterval. It ends when the client goes, the service shuts down, the hub drops a
// stream that fell behind, or after StreamLifetime, when the browser reconnects and is
// authorized again.
func (s *Server) events(w http.ResponseWriter, r *http.Request, p rails.Page) {
	if s.opt.Hub == nil {
		jsonError(w, http.StatusServiceUnavailable, "Live updates are not available.")
		return
	}
	sub, err := s.opt.Hub.Subscribe(r.Context(), p.PublicID)
	if err != nil {
		s.log.Warn("subscribing to a page's events failed", "page", p.PublicID, "error", err.Error())
		jsonError(w, http.StatusServiceUnavailable, "Live updates are not available.")
		return
	}
	defer sub.Close()

	rc := http.NewResponseController(w)
	h := w.Header()
	h.Set("Content-Type", "text/event-stream; charset=utf-8")
	h.Set("Cache-Control", "no-store")
	h.Set("X-Accel-Buffering", "no")
	w.WriteHeader(http.StatusOK)
	send := func(chunk string) bool {
		rc.SetWriteDeadline(time.Now().Add(writeWait))
		if _, err := io.WriteString(w, chunk); err != nil {
			return false
		}
		return rc.Flush() == nil
	}
	if !send(": connected\n\n") {
		return
	}

	ping := time.NewTicker(s.opt.PingInterval)
	defer ping.Stop()
	lifetime := time.NewTimer(s.opt.StreamLifetime)
	defer lifetime.Stop()
	for {
		select {
		case <-r.Context().Done():
			return
		case <-s.shutdown:
			return
		case <-lifetime.C:
			return
		case <-ping.C:
			if !send(": ping\n\n") {
				return
			}
		case ev, ok := <-sub.C:
			if !ok {
				return
			}
			if ev.Type == "state" && s.accessEnded(r, p) {
				return
			}
			if !send(fmt.Sprintf("event: %s\ndata: %s\n\n", ev.Type, ev.Data)) {
				return
			}
		}
	}
}
