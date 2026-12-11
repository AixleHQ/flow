package relay

import (
	"context"
	"encoding/json"
	"log/slog"
	"regexp"
	"sync"
	"sync/atomic"
	"time"

	"github.com/redis/go-redis/v9"

	"github.com/aixlehq/aixle-runner/protocol/tunnel"
)

// The subscriber of the ops long-poll (docs/design/agent-runtimes/runner-relay.md §10.2.2):
// one redis.PubSub for every machine's `runner_env_<id>` channel, a table of the polls
// waiting on each, and the announcement that ends an older poll of the same machine.
const (
	// DefaultOpsKeep is how long a machine's subscription outlives its last poll, so a
	// steady poll loop finds it live and needs no second read.
	DefaultOpsKeep = 60 * time.Second
	// DefaultOpsSubscribeTimeout is how long a poll waits for Redis to confirm a new
	// subscription (Queue::SUBSCRIBE_TIMEOUT).
	DefaultOpsSubscribeTimeout = 2 * time.Second

	opsWakeType     = "op_enqueued"
	opsAnnounceType = "poll_waiting"
)

// wakeChannelName is what the platform puts in X-Aixle-Runner-Wake (Queue.channel_for).
var wakeChannelName = regexp.MustCompile(`^runner_env_([0-9]{1,18})$`)

type endReason int

const (
	endWoken endReason = iota + 1
	endReplaced
	endTimeout
	endDrained
)

// opsPoll is one waiting request. end takes the first reason that arrives and no other.
type opsPoll struct {
	// id is random per poll, never per pod or machine: the filter that tells a poll's own
	// announcement from another's depends on it.
	id      string
	digest  string
	end     chan endReason
	wokenAt atomic.Int64
}

func newOpsPoll(id, digest string) *opsPoll {
	return &opsPoll{id: id, digest: digest, end: make(chan endReason, 1)}
}

func (p *opsPoll) finish(r endReason) {
	if r == endWoken {
		p.wokenAt.CompareAndSwap(0, time.Now().UnixNano())
	}
	select {
	case p.end <- r:
	default:
	}
}

// opsEntry is one machine's channel on the shared subscription.
type opsEntry struct {
	channel     string
	polls       map[*opsPoll]struct{}
	confirmed   bool
	liveSince   time.Time
	confirmedCh chan struct{}
	// failed is set when the subscription could not be made: the entry is out of the table,
	// its confirmedCh is closed so that the holders stop waiting, and nobody joins it again.
	failed bool
	// lastWake is the hub's message count at the last `op_enqueued` of this channel.
	lastWake uint64
	// active counts the requests between Acquire and Release; the keep timer runs only at 0.
	active   int
	timer    tunnel.Timer
	timerGen uint64
}

// OpsHubOptions configure an OpsHub.
type OpsHubOptions struct {
	Redis *redis.Client
	// ChannelPrefix is Action Cable's `channel_prefix`, without the colon.
	ChannelPrefix string
	// Clock times the keep; nil is the real one.
	Clock tunnel.Clock
	// Keep is how long a subscription outlives its last poll; zero is 60 s.
	Keep time.Duration
	// SubscribeTimeout bounds the wait for a confirmation; zero is 2 s.
	SubscribeTimeout time.Duration
	// Idle is how long the connection may be quiet before it is pinged; zero is 15 s.
	Idle time.Duration
	// Retry is the step of the wait before a broken connection is tried again; zero is 1 s.
	Retry   time.Duration
	Logger  *slog.Logger
	Metrics *Metrics
}

// OpsHub owns the one Redis subscription that serves every waiting ops poll of the process.
type OpsHub struct {
	opts OpsHubOptions
	ps   *redis.PubSub
	live atomic.Bool

	// psMu orders the changes of the subscription itself, so that the expiry of an entry
	// cannot unsubscribe a channel that a new entry has just subscribed to.
	psMu    sync.Mutex
	mu      sync.Mutex
	entries map[string]*opsEntry
	seq     uint64
}

// NewOpsHub returns a hub. Run it for the subscription to work.
func NewOpsHub(opts OpsHubOptions) *OpsHub {
	if opts.Clock == nil {
		opts.Clock = tunnel.RealClock
	}
	if opts.Keep == 0 {
		opts.Keep = DefaultOpsKeep
	}
	if opts.SubscribeTimeout == 0 {
		opts.SubscribeTimeout = DefaultOpsSubscribeTimeout
	}
	if opts.Idle == 0 {
		opts.Idle = 15 * time.Second
	}
	if opts.Retry == 0 {
		opts.Retry = time.Second
	}
	if opts.Logger == nil {
		opts.Logger = slog.New(slog.NewJSONHandler(discard{}, nil))
	}
	if opts.Metrics == nil {
		opts.Metrics = NewMetrics()
	}
	return &OpsHub{opts: opts, ps: opts.Redis.Subscribe(context.Background()), entries: map[string]*opsEntry{}}
}

// Live says whether the subscriber's connection to Redis worked at its last use.
func (h *OpsHub) Live() bool { return h.live.Load() }

// ChannelFor is the Redis channel of an Action Cable channel name.
func (h *OpsHub) ChannelFor(name string) string { return NamedChannel(h.opts.ChannelPrefix, name) }

// Now is the hub's clock.
func (h *OpsHub) Now() time.Time { return h.opts.Clock.Now() }

// Mark is the count of wake messages so far: a poll that reads, and then joins a channel,
// asks Join to count the wakes that came after its mark.
func (h *OpsHub) Mark() uint64 {
	h.mu.Lock()
	defer h.mu.Unlock()
	return h.seq
}

// Subscriptions is the number of channels held.
func (h *OpsHub) Subscriptions() int {
	h.mu.Lock()
	defer h.mu.Unlock()
	return len(h.entries)
}

// Acquire takes the machine's subscription, making it if there is none, and keeps it
// until Release. liveBefore says that the subscription was confirmed and unbroken before
// readStart, so that a read made at readStart needs no second read behind it.
func (h *OpsHub) Acquire(ctx context.Context, channel string, readStart time.Time) (e *opsEntry, liveBefore bool, err error) {
	h.mu.Lock()
	if e, ok := h.entries[channel]; ok {
		live := h.take(e, readStart)
		h.mu.Unlock()
		return e, live, nil
	}
	h.mu.Unlock()

	h.psMu.Lock()
	defer h.psMu.Unlock()
	h.mu.Lock()
	if e, ok := h.entries[channel]; ok {
		live := h.take(e, readStart)
		h.mu.Unlock()
		return e, live, nil
	}
	e = &opsEntry{channel: channel, polls: map[*opsPoll]struct{}{}, confirmedCh: make(chan struct{}), active: 1}
	h.entries[channel] = e
	h.opts.Metrics.OpsSubscriptions.Set(float64(len(h.entries)))
	h.mu.Unlock()

	sctx, cancel := context.WithTimeout(ctx, h.opts.SubscribeTimeout)
	err = h.ps.Subscribe(sctx, channel)
	cancel()
	if err == nil {
		return e, false, nil
	}
	// The entry goes whoever else holds it: an entry that stayed unconfirmed would never be
	// subscribed again, and every later poll would wait out the subscribe timeout. The other
	// holders are released at once, and the next Acquire makes a new entry.
	h.mu.Lock()
	e.active--
	e.failed = true
	close(e.confirmedCh)
	if h.entries[channel] == e {
		delete(h.entries, channel)
		h.opts.Metrics.OpsSubscriptions.Set(float64(len(h.entries)))
	}
	h.mu.Unlock()
	// So that a reconnect does not subscribe to a channel nobody holds.
	uctx, ucancel := context.WithTimeout(context.Background(), h.opts.SubscribeTimeout)
	_ = h.ps.Unsubscribe(uctx, channel)
	ucancel()
	return nil, false, err
}

// take is Acquire's part for an entry that exists, under h.mu.
func (h *OpsHub) take(e *opsEntry, readStart time.Time) bool {
	e.active++
	e.timerGen++
	if e.timer != nil {
		e.timer.Stop()
		e.timer = nil
	}
	return e.confirmed && !e.liveSince.After(readStart)
}

// WaitConfirmed waits for Redis to confirm the entry's subscription, for at most the
// subscribe timeout.
func (h *OpsHub) WaitConfirmed(ctx context.Context, e *opsEntry) bool {
	h.mu.Lock()
	ok, ch := e.confirmed, e.confirmedCh
	h.mu.Unlock()
	if ok {
		return true
	}
	if h.entryFailed(e) {
		return false
	}
	t := time.NewTimer(h.opts.SubscribeTimeout)
	defer t.Stop()
	select {
	case <-ch:
		return !h.entryFailed(e)
	case <-t.C:
		return false
	case <-ctx.Done():
		return false
	}
}

func (h *OpsHub) entryFailed(e *opsEntry) bool {
	h.mu.Lock()
	defer h.mu.Unlock()
	return e.failed
}

// Join registers p as waiting on the entry. A wake that arrived after mark ends it at once.
func (h *OpsHub) Join(e *opsEntry, p *opsPoll, mark uint64) {
	h.mu.Lock()
	e.polls[p] = struct{}{}
	woken := e.lastWake > mark
	h.mu.Unlock()
	if woken {
		p.finish(endWoken)
	}
}

// Release gives the entry back; p is nil for a request that never joined. The
// subscription stays for the keep time after the last holder leaves, and each poll
// restarts that time.
func (h *OpsHub) Release(e *opsEntry, p *opsPoll) {
	h.mu.Lock()
	defer h.mu.Unlock()
	if p != nil {
		delete(e.polls, p)
	}
	e.active--
	if e.active > 0 || e.failed {
		// A failed entry is already out of the table: no keep timer for it.
		return
	}
	e.timerGen++
	gen := e.timerGen
	e.timer = h.opts.Clock.AfterFunc(h.opts.Keep, func() { h.expire(e, gen) })
}

func (h *OpsHub) expire(e *opsEntry, gen uint64) {
	h.psMu.Lock()
	defer h.psMu.Unlock()
	h.mu.Lock()
	if e.active > 0 || e.timerGen != gen || h.entries[e.channel] != e {
		h.mu.Unlock()
		return
	}
	delete(h.entries, e.channel)
	h.opts.Metrics.OpsSubscriptions.Set(float64(len(h.entries)))
	h.mu.Unlock()
	ctx, cancel := context.WithTimeout(context.Background(), h.opts.SubscribeTimeout)
	defer cancel()
	_ = h.ps.Unsubscribe(ctx, e.channel)
}

// Announce tells the machine's other waiting polls, on every pod, that a newer one has
// started. It is sent once the subscription is confirmed, and a failure to send it costs
// the older poll its wait, nothing more.
func (h *OpsHub) Announce(ctx context.Context, channel, pollID string) {
	payload, _ := json.Marshal(map[string]string{"type": opsAnnounceType, "poll_id": pollID})
	pctx, cancel := context.WithTimeout(ctx, h.opts.SubscribeTimeout)
	defer cancel()
	if err := h.opts.Redis.Publish(pctx, channel, payload).Err(); err != nil && ctx.Err() == nil {
		h.opts.Logger.Warn("announcing an ops poll failed", "error", err.Error())
	}
}

// Run reads the subscription until ctx is done. A connection that breaks ends every wait
// at once, so that each poll reads once more and no op enqueued meanwhile waits for the
// end of a wait; the next poll subscribes again.
func (h *OpsHub) Run(ctx context.Context) {
	// A read that is under way does not see ctx end: closing the connection ends it.
	stopped := make(chan struct{})
	defer close(stopped)
	go func() {
		select {
		case <-ctx.Done():
			h.ps.Close()
		case <-stopped:
		}
	}()
	defer h.ps.Close()
	defer h.setLive(false)
	if err := h.ps.Ping(ctx); err == nil {
		h.setLive(true)
	}
	failures := 0
	for ctx.Err() == nil {
		msg, err := h.ps.ReceiveTimeout(ctx, h.opts.Idle)
		if err != nil {
			if ctx.Err() != nil {
				return
			}
			if isTimeout(err) {
				// Quiet channel: a ping tells a live connection from a dead one.
				perr := h.ps.Ping(ctx)
				if perr == nil {
					h.setLive(true)
					continue
				}
				err = perr
			}
			h.broken()
			failures++
			wait := min(time.Duration(failures)*h.opts.Retry, 30*time.Second)
			h.opts.Logger.Warn("the ops subscription broke", "error", err.Error(), "retry_in", wait.String())
			if !sleep(ctx, wait) {
				return
			}
			continue
		}
		failures = 0
		h.setLive(true)
		switch m := msg.(type) {
		case *redis.Subscription:
			if m.Kind == "subscribe" {
				h.confirm(m.Channel)
			}
		case *redis.Message:
			h.dispatch(m.Channel, m.Payload)
		}
	}
}

func (h *OpsHub) setLive(v bool) {
	h.live.Store(v)
	if v {
		h.opts.Metrics.OpsSubscriberUp.Set(1)
	} else {
		h.opts.Metrics.OpsSubscriberUp.Set(0)
	}
}

func (h *OpsHub) confirm(channel string) {
	h.mu.Lock()
	defer h.mu.Unlock()
	if e, ok := h.entries[channel]; ok && !e.confirmed {
		e.confirmed = true
		e.liveSince = h.opts.Clock.Now()
		close(e.confirmedCh)
	}
}

// broken makes every subscription unconfirmed, until the connection's own resubscribing
// confirms it again, and ends every wait.
func (h *OpsHub) broken() {
	h.setLive(false)
	var polls []*opsPoll
	h.mu.Lock()
	for _, e := range h.entries {
		if e.confirmed {
			e.confirmed = false
			e.liveSince = time.Time{}
			e.confirmedCh = make(chan struct{})
		}
		for p := range e.polls {
			polls = append(polls, p)
		}
	}
	h.mu.Unlock()
	for _, p := range polls {
		p.finish(endWoken)
	}
}

// dispatch applies one message of a machine's channel. An `op_enqueued` ends every poll
// waiting on it. A `poll_waiting` ends every poll but the one that sent it. Any other
// message, readable or not, is ignored: the platform sends nothing else that a poll needs,
// and a poll that misses a wake still reads at the end of its wait.
func (h *OpsHub) dispatch(channel, payload string) {
	var msg map[string]any
	if json.Unmarshal([]byte(payload), &msg) != nil {
		return
	}
	kind, _ := msg["type"].(string)

	h.mu.Lock()
	e, ok := h.entries[channel]
	if !ok {
		h.mu.Unlock()
		return
	}
	var targets []*opsPoll
	reason := endWoken
	switch kind {
	case opsWakeType:
		h.seq++
		e.lastWake = h.seq
		for p := range e.polls {
			targets = append(targets, p)
		}
	case opsAnnounceType:
		reason = endReplaced
		from, _ := msg["poll_id"].(string)
		for p := range e.polls {
			if p.id != from {
				targets = append(targets, p)
			}
		}
	}
	h.mu.Unlock()
	for _, p := range targets {
		p.finish(reason)
	}
}
