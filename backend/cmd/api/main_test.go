package main

import (
	"context"
	"log/slog"
	"net"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/sideral-dev/garrison/backend/internal/platform/httpserver"
)

func TestExecuteUsageErrors(t *testing.T) {
	t.Parallel()

	for _, args := range [][]string{nil, {"unknown"}, {"migrate"}, {"migrate", "down"}, {"migrate", "up", "extra"}} {
		if err := execute(t.Context(), args); err == nil {
			t.Errorf("execute(%v) = nil, want a usage error", args)
		}
	}
}

func TestBuildVersion(t *testing.T) {
	t.Parallel()

	if got := buildVersion(); got == "" {
		t.Error("buildVersion() returned empty string")
	}
}

func TestHealthcheckStatusesAndNoRedirect(t *testing.T) {
	cases := []struct {
		name    string
		handler http.HandlerFunc
		wantErr string
	}{
		{
			name:    "ready",
			handler: func(w http.ResponseWriter, _ *http.Request) { w.WriteHeader(http.StatusOK) },
		},
		{
			name:    "not ready",
			handler: func(w http.ResponseWriter, _ *http.Request) { w.WriteHeader(http.StatusServiceUnavailable) },
			wantErr: "status 503",
		},
		{
			name: "redirect is not followed",
			handler: func(w http.ResponseWriter, r *http.Request) {
				if r.URL.Path == "/readyz" {
					http.Redirect(w, r, "/other", http.StatusFound)
					return
				}
				w.WriteHeader(http.StatusOK)
			},
			wantErr: "status 302",
		},
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			server := httptest.NewServer(tc.handler)
			t.Cleanup(server.Close)

			_, port, err := net.SplitHostPort(server.Listener.Addr().String())
			if err != nil {
				t.Fatalf("split host port: %v", err)
			}
			t.Setenv("HTTP_ADDR", ":"+port)

			err = healthcheck(t.Context())
			if tc.wantErr == "" {
				if err != nil {
					t.Fatalf("healthcheck = %v, want nil", err)
				}
				return
			}
			if err == nil || !strings.Contains(err.Error(), tc.wantErr) {
				t.Fatalf("healthcheck = %v, want error containing %q", err, tc.wantErr)
			}
		})
	}
}

func TestRunServersStopsDebugWhenMainFails(t *testing.T) {
	t.Parallel()

	var lc net.ListenConfig
	taken, err := lc.Listen(t.Context(), "tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatalf("listen: %v", err)
	}
	t.Cleanup(func() {
		if err := taken.Close(); err != nil {
			t.Errorf("close listener: %v", err)
		}
	})

	ctx, cancel := context.WithTimeout(t.Context(), 500*time.Millisecond)
	defer cancel()

	err = runServers(ctx, httpserver.Options{
		Addr:            taken.Addr().String(),
		Handler:         http.NotFoundHandler(),
		Logger:          slog.New(slog.DiscardHandler),
		RequestTimeout:  time.Second,
		ShutdownTimeout: time.Second,
	}, "127.0.0.1:0", slog.New(slog.DiscardHandler))
	if err == nil {
		t.Fatal("runServers = nil, want listen error")
	}
	if ctx.Err() != nil {
		t.Fatalf("runServers hung until parent context expired (%v) instead of shutting down debug server when main failed: %v", ctx.Err(), err)
	}
}
