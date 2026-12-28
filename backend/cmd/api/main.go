// Command api is the garrison backend. It only wires packages together.
//
//	api serve        run the HTTP server
//	api migrate up   apply pending database migrations
//	api healthcheck  exit 0 when the server on this host is ready (container health probes)
//	api version      print the build version
package main

import (
	"context"
	"errors"
	"fmt"
	"log/slog"
	"net"
	"net/http"
	"net/http/pprof"
	"os"
	"os/signal"
	"runtime/debug"
	"slices"
	"syscall"
	"time"

	"golang.org/x/sync/errgroup"

	"github.com/sideral-dev/garrison/backend/db"
	"github.com/sideral-dev/garrison/backend/internal/app"
	"github.com/sideral-dev/garrison/backend/internal/platform/clock"
	"github.com/sideral-dev/garrison/backend/internal/platform/config"
	"github.com/sideral-dev/garrison/backend/internal/platform/httpserver"
	"github.com/sideral-dev/garrison/backend/internal/platform/postgres"
	"github.com/sideral-dev/garrison/backend/internal/platform/telemetry"
	"github.com/sideral-dev/garrison/backend/internal/platform/valkey"
)

const serviceName = "garrison-api"

// version is set at build time with -ldflags "-X main.version=...".
var version string

func main() {
	os.Exit(run())
}

func run() int {
	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGINT, syscall.SIGTERM)
	defer stop()

	if err := execute(ctx, os.Args[1:]); err != nil {
		fmt.Fprintf(os.Stderr, "%s: %v\n", serviceName, err)
		return 1
	}
	return 0
}

func execute(ctx context.Context, args []string) error {
	var command string
	if len(args) > 0 {
		command = args[0]
	}
	switch command {
	case "serve":
		return serve(ctx)
	case "migrate":
		if len(args) != 2 || args[1] != "up" {
			return errors.New("usage: api migrate up")
		}
		return migrate(ctx)
	case "healthcheck":
		return healthcheck(ctx)
	case "version":
		_, err := fmt.Fprintln(os.Stdout, buildVersion())
		return err
	default:
		return errors.New("usage: api <serve|migrate up|healthcheck|version>")
	}
}

// healthcheck asks the server running in this container whether it is ready. The image
// has no shell and no curl, so the binary is its own probe client.
func healthcheck(ctx context.Context) error {
	probe, err := config.LoadProbe()
	if err != nil {
		return err
	}
	target, err := probe.ReadinessURL()
	if err != nil {
		return err
	}

	ctx, cancel := context.WithTimeout(ctx, 3*time.Second)
	defer cancel()
	request, err := http.NewRequestWithContext(ctx, http.MethodGet, target, http.NoBody)
	if err != nil {
		return err
	}
	client := httpserver.NewProbeClient(3 * time.Second)
	response, err := client.Do(request)
	if err != nil {
		return err
	}
	// Only the status matters; the body is not read.
	if err := response.Body.Close(); err != nil {
		return err
	}
	if response.StatusCode != http.StatusOK {
		return fmt.Errorf("not ready: status %d", response.StatusCode)
	}
	return nil
}

// migrate applies pending migrations and exits. In Kubernetes it runs as an init
// container, with the migration role's credentials, before the server starts.
func migrate(ctx context.Context) error {
	cfg, err := config.LoadMigrate()
	if err != nil {
		return err
	}
	logger := slog.New(slog.NewJSONHandler(os.Stdout, &slog.HandlerOptions{Level: cfg.LogLevel}))

	applied, err := postgres.Migrate(ctx, cfg.DatabaseMigrateURL.Reveal(), db.Migrations(), logger)
	if err != nil {
		return err
	}
	logger.InfoContext(ctx, "database is up to date", slog.Int("applied", applied))
	return nil
}

func serve(ctx context.Context) error {
	cfg, err := config.Load()
	if err != nil {
		return err
	}

	tel, err := telemetry.Setup(ctx, telemetry.Options{
		ServiceName:    serviceName,
		ServiceVersion: buildVersion(),
		LogLevel:       cfg.LogLevel,
		LogOutput:      os.Stdout,
		ExportTraces:   cfg.Telemetry.Traces,
		ExportMetrics:  cfg.Telemetry.Metrics,
		ExportLogs:     cfg.Telemetry.Logs,
	})
	if err != nil {
		return err
	}
	logger := tel.Logger
	defer func() {
		// The signal context is already cancelled here; flushing needs its own deadline.
		flushCtx, cancel := context.WithTimeout(context.WithoutCancel(ctx), 5*time.Second)
		defer cancel()
		if err := tel.Shutdown(flushCtx); err != nil {
			fmt.Fprintf(os.Stderr, "%s: telemetry shutdown: %v\n", serviceName, err)
		}
	}()

	logger.InfoContext(ctx, "starting",
		slog.String("version", buildVersion()),
		slog.Bool("export_traces", cfg.Telemetry.Traces),
		slog.Bool("export_metrics", cfg.Telemetry.Metrics),
		slog.Bool("export_logs", cfg.Telemetry.Logs),
	)

	pool, err := postgres.Open(ctx, postgres.Options{
		URL:             cfg.DatabaseURL.Reveal(),
		MaxConns:        cfg.DatabaseMaxConns,
		ApplicationName: serviceName,
	})
	if err != nil {
		return err
	}
	defer pool.Close()

	valkeyClient, err := valkey.Open(ctx, cfg.ValkeyURL.Reveal())
	if err != nil {
		return err
	}
	defer valkeyClient.Close()

	application, err := app.New(ctx, app.Deps{
		Config:   cfg,
		Logger:   logger,
		Clock:    clock.System{},
		Postgres: pool,
		Valkey:   valkeyClient,
		Version:  buildVersion(),
	})
	if err != nil {
		return err
	}
	defer func() {
		if err := application.Close(); err != nil {
			logger.ErrorContext(ctx, "closing the application failed", slog.String("error", err.Error()))
		}
	}()
	if _, err := application.BootstrapAdmin(ctx); err != nil {
		return err
	}

	err = runServers(ctx, httpserver.Options{
		Addr:            cfg.HTTPAddr,
		Handler:         application.Handler,
		Logger:          logger,
		RequestTimeout:  cfg.RequestTimeout,
		ShutdownTimeout: cfg.ShutdownTimeout,
		OnShutdown:      application.SetDraining,
	}, cfg.DebugAddr, logger)
	if err != nil {
		return err
	}
	logger.InfoContext(ctx, "stopped")
	return nil
}

func runServers(ctx context.Context, mainOpts httpserver.Options, debugAddr string, logger *slog.Logger) error {
	grp, grpCtx := errgroup.WithContext(ctx)
	if debugAddr != "" {
		grp.Go(func() error {
			serveDebug(grpCtx, debugAddr, logger)
			return nil
		})
	}
	grp.Go(func() error {
		return httpserver.Run(grpCtx, mainOpts)
	})
	return grp.Wait()
}

// serveDebug exposes pprof on its own listener. It is off unless DEBUG_ADDR is set
// and must only ever be bound to a private address.
func serveDebug(ctx context.Context, addr string, logger *slog.Logger) {
	var lc net.ListenConfig
	listener, err := lc.Listen(ctx, "tcp", addr)
	if err != nil {
		if ctx.Err() == nil {
			logger.ErrorContext(ctx, "debug server listen failed", slog.String("error", err.Error()))
		}
		return
	}

	mux := http.NewServeMux()
	mux.HandleFunc("GET /debug/pprof/", pprof.Index)
	mux.HandleFunc("GET /debug/pprof/cmdline", pprof.Cmdline)
	mux.HandleFunc("GET /debug/pprof/profile", pprof.Profile)
	mux.HandleFunc("GET /debug/pprof/symbol", pprof.Symbol)
	mux.HandleFunc("POST /debug/pprof/symbol", pprof.Symbol) // takes addresses in the body
	mux.HandleFunc("GET /debug/pprof/trace", pprof.Trace)

	server := &http.Server{
		Handler:           mux,
		ReadHeaderTimeout: 5 * time.Second,
		IdleTimeout:       30 * time.Second,
		MaxHeaderBytes:    64 << 10,
	}
	stop := context.AfterFunc(ctx, func() {
		if err := server.Close(); err != nil {
			logger.ErrorContext(ctx, "debug server close failed", slog.String("error", err.Error()))
		}
	})
	defer stop()
	logger.InfoContext(ctx, "debug server listening", slog.String("addr", listener.Addr().String()))
	if err := server.Serve(listener); err != nil && !errors.Is(err, http.ErrServerClosed) {
		logger.ErrorContext(ctx, "debug server failed", slog.String("error", err.Error()))
	}
}

func buildVersion() string {
	if version != "" {
		return version
	}
	if info, ok := debug.ReadBuildInfo(); ok {
		if i := slices.IndexFunc(info.Settings, func(setting debug.BuildSetting) bool {
			return setting.Key == "vcs.revision" && setting.Value != ""
		}); i >= 0 {
			return info.Settings[i].Value
		}
	}
	return "dev"
}
