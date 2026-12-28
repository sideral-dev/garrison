package ratelimit_test

import (
	"strings"
	"testing"
	"time"

	valkeygo "github.com/valkey-io/valkey-go"

	"github.com/sideral-dev/garrison/backend/internal/platform/ratelimit"
	"github.com/sideral-dev/garrison/backend/internal/testenv"
)

func TestMain(m *testing.M) { testenv.Run(m) }

func TestLimitUnmarshalText(t *testing.T) {
	t.Parallel()

	valid := []struct {
		input string
		want  ratelimit.Limit
	}{
		{"10/1m", ratelimit.Limit{Count: 10, Window: time.Minute}},
		{"1/1s", ratelimit.Limit{Count: 1, Window: time.Second}},
		{" 300 /1h", ratelimit.Limit{Count: 300, Window: time.Hour}},
	}
	for _, tt := range valid {
		var got ratelimit.Limit
		if err := got.UnmarshalText([]byte(tt.input)); err != nil || got != tt.want {
			t.Errorf("UnmarshalText(%q) = %+v, %v; want %+v", tt.input, got, err, tt.want)
		}
	}
	if got := (ratelimit.Limit{Count: 10, Window: time.Minute}).String(); got != "10/1m0s" {
		t.Errorf("String() = %q", got)
	}

	for _, input := range []string{"", "10", "10/", "/1m", "0/1m", "-1/1m", "ten/1m", "10/minute", "10/10ms", "10/0s"} {
		var got ratelimit.Limit
		if err := got.UnmarshalText([]byte(input)); err == nil {
			t.Errorf("UnmarshalText(%q) must fail, got %+v", input, got)
		}
	}
}

func TestLimiterAllow(t *testing.T) {
	t.Parallel()
	limiter := ratelimit.New(testenv.Valkey(t))
	limit := ratelimit.Limit{Count: 3, Window: time.Minute}

	for i := range 3 {
		result, err := limiter.Allow(t.Context(), "test", "203.0.113.7", limit)
		if err != nil || !result.Allowed {
			t.Fatalf("event %d: %+v, %v; want allowed", i+1, result, err)
		}
	}

	result, err := limiter.Allow(t.Context(), "test", "203.0.113.7", limit)
	if err != nil {
		t.Fatalf("Allow: %v", err)
	}
	if result.Allowed {
		t.Fatal("the fourth event must be refused")
	}
	if result.RetryAfter <= 0 || result.RetryAfter > limit.Window {
		t.Errorf("RetryAfter = %v, want within the window", result.RetryAfter)
	}

	// Another subject, and the same subject in another scope, have their own counters.
	for _, other := range [][2]string{{"test", "198.51.100.9"}, {"other-scope", "203.0.113.7"}} {
		result, err := limiter.Allow(t.Context(), other[0], other[1], limit)
		if err != nil || !result.Allowed {
			t.Errorf("%v must have its own counter: %+v, %v", other, result, err)
		}
	}
}

func TestLimiterWindowEnds(t *testing.T) {
	t.Parallel()
	limiter := ratelimit.New(testenv.Valkey(t))
	limit := ratelimit.Limit{Count: 1, Window: time.Second}

	if result, err := limiter.Allow(t.Context(), "test", "subject", limit); err != nil || !result.Allowed {
		t.Fatalf("first event: %+v, %v", result, err)
	}
	refused, err := limiter.Allow(t.Context(), "test", "subject", limit)
	if err != nil || refused.Allowed {
		t.Fatalf("second event: %+v, %v; want refused", refused, err)
	}

	// The window is kept by Valkey, so this test waits for real time to pass.
	timer := time.NewTimer(refused.RetryAfter + 100*time.Millisecond)
	defer timer.Stop()
	select {
	case <-timer.C:
	case <-t.Context().Done():
		t.Fatal("test cancelled")
	}

	if result, err := limiter.Allow(t.Context(), "test", "subject", limit); err != nil || !result.Allowed {
		t.Errorf("after the window: %+v, %v; want allowed", result, err)
	}
}

func TestLimiterKeysHoldNoPersonalData(t *testing.T) {
	t.Parallel()
	client := testenv.Valkey(t)
	limiter := ratelimit.New(client)

	const subject = "alice@example.com"
	if _, err := limiter.Allow(t.Context(), "login-user", subject, ratelimit.Limit{Count: 5, Window: time.Minute}); err != nil {
		t.Fatalf("Allow: %v", err)
	}

	// SCAN is not in the application user's ACL (no dangerous commands), so look the key up
	// the way a curious operator would: it must not be derivable without hashing.
	_, err := client.Do(t.Context(), client.B().Get().Key("garrison:ratelimit:login-user:"+subject).Build()).ToString()
	if !valkeygo.IsValkeyNil(err) {
		t.Errorf("a key containing the plain subject exists or lookup failed (err=%v)", err)
	}
}

func TestLimiterReportsValkeyFailures(t *testing.T) {
	t.Parallel()
	client := testenv.Valkey(t)
	limiter := ratelimit.New(client)
	client.Close()

	_, err := limiter.Allow(t.Context(), "test", "subject", ratelimit.Limit{Count: 1, Window: time.Minute})
	if err == nil || !strings.HasPrefix(err.Error(), "ratelimit:") {
		t.Errorf("error = %v, want a ratelimit error so callers refuse the request", err)
	}
}
