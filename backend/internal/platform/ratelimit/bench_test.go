package ratelimit_test

import (
	"testing"
	"time"

	"github.com/sideral-dev/garrison/backend/internal/platform/ratelimit"
	"github.com/sideral-dev/garrison/backend/internal/testenv"
)

// One Allow is one round trip to Valkey; every request that is not a probe pays for it.
func BenchmarkLimiterAllow(b *testing.B) {
	limiter := ratelimit.New(testenv.Valkey(b))
	limit := ratelimit.Limit{Count: 1 << 30, Window: time.Minute}
	ctx := b.Context()
	// The client sends each command on one of four connections, picked at random and
	// opened on first use, and loads the script on the first call. Without this the
	// set-up would be counted in whichever iteration met it first.
	for range 64 {
		if _, err := limiter.Allow(ctx, "api", "session:benchmark", limit); err != nil {
			b.Fatalf("Allow: %v", err)
		}
	}

	for b.Loop() {
		result, err := limiter.Allow(ctx, "api", "session:benchmark", limit)
		if err != nil || !result.Allowed {
			b.Fatalf("Allow = %+v, %v; want allowed", result, err)
		}
	}
}
