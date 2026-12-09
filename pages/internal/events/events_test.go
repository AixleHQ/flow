package events

import (
	"context"
	"io"
	"log/slog"
	"sync"
	"testing"
	"time"

	"github.com/alicebob/miniredis/v2"
	"github.com/redis/go-redis/v9"
)

func eventually(t *testing.T, what string, cond func() bool) {
	t.Helper()
	deadline := time.Now().Add(5 * time.Second)
	for !cond() {
		if time.Now().After(deadline) {
			t.Fatalf("timed out waiting for %s", what)
		}
		time.Sleep(5 * time.Millisecond)
	}
}

func startHub(t *testing.T, prefix string) (*miniredis.Miniredis, *Hub, context.CancelFunc) {
	t.Helper()
	mr := miniredis.RunT(t)
	rdb := redis.NewClient(&redis.Options{Addr: mr.Addr()})
	hub := NewHub(rdb, prefix, slog.New(slog.NewTextHandler(io.Discard, nil)))
	ctx, cancel := context.WithCancel(context.Background())
	done := make(chan struct{})
	go func() { hub.Run(ctx); close(done) }()
	t.Cleanup(func() { cancel(); <-done; rdb.Close() })
	return mr, hub, cancel
}

func subscribers(mr *miniredis.Miniredis, channel string) int {
	return mr.PubSubNumSub(channel)[channel]
}

func receive(t *testing.T, s *Subscription) Event {
	t.Helper()
	select {
	case ev, ok := <-s.C:
		if !ok {
			t.Fatal("the subscription closed")
		}
		return ev
	case <-time.After(5 * time.Second):
		t.Fatal("no event")
	}
	return Event{}
}

func TestChannel(t *testing.T) {
	if got := Channel("", "abcdefghij"); got != "pages:events:abcdefghij" {
		t.Fatal(got)
	}
	if got := Channel("aixle_development", "abcdefghij"); got != "aixle_development:pages:events:abcdefghij" {
		t.Fatal(got)
	}
}

func TestParse(t *testing.T) {
	for name, tc := range map[string]struct {
		payload string
		typ     string
		data    string
		ok      bool
	}{
		"message":      {`{"type":"message","n":3}`, "message", `{"type":"message","n":3}`, true},
		"compacted":    {"{\n  \"type\": \"status\",\n  \"status\": \"working\"\n}", "status", `{"type":"status","status":"working"}`, true},
		"unknown type": {`{"type":"session","session_id":1}`, "", "", false},
		"no type":      {`{"n":3}`, "", "", false},
		"not json":     {`hello`, "", "", false},
		"an array":     {`["type"]`, "", "", false},
	} {
		t.Run(name, func(t *testing.T) {
			ev, err := Parse(tc.payload)
			if (err == nil) != tc.ok || ev.Type != tc.typ || string(ev.Data) != tc.data {
				t.Fatalf("Parse = %+v, %v", ev, err)
			}
		})
	}
}

func TestTheHubDeliversAPublishedEventToEveryStreamOfThePage(t *testing.T) {
	mr, hub, _ := startHub(t, "aixle_test")
	var mu sync.Mutex
	var changed []string
	hub.OnEvent = func(id string) { mu.Lock(); changed = append(changed, id); mu.Unlock() }
	ctx := context.Background()
	channel := "aixle_test:pages:events:abcdefghij"

	a, err := hub.Subscribe(ctx, "abcdefghij")
	if err != nil {
		t.Fatal(err)
	}
	b, _ := hub.Subscribe(ctx, "abcdefghij")
	other, _ := hub.Subscribe(ctx, "klmnopqrst")
	eventually(t, "the subscription", func() bool { return subscribers(mr, channel) == 1 })

	mr.Publish(channel, `{"type":"bogus"}`)
	mr.Publish(channel, `{"type":"message","n":7}`)
	for _, s := range []*Subscription{a, b} {
		if ev := receive(t, s); ev.Type != "message" || string(ev.Data) != `{"type":"message","n":7}` {
			t.Fatalf("%+v", ev)
		}
	}
	select {
	case ev := <-other.C:
		t.Fatalf("another page got %+v", ev)
	case <-time.After(50 * time.Millisecond):
	}
	mu.Lock()
	if len(changed) != 1 || changed[0] != "abcdefghij" {
		t.Fatalf("OnEvent: %v", changed)
	}
	mu.Unlock()

	a.Close()
	if subscribers(mr, channel) != 1 {
		t.Fatal("the channel was left with a stream on it")
	}
	b.Close()
	b.Close()
	eventually(t, "leaving the channel", func() bool { return subscribers(mr, channel) == 0 })
	if hub.Streams() != 1 {
		t.Fatalf("%d streams", hub.Streams())
	}
}

func TestAStreamThatFallsBehindIsClosed(t *testing.T) {
	mr, hub, _ := startHub(t, "")
	s, _ := hub.Subscribe(context.Background(), "abcdefghij")
	eventually(t, "the subscription", func() bool { return subscribers(mr, "pages:events:abcdefghij") == 1 })
	for range BufferSize {
		mr.Publish("pages:events:abcdefghij", `{"type":"status"}`)
	}
	eventually(t, "a full buffer", func() bool { return len(s.C) == BufferSize })
	mr.Publish("pages:events:abcdefghij", `{"type":"status"}`)
	eventually(t, "the hub to drop the stream", func() bool { return hub.Streams() == 0 })
	eventually(t, "the close", func() bool {
		for {
			select {
			case _, ok := <-s.C:
				if !ok {
					return true
				}
			default:
				return false
			}
		}
	})
	s.Close()
	eventually(t, "leaving the channel", func() bool { return subscribers(mr, "pages:events:abcdefghij") == 0 })
}

func TestStoppingTheHubClosesItsStreams(t *testing.T) {
	_, hub, cancel := startHub(t, "")
	s, _ := hub.Subscribe(context.Background(), "abcdefghij")
	cancel()
	eventually(t, "the close", func() bool {
		select {
		case _, ok := <-s.C:
			return !ok
		default:
			return false
		}
	})
	s.Close()
	if _, err := hub.Subscribe(context.Background(), "abcdefghij"); err == nil {
		t.Fatal("a closed hub took a subscription")
	}
}
