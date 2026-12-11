package relay

import (
	"context"
	"net"
	"sync/atomic"
	"testing"
	"time"

	"github.com/alicebob/miniredis/v2"
	"github.com/prometheus/client_golang/prometheus/testutil"
	"github.com/redis/go-redis/v9"
)

// A failed subscription leaves no entry behind, whoever else holds it: the holders are
// released at once, and the next Acquire subscribes again once Redis is back (§10.2.3).
func TestAFailedSubscribeRemovesTheEntryAndTheNextAcquireRetries(t *testing.T) {
	mr := miniredis.RunT(t)
	var down atomic.Bool
	down.Store(true)
	rdb := redis.NewClient(&redis.Options{
		Addr:       mr.Addr(),
		MaxRetries: -1,
		// While Redis is "down" a dial hangs until the subscribe timeout ends it.
		Dialer: func(ctx context.Context, network, addr string) (net.Conn, error) {
			if down.Load() {
				<-ctx.Done()
				return nil, ctx.Err()
			}
			return (&net.Dialer{}).DialContext(ctx, network, addr)
		},
	})
	defer rdb.Close()
	metrics := NewMetrics()
	hub := NewOpsHub(OpsHubOptions{Redis: rdb, ChannelPrefix: opsPrefix, SubscribeTimeout: 300 * time.Millisecond, Retry: 10 * time.Millisecond, Metrics: metrics})
	ctx, cancel := context.WithCancel(context.Background())
	runDone := make(chan struct{})
	defer func() { cancel(); <-runDone }()
	// Run is started only once Redis is back; until then the hub is not read.
	startRun := func() { go func() { hub.Run(ctx); close(runDone) }() }

	first := make(chan error, 1)
	go func() {
		_, _, err := hub.Acquire(ctx, opsChannel, time.Now())
		first <- err
	}()
	eventually(t, "the entry to be made", func() bool { return hub.Subscriptions() == 1 })

	// The second Acquire finds the unconfirmed entry and holds it with the first.
	second, _, err := hub.Acquire(ctx, opsChannel, time.Now())
	if err != nil {
		t.Fatalf("the second acquire: %v", err)
	}
	waited := make(chan bool, 1)
	go func() { waited <- hub.WaitConfirmed(ctx, second) }()

	if err := <-first; err == nil {
		t.Fatal("the first subscribe succeeded with Redis down")
	}
	select {
	case ok := <-waited:
		if ok {
			t.Fatal("a holder of the failed entry was told it was confirmed")
		}
	case <-time.After(150 * time.Millisecond):
		t.Fatal("a holder of the failed entry kept waiting")
	}
	if got := hub.Subscriptions(); got != 0 {
		t.Fatalf("subscriptions = %d: the failed entry stays in the table", got)
	}
	if got := testutil.ToFloat64(metrics.OpsSubscriptions); got != 0 {
		t.Fatalf("the gauge = %v", got)
	}
	// The holder leaves the removed entry: no panic, and the entry is not added again.
	hub.Release(second, nil)
	if got := hub.Subscriptions(); got != 0 {
		t.Fatalf("subscriptions = %d after the release", got)
	}

	down.Store(false)
	startRun()
	entry, _, err := hub.Acquire(ctx, opsChannel, time.Now())
	if err != nil {
		t.Fatalf("the acquire after Redis came back: %v", err)
	}
	if entry == second {
		t.Fatal("the failed entry was taken again")
	}
	if !hub.WaitConfirmed(ctx, entry) {
		t.Fatal("the new subscription was not confirmed")
	}
	hub.Release(entry, nil)
}
