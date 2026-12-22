package server

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"net/http"

	"github.com/aixlehq/aixle-pages/internal/rails"
)

// Cookie names. `__Host-` makes a cookie host-only, Secure and Path=/, so a sibling page
// can neither set nor overwrite it (§6.1). Local development is plain http, where the
// prefix is refused, so it drops the prefix.
func (s *Server) accessCookieName() string {
	if s.opt.Insecure {
		return "flow_page"
	}
	return "__Host-flow_page"
}

func (s *Server) appCookieName() string {
	if s.opt.Insecure {
		return "flow_app"
	}
	return "__Host-flow_app"
}

// BasicUser is the one login of every page (§6.3).
const BasicUser = "user"

var errLockedOut = errors.New("too many unlock attempts")

// authorized says whether r may see page: a valid access cookie for the page's current
// password version, or `Authorization: Basic user:<password>` the app accepts. A Basic
// success is remembered for a minute per page and password, so a script does not cost
// an app call per request. errLockedOut is the app's lockout; any other error means
// the app did not answer.
func (s *Server) authorized(ctx context.Context, r *http.Request, page rails.Page) (bool, error) {
	if page.FlowURL != "" {
		return false, nil
	}
	for _, c := range r.Cookies() {
		if c.Name == s.accessCookieName() && s.opt.Signer.VerifyAccessCookie(page.PublicID, c.Value, page.PasswordVersion) == nil {
			return true, nil
		}
	}
	user, password, ok := r.BasicAuth()
	if !ok {
		return false, nil
	}
	if user != BasicUser || password == "" || len(password) > maxPasswordLength {
		return false, nil
	}
	sum := sha256.Sum256([]byte(page.PublicID + "\x00" + password))
	key := hex.EncodeToString(sum[:])
	if v, ok := s.basic.get(key); ok && v == page.PasswordVersion {
		return true, nil
	}
	v, err := s.opt.Rails.Unlock(ctx, page.PublicID, password, s.clientIP(r))
	switch {
	case err == nil:
		s.basic.put(key, v)
		return true, nil
	case rails.Status(err) == http.StatusUnauthorized, errors.Is(err, rails.ErrNotFound), errors.Is(err, rails.ErrGone):
		return false, nil
	case rails.Status(err) == http.StatusTooManyRequests:
		return false, errLockedOut
	default:
		return false, err
	}
}

const maxPasswordLength = 1024
