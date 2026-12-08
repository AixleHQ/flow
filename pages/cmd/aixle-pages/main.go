// Command aixle-pages serves every host of the pages domain: the pages' shells, canvases
// and live apps (docs/design/interactive-pages.md §6.2).
package main

import (
	"context"
	"errors"
	"fmt"
	"log/slog"
	"net"
	"net/http"
	"os"
	"os/signal"
	"syscall"
	"time"

	"github.com/redis/go-redis/v9"

	"github.com/aixlehq/aixle-pages/internal/admin"
	"github.com/aixlehq/aixle-pages/internal/config"
	"github.com/aixlehq/aixle-pages/internal/events"
	"github.com/aixlehq/aixle-pages/internal/host"
	"github.com/aixlehq/aixle-pages/internal/rails"
	"github.com/aixlehq/aixle-pages/internal/ratelimit"
	"github.com/aixlehq/aixle-pages/internal/server"
	"github.com/aixlehq/aixle-pages/internal/signing"
	"github.com/aixlehq/aixle-pages/internal/storage"
)

func main() {
	logger := slog.New(slog.NewJSONHandler(os.Stdout, nil))
	if err := run(logger); err != nil {
		logger.Error("aixle-pages stopped", "error", err.Error())
		os.Exit(1)
	}
}

func run(logger *slog.Logger) error {
	cfg, err := config.FromEnv(os.Getenv)
	if err != nil {
		return fmt.Errorf("configuration: %w", err)
	}
	redisOptions, err := redis.ParseURL(cfg.RedisURL)
	if err != nil {
		return errors.New("PAGES_REDIS_URL is not a Redis URL")
	}
	redis.SetLogger(redisLog{logger})
	rdb := redis.NewClient(redisOptions)
	defer rdb.Close()

	var store storage.Store
	switch cfg.Storage {
	case config.StorageS3:
		s3, err := storage.NewS3(context.Background(), cfg.S3Bucket, cfg.S3Region, cfg.S3Prefix, cfg.S3Endpoint)
		if err != nil {
			return fmt.Errorf("storage: %w", err)
		}
		store = s3
	default:
		store = storage.NewDir(cfg.StorageDir)
	}

	client := rails.New(cfg.RailsURL, cfg.InternalToken)
	pages := rails.NewPageCache(client.Page)
	hub := events.NewHub(rdb, cfg.RedisChannelPrefix, logger)
	hub.OnEvent = pages.Invalidate
	srv := server.New(server.Options{
		Domain:     host.NewDomain(cfg.Domain),
		Insecure:   cfg.Insecure,
		AppOrigin:  cfg.AppOrigin,
		TrustProxy: cfg.TrustProxy,
		AbuseEmail: cfg.AbuseEmail,
		Rails:      client,
		Pages:      pages,
		Signer:     signing.New(cfg.SigningKey),
		Store:      store,
		Limiter:    ratelimit.New(rdb, cfg.RatePerMin),
		Hub:        hub,
		Ping:       func(ctx context.Context) error { return rdb.Ping(ctx).Err() },
		Logger:     logger,
	})

	// No WriteTimeout: event streams and proxied app connections are long-lived; each
	// stream bounds its own writes.
	public := &http.Server{Handler: srv, ReadHeaderTimeout: 10 * time.Second, IdleTimeout: 120 * time.Second}
	adminServer := &http.Server{Handler: admin.Handler(srv), ReadHeaderTimeout: 10 * time.Second}
	publicLn, err := net.Listen("tcp", cfg.Listen)
	if err != nil {
		return err
	}
	adminLn, err := net.Listen("tcp", cfg.AdminListen)
	if err != nil {
		return err
	}
	if cfg.AppOrigin == "" {
		logger.Warn("PAGES_APP_ORIGIN is not set: no Flow screen can frame pages")
	}
	logger.Info("aixle-pages starting", "listen", cfg.Listen, "admin_listen", cfg.AdminListen, "domain", cfg.Domain,
		"storage", cfg.Storage, "insecure", cfg.Insecure, "trust_proxy", cfg.TrustProxy, "rate_per_min", cfg.RatePerMin)

	background, stopBackground := context.WithCancel(context.Background())
	defer stopBackground()
	go hub.Run(background)

	failed := make(chan error, 2)
	go func() { failed <- fmt.Errorf("public server: %w", public.Serve(publicLn)) }()
	go func() { failed <- fmt.Errorf("admin server: %w", adminServer.Serve(adminLn)) }()

	stop, cancel := signal.NotifyContext(context.Background(), syscall.SIGINT, syscall.SIGTERM)
	defer cancel()
	select {
	case err := <-failed:
		return err
	case <-stop.Done():
	}

	logger.Info("shutting down")
	srv.Drain()
	ctx, done := context.WithTimeout(context.Background(), 15*time.Second)
	defer done()
	if err := public.Shutdown(ctx); err != nil {
		logger.Warn("connections left after the shutdown wait; closing them")
		public.Close()
	}
	adminServer.Shutdown(ctx)
	return nil
}

// redisLog routes go-redis's log lines to the service's JSON logger.
type redisLog struct{ logger *slog.Logger }

func (l redisLog) Printf(ctx context.Context, format string, v ...interface{}) {
	l.logger.WarnContext(ctx, fmt.Sprintf(format, v...), "component", "redis")
}
