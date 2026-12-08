package server

import (
	"net/http"
	"strconv"
	"strings"
	"testing"
	"time"
)

const canvasURL = "https://" + pageID + "-c.aixle.page"

func (h *harness) signedCanvas(version int) string {
	return canvasURL + "/v/" + strconv.Itoa(version) + "/" + h.signer.CanvasToken(pageID, version, h.clock().Add(time.Hour))
}

func TestCanvasServesSignedFiles(t *testing.T) {
	h := newHarness(t)
	h.file(1, "index.html", "<html><body><h1>Plan</h1></BODY></html>")
	h.file(1, "assets/app.js", "console.log(1)")
	h.file(1, "page.htm", "<p>no body tag</p>")
	h.file(1, "logo.png", "\x89PNG")
	base := h.signedCanvas(1)

	rec := h.do(req{url: base + "/index.html"})
	if rec.Code != http.StatusOK || rec.Header().Get("Content-Type") != "text/html; charset=utf-8" ||
		rec.Header().Get("Cache-Control") != "private, max-age=300" {
		t.Fatalf("%d %v", rec.Code, rec.Header())
	}
	if got := rec.Body.String(); got != `<html><body><h1>Plan</h1><script src="/_flow/canvas.js"></script></BODY></html>` {
		t.Fatalf("injection: %s", got)
	}
	if rec.Header().Get("Content-Length") != strconv.Itoa(rec.Body.Len()) {
		t.Fatalf("Content-Length %s for %d bytes", rec.Header().Get("Content-Length"), rec.Body.Len())
	}
	if got := h.do(req{url: base + "/"}).Body.String(); !strings.Contains(got, "<h1>Plan</h1>") {
		t.Fatalf("the folder: %s", got)
	}
	if got := h.do(req{url: base + "/page.htm"}).Body.String(); got != `<p>no body tag</p><script src="/_flow/canvas.js"></script>` {
		t.Fatalf("no body: %s", got)
	}
	js := h.do(req{url: base + "/assets/app.js"})
	if js.Body.String() != "console.log(1)" || js.Header().Get("Content-Type") != "text/javascript; charset=utf-8" {
		t.Fatalf("js: %s %v", js.Body.String(), js.Header())
	}
	if png := h.do(req{url: base + "/logo.png"}); png.Header().Get("Content-Type") != "image/png" || png.Header().Get("Content-Length") != "4" {
		t.Fatalf("png: %v", png.Header())
	}
	if head := h.do(req{method: "HEAD", url: base + "/index.html"}); head.Code != http.StatusOK || head.Body.Len() != 0 {
		t.Fatalf("HEAD: %d %d", head.Code, head.Body.Len())
	}
	if rec := h.do(req{url: base}); rec.Code != http.StatusMovedPermanently || rec.Header().Get("Location") != strings.TrimPrefix(base, canvasURL)+"/" {
		t.Fatalf("the version without its slash: %d %s", rec.Code, rec.Header().Get("Location"))
	}
	if rec := h.do(req{url: base + "/assets"}); rec.Code != http.StatusMovedPermanently {
		t.Fatalf("a directory: %d", rec.Code)
	}
	if rec := h.do(req{url: base + "/missing.css"}); rec.Code != http.StatusNotFound {
		t.Fatalf("missing: %d", rec.Code)
	}
	if rec := h.do(req{method: "POST", url: base + "/index.html"}); rec.Code != http.StatusMethodNotAllowed {
		t.Fatalf("POST: %d", rec.Code)
	}
}

func TestCanvasRefusesBadSignatures(t *testing.T) {
	h := newHarness(t)
	h.file(1, "index.html", "<p>v1</p>")
	h.file(2, "index.html", "<p>v2</p>")
	good := h.signer.CanvasToken(pageID, 1, h.clock().Add(time.Hour))
	for name, path := range map[string]string{
		"expired":       "/v/1/" + h.signer.CanvasToken(pageID, 1, h.clock().Add(-time.Second)) + "/index.html",
		"other version": "/v/2/" + good + "/index.html",
		"other page":    "/v/1/" + h.signer.CanvasToken("klmnopqrst", 1, h.clock().Add(time.Hour)) + "/index.html",
		"tampered":      "/v/1/" + good + "x/index.html",
		"no signature":  "/v/1/index.html",
	} {
		rec := h.do(req{url: canvasURL + path})
		if rec.Code != http.StatusForbidden || strings.Contains(rec.Body.String(), "<p>") {
			t.Errorf("%s: %d %s", name, rec.Code, rec.Body.String())
		}
	}
	if rec := h.do(req{url: canvasURL + "/v/1/" + good + "/index.html"}); rec.Code != http.StatusOK {
		t.Fatalf("the good one: %d", rec.Code)
	}
	if rec := h.do(req{url: "https://" + pageID + ".aixle.page/v/1/" + good + "/index.html"}); rec.Code != http.StatusNotFound {
		t.Fatalf("canvas files on the shell origin: %d", rec.Code)
	}
}

func TestCanvasRefusesPathTraversal(t *testing.T) {
	h := newHarness(t)
	h.file(1, "index.html", "<p>v1</p>")
	h.file(2, "secret.html", "<p>v2 secret</p>")
	base := h.signedCanvas(1)
	for _, path := range []string{"/../2/secret.html", "/%2e%2e/2/secret.html", "/sub/../../2/secret.html", "/.%2Findex.html", "//index.html", `/..%5C2%5Csecret.html`} {
		rec := h.do(req{url: base + path})
		if rec.Code != http.StatusNotFound || strings.Contains(rec.Body.String(), "secret") {
			t.Errorf("%s: %d %s", path, rec.Code, rec.Body.String())
		}
	}
}

func TestCanvasStopsWhenThePageIsGone(t *testing.T) {
	h := newHarness(t)
	h.file(1, "index.html", "<p>v1</p>")
	h.rails.set(func(f *fakeRails) { f.pageStatus = http.StatusGone })
	if rec := h.do(req{url: h.signedCanvas(1) + "/index.html"}); rec.Code != http.StatusGone {
		t.Fatalf("%d", rec.Code)
	}
	h.rails.set(func(f *fakeRails) { f.pageStatus = http.StatusBadGateway })
	h.pages.Invalidate(pageID)
	if rec := h.do(req{url: h.signedCanvas(1) + "/index.html"}); rec.Code != http.StatusOK {
		t.Fatalf("an app that does not answer stops the canvas: %d", rec.Code)
	}
}

func TestTheCanvasToolkit(t *testing.T) {
	h := newHarness(t)
	rec := h.do(req{url: canvasURL + "/_flow/canvas.js"})
	body := rec.Body.String()
	if rec.Code != http.StatusOK || rec.Header().Get("Content-Type") != "text/javascript; charset=utf-8" {
		t.Fatalf("%d %v", rec.Code, rec.Header())
	}
	if !strings.Contains(body, `const ALLOWED_ORIGINS = ["https://abcdefghij.aixle.page","https://flow.aixle.com"];`) {
		t.Fatal("the allowed origins are not written in")
	}
	for _, want := range []string{"flow:canvas", "flow:comment-mode", "flow:highlight", "attachShadow", "postMessage"} {
		if !strings.Contains(body, want) {
			t.Errorf("the toolkit has no %s", want)
		}
	}
}

func TestCanvasStreamsWhatItDoesNotReadWhole(t *testing.T) {
	h := newHarness(t)
	big := "<html><body>" + strings.Repeat("x", maxInjectedHTML) + "</body></html>"
	h.file(1, "big.html", big)
	h.file(1, "small.html", "<body>a</body>")
	base := h.signedCanvas(1)

	rec := h.do(req{url: base + "/big.html"})
	if rec.Code != http.StatusOK || rec.Body.String() != big+string(toolkitTag) ||
		rec.Header().Get("Content-Length") != strconv.Itoa(len(big)+len(toolkitTag)) {
		t.Fatalf("a large file: %d, %d bytes, Content-Length %s", rec.Code, rec.Body.Len(), rec.Header().Get("Content-Length"))
	}

	for range htmlReadSlots {
		h.s.takeHTMLRead()
	}
	if got := h.do(req{url: base + "/small.html"}).Body.String(); got != "<body>a</body>"+string(toolkitTag) {
		t.Fatalf("with every read slot taken: %s", got)
	}
	h.s.releaseHTMLRead()
	if got := h.do(req{url: base + "/small.html"}).Body.String(); got != "<body>a"+string(toolkitTag)+"</body>" {
		t.Fatalf("with a slot free: %s", got)
	}
}

func TestToolkitAt(t *testing.T) {
	for in, want := range map[string]string{
		"<body>a</body>":                  `<body>a<script src="/_flow/canvas.js"></script></body>`,
		"<body>a</BoDy >":                 `<body>a<script src="/_flow/canvas.js"></script></BoDy >`,
		"<p>x</body><p>y</body>":          `<p>x</body><p>y<script src="/_flow/canvas.js"></script></body>`,
		"<p>none":                         `<p>none<script src="/_flow/canvas.js"></script>`,
		"":                                `<script src="/_flow/canvas.js"></script>`,
		"<pre>&lt;/body&gt;</pre></body>": `<pre>&lt;/body&gt;</pre><script src="/_flow/canvas.js"></script></body>`,
	} {
		i := toolkitAt([]byte(in))
		if got := in[:i] + string(toolkitTag) + in[i:]; got != want {
			t.Errorf("%q: %q", in, got)
		}
	}
}
