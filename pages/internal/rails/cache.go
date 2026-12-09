package rails

import (
	"context"
	"errors"
	"sync"
	"time"
)

// PageTTL is how long a page's state is reused for authorization: a new password or a
// takedown reaches every request within it.
const PageTTL = 5 * time.Second

// maxEntries bounds the cache; past it, expired entries are dropped on insert.
const maxEntries = 10000

// PageCache keeps each page's state for a few seconds, the absence of an unknown or
// gone page included, and lets concurrent requests for one page share a single call.
type PageCache struct {
	Fetch func(ctx context.Context, id string) (Page, error)
	Now   func() time.Time

	mu       sync.Mutex
	entries  map[string]pageEntry
	inflight map[string]*pageCall
}

type pageEntry struct {
	page Page
	err  error
	at   time.Time
}

type pageCall struct {
	done  chan struct{}
	page  Page
	err   error
	stale bool // invalidated while in flight: answered, not kept
}

// NewPageCache returns a cache over fetch.
func NewPageCache(fetch func(ctx context.Context, id string) (Page, error)) *PageCache {
	return &PageCache{Fetch: fetch, Now: time.Now, entries: map[string]pageEntry{}, inflight: map[string]*pageCall{}}
}

// Get answers page id's state, fetched no longer than maxAge ago.
func (c *PageCache) Get(ctx context.Context, id string, maxAge time.Duration) (Page, error) {
	c.mu.Lock()
	if e, ok := c.entries[id]; ok && c.Now().Sub(e.at) < maxAge {
		c.mu.Unlock()
		return e.page, e.err
	}
	call, ok := c.inflight[id]
	if !ok {
		call = &pageCall{done: make(chan struct{})}
		c.inflight[id] = call
		go c.run(id, call)
	}
	c.mu.Unlock()
	select {
	case <-call.done:
		return call.page, call.err
	case <-ctx.Done():
		return Page{}, ctx.Err()
	}
}

// The fetch runs on its own context, so one caller giving up does not fail the others.
func (c *PageCache) run(id string, call *pageCall) {
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	call.page, call.err = c.Fetch(ctx, id)
	c.mu.Lock()
	delete(c.inflight, id)
	if !call.stale && (call.err == nil || errors.Is(call.err, ErrNotFound) || errors.Is(call.err, ErrGone)) {
		if len(c.entries) >= maxEntries {
			c.prune()
		}
		c.entries[id] = pageEntry{page: call.page, err: call.err, at: c.Now()}
	}
	c.mu.Unlock()
	close(call.done)
}

func (c *PageCache) prune() {
	now := c.Now()
	for id, e := range c.entries {
		if now.Sub(e.at) >= PageTTL {
			delete(c.entries, id)
		}
	}
	if len(c.entries) >= maxEntries {
		clear(c.entries)
	}
}

// Invalidate forgets page id's state: an event said it changed.
func (c *PageCache) Invalidate(id string) {
	c.mu.Lock()
	delete(c.entries, id)
	if call, ok := c.inflight[id]; ok {
		call.stale = true
	}
	c.mu.Unlock()
}
