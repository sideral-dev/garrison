package health_test

import (
	"bytes"
	"context"
	"errors"
	"log/slog"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/sideral-dev/garrison/backend/internal/feature/health"
	"github.com/sideral-dev/garrison/backend/internal/gen/api"
	"github.com/sideral-dev/garrison/backend/internal/platform/clock"
	"github.com/sideral-dev/garrison/backend/internal/platform/clock/clocktest"
)

func up(context.Context) error { return nil }

func down(context.Context) error { return errors.New("connection refused") }

func TestGetHealth(t *testing.T) {
	t.Parallel()

	handler := health.NewHandler(slog.New(slog.DiscardHandler), clock.System{}, down, down)
	res, err := handler.GetHealth(t.Context(), api.GetHealthRequestObject{})
	if err != nil {
		t.Fatalf("GetHealth: %v", err)
	}
	if got, ok := res.(api.GetHealth200JSONResponse); !ok || got.Status != api.HealthStatusOk {
		t.Errorf("liveness must not depend on any check, got %#v", res)
	}
}

func TestGetReadiness(t *testing.T) {
	t.Parallel()

	tests := []struct {
		name         string
		postgres     health.Check
		valkey       health.Check
		draining     bool
		wantReady    bool
		wantPostgres api.CheckStatus
		wantValkey   api.CheckStatus
	}{
		{name: "all up", postgres: up, valkey: up, wantReady: true, wantPostgres: api.CheckStatusOk, wantValkey: api.CheckStatusOk},
		{name: "postgres down", postgres: down, valkey: up, wantPostgres: api.CheckStatusUnavailable, wantValkey: api.CheckStatusOk},
		{name: "valkey down", postgres: up, valkey: down, wantPostgres: api.CheckStatusOk, wantValkey: api.CheckStatusUnavailable},
		{name: "draining", postgres: up, valkey: up, draining: true, wantPostgres: api.CheckStatusUnavailable, wantValkey: api.CheckStatusUnavailable},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			t.Parallel()

			var logged bytes.Buffer
			handler := health.NewHandler(slog.New(slog.NewJSONHandler(&logged, nil)), clock.System{}, tt.postgres, tt.valkey)
			if tt.draining {
				handler.SetDraining()
			}

			res, err := handler.GetReadiness(t.Context(), api.GetReadinessRequestObject{})
			if err != nil {
				t.Fatalf("GetReadiness: %v", err)
			}

			var body api.Readiness
			switch typed := res.(type) {
			case api.GetReadiness200JSONResponse:
				if !tt.wantReady {
					t.Fatal("got 200, want 503")
				}
				body = api.Readiness(typed)
			case api.GetReadiness503JSONResponse:
				if tt.wantReady {
					t.Fatal("got 503, want 200")
				}
				body = api.Readiness(typed)
			default:
				t.Fatalf("unexpected response type %T", res)
			}

			if body.Checks.Postgres != tt.wantPostgres || body.Checks.Valkey != tt.wantValkey {
				t.Errorf("checks = %+v", body.Checks)
			}
			failedCheck := !tt.draining && (tt.wantPostgres != api.CheckStatusOk || tt.wantValkey != api.CheckStatusOk)
			if failedCheck != strings.Contains(logged.String(), "readiness check failed") {
				t.Errorf("a failed check must be logged, and only then; log: %s", logged.String())
			}
		})
	}
}

func TestGetReadinessCoalescesAndCaches(t *testing.T) {
	t.Parallel()

	clk := clocktest.NewFake(time.Date(2026, 12, 22, 10, 0, 0, 0, time.UTC))
	var calls atomic.Int64
	entered := make(chan struct{})
	gate := make(chan struct{})
	check := func(context.Context) error {
		if calls.Add(1) == 1 {
			close(entered)
		}
		<-gate
		return nil
	}
	handler := health.NewHandler(slog.New(slog.DiscardHandler), clk, check, up)

	var wg sync.WaitGroup
	for range 8 {
		wg.Go(func() {
			res, err := handler.GetReadiness(t.Context(), api.GetReadinessRequestObject{})
			if err != nil {
				t.Errorf("GetReadiness: %v", err)
			}
			if _, ok := res.(api.GetReadiness200JSONResponse); !ok {
				t.Errorf("got %T, want 200", res)
			}
		})
	}
	// Let the first call enter check, then release all coalesced callers.
	<-entered
	close(gate)
	wg.Wait()
	if got := calls.Load(); got != 1 {
		t.Errorf("concurrent readiness checks ran %d times, want 1", got)
	}
	// Within cacheTTL, another call reuses the cached result.
	if _, err := handler.GetReadiness(t.Context(), api.GetReadinessRequestObject{}); err != nil {
		t.Fatalf("cached GetReadiness: %v", err)
	}
	if got := calls.Load(); got != 1 {
		t.Errorf("cached readiness check ran %d times, want 1", got)
	}
	// Past cacheTTL, a new check runs.
	clk.Advance(time.Second)
	if _, err := handler.GetReadiness(t.Context(), api.GetReadinessRequestObject{}); err != nil {
		t.Fatalf("expired cache GetReadiness: %v", err)
	}
	if got := calls.Load(); got != 2 {
		t.Errorf("expired cache readiness check ran %d times, want 2", got)
	}
}

func TestGetReadinessBoundsSlowChecks(t *testing.T) {
	t.Parallel()

	var started atomic.Bool
	slow := func(ctx context.Context) error {
		started.Store(true)
		<-ctx.Done()
		return ctx.Err()
	}
	handler := health.NewHandler(slog.New(slog.DiscardHandler), clock.System{}, slow, up)

	ctx, cancel := context.WithCancel(t.Context())
	cancel() // the handler must give up as soon as its context ends
	res, err := handler.GetReadiness(ctx, api.GetReadinessRequestObject{})
	if err != nil {
		t.Fatalf("GetReadiness: %v", err)
	}
	if _, ok := res.(api.GetReadiness503JSONResponse); !ok {
		t.Errorf("a check that does not answer must make readiness fail, got %T", res)
	}
	if started.Load() {
		t.Error("a cancelled readiness request must not start a slow probe")
	}
}

type panicOnceClock struct {
	calls atomic.Int64
}

func (c *panicOnceClock) Now() time.Time {
	if c.calls.Add(1) == 2 {
		panic("boom")
	}
	return time.Date(2026, 12, 22, 10, 0, 0, 0, time.UTC)
}

func TestGetReadinessPanicDoesNotWedgeFutureCalls(t *testing.T) {
	t.Parallel()

	handler := health.NewHandler(slog.New(slog.DiscardHandler), &panicOnceClock{}, up, up)

	func() {
		defer func() {
			if recover() == nil {
				t.Fatal("expected first call to panic")
			}
		}()
		if _, err := handler.GetReadiness(t.Context(), api.GetReadinessRequestObject{}); err != nil {
			t.Errorf("unexpected error before panic: %v", err)
		}
	}()

	ctx, cancel := context.WithTimeout(t.Context(), 200*time.Millisecond)
	defer cancel()
	res, err := handler.GetReadiness(ctx, api.GetReadinessRequestObject{})
	if err != nil {
		t.Fatalf("second GetReadiness: %v", err)
	}
	if _, ok := res.(api.GetReadiness200JSONResponse); !ok {
		t.Errorf("second GetReadiness after leader panic = %T, want 200", res)
	}
}
