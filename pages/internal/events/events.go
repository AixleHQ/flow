// Package events fans the app's page events out to the browsers' event streams
// (docs/design/interactive-pages.md §6.2). The app broadcasts each event through
// Action Cable's Redis pub/sub on the page's channel; the hub holds one Redis
// connection for the whole process and subscribes to a page's channel while at least
// one browser streams that page.
package events

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"log/slog"
	"sync"

	"github.com/redis/go-redis/v9"
)

// ChannelBase starts a page's channel name, before Action Cable's prefix.
const ChannelBase = "pages:events:"

// Channel is the Redis channel of page id. Action Cable's pub/sub names a channel
// `<channel_prefix>:<channel>`, or the channel alone when the configuration has no
// prefix; prefix is `config/cable.yml`'s `channel_prefix` (`aixle_<env>`), without the
// colon. The same rule as runner-relay's relay.Channel.
func Channel(prefix, id string) string {
	if prefix == "" {
		return ChannelBase + id
	}
	return prefix + ":" + ChannelBase + id
}

// Types are the event types passed to browsers; others are dropped.
var Types = map[string]bool{"message": true, "version": true, "status": true, "review": true, "state": true}

// Event is one event of a page: its type and its JSON, on one line.
type Event struct {
	Type string
	Data []byte
}

// Parse reads a broadcast: a JSON object with a known `type`.
func Parse(payload string) (Event, error) {
	var head struct {
		Type string `json:"type"`
	}
	if err := json.Unmarshal([]byte(payload), &head); err != nil {
		return Event{}, err
	}
	if !Types[head.Type] {
		return Event{}, errors.New("events: unknown type")
	}
	var buf bytes.Buffer
	if err := json.Compact(&buf, []byte(payload)); err != nil {
		return Event{}, err
	}
	return Event{Type: head.Type, Data: buf.Bytes()}, nil
}

// BufferSize is how many events a stream may fall behind before it is closed; the
// browser reconnects and reads what it missed.
const BufferSize = 64

// Hub subscribes to pages' channels and fans their events out.
type Hub struct {
	prefix string
	logger *slog.Logger
	// OnEvent, when set, is told of every page that had an event (the page cache).
	OnEvent func(id string)

	ps *redis.PubSub

	mu     sync.Mutex
	topics map[string]*topic // by channel
	closed bool
}

type topic struct {
	id   string
	subs map[*Subscription]struct{}
}

// Subscription is one stream's view of a page's events. C is closed when the hub
// stops, or when the stream fell too far behind.
type Subscription struct {
	C       <-chan Event
	c       chan Event
	hub     *Hub
	channel string
	done    bool
}

// NewHub returns a hub on rdb. Run must be running for events to arrive.
func NewHub(rdb *redis.Client, prefix string, logger *slog.Logger) *Hub {
	return &Hub{
		prefix: prefix,
		logger: logger,
		ps:     rdb.Subscribe(context.Background()),
		topics: map[string]*topic{},
	}
}

// Run receives the hub's messages until ctx ends, then closes every subscription.
func (h *Hub) Run(ctx context.Context) {
	messages := h.ps.Channel(redis.WithChannelSize(256))
	defer h.close()
	for {
		select {
		case <-ctx.Done():
			return
		case msg, ok := <-messages:
			if !ok {
				return
			}
			h.dispatch(msg.Channel, msg.Payload)
		}
	}
}

func (h *Hub) close() {
	h.mu.Lock()
	defer h.mu.Unlock()
	h.closed = true
	for _, t := range h.topics {
		for s := range t.subs {
			s.done = true
			close(s.c)
		}
	}
	clear(h.topics)
	h.ps.Close()
}

func (h *Hub) dispatch(channel, payload string) {
	ev, err := Parse(payload)
	h.mu.Lock()
	t := h.topics[channel]
	if t == nil {
		h.mu.Unlock()
		return
	}
	id := t.id
	if err == nil {
		for s := range t.subs {
			select {
			case s.c <- ev:
			default:
				delete(t.subs, s)
				s.done = true
				close(s.c)
			}
		}
	}
	h.mu.Unlock()
	if err != nil {
		h.logger.Warn("page event refused", "page", id, "reason", err.Error())
		return
	}
	if h.OnEvent != nil {
		h.OnEvent(id)
	}
}

// Subscribe starts receiving page id's events.
func (h *Hub) Subscribe(ctx context.Context, id string) (*Subscription, error) {
	channel := Channel(h.prefix, id)
	c := make(chan Event, BufferSize)
	s := &Subscription{C: c, c: c, hub: h, channel: channel}
	h.mu.Lock()
	defer h.mu.Unlock()
	if h.closed {
		return nil, errors.New("events: the hub is closed")
	}
	t := h.topics[channel]
	if t == nil {
		if err := h.ps.Subscribe(ctx, channel); err != nil {
			return nil, err
		}
		t = &topic{id: id, subs: map[*Subscription]struct{}{}}
		h.topics[channel] = t
	}
	t.subs[s] = struct{}{}
	return s, nil
}

// Close stops the subscription. The hub leaves the page's channel with its last stream.
func (s *Subscription) Close() {
	h := s.hub
	h.mu.Lock()
	defer h.mu.Unlock()
	t := h.topics[s.channel]
	if !s.done {
		s.done = true
		close(s.c)
	}
	if t == nil {
		return
	}
	delete(t.subs, s)
	if len(t.subs) == 0 {
		delete(h.topics, s.channel)
		if err := h.ps.Unsubscribe(context.Background(), s.channel); err != nil && !h.closed {
			h.logger.Warn("leaving a page channel failed", "page", t.id, "error", err.Error())
		}
	}
}

// Streams is how many streams are open, for logs and tests.
func (h *Hub) Streams() int {
	h.mu.Lock()
	defer h.mu.Unlock()
	n := 0
	for _, t := range h.topics {
		n += len(t.subs)
	}
	return n
}
