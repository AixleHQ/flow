// Package assets holds Flow's own code on the pages domain, built into the binary: the
// shell's page, script and styles, the unlock page, and the canvas toolkit
// (docs/design/interactive-pages.md §6.5, §6.9). Nothing here is served inline: the
// shell's CSP is `script-src 'self'`.
package assets

import (
	"bytes"
	"embed"
	"encoding/json"
	"html/template"
	"path"
)

//go:embed static templates canvas
var files embed.FS

// Templates are the HTML pages: shell.html, unlock.html, message.html.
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
