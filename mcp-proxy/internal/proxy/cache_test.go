package proxy

import (
	"context"
	"errors"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

type countingAuthorizer struct {
	calls int
	err   error
}

func (c *countingAuthorizer) Authorize(context.Context, string, string) (Authorization, error) {
	c.calls++
	return Authorization{ServerID: int64(c.calls)}, c.err
}

func TestCachingAuthorizerKeepsAnAnswerForItsTTL(t *testing.T) {
	next := &countingAuthorizer{}
	now := time.Unix(0, 0)
	c := NewCachingAuthorizer(next, 15*time.Second)
	c.now = func() time.Time { return now }

	c.Authorize(context.Background(), "key", "7")
	c.Authorize(context.Background(), "key", "7")
	c.Authorize(context.Background(), "key", "8")
	c.Authorize(context.Background(), "other", "7")
	if next.calls != 3 {
		t.Fatalf("rails asked %d times, want 3", next.calls)
	}

	now = now.Add(16 * time.Second)
	c.Authorize(context.Background(), "key", "7")
	if next.calls != 4 {
		t.Fatalf("an expired answer was used")
	}

	c.Forget("key", "7")
	c.Authorize(context.Background(), "key", "7")
	if next.calls != 5 {
		t.Fatalf("a forgotten answer was used")
	}
}

func TestCachingAuthorizerKeepsNoRefusal(t *testing.T) {
	next := &countingAuthorizer{err: &Refusal{Status: 401, Message: "no"}}
	c := NewCachingAuthorizer(next, time.Minute)

	_, err1 := c.Authorize(context.Background(), "key", "7")
	_, err2 := c.Authorize(context.Background(), "key", "7")

	var refusal *Refusal
	if !errors.As(err1, &refusal) || !errors.As(err2, &refusal) || next.calls != 2 {
		t.Fatalf("calls %d, errors %v %v", next.calls, err1, err2)
	}
}

func TestZeroTTLAsksEveryTime(t *testing.T) {
	next := &countingAuthorizer{}
	c := NewCachingAuthorizer(next, 0)
	c.Authorize(context.Background(), "key", "7")
	c.Authorize(context.Background(), "key", "7")
	if next.calls != 2 {
		t.Fatalf("calls %d", next.calls)
	}
}

func TestConcurrentMissesAskRailsOnce(t *testing.T) {
	var calls atomic.Int32
	release := make(chan struct{})
	c := NewCachingAuthorizer(authorizerFunc(func(context.Context, string, string) (Authorization, error) {
		calls.Add(1)
		<-release
		return Authorization{ServerID: 7}, nil
	}), time.Minute)

	var wg sync.WaitGroup
	for i := 0; i < 20; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			if a, err := c.Authorize(context.Background(), "key", "7"); err != nil || a.ServerID != 7 {
				t.Errorf("answer %+v, %v", a, err)
			}
		}()
	}
	time.Sleep(50 * time.Millisecond)
	close(release)
	wg.Wait()

	if calls.Load() != 1 {
		t.Fatalf("rails asked %d times, want 1", calls.Load())
	}
}
