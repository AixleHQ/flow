package proxy

import (
	"context"
	"crypto/sha256"
	"sync"
	"time"
)

// maxCached bounds the cache: past it, expired entries are dropped, and if none has
// expired the new answer is not kept.
const maxCached = 20000

// CachingAuthorizer keeps Rails' answer for a session key and a server for a short time,
// so a burst of calls asks Rails once instead of once per call: calls that arrive while
// the answer is being fetched wait for that one fetch. Refusals are not kept: a
// person who reconnects a server is let through at the next call. The cost is that a
// session that ends, or a credential that is revoked, still passes for up to TTL.
type CachingAuthorizer struct {
	next Authorizer
	ttl  time.Duration
	now  func() time.Time

	mu       sync.Mutex
	entries  map[cacheKey]cached
	inFlight map[cacheKey]*fetch
}

// fetch is one call to Rails that others wait on.
type fetch struct {
	done chan struct{}
	auth Authorization
	err  error
}

type cacheKey struct {
	key      [sha256.Size]byte // the session key's digest: the cache never holds the key itself
	serverID string
}

type cached struct {
	auth    Authorization
	expires time.Time
}

// NewCachingAuthorizer wraps next. A ttl of zero or less keeps nothing.
func NewCachingAuthorizer(next Authorizer, ttl time.Duration) *CachingAuthorizer {
	return &CachingAuthorizer{next: next, ttl: ttl, now: time.Now, entries: map[cacheKey]cached{}, inFlight: map[cacheKey]*fetch{}}
}

func (c *CachingAuthorizer) Authorize(ctx context.Context, sessionKey, serverID string) (Authorization, error) {
	if c.ttl <= 0 {
		return c.next.Authorize(ctx, sessionKey, serverID)
	}
	k := cacheKey{key: sha256.Sum256([]byte(sessionKey)), serverID: serverID}
	c.mu.Lock()
	if entry, ok := c.entries[k]; ok && c.now().Before(entry.expires) {
		c.mu.Unlock()
		return entry.auth, nil
	}
	if f, ok := c.inFlight[k]; ok {
		c.mu.Unlock()
		select {
		case <-f.done:
			return f.auth, f.err
		case <-ctx.Done():
			return Authorization{}, ctx.Err()
		}
	}
	f := &fetch{done: make(chan struct{})}
	c.inFlight[k] = f
	c.mu.Unlock()

	// The fetch is not cut short by the first caller's context: the others wait on it.
	f.auth, f.err = c.next.Authorize(context.WithoutCancel(ctx), sessionKey, serverID)
	c.mu.Lock()
	defer c.mu.Unlock()
	delete(c.inFlight, k)
	close(f.done)
	if f.err != nil {
		delete(c.entries, k)
		return f.auth, f.err
	}
	auth := f.auth
	now := c.now()
	if len(c.entries) >= maxCached {
		for key, e := range c.entries {
			if !now.Before(e.expires) {
				delete(c.entries, key)
			}
		}
	}
	if len(c.entries) < maxCached {
		c.entries[k] = cached{auth: auth, expires: now.Add(c.ttl)}
	}
	return auth, nil
}

// Forget drops the answer kept for a session key and a server: the server refused the
// credential in it, so the next call asks Rails, which may hold a newer one.
func (c *CachingAuthorizer) Forget(sessionKey, serverID string) {
	c.mu.Lock()
	delete(c.entries, cacheKey{key: sha256.Sum256([]byte(sessionKey)), serverID: serverID})
	c.mu.Unlock()
}
