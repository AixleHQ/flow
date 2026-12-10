package relay

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"log/slog"
	"net"
	"net/http"
	"net/http/httptest"
	"runtime"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/alicebob/miniredis/v2"
	"github.com/prometheus/client_golang/prometheus/testutil"
	"github.com/redis/go-redis/v9"

	"github.com/aixlehq/aixle-runner-relay/internal/config"
	"github.com/aixlehq/aixle-runner-relay/internal/rails"
	"github.com/aixlehq/aixle-runner/protocol/tunnel"
)

const (
	opsPrefix  = "aixle_test"
	opsChannel = opsPrefix + ":runner_env_7"
	opsToken   = "aracc_machine_one"
)

// fakeOps is the gateway's short read: it answers by the number of the read.
type fakeOps struct {
	mu     sync.Mutex
	reads  []rails.OpsRequest
	answer func(n int, in rails.OpsRequest) (rails.OpsAnswer, error)
}

func (f *fakeOps) ReadOps(_ context.Context, in rails.OpsRequest) (rails.OpsAnswer, error) {
	f.mu.Lock()
	f.reads = append(f.reads, in)
	n := len(f.reads)
	f.mu.Unlock()
	return f.answer(n, in)
}

// script replaces the answers and forgets the reads so far, so that a test can count from a point.
func (f *fakeOps) script(answer func(int, rails.OpsRequest) (rails.OpsAnswer, error)) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.answer = answer
	f.reads = nil
}

func (f *fakeOps) count() int {
	f.mu.Lock()
	defer f.mu.Unlock()
	return len(f.reads)
}

func (f *fakeOps) read(i int) rails.OpsRequest {
	f.mu.Lock()
	defer f.mu.Unlock()
	return f.reads[i]
}

func answer(status int, body string, wake string) rails.OpsAnswer {
	return rails.OpsAnswer{Status: status, Body: []byte(body), Wake: wake, Header: http.Header{
		"Content-Type": {"application/json"}, "Cache-Control": {"no-store"},
	}}
}

// idle is the answer of a read with nothing to return: `wait=0`, no ops, no update.
func idle() rails.OpsAnswer { return answer(200, `{"ops":[]}`, "runner_env_7") }

func withOps() rails.OpsAnswer {
	return answer(200, `{"ops":[{"id":1,"sequence":1,"op":"exec"}]}`, "")
}

// statelessOptions is what the `stateless` role is given: no ticket key, registry entries or
// Rails client.
func statelessOptions(hub *OpsHub, reader OpsReader, metrics *Metrics, logger *slog.Logger) Options {
	return Options{Role: config.RoleStateless, OpsReader: reader, OpsHub: hub, Metrics: metrics, Logger: logger}
}

type opsHarness struct {
	t       *testing.T
	redis   *miniredis.Miniredis
	rdb     *redis.Client
	hub     *OpsHub
	server  *Server
	http    *httptest.Server
	fake    *fakeOps
	clock   *tunnel.FakeClock
	metrics *Metrics
	logs    *syncBuffer
	cancel  context.CancelFunc
	done    chan struct{}
}

func newOpsHarness(t *testing.T, answer func(int, rails.OpsRequest) (rails.OpsAnswer, error), mutate func(*Options)) *opsHarness {
	t.Helper()
	return newOpsHarnessOn(t, miniredis.RunT(t), answer, mutate)
}

func newOpsHarnessOn(t *testing.T, mr *miniredis.Miniredis, answer func(int, rails.OpsRequest) (rails.OpsAnswer, error), mutate func(*Options)) *opsHarness {
	t.Helper()
	h := &opsHarness{t: t, redis: mr, metrics: NewMetrics(), logs: &syncBuffer{}, clock: tunnel.NewFakeClock(), done: make(chan struct{})}
	h.fake = &fakeOps{answer: answer}
	h.rdb = redis.NewClient(&redis.Options{Addr: mr.Addr(), MaxRetries: -1})
	logger := slog.New(slog.NewJSONHandler(h.logs, &slog.HandlerOptions{Level: slog.LevelDebug}))
	h.hub = NewOpsHub(OpsHubOptions{
		Redis: h.rdb, ChannelPrefix: opsPrefix, Clock: h.clock, Retry: 10 * time.Millisecond, Logger: logger, Metrics: h.metrics,
	})
	opts := statelessOptions(h.hub, h.fake, h.metrics, logger)
	if mutate != nil {
		mutate(&opts)
	}
	h.server = New(opts)
	h.http = httptest.NewServer(h.server.Handler())
	ctx, cancel := context.WithCancel(context.Background())
	h.cancel = cancel
	go func() { h.hub.Run(ctx); close(h.done) }()
	t.Cleanup(h.close)
	return h
}

func (h *opsHarness) close() {
	h.server.Drain()
	h.http.CloseClientConnections()
	h.http.Close()
	h.cancel()
	<-h.done
	h.rdb.Close()
}

type opsResult struct {
	status int
	body   string
	header http.Header
	err    error
}

// poll sends a runner's ops request and returns the channel its answer arrives on.
func (h *opsHarness) poll(token, query string) (<-chan opsResult, context.CancelFunc) {
	ctx, cancel := context.WithCancel(context.Background())
	out := make(chan opsResult, 1)
	go func() {
		req, _ := http.NewRequestWithContext(ctx, http.MethodGet, h.http.URL+OpsPath+"?"+query, nil)
		req.Header.Set("Authorization", "Bearer "+token)
		req.Header.Set("X-Aixle-Runner-Protocol", "1")
		resp, err := http.DefaultTransport.RoundTrip(req)
		if err != nil {
			out <- opsResult{err: err}
			return
		}
		defer resp.Body.Close()
		body, _ := io.ReadAll(resp.Body)
		out <- opsResult{status: resp.StatusCode, body: string(body), header: resp.Header}
	}()
	t := h.t
	t.Cleanup(cancel)
	return out, cancel
}

func (h *opsHarness) await(ch <-chan opsResult) opsResult {
	h.t.Helper()
	select {
	case r := <-ch:
		if r.err != nil {
			h.t.Fatalf("request failed: %v", r.err)
		}
		return r
	case <-time.After(5 * time.Second):
		h.t.Fatal("no answer")
		return opsResult{}
	}
}

func (h *opsHarness) noAnswer(ch <-chan opsResult, d time.Duration) {
	h.t.Helper()
	select {
	case r := <-ch:
		h.t.Fatalf("answered early: %+v", r)
	case <-time.After(d):
	}
}

// waiting blocks until n polls hold their wait: past their reads, subscribed and announced.
func (h *opsHarness) waiting(n int) {
	h.t.Helper()
	eventually(h.t, "the polls to wait", func() bool {
		return testutil.ToFloat64(h.metrics.OpsWaiting) == float64(n) && h.awaitTimers() >= n
	})
}

// awaitTimers counts the wait timers: every pending timer that is not a kept subscription's.
func (h *opsHarness) awaitTimers() int {
	return h.clock.Pending() - h.kept()
}

func (h *opsHarness) kept() int {
	h.hub.mu.Lock()
	defer h.hub.mu.Unlock()
	n := 0
	for _, e := range h.hub.entries {
		if e.timer != nil {
			n++
		}
	}
	return n
}

func (h *opsHarness) wake() {
	h.t.Helper()
	h.publish(`{"type":"op_enqueued","sequence":1}`)
}

func (h *opsHarness) publish(payload string) {
	h.t.Helper()
	if n := h.redis.Publish(opsChannel, payload); n < 1 {
		h.t.Fatalf("%d subscribers got %s", n, payload)
	}
}

func (h *opsHarness) result(name string) float64 {
	return testutil.ToFloat64(h.metrics.OpsRequests.WithLabelValues(name))
}

// scripted answers the first reads in order, and the last one for every later read.
func scripted(answers ...rails.OpsAnswer) func(int, rails.OpsRequest) (rails.OpsAnswer, error) {
	return func(n int, _ rails.OpsRequest) (rails.OpsAnswer, error) {
		return answers[min(n, len(answers))-1], nil
	}
}

func TestParseOpsQuery(t *testing.T) {
	for _, tc := range []struct {
		raw     string
		hold    bool
		wait    time.Duration
		forward string
	}{
		{"", true, 25 * time.Second, "wait=0"},
		{"after=5&wait=10", true, 10 * time.Second, "after=5&wait=0"},
		{"after=3", true, 25 * time.Second, "after=3&wait=0"},
		{"wait=99", true, 25 * time.Second, "wait=0"},
		{"wait=025", true, 25 * time.Second, "wait=0"},
		{"wait=99999999999999999999999", true, 25 * time.Second, "wait=0"},
		{"wait=0", false, 0, "wait=0"},
		{"after=1&wait=000", false, 0, "after=1&wait=000"},
		{"wait=soon", false, 0, "wait=soon"},
		{"wait=-1", false, 0, "wait=-1"},
		{"wait=%2B5", true, 5 * time.Second, "wait=0"},
		{"wait=2_5", true, 25 * time.Second, "wait=0"},
		{"wait=%205%20", true, 5 * time.Second, "wait=0"},
		{"wait=1_", false, 0, "wait=1_"},
		{"wait=-0", false, 0, "wait=-0"},
		{"after=x&wait=5", false, 0, "after=x&wait=5"},
		{"after=9223372036854775808&wait=5", false, 0, "after=9223372036854775808&wait=5"},
		{"after=9223372036854775807&wait=5", true, 5 * time.Second, "after=9223372036854775807&wait=0"},
		{"wait[]=5", false, 0, "wait[]=5"},
		// The platform ignores another key, and reads the last of a repeated one.
		{"wait=25&x=1", true, 25 * time.Second, "wait=0"},
		{"wait=5&other=1", true, 5 * time.Second, "wait=0"},
		{"wait=5&wait=6", true, 6 * time.Second, "wait=0"},
		{"wait=0&wait=6", true, 6 * time.Second, "wait=0"},
		{"wait=6&wait=0", false, 0, "wait=6&wait=0"},
		{"wait=6&wait=x", false, 0, "wait=6&wait=x"},
		{"after=1&after=2&wait=5", true, 5 * time.Second, "after=2&wait=0"},
		{"wait=5&%zz", false, 0, "wait=5&%zz"},
	} {
		got := parseOpsQuery(tc.raw)
		if got.hold != tc.hold || got.wait != tc.wait || got.forward != tc.forward {
			t.Errorf("%q: got %+v, want hold=%v wait=%v forward=%q", tc.raw, got, tc.hold, tc.wait, tc.forward)
		}
	}
}

func TestAnAnswerThatIsNotAnIdleOneIsPassedOnAtOnce(t *testing.T) {
	update := answer(200, `{"ops":[],"update":{"version":"1.5.0","sha256":"ab"}}`, "")
	refusal := func(status int, code string) rails.OpsAnswer {
		a := answer(status, `{"error":"`+code+`"}`, "")
		a.Header.Set("X-Aixle-Runner-Refusal", code)
		return a
	}
	throttled := rails.OpsAnswer{Status: 429, Body: []byte("Retry later\n"), Header: http.Header{"Content-Type": {"text/plain; charset=utf-8"}}}

	for name, in := range map[string]rails.OpsAnswer{
		"ops": withOps(), "an update": update, "invalid_token": refusal(401, "invalid_token"),
		"runners_disabled": refusal(403, "runners_disabled"), "invalid_request": refusal(400, "invalid_request"), "a throttle": throttled,
	} {
		t.Run(name, func(t *testing.T) {
			h := newOpsHarness(t, scripted(in), nil)

			r := h.await(first(h.poll(opsToken, "after=0&wait=25")))

			if r.status != in.Status || r.body != string(in.Body) {
				t.Fatalf("answer = %d %q, want %d %q", r.status, r.body, in.Status, in.Body)
			}
			for k := range in.Header {
				if r.header.Get(k) != in.Header.Get(k) {
					t.Errorf("%s = %q, want %q", k, r.header.Get(k), in.Header.Get(k))
				}
			}
			if r.header.Get(rails.WakeHeader) != "" {
				t.Error("the wake header reached the runner")
			}
			if h.fake.count() != 1 || h.hub.Subscriptions() != 0 || h.result(OpsPassed) != 1 {
				t.Fatalf("reads %d, subscriptions %d, passed %v", h.fake.count(), h.hub.Subscriptions(), h.result(OpsPassed))
			}
			if got := h.fake.read(0); got.RawQuery != "after=0&wait=0" {
				t.Errorf("the read's query = %q", got.RawQuery)
			}
		})
	}
}

func first(ch <-chan opsResult, _ context.CancelFunc) <-chan opsResult { return ch }

func TestAQueryTheRelayDoesNotReadIsForwardedUnchangedAndNeverWaited(t *testing.T) {
	for _, query := range []string{"wait=soon", "after=1&wait=x", "wait=5&wait=x", "wait=-1", "wait[]=5"} {
		t.Run(query, func(t *testing.T) {
			// The platform answers 400; even an answer with a wake header would not be waited on.
			h := newOpsHarness(t, scripted(answer(400, `{"error":"invalid_request"}`, "runner_env_7")), nil)

			r := h.await(first(h.poll(opsToken, query)))

			if r.status != 400 || r.body != `{"error":"invalid_request"}` {
				t.Fatalf("answer = %d %q", r.status, r.body)
			}
			if h.fake.count() != 1 || h.fake.read(0).RawQuery != query {
				t.Fatalf("reads %d, query %q", h.fake.count(), h.fake.read(0).RawQuery)
			}
		})
	}
}

func TestAWaitZeroRequestIsAnsweredAtOnceWithTheWakeHeaderStripped(t *testing.T) {
	h := newOpsHarness(t, scripted(idle()), nil)

	r := h.await(first(h.poll(opsToken, "after=0&wait=0")))

	if r.status != 200 || r.body != `{"ops":[]}` || r.header.Get(rails.WakeHeader) != "" || h.fake.count() != 1 {
		t.Fatalf("answer = %d %q %v, reads %d", r.status, r.body, r.header, h.fake.count())
	}
	if h.fake.read(0).RawQuery != "after=0&wait=0" {
		t.Fatalf("query = %q", h.fake.read(0).RawQuery)
	}
}

func TestTheRunnersAddressAndHeadersAreForwarded(t *testing.T) {
	h := newOpsHarness(t, scripted(withOps()), nil)
	req, _ := http.NewRequest(http.MethodGet, h.http.URL+OpsPath+"?wait=5", nil)
	req.Header.Set("Authorization", "Bearer "+opsToken)
	req.Header.Set("X-Forwarded-For", "203.0.113.9")
	req.Header.Set("X-Aixle-Runner-Version", "1.4.0")
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	resp.Body.Close()

	got := h.fake.read(0)
	if got.Header.Get("Authorization") != "Bearer "+opsToken || got.Header.Get("X-Aixle-Runner-Version") != "1.4.0" {
		t.Errorf("headers = %v", got.Header)
	}
	if !strings.HasPrefix(got.ForwardedFor, "203.0.113.9, ") {
		t.Errorf("X-Forwarded-For = %q", got.ForwardedFor)
	}
}

func TestAnAnswerFromTheGatewayThatIsNotCleanIs502(t *testing.T) {
	for name, fn := range map[string]func(int, rails.OpsRequest) (rails.OpsAnswer, error){
		"an error":  func(int, rails.OpsRequest) (rails.OpsAnswer, error) { return rails.OpsAnswer{}, errors.New("refused") },
		"a 500":     scripted(answer(500, "boom", "")),
		"a 503":     scripted(answer(503, "down", "")),
		"a final":   func(n int, _ rails.OpsRequest) (rails.OpsAnswer, error) { return finalFails(n) },
		"a gateway": scripted(answer(502, "bad gateway", "")),
	} {
		t.Run(name, func(t *testing.T) {
			h := newOpsHarness(t, fn, nil)
			ch := first(h.poll(opsToken, "wait=25"))
			if name == "a final" {
				h.waiting(1)
				h.wake()
			}

			r := h.await(ch)

			if r.status != 502 || r.header.Get("X-Aixle-Runner-Refusal") != "upstream_unavailable" || !strings.Contains(r.body, "upstream_unavailable") {
				t.Fatalf("answer = %d %q %v", r.status, r.body, r.header)
			}
			if h.result(OpsUnavailable) != 1 {
				t.Fatalf("unavailable = %v", h.result(OpsUnavailable))
			}
		})
	}
}

func finalFails(n int) (rails.OpsAnswer, error) {
	if n <= 2 {
		return idle(), nil
	}
	return rails.OpsAnswer{}, errors.New("the gateway went away")
}

func TestAFirstPollSubscribesReadsAgainAndIsWokenByAMessage(t *testing.T) {
	h := newOpsHarness(t, scripted(idle(), idle(), withOps()), nil)
	announced := h.listen()

	ch := first(h.poll(opsToken, "after=0&wait=25"))
	h.waiting(1)

	if h.fake.count() != 2 {
		t.Fatalf("a poll with no live subscription makes two reads before it waits, made %d", h.fake.count())
	}
	if h.hub.Subscriptions() != 1 {
		t.Fatalf("subscriptions = %d", h.hub.Subscriptions())
	}
	h.noAnswer(ch, 100*time.Millisecond)
	if got := announced(); len(got) != 1 || got[0]["type"] != "poll_waiting" || len(got[0]["poll_id"]) != 32 {
		t.Fatalf("announcements = %v", got)
	}

	h.wake()
	r := h.await(ch)

	if r.status != 200 || !strings.Contains(r.body, `"op":"exec"`) || r.header.Get(rails.WakeHeader) != "" {
		t.Fatalf("answer = %d %q", r.status, r.body)
	}
	if h.fake.count() != 3 || h.fake.read(2).RawQuery != "after=0&wait=0" {
		t.Fatalf("reads %d, last query %q", h.fake.count(), h.fake.read(2).RawQuery)
	}
	if h.result(OpsWoken) != 1 || testutil.CollectAndCount(h.metrics.OpsWakeLag) == 0 {
		t.Fatalf("woken = %v", h.result(OpsWoken))
	}
}

// listen records the `poll_waiting` announcements on the machine's channel, as another pod
// would hear them.
func (h *opsHarness) listen() func() []map[string]string {
	h.t.Helper()
	sub := redis.NewClient(&redis.Options{Addr: h.redis.Addr()}).Subscribe(context.Background(), opsChannel)
	if _, err := sub.Receive(context.Background()); err != nil {
		h.t.Fatal(err)
	}
	var mu sync.Mutex
	var got []map[string]string
	go func() {
		for m := range sub.Channel() {
			var msg map[string]string
			if json.Unmarshal([]byte(m.Payload), &msg) == nil && msg["type"] == "poll_waiting" {
				mu.Lock()
				got = append(got, msg)
				mu.Unlock()
			}
		}
	}()
	h.t.Cleanup(func() { sub.Close() })
	return func() []map[string]string {
		time.Sleep(100 * time.Millisecond)
		mu.Lock()
		defer mu.Unlock()
		return append([]map[string]string(nil), got...)
	}
}

func TestASubscriptionKeptBetweenPollsNeedsNoSecondRead(t *testing.T) {
	h := newOpsHarness(t, scripted(idle(), idle(), withOps(), idle(), withOps()), nil)

	ch := first(h.poll(opsToken, "wait=25"))
	h.waiting(1)
	h.wake()
	h.await(ch)
	if h.hub.Subscriptions() != 1 {
		t.Fatalf("the subscription was dropped with the poll: %d", h.hub.Subscriptions())
	}

	// The next poll: the first read, the wait, the read after the wait. Two.
	h.fake.script(scripted(idle(), withOps()))
	ch = first(h.poll(opsToken, "wait=25"))
	h.waiting(1)
	if h.fake.count() != 1 {
		t.Fatalf("a poll with a live subscription reads once before it waits, made %d", h.fake.count())
	}
	h.wake()
	h.await(ch)

	if h.fake.count() != 2 {
		t.Fatalf("an idle cycle is two reads, made %d", h.fake.count())
	}
}

func TestAWaitEndsAtItsTimeoutWithAFinalRead(t *testing.T) {
	h := newOpsHarness(t, scripted(idle(), idle(), idle()), nil)
	ch := first(h.poll(opsToken, "wait=10"))
	h.waiting(1)

	h.clock.Advance(9 * time.Second)
	h.noAnswer(ch, 100*time.Millisecond)
	h.clock.Advance(time.Second)
	r := h.await(ch)

	if r.status != 200 || r.body != `{"ops":[]}` || r.header.Get(rails.WakeHeader) != "" {
		t.Fatalf("answer = %d %q %v", r.status, r.body, r.header)
	}
	if h.fake.count() != 3 || h.result(OpsTimedOut) != 1 || testutil.ToFloat64(h.metrics.OpsWaiting) != 0 {
		t.Fatalf("reads %d, timed out %v", h.fake.count(), h.result(OpsTimedOut))
	}
}

func TestAMessageBeforeTheWaitBeginsIsNotLost(t *testing.T) {
	// An op enqueued between the first read and the poll joining its channel: the kept
	// subscription heard it, and the poll counts it.
	h := newOpsHarness(t, scripted(idle(), withOps()), nil)
	e, _, err := h.hub.Acquire(context.Background(), opsChannel, h.hub.Now())
	if err != nil {
		t.Fatal(err)
	}
	if !h.hub.WaitConfirmed(context.Background(), e) {
		t.Fatal("not confirmed")
	}
	h.hub.Release(e, nil)
	mark := h.hub.Mark()

	h.wake()
	eventually(t, "the message to be counted", func() bool { return h.hub.Mark() > mark })
	p := newOpsPoll("p", "d")
	e, _, _ = h.hub.Acquire(context.Background(), opsChannel, h.hub.Now())
	h.hub.Join(e, p, mark)

	select {
	case r := <-p.end:
		if r != endWoken {
			t.Fatalf("reason = %v", r)
		}
	default:
		t.Fatal("a message that came after the mark did not end the poll")
	}

	later := newOpsPoll("q", "d")
	h.hub.Join(e, later, h.hub.Mark())
	select {
	case r := <-later.end:
		t.Fatalf("a poll that marked after the message was ended: %v", r)
	default:
	}
}

func TestANewerPollOfTheSameBearerReplacesTheOlderOne(t *testing.T) {
	h := newOpsHarness(t, scripted(idle(), idle(), idle(), idle(), withOps()), nil)
	older := first(h.poll(opsToken, "wait=25"))
	h.waiting(1)
	reads := h.fake.count()

	newer := first(h.poll(opsToken, "wait=25"))

	r := h.await(older)
	if r.status != 200 || r.body != `{"ops":[]}` || r.header.Get("Cache-Control") != "no-store" {
		t.Fatalf("the older poll answered %d %q %v", r.status, r.body, r.header)
	}
	if h.fake.count() < reads+2 {
		t.Fatalf("the older poll made no final read: %d reads", h.fake.count())
	}
	h.waiting(1)
	h.noAnswer(newer, 100*time.Millisecond)
	if h.result(OpsReplaced) != 1 {
		t.Fatalf("replaced = %v", h.result(OpsReplaced))
	}
	h.wake()
	if got := h.await(newer); !strings.Contains(got.body, `"op":"exec"`) {
		t.Fatalf("the newer poll answered %q", got.body)
	}
}

func TestPollsOfOtherMachinesDoNotReplaceEachOther(t *testing.T) {
	// A machine is a channel: another bearer on the same channel is the same machine.
	h := newOpsHarness(t, func(_ int, in rails.OpsRequest) (rails.OpsAnswer, error) {
		if in.Header.Get("Authorization") == "Bearer aracc_b" {
			return answer(200, `{"ops":[]}`, "runner_env_8"), nil
		}
		return idle(), nil
	}, nil)
	a := first(h.poll("aracc_a", "wait=25"))
	h.waiting(1)
	b := first(h.poll("aracc_b", "wait=25"))
	h.waiting(2)
	h.noAnswer(a, 100*time.Millisecond)
	h.noAnswer(b, 10*time.Millisecond)
	if h.result(OpsReplaced) != 0 {
		t.Fatalf("replaced = %v", h.result(OpsReplaced))
	}
}

func TestAnAnnouncementOfAnotherPollEndsAPollAndItsOwnDoesNot(t *testing.T) {
	h := newOpsHarness(t, scripted(idle()), nil)
	announced := h.listen()
	ch := first(h.poll(opsToken, "wait=25"))
	h.waiting(1)
	own := announced()
	if len(own) != 1 {
		t.Fatalf("announcements = %v", own)
	}

	// Its own announcement, heard again: no effect.
	h.publish(`{"type":"poll_waiting","poll_id":"` + own[0]["poll_id"] + `"}`)
	h.noAnswer(ch, 200*time.Millisecond)
	// Messages that are not a wake or an announcement: ignored.
	h.publish(`not json`)
	h.publish(`[1]`)
	h.publish(`{"type":"something_else"}`)
	h.noAnswer(ch, 200*time.Millisecond)

	h.publish(`{"type":"poll_waiting","poll_id":"another"}`)
	r := h.await(ch)

	if r.status != 200 || r.body != `{"ops":[]}` || h.result(OpsReplaced) != 1 {
		t.Fatalf("answer = %d %q, replaced %v", r.status, r.body, h.result(OpsReplaced))
	}
}

func TestEachPollAnnouncesWithItsOwnRandomID(t *testing.T) {
	h := newOpsHarness(t, scripted(idle()), nil)
	announced := h.listen()
	h.poll("aracc_a", "wait=25")
	h.waiting(1)
	h.poll("aracc_b", "wait=25")
	eventually(t, "the first poll to be replaced", func() bool { return h.result(OpsReplaced) == 1 })
	h.waiting(1)

	got := announced()

	if len(got) != 2 || got[0]["poll_id"] == got[1]["poll_id"] {
		t.Fatalf("announcements = %v", got)
	}
}

func TestTwoPodsOnOneRedisEndEachOthersPoll(t *testing.T) {
	mr := miniredis.RunT(t)
	a := newOpsHarnessOn(t, mr, scripted(idle()), nil)
	b := newOpsHarnessOn(t, mr, scripted(idle()), nil)

	older := first(a.poll(opsToken, "wait=25"))
	a.waiting(1)
	newer := first(b.poll(opsToken, "wait=25"))

	r := a.await(older)
	if r.status != 200 || r.body != `{"ops":[]}` {
		t.Fatalf("the older poll, on the other pod, answered %d %q", r.status, r.body)
	}
	b.waiting(1)
	b.noAnswer(newer, 200*time.Millisecond)
	if a.result(OpsReplaced) != 1 || b.result(OpsReplaced) != 0 {
		t.Fatalf("replaced: pod a %v, pod b %v", a.result(OpsReplaced), b.result(OpsReplaced))
	}
}

func TestAnOpEnqueuedReachesThePodHoldingTheMachinesPoll(t *testing.T) {
	mr := miniredis.RunT(t)
	a := newOpsHarnessOn(t, mr, scripted(idle(), idle(), withOps()), nil)
	b := newOpsHarnessOn(t, mr, scripted(idle(), idle(), withOps()), nil)
	// The machine's polls alternate between pods: the older, on pod a, ends by the
	// announcement of the newer, on pod b, and the wake reaches the newer one.
	older := first(a.poll(opsToken, "wait=25"))
	a.waiting(1)
	newer := first(b.poll(opsToken, "wait=25"))
	a.await(older)
	b.waiting(1)

	mr.Publish(opsChannel, `{"type":"op_enqueued","sequence":1}`)

	if r := b.await(newer); !strings.Contains(r.body, `"op":"exec"`) {
		t.Fatalf("answer = %q", r.body)
	}
}

func TestAClientThatLeavesMakesNoFinalRead(t *testing.T) {
	h := newOpsHarness(t, scripted(idle()), nil)
	ch, cancel := h.poll(opsToken, "wait=25")
	h.waiting(1)
	reads := h.fake.count()

	cancel()
	<-ch
	eventually(t, "the poll to be gone", func() bool { return h.result(OpsGone) == 1 })
	h.wake()
	time.Sleep(100 * time.Millisecond)

	if h.fake.count() != reads || testutil.ToFloat64(h.metrics.OpsWaiting) != 0 {
		t.Fatalf("reads %d (was %d), waiting %v", h.fake.count(), reads, testutil.ToFloat64(h.metrics.OpsWaiting))
	}
}

func TestAnExtraKeyAndARepeatedWaitAreHeldAsThePlatformWouldHoldThem(t *testing.T) {
	for query, forwarded := range map[string]string{
		"wait=25&x=1":        "wait=0",
		"wait=1&wait=25":     "wait=0",
		"after=4&wait=%2B25": "after=4&wait=0",
	} {
		t.Run(query, func(t *testing.T) {
			h := newOpsHarness(t, scripted(idle(), idle(), withOps()), nil)
			ch := first(h.poll(opsToken, query))
			h.waiting(1)
			h.wake()

			r := h.await(ch)

			if r.status != 200 || h.result(OpsWoken) != 1 {
				t.Fatalf("answer = %d %q, woken %v", r.status, r.body, h.result(OpsWoken))
			}
			for i := 0; i < h.fake.count(); i++ {
				if h.fake.read(i).RawQuery != forwarded {
					t.Fatalf("read %d has the query %q, want %q", i, h.fake.read(i).RawQuery, forwarded)
				}
			}
		})
	}
}

func TestADrainEndsEveryWaitWithAFinalReadAndRefusesNewRequests(t *testing.T) {
	h := newOpsHarness(t, scripted(idle(), idle(), withOps()), nil)
	ch := first(h.poll(opsToken, "wait=25"))
	h.waiting(1)
	reads := h.fake.count()

	h.server.Drain()
	r := h.await(ch)

	if r.status != 200 || !strings.Contains(r.body, `"op":"exec"`) || h.fake.count() != reads+1 || h.result(OpsDrained) != 1 {
		t.Fatalf("answer = %d %q, reads %d (was %d)", r.status, r.body, h.fake.count(), reads)
	}
	refused := h.await(first(h.poll(opsToken, "wait=25")))
	if refused.status != 503 || refused.header.Get("X-Aixle-Runner-Refusal") != "unavailable" || h.fake.count() != reads+1 {
		t.Fatalf("a request while draining: %d, reads %d", refused.status, h.fake.count())
	}
}

func TestABrokenRedisConnectionWakesEveryWaitAndThePollsAfterItWork(t *testing.T) {
	h := newOpsHarness(t, scripted(idle(), idle(), idle(), idle(), withOps()), nil)
	ch := first(h.poll(opsToken, "wait=25"))
	h.waiting(1)

	h.redis.Close()
	if err := h.redis.Restart(); err != nil {
		t.Fatal(err)
	}
	r := h.await(ch)

	if r.status != 200 || h.result(OpsWoken) != 1 {
		t.Fatalf("answer = %d %q, woken %v", r.status, r.body, h.result(OpsWoken))
	}
	eventually(t, "the subscription to be made again", func() bool {
		h.hub.mu.Lock()
		defer h.hub.mu.Unlock()
		e := h.hub.entries[opsChannel]
		return e != nil && e.confirmed
	})

	next := first(h.poll(opsToken, "wait=25"))
	h.waiting(1)
	h.wake()
	if got := h.await(next); !strings.Contains(got.body, `"op":"exec"`) {
		t.Fatalf("the poll after the reconnect answered %q", got.body)
	}
}

func TestWithRedisDownAPollIsAShortPollAfterAPause(t *testing.T) {
	h := newOpsHarness(t, scripted(idle()), nil)
	h.redis.Close()
	started := time.Now()

	r := h.await(first(h.poll(opsToken, "wait=25")))

	if r.status != 200 || r.body != `{"ops":[]}` || r.header.Get(rails.WakeHeader) != "" {
		t.Fatalf("answer = %d %q", r.status, r.body)
	}
	if elapsed := time.Since(started); elapsed < 900*time.Millisecond {
		t.Fatalf("answered after %v: no pause", elapsed)
	}
	if h.fake.count() != 2 || h.result(OpsShortPoll) != 1 || h.hub.Subscriptions() != 0 {
		t.Fatalf("reads %d, short polls %v, subscriptions %d", h.fake.count(), h.result(OpsShortPoll), h.hub.Subscriptions())
	}
}

func TestASubscriptionIsKeptSixtySecondsAfterTheLastPollAndEachPollRestartsTheTime(t *testing.T) {
	h := newOpsHarness(t, scripted(idle()), nil)
	ch := first(h.poll(opsToken, "wait=1"))
	h.waiting(1)
	h.clock.Advance(time.Second)
	h.await(ch)
	if h.hub.Subscriptions() != 1 || h.redis.PubSubNumSub(opsChannel)[opsChannel] != 1 {
		t.Fatalf("the subscription was dropped with the poll")
	}

	h.clock.Advance(50 * time.Second)
	ch = first(h.poll(opsToken, "wait=1"))
	h.waiting(1)
	h.clock.Advance(time.Second)
	h.await(ch)
	h.clock.Advance(59 * time.Second)
	if h.hub.Subscriptions() != 1 {
		t.Fatal("the second poll did not restart the time")
	}

	h.clock.Advance(2 * time.Second)

	eventually(t, "the subscription to be dropped", func() bool {
		return h.hub.Subscriptions() == 0 && h.redis.PubSubNumSub(opsChannel)[opsChannel] == 0
	})
}

func TestASubscriptionInUseIsNotDroppedByAnOlderTimer(t *testing.T) {
	h := newOpsHarness(t, scripted(idle()), nil)
	e, _, err := h.hub.Acquire(context.Background(), opsChannel, h.hub.Now())
	if err != nil {
		t.Fatal(err)
	}
	h.hub.Release(e, nil)
	h.clock.Advance(59 * time.Second)
	e2, _, _ := h.hub.Acquire(context.Background(), opsChannel, h.hub.Now())

	h.clock.Advance(time.Hour)

	if e2 != e || h.hub.Subscriptions() != 1 {
		t.Fatalf("a subscription in use was dropped")
	}
	h.hub.Release(e2, nil)
}

func TestTheStatelessRoleServesOpsAndTheProxyAndNothingElse(t *testing.T) {
	gw := &fakeGateway{err: &rails.Refusal{Status: 418, Header: http.Header{}, Body: []byte("teapot")}}
	h := newOpsHarness(t, scripted(withOps()), func(o *Options) { o.Gateway = gw })

	status := func(method, path string) int {
		req, _ := http.NewRequest(method, h.http.URL+path, nil)
		resp, err := http.DefaultClient.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		resp.Body.Close()
		return resp.StatusCode
	}

	if got := status("GET", "/runner/v1/ops?wait=5"); got != 200 {
		t.Errorf("ops: %d", got)
	}
	if got := status("GET", "/runner/v1/proxy/mcp"); got != 418 {
		t.Errorf("proxy: %d", got)
	}
	for _, path := range []string{"/runner/v1/tunnel", "/t/abc/ide/", "/runner/v1/register", "/", "/metrics"} {
		if got := status("GET", path); got != 404 {
			t.Errorf("%s: %d, want 404", path, got)
		}
	}
}

func TestTheFullRoleServesTheTunnelTheEdgeTheProxyAndOps(t *testing.T) {
	gw := &fakeGateway{err: &rails.Refusal{Status: 418, Header: http.Header{}, Body: []byte("teapot")}}
	fake := &fakeOps{answer: scripted(withOps())}
	h := newHarness(t, func(o *Options) {
		o.Gateway = gw
		o.OpsReader = fake
		o.OpsHub = NewOpsHub(OpsHubOptions{Redis: redis.NewClient(&redis.Options{Addr: "127.0.0.1:1"}), Metrics: o.Metrics})
	})

	status := func(path string) int {
		resp, err := http.Get(h.http.URL + path)
		if err != nil {
			t.Fatal(err)
		}
		resp.Body.Close()
		return resp.StatusCode
	}

	if got := status("/runner/v1/ops?wait=5"); got != 200 {
		t.Errorf("ops: %d", got)
	}
	if got := status("/runner/v1/proxy/mcp"); got != 418 {
		t.Errorf("proxy: %d", got)
	}
	if got := status("/runner/v1/tunnel"); got != 400 {
		t.Errorf("tunnel: %d, want the upgrade's own refusal", got)
	}
	if got := status("/other"); got != 404 {
		t.Errorf("other: %d", got)
	}
}

func TestReadyByRole(t *testing.T) {
	ctx := context.Background()

	full := newHarness(t, nil)
	if err := full.server.Ready(ctx); err != nil {
		t.Fatalf("full, Redis up: %v", err)
	}
	full.redis.Close()
	if err := full.server.Ready(ctx); err == nil {
		t.Error("full is ready with Redis down")
	}

	mr := miniredis.RunT(t)
	h := newOpsHarnessOn(t, mr, scripted(idle()), nil)
	if err := h.server.Ready(ctx); err != nil {
		t.Fatalf("stateless, Redis up: %v", err)
	}
	mr.Close()
	eventually(t, "the subscriber to notice", func() bool { return !h.hub.Live() })
	if err := h.server.Ready(ctx); err != nil {
		t.Errorf("stateless is not ready with Redis down, which would take every pod out of the Service: %v", err)
	}
	h.server.Drain()
	if err := h.server.Ready(ctx); err == nil {
		t.Error("a draining stateless pod is ready")
	}
}

func TestAProxiedRequestRunsOnAStatelessServerWithNoTicketKeyRegistryOrRailsClient(t *testing.T) {
	up := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("X-From", "upstream")
		io.WriteString(w, "hello "+r.URL.Path)
	}))
	defer up.Close()
	gw := &fakeGateway{upstream: up.URL + "/action_mcp"}
	metrics := NewMetrics()
	server := New(Options{Role: config.RoleStateless, Gateway: gw, Metrics: metrics})
	srv := httptest.NewServer(server.Handler())
	defer srv.Close()

	resp, err := http.Post(srv.URL+"/runner/v1/proxy/mcp", "application/json", strings.NewReader("{}"))
	if err != nil {
		t.Fatal(err)
	}
	body, _ := io.ReadAll(resp.Body)
	resp.Body.Close()

	if resp.StatusCode != 200 || string(body) != "hello /action_mcp" || resp.Header.Get("X-From") != "upstream" {
		t.Fatalf("answer = %d %q %v", resp.StatusCode, body, resp.Header)
	}
	if server.Registry().Len() != 0 || testutil.ToFloat64(metrics.ProxyRequests.WithLabelValues(ProxyForwarded)) != 1 {
		t.Fatalf("registry %d", server.Registry().Len())
	}
}

func TestShutdownLetsAShortProxyRequestFinishAndCutsALongOneAndCountsIt(t *testing.T) {
	release := make(chan struct{})
	up := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Query().Get("mode") == "short" {
			time.Sleep(300 * time.Millisecond)
			io.WriteString(w, "short done")
			return
		}
		w.WriteHeader(200)
		w.(http.Flusher).Flush()
		select {
		case <-release:
		case <-r.Context().Done():
		}
	}))
	defer up.Close()
	defer close(release)

	gw := &fakeGateway{upstream: up.URL}
	metrics := NewMetrics()
	server := New(Options{Role: config.RoleStateless, Gateway: gw, Metrics: metrics})
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	srv := &http.Server{Handler: server.Handler()}
	go srv.Serve(ln)
	base := "http://" + ln.Addr().String()

	short := make(chan string, 1)
	go func() {
		resp, err := http.Get(base + "/runner/v1/proxy/r/x?mode=short")
		if err != nil {
			short <- "error: " + err.Error()
			return
		}
		b, _ := io.ReadAll(resp.Body)
		resp.Body.Close()
		short <- string(b)
	}()
	long := make(chan error, 1)
	go func() {
		resp, err := http.Get(base + "/runner/v1/proxy/r/x?mode=long")
		if err != nil {
			long <- err
			return
		}
		_, err = io.Copy(io.Discard, resp.Body)
		resp.Body.Close()
		long <- err
	}()
	eventually(t, "both requests to be in flight", func() bool { return testutil.ToFloat64(metrics.ProxyInFlight) == 2 })

	if err := server.ShutdownStateless(srv, time.Second); err == nil {
		t.Fatal("the long request was waited for past the grace period")
	}
	// ShutdownStateless has waited for the cut handler: no polling here.
	if got := testutil.ToFloat64(metrics.ProxyInFlight); got != 0 {
		t.Fatalf("in flight = %v after the shutdown returned", got)
	}
	if got := testutil.ToFloat64(metrics.ProxyRequests.WithLabelValues(ProxyCut)); got != 1 {
		t.Fatalf("cut = %v after the shutdown returned", got)
	}

	if got := <-short; got != "short done" {
		t.Fatalf("the short request: %q", got)
	}
	if err := <-long; err == nil {
		t.Fatal("the long request was not cut")
	}
	if got := testutil.ToFloat64(metrics.ProxyRequests.WithLabelValues(ProxyForwarded)); got != 1 {
		t.Fatalf("forwarded = %v: the short request is not a cut", got)
	}
}

func TestOpsPollsLeaveNoGoroutinesBehind(t *testing.T) {
	http.DefaultTransport.(*http.Transport).CloseIdleConnections()
	before := runtime.NumGoroutine()

	func() {
		mr := miniredis.NewMiniRedis()
		if err := mr.Start(); err != nil {
			t.Fatal(err)
		}
		defer mr.Close()
		h := newOpsHarnessOn(t, mr, scripted(idle()), nil)
		// Five polls of one bearer: four are replaced, one is woken.
		var chans []<-chan opsResult
		for i := 0; i < 5; i++ {
			chans = append(chans, first(h.poll(opsToken, "wait=25")))
			eventually(t, "the older poll to be replaced", func() bool { return h.result(OpsReplaced) == float64(i) })
			h.waiting(1)
		}
		h.wake()
		for _, ch := range chans {
			select {
			case <-ch:
			case <-time.After(5 * time.Second):
				t.Fatal("a poll did not end")
			}
		}
		timed := first(h.poll("aracc_timeout", "wait=2"))
		h.waiting(1)
		h.clock.Advance(2 * time.Second)
		h.await(timed)
		_, cancel := h.poll("aracc_left", "wait=25")
		h.waiting(1)
		cancel()
		eventually(t, "the poll to be gone", func() bool { return testutil.ToFloat64(h.metrics.OpsWaiting) == 0 })
		h.close()
	}()
	http.DefaultTransport.(*http.Transport).CloseIdleConnections()

	eventually(t, "the goroutines to end", func() bool { return runtime.NumGoroutine() <= before+2 })
}
