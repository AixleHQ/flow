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

// A canvas version may hold 20 MiB of HTML (§6.7) and a page's owner signs its own
// canvas URLs, so whole reads must not add up to the pod's memory: only an HTML file up
// to maxInjectedHTML is read whole, to put the toolkit before its `</body>`, and only
// htmlReadSlots at once. Any other is streamed with the toolkit after its end, which a
// browser still runs at the end of the body.
const (
	maxInjectedHTML = 2 << 20
	htmlReadSlots   = 16
)

var toolkitTag = []byte(`<script src="/_flow/canvas.js"></script>`)

// serveCanvas answers a page's canvas origin: the canvas toolkit, and the files of a
// version behind a signed URL, `/v/<n>/<exp>.<sig>/<path>`. The signature is the only
// credential, so the canvas needs no password and no cookie (§6.5).
func (s *Server) serveCanvas(w http.ResponseWriter, r *http.Request, id string) {
	w.Header().Set("Content-Security-Policy", s.canvasCSP(id))
	if s.flooded(w, r, host.Target{ID: id, Kind: host.Canvas}) {
		return
	}
	if r.Method != http.MethodGet && r.Method != http.MethodHead {
		w.Header().Set("Allow", "GET, HEAD")
		plain(w, http.StatusMethodNotAllowed, "Method not allowed")
		return
	}
	// A browser fetches a service worker's script with this header, which a page's own
	// fetch can neither set nor drop. A worker registered on this origin would answer
	// the canvas's navigations itself, with a response that carries no policy.
	if r.Header.Get("Service-Worker") != "" {
		plain(w, http.StatusForbidden, "A page cannot register a service worker")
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
	if name, ok := strings.CutPrefix(r.URL.Path, "/_flow/viewer/"); ok {
		f, found := assets.ViewerFile(name)
		if !found {
			plain(w, http.StatusNotFound, "Not found")
			return
		}
		w.Header().Set("Content-Type", f.ContentType)
		w.Header().Set("Cache-Control", "public, max-age=3600")
		w.Header().Set("Content-Length", strconv.Itoa(len(f.Body)))
		if r.Method != http.MethodHead {
			w.Write(f.Body)
		}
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

	// A document a page holds (a .docx, a PDF, a sheet, an image), asked for its view:
	// Flow's viewer shows it on this origin, and the toolkit's comments work on it.
	if r.URL.Query().Get("view") == "document" {
		if kind := assets.ViewerKind(parts[2]); kind != "" {
			s.serveViewer(w, r, id, kind, parts[2])
			return
		}
	}

	ct := storage.ContentType(key)
	h := w.Header()
	h.Set("Content-Type", ct)
	h.Set("Cache-Control", "private, max-age=300")
	if strings.HasPrefix(ct, "text/html") {
		s.serveHTML(w, r, id, n, obj)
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

// serveHTML answers an HTML file of a canvas with the toolkit's script tag added.
func (s *Server) serveHTML(w http.ResponseWriter, r *http.Request, id string, n int, obj storage.Object) {
	h := w.Header()
	if obj.Size >= 0 {
		h.Set("Content-Length", strconv.FormatInt(obj.Size+int64(len(toolkitTag)), 10))
	}
	if r.Method == http.MethodHead {
		return
	}
	var rest io.Reader = obj.Body
	if obj.Size <= maxInjectedHTML && s.takeHTMLRead() {
		defer s.releaseHTMLRead()
		body, err := io.ReadAll(io.LimitReader(obj.Body, maxInjectedHTML+1))
		if err != nil {
			s.log.Error("reading a canvas file failed", "page", id, "version", n, "error", err.Error())
			h.Del("Content-Length")
			plain(w, http.StatusBadGateway, "The file could not be read. Try again.")
			return
		}
		if len(body) <= maxInjectedHTML {
			if obj.Size < 0 {
				h.Set("Content-Length", strconv.Itoa(len(body)+len(toolkitTag)))
			}
			i := toolkitAt(body)
			w.Write(body[:i])
			w.Write(toolkitTag)
			w.Write(body[i:])
			return
		}
		rest = io.MultiReader(bytes.NewReader(body), obj.Body)
	}
	io.Copy(w, rest)
	w.Write(toolkitTag)
}

// serveViewer answers a document's view: the viewer's page, which reads the file from
// the same address without the query. Only this page may fetch from its own origin; a
// page's HTML keeps `connect-src 'none'`.
func (s *Server) serveViewer(w http.ResponseWriter, r *http.Request, id, kind, file string) {
	body := assets.ViewerHTML(kind, file)
	h := w.Header()
	h.Set("Content-Security-Policy", s.viewerCSP(id))
	h.Set("Content-Type", "text/html; charset=utf-8")
	h.Set("Cache-Control", "private, max-age=300")
	h.Set("Content-Length", strconv.Itoa(len(body)))
	if r.Method == http.MethodHead {
		return
	}
	w.Write(body)
}

func (s *Server) takeHTMLRead() bool {
	select {
	case s.htmlReads <- struct{}{}:
		return true
	default:
		return false
	}
}

func (s *Server) releaseHTMLRead() { <-s.htmlReads }

// toolkitAt is where the toolkit's script tag goes: right before the last `</body>`, in
// any case, or at the end when there is none.
func toolkitAt(html []byte) int {
	if i := lastIndexFold(html, []byte("</body")); i >= 0 {
		return i
	}
	return len(html)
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
