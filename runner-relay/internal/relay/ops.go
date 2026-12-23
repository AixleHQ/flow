package relay

import (
	"context"
	"crypto/rand"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"math"
	"math/big"
	"net/http"
	"net/url"
	"regexp"
	"strings"
	"sync"
	"time"

	"github.com/aixlehq/aixle-runner-relay/internal/rails"
)

// The ops long-poll (docs/design/agent-runtimes/runner-relay.md §10.2): `GET /runner/v1/ops`.
// The relay forwards each request to the platform as a short read with `wait=0`, holds the
// wait itself on the machine's Redis channel, and reads once more when the wait ends. Every
// read is a real request of the runner's own bearer, so the token check and the throttles
// stay in the platform.
const (
	// OpsPath is the runner's entry point for the long-poll.
	OpsPath = rails.OpsPath

	opsMaxWait = 25
	// opsSubscribeFailurePause is how long a poll waits before it answers by a plain short
	// read when no subscription could be had: a runner would otherwise poll in a tight loop.
	opsSubscribeFailurePause = time.Second
)

// OpsReader makes the short reads; rails.Gateway is it.
type OpsReader interface {
	ReadOps(ctx context.Context, in rails.OpsRequest) (rails.OpsAnswer, error)
}

// rubyInteger is what Ruby's `Integer(value, 10)` accepts, which is what the platform makes of
// a query value before it checks it (`decimal` in OperationsController): optional
// surrounding white space, an optional sign, and digits that may be joined by single
// underscores.
var rubyInteger = regexp.MustCompile(`^[ \t\n\v\f\r]*([+-]?)([0-9]+(?:_[0-9]+)*)[ \t\n\v\f\r]*$`)

// maxAfter is the largest `after` the platform accepts (ops.query.json).
var maxAfter = new(big.Int).SetInt64(math.MaxInt64)

// opsQuery is a request's query as the relay reads it.
type opsQuery struct {
	// hold says the relay waits for the request: a valid `wait` above 0.
	hold bool
	wait time.Duration
	// forward is the query of every read: the request's own, unchanged, unless the relay
	// holds the wait, when it is `after` and `wait=0`.
	forward string
}

// nonNegativeInteger reads v as the platform does and says whether it is an integer of 0 or more.
func nonNegativeInteger(v string) (*big.Int, bool) {
	m := rubyInteger.FindStringSubmatch(v)
	if m == nil {
		return nil, false
	}
	n, ok := new(big.Int).SetString(strings.ReplaceAll(m[2], "_", ""), 10)
	if !ok || (m[1] == "-" && n.Sign() != 0) {
		return nil, false
	}
	return n, true
}

// parseOpsQuery reads the query as the platform does (OperationsController, ops.query.json):
// only `after` and `wait` count, any other key is ignored, and a repeated key takes its last
// value. A request the platform would hold, a valid `wait` above 0 (`wait` over 25 is 25, and
// 25 is the default), is held by the relay and forwarded as `after` and `wait=0`. Anything the
// platform would refuse (a bad value, a key written as a list or a map) is forwarded
// unchanged and never held: replacing a bad `wait` by `wait=0` would turn its
// `400 invalid_request` into a `200`.
func parseOpsQuery(raw string) opsQuery {
	unchanged := opsQuery{forward: raw}
	values, err := url.ParseQuery(raw)
	if err != nil {
		return unchanged
	}
	for key := range values {
		if strings.HasPrefix(key, "after[") || strings.HasPrefix(key, "wait[") {
			return unchanged
		}
	}
	// Values.Get is the first value; the platform reads the last.
	last := func(key string) (string, bool) {
		v := values[key]
		if len(v) == 0 {
			return "", false
		}
		return v[len(v)-1], true
	}
	after, hasAfter := last("after")
	if hasAfter {
		if n, ok := nonNegativeInteger(after); !ok || n.Cmp(maxAfter) > 0 {
			return unchanged
		}
	}
	wait := opsMaxWait
	if v, ok := last("wait"); ok {
		n, valid := nonNegativeInteger(v)
		if !valid {
			return unchanged
		}
		if n.Cmp(big.NewInt(opsMaxWait)) < 0 {
			wait = int(n.Int64())
		}
	}
	if wait == 0 {
		return unchanged
	}
	forward := url.Values{"wait": {"0"}}
	if hasAfter {
		forward.Set("after", after)
	}
	return opsQuery{hold: true, wait: time.Duration(wait) * time.Second, forward: forward.Encode()}
}

// opsService is the handler and the table of the polls it holds.
type opsService struct {
	s      *Server
	reader OpsReader
	hub    *OpsHub

	mu sync.Mutex
	// table holds the waiting poll of each bearer, by the SHA-256 of the token.
	table map[string]*opsPoll
}

func newOpsService(s *Server) *opsService {
	return &opsService{s: s, reader: s.opts.OpsReader, hub: s.opts.OpsHub, table: map[string]*opsPoll{}}
}

// drain ends every wait, each with its final read.
func (o *opsService) drain() {
	o.mu.Lock()
	polls := make([]*opsPoll, 0, len(o.table))
	for _, p := range o.table {
		polls = append(polls, p)
	}
	o.mu.Unlock()
	for _, p := range polls {
		p.finish(endDrained)
	}
}

// enter records p as its bearer's waiting poll; the older one, if there is one, is ended.
func (o *opsService) enter(p *opsPoll) {
	o.s.metrics.OpsWaiting.Inc()
	if p.digest == "" {
		return
	}
	o.mu.Lock()
	old := o.table[p.digest]
	o.table[p.digest] = p
	o.mu.Unlock()
	if old != nil {
		old.finish(endReplaced)
	}
}

func (o *opsService) exit(p *opsPoll) {
	o.s.metrics.OpsWaiting.Dec()
	if p.digest == "" {
		return
	}
	o.mu.Lock()
	if o.table[p.digest] == p {
		delete(o.table, p.digest)
	}
	o.mu.Unlock()
}

// opsOutcome is what one request ended as, for the log and the metric.
type opsOutcome struct {
	result string
	status int
	env    string
}

func (o *opsService) serve(w http.ResponseWriter, r *http.Request) {
	start := time.Now()
	out := o.handle(w, r)
	o.s.metrics.OpsRequests.WithLabelValues(out.result).Inc()
	// Never the query or a token: the environment, when the platform named it, the result
	// and the duration.
	o.s.log.Info("ops request", "environment", out.env, "status", out.status, "result", out.result,
		"duration_ms", time.Since(start).Milliseconds())
}

func (o *opsService) handle(w http.ResponseWriter, r *http.Request) opsOutcome {
	if o.s.Draining() {
		return opsRefuse(w, r, OpsDrained, "The relay is restarting. Try again.")
	}
	ctx := r.Context()
	started := o.hub.Now()
	q := parseOpsQuery(r.URL.RawQuery)
	req := rails.OpsRequest{Header: r.Header, RawQuery: q.forward, ForwardedFor: forwardedFor(r)}

	mark := o.hub.Mark()
	first, err := o.reader.ReadOps(ctx, req)
	if err != nil {
		return o.readFailed(w, r, err, "")
	}
	if first.Status >= 500 {
		return unavailableOps(w, r, "")
	}
	name, ok := wakeName(first.Wake)
	if !q.hold || first.Status != http.StatusOK || !ok {
		writeOpsAnswer(w, first)
		return opsOutcome{OpsPassed, first.Status, ""}
	}
	env := strings.TrimPrefix(name, "runner_env_")

	channel := o.hub.ChannelFor(name)
	entry, liveBefore, err := o.hub.Acquire(ctx, channel, started)
	if err != nil {
		if ctx.Err() != nil {
			return opsOutcome{OpsGone, 0, env}
		}
		o.s.log.Warn("subscribing for an ops poll failed", "environment", env, "error", err.Error())
		return o.shortPoll(w, r, req, env, true)
	}
	poll := newOpsPoll(randomID(), tokenDigest(r))
	defer o.hub.Release(entry, poll)
	o.hub.Join(entry, poll, mark)
	o.enter(poll)
	defer o.exit(poll)
	// The drain sets its flag and then reads the table, and this adds to the table and then
	// reads the flag, so one of the two sees the other.
	if o.s.Draining() {
		poll.finish(endDrained)
	}

	if !o.hub.WaitConfirmed(ctx, entry) {
		if ctx.Err() != nil {
			return opsOutcome{OpsGone, 0, env}
		}
		o.s.log.Warn("the subscription of an ops poll was not confirmed", "environment", env)
		return o.shortPoll(w, r, req, env, false)
	}
	// Only now: an older poll that is subscribed hears it, and one that is not could miss it.
	o.hub.Announce(ctx, channel, poll.id)

	if !liveBefore {
		// The subscription began after the first read, so an op enqueued in between is in
		// neither: this read sees it.
		second, err := o.reader.ReadOps(ctx, req)
		if err != nil {
			return o.readFailed(w, r, err, env)
		}
		if second.Status >= 500 {
			return unavailableOps(w, r, env)
		}
		if _, ok := wakeName(second.Wake); second.Status != http.StatusOK || !ok {
			writeOpsAnswer(w, second)
			return opsOutcome{OpsPassed, second.Status, env}
		}
	}

	waitStart := o.hub.Now()
	reason := o.await(ctx, poll, q.wait-waitStart.Sub(started))
	if reason == 0 {
		return opsOutcome{OpsGone, 0, env}
	}
	o.s.metrics.OpsWaitSeconds.Observe(o.hub.Now().Sub(waitStart).Seconds())

	// The final read is also the check after the wait of PROTOCOL.md §3. A runner that has
	// gone gets none: it would record a sign of life for a machine that is not there.
	final, err := o.reader.ReadOps(ctx, req)
	if err != nil {
		return o.readFailed(w, r, err, env)
	}
	if final.Status >= 500 {
		return unavailableOps(w, r, env)
	}
	result := OpsTimedOut
	switch reason {
	case endWoken:
		result = OpsWoken
	case endReplaced:
		result = OpsReplaced
		if final.Status == http.StatusOK {
			// The ops this read marked delivered are returned again to the poll that
			// replaced this one, until `after` acknowledges them.
			final = rails.OpsAnswer{Status: http.StatusOK, Body: []byte(`{"ops":[]}`), Header: http.Header{
				"Content-Type": {"application/json"}, "Cache-Control": {"no-store"},
			}}
		}
	case endDrained:
		result = OpsDrained
	}
	writeOpsAnswer(w, final)
	if at := poll.wokenAt.Load(); at != 0 && reason == endWoken {
		o.s.metrics.OpsWakeLag.Observe(time.Since(time.Unix(0, at)).Seconds())
	}
	return opsOutcome{result, final.Status, env}
}

// await returns why the wait ended, or 0 when the runner left.
func (o *opsService) await(ctx context.Context, p *opsPoll, remaining time.Duration) endReason {
	if remaining > 0 {
		timer := o.hub.opts.Clock.AfterFunc(remaining, func() { p.finish(endTimeout) })
		defer timer.Stop()
	} else {
		p.finish(endTimeout)
	}
	select {
	case reason := <-p.end:
		return reason
	case <-ctx.Done():
		return 0
	}
}

// shortPoll answers a poll that could not wait as the platform answers a read, so that
// delivery goes on at the runner's own pace while Redis is out (§10.2.3). A failed
// subscribe pauses first, or a runner would poll in a tight loop.
func (o *opsService) shortPoll(w http.ResponseWriter, r *http.Request, req rails.OpsRequest, env string, pause bool) opsOutcome {
	ctx := r.Context()
	if pause {
		t := time.NewTimer(opsSubscribeFailurePause)
		defer t.Stop()
		select {
		case <-t.C:
		case <-ctx.Done():
			return opsOutcome{OpsGone, 0, env}
		}
	}
	a, err := o.reader.ReadOps(ctx, req)
	if err != nil {
		return o.readFailed(w, r, err, env)
	}
	if a.Status >= 500 {
		return unavailableOps(w, r, env)
	}
	writeOpsAnswer(w, a)
	return opsOutcome{OpsShortPoll, a.Status, env}
}

// readFailed is the answer to a read that the gateway did not answer: `502`, unless the
// runner has left.
func (o *opsService) readFailed(w http.ResponseWriter, r *http.Request, err error, env string) opsOutcome {
	if r.Context().Err() != nil {
		return opsOutcome{OpsGone, 0, env}
	}
	o.s.log.Warn("the gateway did not answer an ops read", "environment", env, "error", err.Error())
	return unavailableOps(w, r, env)
}

func unavailableOps(w http.ResponseWriter, r *http.Request, env string) opsOutcome {
	out := proxyUnavailable(w, r, "The platform's gateway did not answer.")
	return opsOutcome{OpsUnavailable, out.status, env}
}

// opsRefuse is `503 unavailable`, with the refusal header and a Retry-After: the relay is
// draining.
func opsRefuse(w http.ResponseWriter, r *http.Request, result, message string) opsOutcome {
	body, _ := json.Marshal(refusalBody(r, "unavailable", message))
	w.Header().Set("Content-Type", "application/json")
	w.Header().Set("Cache-Control", "no-store")
	w.Header().Set("Retry-After", "2")
	w.Header().Set(refusalHeader, "unavailable")
	w.WriteHeader(http.StatusServiceUnavailable)
	w.Write(body)
	return opsOutcome{result, http.StatusServiceUnavailable, ""}
}

func writeOpsAnswer(w http.ResponseWriter, a rails.OpsAnswer) {
	for name, values := range a.Header {
		w.Header()[name] = values
	}
	w.WriteHeader(a.Status)
	w.Write(a.Body)
}

// wakeName is the channel name of an answer's wake header, if it is one the platform makes.
func wakeName(v string) (string, bool) {
	if !wakeChannelName.MatchString(v) {
		return "", false
	}
	return v, true
}

// tokenDigest keys a bearer in the table: never the token, which is never logged either.
func tokenDigest(r *http.Request) string {
	token, ok := bearer(r)
	if !ok {
		return ""
	}
	sum := sha256.Sum256([]byte(token))
	return hex.EncodeToString(sum[:])
}

func randomID() string {
	var b [16]byte
	rand.Read(b[:])
	return hex.EncodeToString(b[:])
}
