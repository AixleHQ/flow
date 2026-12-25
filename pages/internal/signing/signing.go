// Package signing makes and checks the signed values of the pages domain
// (docs/design/interactive-pages.md §6.3, §6.5): canvas URLs, the access cookie, the
// live app's entry link and its cookie. Each is an HMAC-SHA256 under PAGES_SIGNING_KEY,
// which the Rails app holds too, base64url without padding, over a message that names
// its purpose, so a value made for one use never verifies as another:
//
//	canvas|<id>|<version>|<exp>     canvas URL      /v/<version>/<exp>.<sig>/<path>
//	cookie|<id>|<pwver>|<exp>       access cookie   <pwver>.<exp>.<sig>
//	app|<id>|<exp>                  app entry, from Flow     /_flow/enter/<exp>.<sig>
//	appentry|<id>|<pwver>|<exp>     app entry, from a shell  /_flow/enter/<pwver>.<exp>.<sig>
//	appcookie|<id>|<pwver>|<exp>    app cookie               <pwver>.<exp>.<sig>
//
// <exp> is unix seconds. The Rails app mints canvas URLs and Flow's app entry links
// with the same format (Pages::Urls): change it on both sides at once.
package signing

import (
	"crypto/hmac"
	"crypto/sha256"
	"encoding/base64"
	"errors"
	"regexp"
	"strconv"
	"strings"
	"time"
)

// ErrInvalid is every refusal: malformed, tampered, for another page or version, or
// expired. The caller learns nothing more, so a probe cannot tell the cases apart.
var ErrInvalid = errors.New("signing: invalid")

// Signer signs and verifies under one key.
type Signer struct {
	key []byte
	// Now is replaced in tests.
	Now func() time.Time
}

// New returns a Signer for key.
func New(key []byte) *Signer {
	return &Signer{key: append([]byte(nil), key...), Now: time.Now}
}

var (
	number   = regexp.MustCompile(`^(0|[1-9][0-9]{0,11})$`)
	sigShape = regexp.MustCompile(`^[A-Za-z0-9_-]{43}$`)
)

func (s *Signer) sign(parts ...string) string {
	mac := hmac.New(sha256.New, s.key)
	mac.Write([]byte(strings.Join(parts, "|")))
	return base64.RawURLEncoding.EncodeToString(mac.Sum(nil))
}

func (s *Signer) check(sig string, parts ...string) bool {
	if !sigShape.MatchString(sig) {
		return false
	}
	return hmac.Equal([]byte(sig), []byte(s.sign(parts...)))
}

// parseExp reads an expiry that must still be in the future.
func (s *Signer) parseExp(v string) bool {
	if !number.MatchString(v) {
		return false
	}
	exp, err := strconv.ParseInt(v, 10, 64)
	return err == nil && s.Now().Unix() < exp
}

func unix(t time.Time) string { return strconv.FormatInt(t.Unix(), 10) }

// CanvasToken is the `<exp>.<sig>` segment of a canvas URL for version of page id.
func (s *Signer) CanvasToken(id string, version int, exp time.Time) string {
	e := unix(exp)
	return e + "." + s.sign("canvas", id, strconv.Itoa(version), e)
}

// VerifyCanvas checks a canvas URL's segment for version of page id.
func (s *Signer) VerifyCanvas(id string, version int, token string) error {
	e, sig, ok := strings.Cut(token, ".")
	if !ok || version <= 0 || !s.check(sig, "canvas", id, strconv.Itoa(version), e) || !s.parseExp(e) {
		return ErrInvalid
	}
	return nil
}

// AccessCookie is the access cookie's value for page id at password version pwver.
func (s *Signer) AccessCookie(id string, pwver int, exp time.Time) string {
	return s.versioned("cookie", id, pwver, exp)
}

// VerifyAccessCookie checks an access cookie of page id. It is valid only for the
// page's current password version: a new password kills every remembered browser.
func (s *Signer) VerifyAccessCookie(id string, value string, currentPwver int) error {
	return s.verifyVersioned("cookie", id, value, currentPwver)
}

func (s *Signer) versioned(kind, id string, pwver int, exp time.Time) string {
	p, e := strconv.Itoa(pwver), unix(exp)
	return p + "." + e + "." + s.sign(kind, id, p, e)
}

func (s *Signer) verifyVersioned(kind, id, value string, currentPwver int) error {
	parts := strings.Split(value, ".")
	if len(parts) != 3 || !number.MatchString(parts[0]) {
		return ErrInvalid
	}
	if !s.check(parts[2], kind, id, parts[0], parts[1]) || !s.parseExp(parts[1]) {
		return ErrInvalid
	}
	if parts[0] != strconv.Itoa(currentPwver) {
		return ErrInvalid
	}
	return nil
}

// AppEntry is the `<exp>.<sig>` segment of the entry link Flow signs for a member who
// opens the live app of page id there (Pages::Urls.app_entry_url).
func (s *Signer) AppEntry(id string, exp time.Time) string {
	e := unix(exp)
	return e + "." + s.sign("app", id, e)
}

// VerifyAppEntry checks an entry link's segment for page id.
func (s *Signer) VerifyAppEntry(id, token string) error {
	e, sig, ok := strings.Cut(token, ".")
	if !ok || !s.check(sig, "app", id, e) || !s.parseExp(e) {
		return ErrInvalid
	}
	return nil
}

// VisitorAppEntry is the segment of the entry link the page's shell hands a visitor who
// got in with the password. It names the password version it was made under: one made
// before the password changed, or before password access was switched off, would
// otherwise still be traded for a cookie of the new version.
func (s *Signer) VisitorAppEntry(id string, pwver int, exp time.Time) string {
	return s.versioned("appentry", id, pwver, exp)
}

// VerifyVisitorAppEntry checks a visitor's entry link segment for page id against the
// page's current password version.
func (s *Signer) VerifyVisitorAppEntry(id, token string, currentPwver int) error {
	return s.verifyVersioned("appentry", id, token, currentPwver)
}

// AppCookie is the value of the live app origin's own cookie for page id at password
// version pwver.
func (s *Signer) AppCookie(id string, pwver int, exp time.Time) string {
	return s.versioned("appcookie", id, pwver, exp)
}

// VerifyAppCookie checks an app cookie of page id. A new password kills it, as it does the
// access cookie: a visitor shut out of the page would otherwise keep its app.
func (s *Signer) VerifyAppCookie(id, value string, currentPwver int) error {
	return s.verifyVersioned("appcookie", id, value, currentPwver)
}
