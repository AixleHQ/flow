// Package storage reads the pages' published files (docs/design/interactive-pages.md
// §6.1, §6.2). A page version is an immutable folder the app writes:
//
//	pages/<public_id>/v/<n>/<path>
//
// under a directory (`dir`, a read-only mount of what the app writes) or an S3 prefix
// (`s3`, a role read-only on that prefix). The service never writes.
package storage

import (
	"context"
	"errors"
	"io"
	"path"
	"strconv"
	"strings"
)

var (
	// ErrNotFound is a file that is not there, or that the store may not read.
	ErrNotFound = errors.New("storage: not found")
	// ErrIsDir is a path that names a directory of a `dir` store.
	ErrIsDir = errors.New("storage: a directory")
)

// Object is an open file. Size is -1 when the store does not say.
type Object struct {
	Body io.ReadCloser
	Size int64
}

// Store opens files by key.
type Store interface {
	Open(ctx context.Context, key string) (Object, error)
}

// Key is the key of file p of version n of page id. p is a request path below the
// version, already URL-decoded; empty or ending in "/" names the folder's index.html.
// It is false for a path that is not plainly inside the version: `..` or `.`
// segments, empty segments, backslashes or control characters.
func Key(id string, n int, p string) (string, bool) {
	if p == "" || strings.HasSuffix(p, "/") {
		p += "index.html"
	}
	if len(p) > 1024 {
		return "", false
	}
	for _, r := range p {
		if r < 0x20 || r == 0x7f || r == '\\' {
			return "", false
		}
	}
	for _, seg := range strings.Split(p, "/") {
		if seg == "" || seg == "." || seg == ".." {
			return "", false
		}
	}
	return "pages/" + id + "/v/" + strconv.Itoa(n) + "/" + p, true
}

var contentTypes = map[string]string{
	".html":  "text/html; charset=utf-8",
	".htm":   "text/html; charset=utf-8",
	".css":   "text/css; charset=utf-8",
	".js":    "text/javascript; charset=utf-8",
	".mjs":   "text/javascript; charset=utf-8",
	".json":  "application/json",
	".map":   "application/json",
	".txt":   "text/plain; charset=utf-8",
	".md":    "text/markdown; charset=utf-8",
	".csv":   "text/csv; charset=utf-8",
	".xml":   "application/xml",
	".svg":   "image/svg+xml",
	".png":   "image/png",
	".jpg":   "image/jpeg",
	".jpeg":  "image/jpeg",
	".gif":   "image/gif",
	".webp":  "image/webp",
	".avif":  "image/avif",
	".ico":   "image/x-icon",
	".bmp":   "image/bmp",
	".woff":  "font/woff",
	".woff2": "font/woff2",
	".ttf":   "font/ttf",
	".otf":   "font/otf",
	".pdf":   "application/pdf",
	".docx":  "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
	".xlsx":  "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
	".xls":   "application/vnd.ms-excel",
	".wasm":  "application/wasm",
	".mp4":   "video/mp4",
	".webm":  "video/webm",
	".mp3":   "audio/mpeg",
	".wav":   "audio/wav",
	".ogg":   "audio/ogg",
}

// ContentType is the Content-Type of a file by its extension, from a fixed table so it
// does not depend on the image's mime database. Unknown extensions are
// application/octet-stream, which nosniff keeps from being read as anything else.
func ContentType(p string) string {
	if ct, ok := contentTypes[strings.ToLower(path.Ext(p))]; ok {
		return ct
	}
	return "application/octet-stream"
}
