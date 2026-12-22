// Package assets holds Flow's own code on the pages domain, built into the binary: the
// shell's page, script and styles, the unlock page, the canvas toolkit and the document
// viewer (docs/design/interactive-pages.md §6.5, §6.9, §6.14). Nothing here is served
// inline: the shell's CSP is `script-src 'self'`.
package assets

import (
	"bytes"
	"crypto/sha256"
	"embed"
	"encoding/hex"
	"encoding/json"
	"html/template"
	"io/fs"
	"path"
	"strings"
	"sync"
)

//go:embed static templates canvas viewer
var files embed.FS

// Templates are the HTML pages: shell.html, unlock.html, members.html, message.html.
var Templates = template.Must(template.ParseFS(files, "templates/*.html"))

// File is an embedded file and its Content-Type.
type File struct {
	Body        []byte
	ContentType string
}

var types = map[string]string{
	".js":  "text/javascript; charset=utf-8",
	".css": "text/css; charset=utf-8",
}

var viewerTypes = map[string]string{
	".js":    "text/javascript; charset=utf-8",
	".mjs":   "text/javascript; charset=utf-8",
	".css":   "text/css; charset=utf-8",
	".woff2": "font/woff2",
}

// Static is a file of the shell's `/_flow/static/` by name (`shell.js`).
func Static(name string) (File, bool) {
	if name == "" || path.Base(name) != name {
		return File{}, false
	}
	ct, ok := types[path.Ext(name)]
	if !ok {
		return File{}, false
	}
	body, err := files.ReadFile("static/" + name)
	if err != nil {
		return File{}, false
	}
	return File{Body: body, ContentType: ct}, true
}

// allowedOriginsMark is where CanvasJS writes the origins allowed to drive the toolkit.
var allowedOriginsMark = []byte("/*FLOW_ALLOWED_ORIGINS*/[]")

// CanvasJS is the canvas toolkit, served on a canvas origin at `/_flow/canvas.js`, with
// the origins whose messages it accepts (the page's shell and the Flow app) written in.
func CanvasJS(allowedOrigins []string) []byte {
	body, err := files.ReadFile("canvas/canvas.js")
	if err != nil || !bytes.Contains(body, allowedOriginsMark) {
		panic("assets: canvas.js is not embedded with its origins mark")
	}
	list, _ := json.Marshal(allowedOrigins)
	return bytes.Replace(body, allowedOriginsMark, list, 1)
}

// ViewerFile is a file of the document viewer's `/_flow/viewer/` by its path below it
// (`viewer.js`, `vendor/pdf.min.mjs`, `fonts/Carlito-Regular.woff2`).
func ViewerFile(name string) (File, bool) {
	clean := path.Clean(name)
	if name == "" || clean != name || strings.HasPrefix(clean, "../") || strings.HasPrefix(clean, "/") {
		return File{}, false
	}
	ct, ok := viewerTypes[path.Ext(clean)]
	if !ok {
		return File{}, false
	}
	body, err := files.ReadFile("viewer/" + clean)
	if err != nil {
		return File{}, false
	}
	return File{Body: body, ContentType: ct}, true
}

// viewerKinds are the files the viewer shows, by extension.
var viewerKinds = map[string]string{
	".docx": "docx",
	".pdf":  "pdf",
	".xlsx": "sheet",
	".xls":  "sheet",
	".csv":  "sheet",
	".png":  "image",
	".jpg":  "image",
	".jpeg": "image",
	".gif":  "image",
	".webp": "image",
	".avif": "image",
}

// ViewerKind is how the viewer shows a file (docx, pdf, sheet, image), or "" for a file
// it does not show.
func ViewerKind(file string) string {
	return viewerKinds[strings.ToLower(path.Ext(file))]
}

// The versions name this build's files: their addresses carry them, so a browser that
// cached the old ones takes the new after a deploy.
var (
	viewerVersion = sync.OnceValue(func() string { return versionOf("viewer") })
	// StaticVersion is the version of the shell's own files.
	StaticVersion = sync.OnceValue(func() string { return versionOf("static") })
)

func versionOf(dir string) string {
	h := sha256.New()
	fs.WalkDir(files, dir, func(name string, d fs.DirEntry, err error) error {
		if err != nil || d.IsDir() {
			return err
		}
		body, err := files.ReadFile(name)
		if err != nil {
			return err
		}
		h.Write([]byte(name))
		h.Write(body)
		return nil
	})
	return hex.EncodeToString(h.Sum(nil))[:12]
}

// ViewerHTML is the viewer's page for one file of a version.
func ViewerHTML(kind, file string) []byte {
	var b bytes.Buffer
	data := struct{ Kind, Name, Version string }{kind, path.Base(file), viewerVersion()}
	if err := Templates.ExecuteTemplate(&b, "viewer.html", data); err != nil {
		panic("assets: viewer.html: " + err.Error())
	}
	return b.Bytes()
}
