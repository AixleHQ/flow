package server

import (
	"bytes"
	"errors"
	"io"
	"net/http"
	"strconv"
	"strings"

	"github.com/aixlehq/aixle-pages/internal/assets"
	"github.com/aixlehq/aixle-pages/internal/host"
	"github.com/aixlehq/aixle-pages/internal/rails"
	"github.com/aixlehq/aixle-pages/internal/storage"
)

// maxHTML bounds an HTML file read whole to add the toolkit: a canvas version is at most
// 20 MiB in all (§6.7).
const maxHTML = 20 << 20

var toolkitTag = []byte(`<script src="/_flow/canvas.js"></script>`)

// serveCanvas answers a page's canvas origin: the canvas toolkit, and the files of a
// version behind a signed URL, `/v/<n>/<exp>.<sig>/<path>`. The signature is the only
// credential, so the canvas needs no password and no cookie (§6.5).
func (s *Server) serveCanvas(w http.ResponseWriter, r *http.Request, id string) {
	w.Header().Set("Content-Security-Policy", s.canvasCSP(id))
	if r.Method != http.MethodGet && r.Method != http.MethodHead {
		w.Header().Set("Allow", "GET, HEAD")
		plain(w, http.StatusMethodNotAllowed, "Method not allowed")
		return
	}
	if r.URL.Path == "/_flow/canvas.js" {
		allowed := []string{s.origin(id, host.Shell)}
		if s.opt.AppOrigin != "" {
			allowed = append(allowed, s.opt.AppOrigin)
		}
		body := assets.CanvasJS(allowed)
		w.Header().Set("Content-Type", "text/javascript; charset=utf-8")
		w.Header().Set("Cache-Control", "private, max-age=300")
		w.Header().Set("Content-Length", strconv.Itoa(len(body)))
		w.Write(body)
		return
	}
	rest, ok := strings.CutPrefix(r.URL.Path, "/v/")
	if !ok {
		plain(w, http.StatusNotFound, "Not found")
		return
	}
	parts := strings.SplitN(rest, "/", 3)
	if len(parts) < 2 || !versionNumber.MatchString(parts[0]) {
		plain(w, http.StatusNotFound, "Not found")
		return
	}
	n, _ := strconv.Atoi(parts[0])
	if s.opt.Signer.VerifyCanvas(id, n, parts[1]) != nil {
		plain(w, http.StatusForbidden, "This link has expired. Reload the page.")
		return
	}
	if len(parts) == 2 {
		// The version's folder without its slash: relative links need it.
		http.Redirect(w, r, r.URL.Path+"/", http.StatusMovedPermanently)
		return
	}
	// A page turned off or taken down stops serving within the cache's few seconds, not
	// when the signature expires. An app that does not answer does not stop it.
	if _, err := s.opt.Pages.Get(r.Context(), id, rails.PageTTL); errors.Is(err, rails.ErrNotFound) || errors.Is(err, rails.ErrGone) {
		plain(w, http.StatusGone, "This page is no longer available.")
		return
	}
	key, ok := storage.Key(id, n, parts[2])
	if !ok {
		plain(w, http.StatusNotFound, "Not found")
		return
	}
	obj, err := s.opt.Store.Open(r.Context(), key)
	switch {
	case errors.Is(err, storage.ErrIsDir):
		http.Redirect(w, r, r.URL.Path+"/", http.StatusMovedPermanently)
		return
	case errors.Is(err, storage.ErrNotFound):
		plain(w, http.StatusNotFound, "Not found")
		return
	case err != nil:
		s.log.Error("reading a canvas file failed", "page", id, "version", n, "error", err.Error())
		plain(w, http.StatusBadGateway, "The file could not be read. Try again.")
		return
	}
	defer obj.Body.Close()

	ct := storage.ContentType(key)
	h := w.Header()
	h.Set("Content-Type", ct)
	h.Set("Cache-Control", "private, max-age=300")
	if strings.HasPrefix(ct, "text/html") {
		body, err := io.ReadAll(io.LimitReader(obj.Body, maxHTML+1))
		if err != nil {
			s.log.Error("reading a canvas file failed", "page", id, "version", n, "error", err.Error())
			plain(w, http.StatusBadGateway, "The file could not be read. Try again.")
			return
		}
		if len(body) > maxHTML {
			plain(w, http.StatusRequestEntityTooLarge, "The file is too large.")
			return
		}
		body = injectToolkit(body)
		h.Set("Content-Length", strconv.Itoa(len(body)))
		if r.Method == http.MethodHead {
			return
		}
		w.Write(body)
		return
	}
	if obj.Size >= 0 {
		h.Set("Content-Length", strconv.FormatInt(obj.Size, 10))
	}
	if r.Method == http.MethodHead {
		return
	}
	io.Copy(w, obj.Body)
}

// injectToolkit puts the toolkit's script tag right before the last `</body>`, in any
// case, or at the end when there is none.
func injectToolkit(html []byte) []byte {
	i := lastIndexFold(html, []byte("</body"))
	out := make([]byte, 0, len(html)+len(toolkitTag))
	if i < 0 {
		out = append(out, html...)
		return append(out, toolkitTag...)
	}
	out = append(out, html[:i]...)
	out = append(out, toolkitTag...)
	return append(out, html[i:]...)
}

// lastIndexFold is bytes.LastIndex ignoring ASCII case; needle is lower case.
func lastIndexFold(s, needle []byte) int {
	for i := len(s) - len(needle); i >= 0; i-- {
		if bytes.EqualFold(s[i:i+len(needle)], needle) {
			return i
		}
	}
	return -1
}
