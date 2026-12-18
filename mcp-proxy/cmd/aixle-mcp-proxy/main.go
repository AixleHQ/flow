// Command aixle-mcp-proxy is the MCP proxy (docs/design/mcp-step-tool-allowlist.md §4.2):
// agent containers reach their sessions' remote MCP servers through it, and it holds the
// servers' credentials and enforces the sessions' tool limits. It is reached only from
// inside the cluster: by agent containers, and by runner sessions through the runner relay's
// callback proxy.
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

	"github.com/aixlehq/aixle-mcp-proxy/internal/admin"
	"github.com/aixlehq/aixle-mcp-proxy/internal/proxy"
)

// drainTime is how long open requests get to finish on shutdown. An open GET stream ends
// with it; the agent's client opens a new one.
const drainTime = 25 * time.Second

func main() {
	logger := slog.New(slog.NewJSONHandler(os.Stdout, nil))
	if err := run(logger); err != nil {
		logger.Error("aixle-mcp-proxy stopped", "error", err.Error())
		os.Exit(1)
	}
}

func run(logger *slog.Logger) error {
	cfg, err := proxy.ConfigFromEnv(os.Getenv)
	if err != nil {
		return fmt.Errorf("configuration: %w", err)
	}
	metrics := proxy.NewMetrics()
	authorizer := proxy.NewRailsAuthorizer(cfg.RailsURL, cfg.InternalToken)
	authorizer.Observe = func(status string, d time.Duration) {
		metrics.AuthorizationSeconds.WithLabelValues(status).Observe(d.Seconds())
	}
	server := proxy.New(proxy.Options{
		Authorizer:            proxy.NewCachingAuthorizer(authorizer, cfg.AuthCache),
		AllowPrivateUpstreams: cfg.AllowPrivateUpstreams,
		Logger:                logger,
		Metrics:               metrics,
		ReadIdle:              cfg.ReadIdle,
	})

	public := &http.Server{Handler: server.Handler(), ReadHeaderTimeout: 10 * time.Second}
	adminServer := &http.Server{Handler: admin.Handler(server, metrics.Registry), ReadHeaderTimeout: 10 * time.Second}
	publicLn, err := net.Listen("tcp", cfg.Listen)
	if err != nil {
		return err
	}
	adminLn, err := net.Listen("tcp", cfg.AdminListen)
	if err != nil {
		return err
	}
	logger.Info("aixle-mcp-proxy starting", "listen", cfg.Listen, "admin_listen", cfg.AdminListen,
		"allow_private_upstreams", cfg.AllowPrivateUpstreams, "read_idle", cfg.ReadIdle.String(), "auth_cache", cfg.AuthCache.String())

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

	logger.Info("shutting down: draining the open requests")
	server.Drain()
	drainCtx, drainCancel := context.WithTimeout(context.Background(), drainTime)
	defer drainCancel()
	if err := public.Shutdown(drainCtx); err != nil && !errors.Is(err, context.DeadlineExceeded) {
		logger.Warn("shutdown", "error", err.Error())
	}
	if err := server.Wait(drainCtx); err != nil {
		logger.Warn("requests were left after the grace period; closed them")
		public.Close()
	}
	shutdownCtx, shutdownCancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer shutdownCancel()
	adminServer.Shutdown(shutdownCtx)
	return nil
}
