package signing

import (
	"crypto/hmac"
	"crypto/sha256"
	"encoding/base64"
	"strings"
	"testing"
	"time"
)

const page = "abcdefghij"

var now = time.Unix(1_800_000_000, 0)

func signer() *Signer {
	s := New([]byte("pages signing key for tests"))
	s.Now = func() time.Time { return now }
	return s
}

// The format is the Rails app's too: pin it against an independent HMAC.
func TestCanvasTokenFormat(t *testing.T) {
	got := signer().CanvasToken(page, 7, time.Unix(1_800_003_600, 0))
	mac := hmac.New(sha256.New, []byte("pages signing key for tests"))
	mac.Write([]byte("canvas|abcdefghij|7|1800003600"))
	want := "1800003600." + base64.RawURLEncoding.EncodeToString(mac.Sum(nil))
	if got != want {
		t.Fatalf("got %s, want %s", got, want)
	}
}

func TestCanvas(t *testing.T) {
	s := signer()
	valid := s.CanvasToken(page, 7, now.Add(time.Hour))
	exp, sig, _ := strings.Cut(valid, ".")
	for name, tc := range map[string]struct {
		id      string
		version int
		token   string
		ok      bool
	}{
		"valid":          {page, 7, valid, true},
		"expired":        {page, 7, s.CanvasToken(page, 7, now.Add(-time.Second)), false},
		"expires now":    {page, 7, s.CanvasToken(page, 7, now), false},
		"wrong page":     {"klmnopqrst", 7, valid, false},
		"wrong version":  {page, 6, valid, false},
		"tampered exp":   {page, 7, "9" + valid, false},
		"tampered sig":   {page, 7, exp + "." + flip(sig), false},
		"no signature":   {page, 7, exp, false},
		"empty":          {page, 7, "", false},
		"padded":         {page, 7, valid + "=", false},
		"leading zero":   {page, 7, "0" + valid, false},
		"other key":      {page, 7, New([]byte("another key entirely")).CanvasToken(page, 7, now.Add(time.Hour)), false},
		"app entry used": {page, 7, s.AppEntry(page, now.Add(time.Hour)), false},
	} {
		t.Run(name, func(t *testing.T) {
			err := s.VerifyCanvas(tc.id, tc.version, tc.token)
			if (err == nil) != tc.ok {
				t.Fatalf("VerifyCanvas = %v, want ok=%v", err, tc.ok)
			}
		})
	}
}

func TestAccessCookie(t *testing.T) {
	s := signer()
	valid := s.AccessCookie(page, 3, now.Add(30*24*time.Hour))
	if !strings.HasPrefix(valid, "3.") {
		t.Fatalf("value %s", valid)
	}
	parts := strings.Split(valid, ".")
	for name, tc := range map[string]struct {
		id    string
		value string
		pwver int
		ok    bool
	}{
		"valid":                  {page, valid, 3, true},
		"password changed":       {page, valid, 4, false},
		"older password version": {page, s.AccessCookie(page, 2, now.Add(time.Hour)), 3, false},
		"expired":                {page, s.AccessCookie(page, 3, now.Add(-time.Minute)), 3, false},
		"wrong page":             {"klmnopqrst", valid, 3, false},
		"version edited":         {page, "4." + parts[1] + "." + parts[2], 4, false},
		"expiry edited":          {page, parts[0] + ".9999999999." + parts[2], 3, false},
		"tampered sig":           {page, parts[0] + "." + parts[1] + "." + flip(parts[2]), 3, false},
		"two parts":              {page, parts[1] + "." + parts[2], 3, false},
		"canvas token":           {page, "3." + s.CanvasToken(page, 3, now.Add(time.Hour)), 3, false},
	} {
		t.Run(name, func(t *testing.T) {
			err := s.VerifyAccessCookie(tc.id, tc.value, tc.pwver)
			if (err == nil) != tc.ok {
				t.Fatalf("VerifyAccessCookie = %v, want ok=%v", err, tc.ok)
			}
		})
	}
}

func TestAppEntryAndCookie(t *testing.T) {
	s := signer()
	entry := s.AppEntry(page, now.Add(2*time.Minute))
	cookie := s.AppCookie(page, 3, now.Add(12*time.Hour))
	visitorEntry := s.VisitorAppEntry(page, 3, now.Add(2*time.Minute))
	verifyCookie := func(id, v string) error { return s.VerifyAppCookie(id, v, 3) }
	verifyVisitor := func(id, v string) error { return s.VerifyVisitorAppEntry(id, v, 3) }
	for name, tc := range map[string]struct {
		verify func(id, v string) error
		id, v  string
		ok     bool
	}{
		"entry":                            {s.VerifyAppEntry, page, entry, true},
		"entry expired":                    {s.VerifyAppEntry, page, s.AppEntry(page, now.Add(-time.Second)), false},
		"entry wrong page":                 {s.VerifyAppEntry, "klmnopqrst", entry, false},
		"entry tampered":                   {s.VerifyAppEntry, page, tamper(entry), false},
		"cookie":                           {verifyCookie, page, cookie, true},
		"cookie expired":                   {verifyCookie, page, s.AppCookie(page, 3, now.Add(-time.Second)), false},
		"cookie wrong page":                {verifyCookie, "klmnopqrst", cookie, false},
		"cookie tampered":                  {verifyCookie, page, tamper(cookie), false},
		"cookie of an old password":        {verifyCookie, page, s.AppCookie(page, 2, now.Add(time.Hour)), false},
		"access cookie":                    {verifyCookie, page, s.AccessCookie(page, 3, now.Add(time.Hour)), false},
		"entry used as cookie":             {verifyCookie, page, entry, false},
		"cookie used as entry":             {s.VerifyAppEntry, page, cookie, false},
		"visitor entry":                    {verifyVisitor, page, visitorEntry, true},
		"visitor entry of an old password": {verifyVisitor, page, s.VisitorAppEntry(page, 2, now.Add(time.Minute)), false},
		"visitor entry expired":            {verifyVisitor, page, s.VisitorAppEntry(page, 3, now.Add(-time.Second)), false},
		"visitor entry wrong page":         {verifyVisitor, "klmnopqrst", visitorEntry, false},
		"cookie used as visitor entry":     {verifyVisitor, page, cookie, false},
		"visitor entry used as cookie":     {verifyCookie, page, visitorEntry, false},
		"visitor entry used as Flow's":     {s.VerifyAppEntry, page, visitorEntry, false},
	} {
		t.Run(name, func(t *testing.T) {
			if err := tc.verify(tc.id, tc.v); (err == nil) != tc.ok {
				t.Fatalf("got %v, want ok=%v", err, tc.ok)
			}
		})
	}
}

func flip(sig string) string {
	b := []byte(sig)
	if b[0] == 'A' {
		b[0] = 'B'
	} else {
		b[0] = 'A'
	}
	return string(b)
}

func tamper(v string) string {
	e, sig, _ := strings.Cut(v, ".")
	return e + "." + flip(sig)
}
