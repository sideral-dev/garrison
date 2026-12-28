package main

import (
	"log/slog"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"

	"github.com/sideral-dev/garrison/backend/internal/platform/webfiles"
)

func TestExecuteUsageErrors(t *testing.T) {
	t.Parallel()

	for _, args := range [][]string{nil, {"unknown"}, {"migrate"}} {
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

func TestNewHandlerServesFilesAndHealthz(t *testing.T) {
	t.Parallel()

	dir := t.TempDir()
	if err := os.WriteFile(filepath.Join(dir, "index.html"), []byte("<!doctype html><html></html>"), 0o600); err != nil {
		t.Fatalf("write index.html: %v", err)
	}
	logger := slog.New(slog.DiscardHandler)
	files, err := webfiles.Open(dir, webfiles.Options{Logger: logger, HTTPS: true})
	if err != nil {
		t.Fatalf("webfiles.Open: %v", err)
	}
	t.Cleanup(func() {
		if err := files.Close(); err != nil {
			t.Errorf("files.Close: %v", err)
		}
	})

	var draining atomic.Bool
	handler := newHandler(files, &draining, logger)

	rec := httptest.NewRecorder()
	handler.ServeHTTP(rec, httptest.NewRequestWithContext(t.Context(), http.MethodGet, "/healthz", http.NoBody))
	if rec.Code != http.StatusOK || !strings.Contains(rec.Body.String(), `"ok"`) {
		t.Fatalf("GET /healthz = %d %q, want 200 ok", rec.Code, rec.Body.String())
	}

	draining.Store(true)
	rec = httptest.NewRecorder()
	handler.ServeHTTP(rec, httptest.NewRequestWithContext(t.Context(), http.MethodGet, "/healthz", http.NoBody))
	if rec.Code != http.StatusServiceUnavailable {
		t.Fatalf("draining GET /healthz = %d, want 503", rec.Code)
	}

	rec = httptest.NewRecorder()
	handler.ServeHTTP(rec, httptest.NewRequestWithContext(t.Context(), http.MethodGet, "/", http.NoBody))
	if rec.Code != http.StatusOK || !strings.Contains(rec.Body.String(), "<!doctype html>") {
		t.Fatalf("GET / = %d %q, want 200 index.html", rec.Code, rec.Body.String())
	}
	if rec.Header().Get("Cross-Origin-Opener-Policy") != "same-origin" {
		t.Errorf("COOP = %q, want same-origin", rec.Header().Get("Cross-Origin-Opener-Policy"))
	}
}

func TestHealthcheckStatusesAndNoRedirect(t *testing.T) {
	cases := []struct {
		name    string
		handler http.HandlerFunc
		wantErr string
	}{
		{
			name:    "healthy",
			handler: func(w http.ResponseWriter, _ *http.Request) { w.WriteHeader(http.StatusOK) },
		},
		{
			name:    "draining",
			handler: func(w http.ResponseWriter, _ *http.Request) { w.WriteHeader(http.StatusServiceUnavailable) },
			wantErr: "status 503",
		},
		{
			name: "redirect is not followed",
			handler: func(w http.ResponseWriter, r *http.Request) {
				if r.URL.Path == "/healthz" {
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
