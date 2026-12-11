package machine

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"log/slog"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/aixlehq/aixle-runner/internal/backoff"
	"github.com/aixlehq/aixle-runner/internal/credentials"
	"github.com/aixlehq/aixle-runner/internal/journal"
	"github.com/aixlehq/aixle-runner/internal/protocol"
	"github.com/aixlehq/aixle-runner/internal/tokens"
)

var now = time.Date(2026, 11, 2, 12, 0, 0, 0, time.UTC)

// gateway is a fake of the ops endpoints, following PROTOCOL.md §5.4 and §5.5: a
// poll returns the ops above `after` that have no result yet, and the first result
// of an op wins.
type gateway struct {
	mu            sync.Mutex
	ops           []protocol.Op
	results       map[int64]protocol.Result
	posts         map[int64]int
	afters        []int64
	tokens        []string
	pollErrs      []error
	heartbeats    []string
	heartbeatErrs []error
	resultErrs    []error
	inFlight      int
	maxInFlight   int
	// idle is called by a poll that has nothing to return, to end the test.
	idle func()
	// update is offered by every poll that has no ops.
	update *protocol.Update
}

func newGateway(ops ...protocol.Op) *gateway {
	return &gateway{ops: ops, results: map[int64]protocol.Result{}, posts: map[int64]int{}}
}

func (g *gateway) PollOps(_ context.Context, access string, after int64, wait time.Duration) (protocol.Poll, error) {
	g.mu.Lock()
	g.inFlight++
	if g.inFlight > g.maxInFlight {
		g.maxInFlight = g.inFlight
	}
	g.mu.Unlock()
	defer func() { g.mu.Lock(); g.inFlight--; g.mu.Unlock() }()

	g.mu.Lock()
	defer g.mu.Unlock()
	g.afters = append(g.afters, after)
	g.tokens = append(g.tokens, access)
	if len(g.pollErrs) > 0 {
		err := g.pollErrs[0]
		g.pollErrs = g.pollErrs[1:]
		return protocol.Poll{}, err
	}
	var out []protocol.Op
	for _, op := range g.ops {
		if _, done := g.results[op.ID]; op.Sequence > after && !done {
			out = append(out, op)
		}
	}
	poll := protocol.Poll{Ops: out}
	if len(out) == 0 {
		poll.Update = g.update
		if g.idle != nil {
			g.idle()
		}
	}
	return poll, nil
}

func (g *gateway) PostResult(_ context.Context, access string, id int64, r protocol.Result) (protocol.ResultState, error) {
	g.mu.Lock()
	defer g.mu.Unlock()
	g.posts[id]++
	if len(g.resultErrs) > 0 {
		err := g.resultErrs[0]
		g.resultErrs = g.resultErrs[1:]
		if err != nil {
			return protocol.ResultState{}, err
		}
	}
	if _, ok := g.results[id]; !ok {
		g.results[id] = r
	}
	return protocol.ResultState{ID: id, State: "completed"}, nil
}

func (g *gateway) Heartbeat(_ context.Context, access string) error {
	g.mu.Lock()
	defer g.mu.Unlock()
	g.heartbeats = append(g.heartbeats, access)
	if len(g.heartbeatErrs) > 0 {
		err := g.heartbeatErrs[0]
		g.heartbeatErrs = g.heartbeatErrs[1:]
		return err
	}
	return nil
}

type memStore struct{ saved []credentials.Credentials }

func (s *memStore) Save(c credentials.Credentials) error { s.saved = append(s.saved, c); return nil }
func (s *memStore) Delete() error                        { return nil }

type refresher struct{ n int }

func (r *refresher) Refresh(_ context.Context, _ string) (protocol.TokenPair, error) {
	r.n++
	return protocol.TokenPair{
		AccessToken: "aracc_rotated", AccessTokenExpiresAt: now.Add(time.Hour),
		RefreshToken: "arref_rotated", RefreshTokenExpiresAt: now.Add(720 * time.Hour),
	}, nil
}

type harness struct {
	t       *testing.T
	dir     string
	gw      *gateway
	journal *journal.Journal
	loop    *Loop
	ran     map[int64]int
	sleeps  []time.Duration
	logs    *bytes.Buffer
	store   *memStore
	refresh *refresher
}

func newHarness(t *testing.T, dir string, gw *gateway) *harness {
	t.Helper()
	j, err := journal.Open(dir, func() time.Time { return now })
	if err != nil {
		t.Fatal(err)
	}
	h := &harness{t: t, dir: dir, gw: gw, journal: j, ran: map[int64]int{}, logs: &bytes.Buffer{}, store: &memStore{}, refresh: &refresher{}}
	source := tokens.NewSource(h.store, h.refresh, credentials.Credentials{
		URL: "https://flow.aixle.com",
		TokenPair: protocol.TokenPair{
			AccessToken: "aracc_first", AccessTokenExpiresAt: now.Add(time.Hour),
			RefreshToken: "arref_first", RefreshTokenExpiresAt: now.Add(720 * time.Hour),
		},
	})
	source.SetClock(func() time.Time { return now })
	b := backoff.New(time.Second, time.Minute)
	b.Rand = func() float64 { return 0 }
	h.loop = &Loop{
		Gateway: gw,
		Tokens:  source,
		Journal: j,
		Handlers: map[string]Handler{
			"env.scrub": func(_ context.Context, _ *int64, payload json.RawMessage) protocol.Result {
				var p struct {
					ID int64 `json:"id"`
				}
				_ = json.Unmarshal(payload, &p)
				h.ran[p.ID]++
				return protocol.Result{Status: protocol.StatusOK, Data: map[string]any{"outputs_emptied": true}}
			},
		},
		Logger:  slog.New(slog.NewTextHandler(h.logs, &slog.HandlerOptions{Level: slog.LevelDebug})),
		Backoff: b,
		Wait:    time.Millisecond,
		Now:     func() time.Time { return now },
		Sleep: func(_ context.Context, d time.Duration) error {
			h.sleeps = append(h.sleeps, d)
			return nil
		},
	}
	return h
}

// run runs the loop until the gateway has nothing left to return.
func (h *harness) run() error {
	h.t.Helper()
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	h.gw.idle = cancel
	err := h.loop.Run(ctx)
	if errors.Is(ctx.Err(), context.DeadlineExceeded) {
		h.t.Fatal("the loop did not settle")
	}
	return err
}

func envOp(id, seq int64) protocol.Op {
	payload, _ := json.Marshal(map[string]any{"id": id})
	return protocol.Op{ID: id, Sequence: seq, Op: "env.scrub", DeadlineAt: now.Add(5 * time.Minute), Payload: payload}
}

func refusal(e protocol.Endpoint, status int, code string) error {
	return &protocol.Refusal{Endpoint: e, Status: status, Code: code, Message: "m"}
}

func TestRunsAnOpOncePostsItsResultAndMovesAfter(t *testing.T) {
	h := newHarness(t, t.TempDir(), newGateway(envOp(1031, 7), envOp(1032, 8)))
	if err := h.run(); err != nil {
		t.Fatal(err)
	}
	if h.ran[1031] != 1 || h.ran[1032] != 1 {
		t.Fatalf("ran %v", h.ran)
	}
	if h.gw.posts[1031] != 1 || h.gw.results[1031].Status != protocol.StatusOK {
		t.Fatalf("posts %v results %v", h.gw.posts, h.gw.results)
	}
	if got := h.gw.afters; len(got) != 2 || got[0] != 0 || got[1] != 8 {
		t.Fatalf("polled with after %v", got)
	}
	if h.journal.After() != 8 {
		t.Fatalf("journal after %d", h.journal.After())
	}
	if h.gw.maxInFlight != 1 {
		t.Fatalf("%d polls were outstanding at once", h.gw.maxInFlight)
	}
}

func TestTheResultIsJournalledBeforeItIsPosted(t *testing.T) {
	gw := newGateway(envOp(1, 1))
	h := newHarness(t, t.TempDir(), gw)
	var journalled bool
	gw.resultErrs = []error{nil}
	inner := h.loop.Gateway
	h.loop.Gateway = postHook{Gateway: inner, before: func(id int64) {
		e, ok := h.journal.Lookup(id)
		journalled = ok && e.Result != nil
	}}
	if err := h.run(); err != nil {
		t.Fatal(err)
	}
	if !journalled {
		t.Fatal("the result was posted before it was journalled")
	}
}

type postHook struct {
	Gateway
	before func(id int64)
}

func (p postHook) PostResult(ctx context.Context, access string, id int64, r protocol.Result) (protocol.ResultState, error) {
	p.before(id)
	return p.Gateway.PostResult(ctx, access, id, r)
}

func TestARestartDoesNotRunAnOpAgain(t *testing.T) {
	dir := t.TempDir()
	gw := newGateway(envOp(1, 1))
	first := newHarness(t, dir, gw)
	// The result never arrives, and the runner is stopped while it retries.
	ctx, cancel := context.WithCancel(context.Background())
	gw.resultErrs = []error{&protocol.NetworkError{Endpoint: protocol.EndpointResult, Err: errors.New("connection reset")}}
	first.loop.Sleep = func(context.Context, time.Duration) error { cancel(); return context.Canceled }
	if err := first.loop.Run(ctx); err != nil {
		t.Fatal(err)
	}
	if first.ran[1] != 1 || len(gw.results) != 0 {
		t.Fatalf("ran %v, results %v", first.ran, gw.results)
	}

	// The restarted runner gets the op again and answers it from the journal.
	second := newHarness(t, dir, gw)
	if err := second.run(); err != nil {
		t.Fatal(err)
	}
	if second.ran[1] != 0 {
		t.Fatal("the op ran again after the restart")
	}
	if gw.results[1].Status != protocol.StatusOK || gw.results[1].Data["outputs_emptied"] != true {
		t.Fatalf("posted %#v", gw.results[1])
	}

	// A third start resumes from the persisted `after`.
	third := newHarness(t, dir, gw)
	if err := third.run(); err != nil {
		t.Fatal(err)
	}
	if got := gw.afters[len(gw.afters)-1]; got != 1 {
		t.Fatalf("resumed with after=%d", got)
	}
}

func TestAnOpInterruptedByARestartIsNotRunAgain(t *testing.T) {
	dir := t.TempDir()
	op := envOp(5, 3)
	j, _ := journal.Open(dir, func() time.Time { return now })
	if err := j.Begin(op); err != nil {
		t.Fatal(err)
	}

	h := newHarness(t, dir, newGateway(op))
	if err := h.run(); err != nil {
		t.Fatal(err)
	}
	r := h.gw.results[5]
	if h.ran[5] != 0 || r.Status != protocol.StatusError || r.Error.Class != ClassInterrupted {
		t.Fatalf("ran %d, posted %#v", h.ran[5], r)
	}
}

func TestAGracefulStopDuringAnOpIsAnsweredAsInterrupted(t *testing.T) {
	dir := t.TempDir()
	gw := newGateway(envOp(5, 3))
	first := newHarness(t, dir, gw)
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	// The handler runs until the runner is stopped, as a long op does on SIGTERM, and
	// then fails because of the cancellation.
	first.loop.Handlers["env.scrub"] = func(ctx context.Context, _ *int64, _ json.RawMessage) protocol.Result {
		cancel()
		<-ctx.Done()
		return protocol.ErrorResult("scrub_failed", "scrubbing failed: "+ctx.Err().Error())
	}
	if err := first.loop.Run(ctx); err != nil {
		t.Fatal(err)
	}
	if len(gw.results) != 0 {
		t.Fatalf("posted %#v while stopping", gw.results)
	}
	if e, ok := first.journal.Lookup(5); !ok || e.Result != nil {
		t.Fatalf("journalled %#v", e)
	}

	second := newHarness(t, dir, gw)
	if err := second.run(); err != nil {
		t.Fatal(err)
	}
	r := gw.results[5]
	if second.ran[5] != 0 || gw.posts[5] != 1 || r.Status != protocol.StatusError || r.Error.Class != ClassInterrupted {
		t.Fatalf("ran %d, posts %d, posted %#v", second.ran[5], gw.posts[5], r)
	}
}

func TestAnOpPastItsDeadlineIsExpiredNotRun(t *testing.T) {
	op := envOp(9, 1)
	op.DeadlineAt = now.Add(-time.Second)
	h := newHarness(t, t.TempDir(), newGateway(op))
	if err := h.run(); err != nil {
		t.Fatal(err)
	}
	if h.ran[9] != 0 || h.gw.results[9].Status != protocol.StatusExpired || h.gw.results[9].Error != nil {
		t.Fatalf("ran %d, posted %#v", h.ran[9], h.gw.results[9])
	}
}

func TestAnOpThisVersionDoesNotImplementAnswersAStableClass(t *testing.T) {
	// `session.start` is reserved in protocol 1 and has no handler (PROTOCOL.md §6).
	op := protocol.Op{ID: 3, Sequence: 1, Op: "session.start", DeadlineAt: now.Add(time.Minute), Payload: json.RawMessage(`{}`)}
	h := newHarness(t, t.TempDir(), newGateway(op))
	if err := h.run(); err != nil {
		t.Fatal(err)
	}
	r := h.gw.results[3]
	if r.Status != protocol.StatusError || r.Error.Class != ClassUnsupportedOp || !strings.Contains(r.Error.Message, "session.start") {
		t.Fatalf("posted %#v", r)
	}
}

func TestANotFoundResultIsDropped(t *testing.T) {
	gw := newGateway(envOp(1, 1), envOp(2, 2))
	gw.resultErrs = []error{refusal(protocol.EndpointResult, 404, "not_found")}
	h := newHarness(t, t.TempDir(), gw)
	if err := h.run(); err != nil {
		t.Fatal(err)
	}
	if gw.posts[1] != 1 || len(h.sleeps) != 0 {
		t.Fatalf("the dropped result was sent %d times", gw.posts[1])
	}
	if h.ran[2] != 1 || h.journal.After() != 2 {
		t.Fatalf("ran %v, after %d", h.ran, h.journal.After())
	}
}

func TestARefusedResultIsNotResent(t *testing.T) {
	for _, err := range []error{
		refusal(protocol.EndpointResult, 422, "invalid_result"),
		refusal(protocol.EndpointResult, 413, ""),
	} {
		gw := newGateway(envOp(1, 1))
		gw.resultErrs = []error{err}
		h := newHarness(t, t.TempDir(), gw)
		if err := h.run(); err != nil {
			t.Fatal(err)
		}
		if gw.posts[1] != 1 || len(h.sleeps) != 0 {
			t.Fatalf("%v: sent %d times, slept %v", err, gw.posts[1], h.sleeps)
		}
		if !strings.Contains(h.logs.String(), "bug in aixle-runner") {
			t.Fatalf("%v was not reported: %s", err, h.logs)
		}
	}
}

func TestResultsAreRetriedUntilAccepted(t *testing.T) {
	gw := newGateway(envOp(1, 1))
	gw.resultErrs = []error{
		refusal(protocol.EndpointResult, 429, ""),
		refusal(protocol.EndpointResult, 503, ""),
		&protocol.NetworkError{Endpoint: protocol.EndpointResult, Err: errors.New("timeout")},
	}
	h := newHarness(t, t.TempDir(), gw)
	if err := h.run(); err != nil {
		t.Fatal(err)
	}
	if gw.posts[1] != 4 || gw.results[1].Status != protocol.StatusOK || h.ran[1] != 1 {
		t.Fatalf("posts %d, result %#v, ran %d", gw.posts[1], gw.results[1], h.ran[1])
	}
	if len(h.sleeps) != 3 || !(h.sleeps[0] < h.sleeps[1] && h.sleeps[1] < h.sleeps[2]) {
		t.Fatalf("slept %v", h.sleeps)
	}
}

func TestDisabledRunnersBackOffAndKeepTheCredentials(t *testing.T) {
	gw := newGateway(envOp(1, 1))
	gw.pollErrs = []error{
		refusal(protocol.EndpointOps, 403, "runners_disabled"),
		refusal(protocol.EndpointOps, 403, "runners_disabled"),
	}
	h := newHarness(t, t.TempDir(), gw)
	if err := h.run(); err != nil {
		t.Fatal(err)
	}
	if len(h.sleeps) != 2 || h.ran[1] != 1 {
		t.Fatalf("slept %v, ran %v", h.sleeps, h.ran)
	}
	for _, tok := range gw.tokens {
		if tok != "aracc_first" {
			t.Fatalf("the credentials changed: %v", gw.tokens)
		}
	}
}

func TestAnAccessInvalidTokenRefreshesAndRetries(t *testing.T) {
	gw := newGateway(envOp(1, 1))
	gw.pollErrs = []error{refusal(protocol.EndpointOps, 401, "invalid_token")}
	h := newHarness(t, t.TempDir(), gw)
	if err := h.run(); err != nil {
		t.Fatal(err)
	}
	if h.refresh.n != 1 || len(h.store.saved) != 1 || gw.tokens[1] != "aracc_rotated" || len(h.sleeps) != 0 {
		t.Fatalf("refreshes %d, saved %d, tokens %v, slept %v", h.refresh.n, len(h.store.saved), gw.tokens, h.sleeps)
	}
}

func TestRefusalsThatNeedAnOperatorStopTheLoop(t *testing.T) {
	for _, tc := range []struct {
		err  error
		want protocol.Action
	}{
		{refusal(protocol.EndpointOps, 401, "runner_revoked"), protocol.ActionRevoked},
		{refusal(protocol.EndpointOps, 400, "unsupported_protocol"), protocol.ActionUpdate},
	} {
		gw := newGateway()
		gw.pollErrs = []error{tc.err}
		h := newHarness(t, t.TempDir(), gw)
		err := h.run()
		if stop, ok := tokens.AsStop(err); !ok || stop.Action != tc.want {
			t.Errorf("%v: got %v", tc.err, err)
		}
	}
}

// The relay answers an ops poll `502 upstream_unavailable` when the gateway does not answer and
// `503 unavailable` when it is draining or full (runner-relay.md §10.2.2): both are the
// platform being briefly away, not a bug in the runner.
func TestAPollRefusedWith502Or503BacksOffAndIsNotABug(t *testing.T) {
	for _, tc := range []struct {
		status int
		code   string
	}{{502, "upstream_unavailable"}, {503, "unavailable"}} {
		if got := protocol.Classify(refusal(protocol.EndpointOps, tc.status, tc.code)); got != protocol.ActionBackoff {
			t.Errorf("%d %s is classed %v, not a backoff", tc.status, tc.code, got)
		}

		gw := newGateway(envOp(1, 1))
		gw.pollErrs = []error{refusal(protocol.EndpointOps, tc.status, tc.code), refusal(protocol.EndpointOps, tc.status, tc.code)}
		h := newHarness(t, t.TempDir(), gw)
		if err := h.run(); err != nil {
			t.Fatalf("%d: %v", tc.status, err)
		}
		if len(h.sleeps) != 2 || h.ran[1] != 1 {
			t.Errorf("%d: slept %v, ran %v", tc.status, h.sleeps, h.ran)
		}
		if strings.Contains(h.logs.String(), "bug in aixle-runner") {
			t.Errorf("%d was reported as a bug: %s", tc.status, h.logs)
		}
	}
}

func TestARefusedPollStopsAsABug(t *testing.T) {
	gw := newGateway()
	gw.pollErrs = []error{refusal(protocol.EndpointOps, 400, "invalid_request")}
	h := newHarness(t, t.TempDir(), gw)
	err := h.run()
	if err == nil || !strings.Contains(err.Error(), "bug in aixle-runner") {
		t.Fatalf("got %v", err)
	}
}

func TestNoTokenReachesTheLog(t *testing.T) {
	gw := newGateway(envOp(1, 1))
	gw.pollErrs = []error{refusal(protocol.EndpointOps, 401, "invalid_token"), refusal(protocol.EndpointOps, 403, "runners_disabled")}
	gw.resultErrs = []error{&protocol.NetworkError{Endpoint: protocol.EndpointResult, Err: errors.New("reset")}}
	h := newHarness(t, t.TempDir(), gw)
	if err := h.run(); err != nil {
		t.Fatal(err)
	}
	if h.logs.Len() == 0 {
		t.Fatal("nothing was logged")
	}
	for _, prefix := range []string{"aracc_", "arref_", "arreg_"} {
		if strings.Contains(h.logs.String(), prefix) {
			t.Fatalf("the log carries a token:\n%s", h.logs)
		}
	}
}

// updater records the updates the loop offers it.
type updater struct {
	offers  []protocol.Update
	ranThen []int
	apply   bool
	h       *harness
	cancel  context.CancelFunc
}

func (u *updater) Apply(_ context.Context, offer protocol.Update) bool {
	u.offers = append(u.offers, offer)
	u.ranThen = append(u.ranThen, len(u.h.ran))
	if !u.apply && len(u.offers) == 2 && u.cancel != nil {
		u.cancel()
	}
	return u.apply
}

var offer = protocol.Update{Version: "1.5.0", SHA256: "ab"}

func TestAnUpdateThatReplacedTheBinaryEndsTheLoop(t *testing.T) {
	gw := newGateway()
	gw.update = &offer
	h := newHarness(t, t.TempDir(), gw)
	u := &updater{apply: true, h: h}
	h.loop.Updater = u

	err := h.loop.Run(context.Background())
	if !errors.Is(err, ErrUpdated) {
		t.Fatalf("got %v", err)
	}
	if len(u.offers) != 1 || u.offers[0] != offer {
		t.Fatalf("offers %v", u.offers)
	}
}

func TestAnUpdateNotTakenKeepsThePollGoing(t *testing.T) {
	gw := newGateway()
	gw.update = &offer
	h := newHarness(t, t.TempDir(), gw)
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	u := &updater{h: h, cancel: cancel}
	h.loop.Updater = u

	if err := h.loop.Run(ctx); err != nil {
		t.Fatal(err)
	}
	if len(u.offers) != 2 {
		t.Fatalf("offered %d times, want 2", len(u.offers))
	}
}

func TestAnUpdateIsOfferedOnlyOnceTheOpsAreDone(t *testing.T) {
	gw := newGateway(envOp(1, 1), envOp(2, 2))
	gw.update = &offer
	h := newHarness(t, t.TempDir(), gw)
	u := &updater{apply: true, h: h}
	h.loop.Updater = u

	if err := h.loop.Run(context.Background()); !errors.Is(err, ErrUpdated) {
		t.Fatalf("got %v", err)
	}
	// The gateway offers an update only with no ops, and both ops ran before it.
	if len(u.ranThen) != 1 || u.ranThen[0] != 2 || gw.posts[1] != 1 || gw.posts[2] != 1 {
		t.Fatalf("offered after %v ops, posts %v", u.ranThen, gw.posts)
	}
}

func TestSendsHeartbeatsWhileAnOpRunsAndNoneBetweenOps(t *testing.T) {
	gw := newGateway(envOp(1, 1))
	h := newHarness(t, t.TempDir(), gw)
	h.loop.HeartbeatEvery = 5 * time.Millisecond
	h.loop.Handlers["env.scrub"] = func(ctx context.Context, _ *int64, _ json.RawMessage) protocol.Result {
		deadline := time.Now().Add(3 * time.Second)
		for time.Now().Before(deadline) {
			gw.mu.Lock()
			n := len(gw.heartbeats)
			gw.mu.Unlock()
			if n >= 2 {
				return protocol.Result{Status: protocol.StatusOK}
			}
			time.Sleep(time.Millisecond)
		}
		return protocol.ErrorResult("test", "no heartbeat while the op ran")
	}
	if err := h.run(); err != nil {
		t.Fatal(err)
	}
	gw.mu.Lock()
	defer gw.mu.Unlock()
	if r := gw.results[1]; r.Status != protocol.StatusOK {
		t.Fatalf("the op got no heartbeat while it ran: %+v", r)
	}
	for _, access := range gw.heartbeats {
		if access != "aracc_first" {
			t.Fatalf("a heartbeat carried %q, not the access token", access)
		}
	}
}

func TestSendsNoHeartbeatBeforeTheIntervalHasPassed(t *testing.T) {
	gw := newGateway(envOp(1, 1))
	h := newHarness(t, t.TempDir(), gw)
	if err := h.run(); err != nil {
		t.Fatal(err)
	}
	if len(gw.heartbeats) != 0 {
		t.Fatalf("an op that ended at once sent %d heartbeats", len(gw.heartbeats))
	}
}

func TestATerminalHeartbeatRefusalCancelsTheOpAndStopsTheLoop(t *testing.T) {
	gw := newGateway(envOp(1, 1))
	gw.heartbeatErrs = []error{refusal(protocol.EndpointHeartbeat, 401, "runner_revoked")}
	h := newHarness(t, t.TempDir(), gw)
	h.loop.HeartbeatEvery = 5 * time.Millisecond
	cancelled := make(chan struct{})
	h.loop.Handlers["env.scrub"] = func(ctx context.Context, _ *int64, _ json.RawMessage) protocol.Result {
		select {
		case <-ctx.Done():
			close(cancelled)
			return protocol.ErrorResult("scrub_failed", "cut short: "+ctx.Err().Error())
		case <-time.After(3 * time.Second):
			return protocol.Result{Status: protocol.StatusOK}
		}
	}
	err := h.run()
	if stop, ok := tokens.AsStop(err); !ok || stop.Action != protocol.ActionRevoked {
		t.Fatalf("got %v", err)
	}
	select {
	case <-cancelled:
	default:
		t.Fatal("the handler was not cancelled")
	}
	gw.mu.Lock()
	defer gw.mu.Unlock()
	if len(gw.results) != 0 {
		t.Fatalf("posted %#v after the refusal", gw.results)
	}
	if e, ok := h.journal.Lookup(1); !ok || e.Result != nil {
		t.Fatalf("journalled %#v", e)
	}
}

func TestATransientHeartbeatFailureIsOnlyLogged(t *testing.T) {
	gw := newGateway(envOp(1, 1))
	gw.heartbeatErrs = []error{refusal(protocol.EndpointHeartbeat, 503, "")}
	h := newHarness(t, t.TempDir(), gw)
	h.loop.HeartbeatEvery = 5 * time.Millisecond
	h.loop.Handlers["env.scrub"] = func(ctx context.Context, _ *int64, _ json.RawMessage) protocol.Result {
		deadline := time.Now().Add(3 * time.Second)
		for time.Now().Before(deadline) {
			gw.mu.Lock()
			n := len(gw.heartbeats)
			gw.mu.Unlock()
			if n >= 2 {
				return protocol.Result{Status: protocol.StatusOK}
			}
			time.Sleep(time.Millisecond)
		}
		return protocol.ErrorResult("test", "heartbeats stopped after a failure")
	}
	if err := h.run(); err != nil {
		t.Fatal(err)
	}
	if r := gw.results[1]; r.Status != protocol.StatusOK {
		t.Fatalf("got %+v", r)
	}
}

func TestHeartbeatsContinueWhileTheResultIsRetriedAndStopAfter(t *testing.T) {
	gw := newGateway(envOp(1, 1))
	gw.resultErrs = []error{refusal(protocol.EndpointResult, 503, ""), refusal(protocol.EndpointResult, 503, "")}
	h := newHarness(t, t.TempDir(), gw)
	h.loop.HeartbeatEvery = 5 * time.Millisecond
	// Each failed post waits until two more heartbeats have been sent, so the retries
	// span several heartbeat intervals.
	var seen []int
	h.loop.Sleep = func(ctx context.Context, _ time.Duration) error {
		gw.mu.Lock()
		target := len(gw.heartbeats) + 2
		seen = append(seen, len(gw.heartbeats))
		gw.mu.Unlock()
		deadline := time.Now().Add(3 * time.Second)
		for time.Now().Before(deadline) {
			gw.mu.Lock()
			n := len(gw.heartbeats)
			gw.mu.Unlock()
			if n >= target {
				return nil
			}
			time.Sleep(time.Millisecond)
		}
		return errors.New("no heartbeat during the result retries")
	}
	if err := h.run(); err != nil {
		t.Fatal(err)
	}
	gw.mu.Lock()
	after := len(gw.heartbeats)
	gw.mu.Unlock()
	if gw.posts[1] != 3 || gw.results[1].Status != protocol.StatusOK || len(seen) != 2 {
		t.Fatalf("posts %d, result %#v, retries %v", gw.posts[1], gw.results[1], seen)
	}
	if after < seen[0]+4 {
		t.Fatalf("%d heartbeats by the end, %v at the retries", after, seen)
	}
	time.Sleep(30 * time.Millisecond)
	gw.mu.Lock()
	defer gw.mu.Unlock()
	if len(gw.heartbeats) != after {
		t.Fatalf("heartbeats went on after the result was accepted: %d, then %d", after, len(gw.heartbeats))
	}
}
