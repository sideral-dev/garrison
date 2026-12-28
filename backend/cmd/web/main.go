// Command web serves the release web build of garrison from a read-only distroless container.
//
//	web serve        run the static HTTP server
//	web healthcheck  exit 0 when the server on this host is healthy (container health probes)
//	web version      print the build version
package main

import (
	"context"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"net/http"
	"os"
	"os/signal"
	"runtime/debug"
	"slices"
	"sync/atomic"
	"syscall"
	"time"

	"github.com/sideral-dev/garrison/backend/internal/platform/config"
	"github.com/sideral-dev/garrison/backend/internal/platform/httpserver"
	"github.com/sideral-dev/garrison/backend/internal/platform/webfiles"
)

const serviceName = "garrison-web"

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
	case "healthcheck":
		return healthcheck(ctx)
	case "version":
		_, err := fmt.Fprintln(os.Stdout, buildVersion())
		return err
	default:
		return errors.New("usage: web <serve|healthcheck|version>")
	}
}

func healthcheck(ctx context.Context) error {
	probe, err := config.LoadProbe()
	if err != nil {
		return err
	}
	target, err := probe.HealthURL()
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
	if err := response.Body.Close(); err != nil {
		return err
	}
	if response.StatusCode != http.StatusOK {
		return fmt.Errorf("not healthy: status %d", response.StatusCode)
	}
	return nil
}

func serve(ctx context.Context) error {
	cfg, err := config.LoadWeb()
	if err != nil {
		return err
	}
	logger := slog.New(slog.NewJSONHandler(os.Stdout, &slog.HandlerOptions{Level: cfg.LogLevel}))

	files, err := webfiles.Open(cfg.WebDir, webfiles.Options{
		Logger: logger,
		HTTPS:  cfg.HTTPS,
	})
	if err != nil {
		return err
	}
	defer func() {
		if err := files.Close(); err != nil {
			logger.ErrorContext(ctx, "closing web files failed", slog.String("error", err.Error()))
		}
	}()

	var draining atomic.Bool
	handler := newHandler(files, &draining, logger)

	logger.InfoContext(ctx, "starting",
		slog.String("version", buildVersion()),
		slog.String("addr", cfg.HTTPAddr),
	)
	err = httpserver.Run(ctx, httpserver.Options{
		Addr:            cfg.HTTPAddr,
		Handler:         handler,
		Logger:          logger,
		ShutdownTimeout: cfg.ShutdownTimeout,
		OnShutdown:      func() { draining.Store(true) },
	})
	if err != nil {
		return err
	}
	logger.InfoContext(ctx, "stopped")
	return nil
}

func newHandler(files http.Handler, draining *atomic.Bool, logger *slog.Logger) http.Handler {
	mux := http.NewServeMux()
	probe := func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		w.Header().Set("Cache-Control", "no-store")
		if draining.Load() {
			w.WriteHeader(http.StatusServiceUnavailable)
			if r.Method != http.MethodHead {
				if _, err := io.WriteString(w, "{\"status\":\"draining\"}\n"); err != nil {
					logger.ErrorContext(r.Context(), "writing probe response failed", slog.String("error", err.Error()))
				}
			}
			return
		}
		w.WriteHeader(http.StatusOK)
		if r.Method != http.MethodHead {
			if _, err := io.WriteString(w, "{\"status\":\"ok\"}\n"); err != nil {
				logger.ErrorContext(r.Context(), "writing probe response failed", slog.String("error", err.Error()))
			}
		}
	}
	mux.HandleFunc("GET /healthz", probe)
	mux.HandleFunc("HEAD /healthz", probe)
	mux.Handle("/", files)
	return httpserver.Recover(logger, httpserver.NewProblems(logger))(mux)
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
