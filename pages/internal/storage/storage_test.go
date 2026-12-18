package storage

import (
	"context"
	"errors"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"sync"
	"testing"

	"github.com/aws/aws-sdk-go-v2/aws"
	"github.com/aws/aws-sdk-go-v2/credentials"
	"github.com/aws/aws-sdk-go-v2/service/s3"
)

func TestKey(t *testing.T) {
	for name, tc := range map[string]struct {
		path string
		want string
		ok   bool
	}{
		"file":            {"index.html", "pages/abcdefghij/v/3/index.html", true},
		"nested":          {"assets/app.js", "pages/abcdefghij/v/3/assets/app.js", true},
		"folder":          {"", "pages/abcdefghij/v/3/index.html", true},
		"sub folder":      {"docs/", "pages/abcdefghij/v/3/docs/index.html", true},
		"dot dot":         {"../4/index.html", "", false},
		"inner dot dot":   {"a/../../x", "", false},
		"dot":             {"./index.html", "", false},
		"double slash":    {"a//b", "", false},
		"leading slash":   {"/etc/passwd", "", false},
		"backslash":       {`..\secret`, "", false},
		"nul":             {"a\x00b", "", false},
		"newline":         {"a\nb", "", false},
		"dots in a name":  {"a..b.js", "pages/abcdefghij/v/3/a..b.js", true},
		"unicode is fine": {"café.png", "pages/abcdefghij/v/3/café.png", true},
	} {
		t.Run(name, func(t *testing.T) {
			got, ok := Key("abcdefghij", 3, tc.path)
			if got != tc.want || ok != tc.ok {
				t.Fatalf("Key(%q) = %q, %v", tc.path, got, ok)
			}
		})
	}
}

func TestContentType(t *testing.T) {
	for p, want := range map[string]string{
		"index.html": "text/html; charset=utf-8", "A.JS": "text/javascript; charset=utf-8", "x.svg": "image/svg+xml",
		"f.woff2": "font/woff2", "data.bin": "application/octet-stream", "noext": "application/octet-stream",
		"r.docx": "application/vnd.openxmlformats-officedocument.wordprocessingml.document", "s.xlsx": "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
	} {
		if got := ContentType(p); got != want {
			t.Errorf("%s: %s", p, got)
		}
	}
}

func TestDir(t *testing.T) {
	outside := t.TempDir()
	os.WriteFile(filepath.Join(outside, "secret.txt"), []byte("secret"), 0o644)
	root := t.TempDir()
	version := filepath.Join(root, "pages", "abcdefghij", "v", "1")
	os.MkdirAll(filepath.Join(version, "sub"), 0o755)
	os.WriteFile(filepath.Join(version, "index.html"), []byte("<p>hi</p>"), 0o644)
	if err := os.Symlink(filepath.Join(outside, "secret.txt"), filepath.Join(version, "link.txt")); err != nil {
		t.Fatal(err)
	}
	store := NewDir(root)
	ctx := context.Background()

	obj, err := store.Open(ctx, "pages/abcdefghij/v/1/index.html")
	if err != nil {
		t.Fatal(err)
	}
	body, _ := io.ReadAll(obj.Body)
	obj.Body.Close()
	if string(body) != "<p>hi</p>" || obj.Size != 9 {
		t.Fatalf("%q %d", body, obj.Size)
	}
	if _, err := store.Open(ctx, "pages/abcdefghij/v/1/missing.html"); !errors.Is(err, ErrNotFound) {
		t.Fatal(err)
	}
	if _, err := store.Open(ctx, "pages/abcdefghij/v/1/sub"); !errors.Is(err, ErrIsDir) {
		t.Fatal(err)
	}
	if _, err := store.Open(ctx, "pages/abcdefghij/v/1/link.txt"); !errors.Is(err, ErrNotFound) {
		t.Fatalf("a link out of the root opened: %v", err)
	}
	if _, err := store.Open(ctx, "../"+filepath.Base(outside)+"/secret.txt"); !errors.Is(err, ErrNotFound) {
		t.Fatalf("a key out of the root opened: %v", err)
	}
	if _, err := NewDir(filepath.Join(root, "missing")).Open(ctx, "pages/abcdefghij/v/1/index.html"); !errors.Is(err, ErrNotFound) {
		t.Fatalf("a missing root: %v", err)
	}
}

func TestS3(t *testing.T) {
	var mu sync.Mutex
	var last string
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		mu.Lock()
		last = r.URL.Path
		mu.Unlock()
		switch r.URL.Path {
		case "/bucket/store/pages/abcdefghij/v/1/index.html":
			w.Header().Set("Content-Length", "9")
			io.WriteString(w, "<p>hi</p>")
		case "/bucket/store/pages/abcdefghij/v/1/forbidden.html":
			w.WriteHeader(http.StatusForbidden)
			io.WriteString(w, `<?xml version="1.0"?><Error><Code>AccessDenied</Code><Message>denied</Message></Error>`)
		default:
			w.Header().Set("Content-Type", "application/xml")
			w.WriteHeader(http.StatusNotFound)
			io.WriteString(w, `<?xml version="1.0"?><Error><Code>NoSuchKey</Code><Message>none</Message></Error>`)
		}
	}))
	defer srv.Close()
	client := s3.New(s3.Options{
		Region:       "eu-west-1",
		BaseEndpoint: aws.String(srv.URL),
		UsePathStyle: true,
		Credentials:  credentials.NewStaticCredentialsProvider("AKID", "SECRET", ""),
	})
	store := NewS3WithClient(client, "bucket", "store")
	ctx := context.Background()

	obj, err := store.Open(ctx, "pages/abcdefghij/v/1/index.html")
	if err != nil {
		t.Fatal(err)
	}
	body, _ := io.ReadAll(obj.Body)
	obj.Body.Close()
	if string(body) != "<p>hi</p>" || obj.Size != 9 {
		t.Fatalf("%q %d", body, obj.Size)
	}
	if _, err := store.Open(ctx, "pages/abcdefghij/v/1/missing.html"); !errors.Is(err, ErrNotFound) {
		t.Fatal(err)
	}
	if _, err := store.Open(ctx, "pages/abcdefghij/v/1/forbidden.html"); !errors.Is(err, ErrNotFound) {
		t.Fatal(err)
	}
	if _, err := NewS3WithClient(client, "bucket", "").Open(ctx, "pages/x"); !errors.Is(err, ErrNotFound) {
		t.Fatal(err)
	}
	mu.Lock()
	defer mu.Unlock()
	if last != "/bucket/pages/x" {
		t.Fatalf("an empty prefix: %s", last)
	}
}
