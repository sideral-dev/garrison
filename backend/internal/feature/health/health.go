// Package health serves the liveness and readiness probes.
package health

import (
	"context"
	"log/slog"
	"sync"
	"sync/atomic"
	"time"

	"github.com/sideral-dev/garrison/backend/internal/gen/api"
	"github.com/sideral-dev/garrison/backend/internal/platform/clock"
	"github.com/sideral-dev/garrison/backend/internal/platform/coalesce"
)

// checkTimeout bounds one readiness probe. Keep it below the kubelet probe timeout.
const checkTimeout = 2 * time.Second

// cacheTTL bounds how long a coalesced readiness probe result is reused so bursts on
// /readyz cannot exhaust the Postgres or Valkey connection pools.
const cacheTTL = 250 * time.Millisecond

// Check reports whether a dependency answers.
type Check func(ctx context.Context) error

// Handler implements the health operations of the API. It is safe for concurrent use.
type Handler struct {
	logger   *slog.Logger
	clock    clock.Clock
	postgres Check
	valkey   Check
	draining atomic.Bool

	mu      sync.Mutex
	checked time.Time
	cached  api.ReadinessChecks
	flight  coalesce.Single[api.ReadinessChecks]
}

// NewHandler returns a Handler that probes Postgres and Valkey.
func NewHandler(logger *slog.Logger, clk clock.Clock, postgres, valkey Check) *Handler {
	return &Handler{logger: logger, clock: clk, postgres: postgres, valkey: valkey}
}

// SetDraining makes readiness fail, so load balancers stop sending new requests
// while the server shuts down.
func (h *Handler) SetDraining() {
	h.draining.Store(true)
}

// GetHealth answers as long as the process runs.
func (h *Handler) GetHealth(context.Context, api.GetHealthRequestObject) (api.GetHealthResponseObject, error) {
	return api.GetHealth200JSONResponse{Status: api.HealthStatusOk}, nil
}

// GetReadiness probes every dependency in parallel, coalescing concurrent callers.
func (h *Handler) GetReadiness(ctx context.Context, _ api.GetReadinessRequestObject) (api.GetReadinessResponseObject, error) {
	if h.draining.Load() {
		checks := api.ReadinessChecks{
			Postgres: api.CheckStatusUnavailable,
			Valkey:   api.CheckStatusUnavailable,
		}
		return api.GetReadiness503JSONResponse{Status: api.CheckStatusUnavailable, Checks: checks}, nil
	}

	checks := h.probe(ctx)
	ready := !h.draining.Load() &&
		checks.Postgres == api.CheckStatusOk &&
		checks.Valkey == api.CheckStatusOk
	if !ready {
		return api.GetReadiness503JSONResponse{Status: api.CheckStatusUnavailable, Checks: checks}, nil
	}
	return api.GetReadiness200JSONResponse{Status: api.CheckStatusOk, Checks: checks}, nil
}

func (h *Handler) probe(ctx context.Context) api.ReadinessChecks {
	now := h.clock.Now()
	h.mu.Lock()
	if !h.checked.IsZero() && now.Sub(h.checked) < cacheTTL {
		checks := h.cached
		h.mu.Unlock()
		return checks
	}
	h.mu.Unlock()

	checks, err := h.flight.Do(ctx, func() (api.ReadinessChecks, error) {
		h.mu.Lock()
		if !h.checked.IsZero() && now.Sub(h.checked) < cacheTTL {
			cached := h.cached
			h.mu.Unlock()
			return cached, nil
		}
		h.mu.Unlock()

		probeCtx, cancel := context.WithTimeout(context.WithoutCancel(ctx), checkTimeout)
		defer cancel()

		var wg sync.WaitGroup
		var result api.ReadinessChecks
		wg.Go(func() { result.Postgres = h.run(probeCtx, "postgres", h.postgres) })
		wg.Go(func() { result.Valkey = h.run(probeCtx, "valkey", h.valkey) })
		wg.Wait()

		checkedAt := h.clock.Now()
		h.mu.Lock()
		h.cached = result
		h.checked = checkedAt
		h.mu.Unlock()
		return result, nil
	})
	if err != nil {
		return api.ReadinessChecks{
			Postgres: api.CheckStatusUnavailable,
			Valkey:   api.CheckStatusUnavailable,
		}
	}
	return checks
}

func (h *Handler) run(ctx context.Context, name string, check Check) api.CheckStatus {
	if err := check(ctx); err != nil {
		h.logger.WarnContext(ctx, "readiness check failed",
			slog.String("check", name),
			slog.String("error", err.Error()),
		)
		return api.CheckStatusUnavailable
	}
	return api.CheckStatusOk
}
