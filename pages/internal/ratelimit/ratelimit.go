// Package ratelimit is the flood guard of the pages API (docs/design/interactive-pages.md
// §6.7): a fixed window per client address in Redis, shared by every replica. It is a
// technical guard against a broken or hostile script, generous by default (300 a
// minute); failed unlocks are throttled by the app, not here.
package ratelimit

import (
	"context"
	"strconv"
	"time"

	"github.com/redis/go-redis/v9"
)

// KeyPrefix starts every counter's key: `pages:rate:<address>:<window>`.
const KeyPrefix = "pages:rate:"

// Limiter counts requests per key in fixed windows.
type Limiter struct {
	rdb    redis.Cmdable
	limit  int
	window time.Duration
	// Now is replaced in tests.
	Now func() time.Time
}

// New returns a Limiter of limit requests a minute.
func New(rdb redis.Cmdable, limit int) *Limiter {
	return &Limiter{rdb: rdb, limit: limit, window: time.Minute, Now: time.Now}
}

// Allow counts one request for key. When the window is full it answers false and how
// long until the next one opens.
func (l *Limiter) Allow(ctx context.Context, key string) (bool, time.Duration, error) {
	now := l.Now()
	size := int64(l.window / time.Second)
	bucket := now.Unix() / size
	redisKey := KeyPrefix + key + ":" + strconv.FormatInt(bucket, 10)
	var incr *redis.IntCmd
	_, err := l.rdb.TxPipelined(ctx, func(p redis.Pipeliner) error {
		incr = p.Incr(ctx, redisKey)
		p.Expire(ctx, redisKey, l.window+10*time.Second)
		return nil
	})
	if err != nil {
		return true, 0, err
	}
	if incr.Val() <= int64(l.limit) {
		return true, 0, nil
	}
	retry := time.Unix((bucket+1)*size, 0).Sub(now)
	if retry < time.Second {
		retry = time.Second
	}
	return false, retry, nil
}
