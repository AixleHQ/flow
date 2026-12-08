package ratelimit

import (
	"context"
	"testing"
	"time"

	"github.com/alicebob/miniredis/v2"
	"github.com/redis/go-redis/v9"
)

func TestAllowCountsAFixedWindowPerKey(t *testing.T) {
	mr := miniredis.RunT(t)
	rdb := redis.NewClient(&redis.Options{Addr: mr.Addr()})
	defer rdb.Close()
	l := New(rdb, 3)
	now := time.Unix(1_800_000_000+15, 0) // 15 s into a window
	l.Now = func() time.Time { return now }
	ctx := context.Background()

	for i := range 3 {
		if ok, _, err := l.Allow(ctx, "1.2.3.4"); !ok || err != nil {
			t.Fatalf("request %d refused: %v", i+1, err)
		}
	}
	ok, retry, err := l.Allow(ctx, "1.2.3.4")
	if ok || err != nil || retry != 45*time.Second {
		t.Fatalf("the fourth: ok=%v retry=%s err=%v", ok, retry, err)
	}
	if ok, _, _ := l.Allow(ctx, "5.6.7.8"); !ok {
		t.Fatal("another address shares the window")
	}
	if ttl := mr.TTL(KeyPrefix + "1.2.3.4:" + "30000000"); ttl <= 0 || ttl > 70*time.Second {
		t.Fatalf("the counter's TTL is %s", ttl)
	}

	now = now.Add(45 * time.Second)
	if ok, _, _ := l.Allow(ctx, "1.2.3.4"); !ok {
		t.Fatal("the next window is refused")
	}
}

func TestAllowFailsOpenWithTheError(t *testing.T) {
	mr := miniredis.RunT(t)
	rdb := redis.NewClient(&redis.Options{Addr: mr.Addr(), MaxRetries: -1})
	defer rdb.Close()
	mr.Close()
	ok, _, err := New(rdb, 1).Allow(context.Background(), "1.2.3.4")
	if !ok || err == nil {
		t.Fatalf("ok=%v err=%v", ok, err)
	}
}
