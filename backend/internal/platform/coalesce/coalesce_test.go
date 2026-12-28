package coalesce_test

import (
	"context"
	"errors"
	"sync"
	"sync/atomic"
	"testing"
	"testing/synctest"

	"github.com/sideral-dev/garrison/backend/internal/platform/coalesce"
)

func TestSingleCoalescesConcurrentCallers(t *testing.T) {
	t.Parallel()

	synctest.Test(t, func(t *testing.T) {
		var s coalesce.Single[int]
		var calls atomic.Int64
		release := make(chan struct{})

		const callers = 8
		var wg sync.WaitGroup
		for range callers {
			wg.Go(func() {
				got, err := s.Do(t.Context(), func() (int, error) {
					calls.Add(1)
					<-release
					return 42, nil
				})
				if err != nil {
					t.Errorf("Do error = %v, want nil", err)
				}
				if got != 42 {
					t.Errorf("Do value = %d, want 42", got)
				}
			})
		}

		// Wait until the leader is blocked on release and every other caller is waiting on it.
		synctest.Wait()
		close(release)
		wg.Wait()

		if got := calls.Load(); got != 1 {
			t.Errorf("fn ran %d times, want 1", got)
		}
	})
}

func TestSingleWaiterHonoursContextCancellation(t *testing.T) {
	t.Parallel()

	synctest.Test(t, func(t *testing.T) {
		var s coalesce.Single[string]
		release := make(chan struct{})

		var leaderWG sync.WaitGroup
		leaderWG.Go(func() {
			got, err := s.Do(t.Context(), func() (string, error) {
				<-release
				return "ok", nil
			})
			if err != nil || got != "ok" {
				t.Errorf("leader Do = (%q, %v), want (%q, nil)", got, err, "ok")
			}
		})
		defer func() {
			close(release)
			leaderWG.Wait()
		}()
		synctest.Wait()

		waiterCtx, cancel := context.WithCancel(t.Context())
		cancel()
		if _, err := s.Do(waiterCtx, func() (string, error) {
			t.Error("cancelled waiter must not invoke fn")
			return "", nil
		}); !errors.Is(err, context.Canceled) {
			t.Errorf("waiter Do error = %v, want context.Canceled", err)
		}

		// An active waiter whose context cancels mid-flight also returns promptly.
		midCtx, midCancel := context.WithCancel(t.Context())
		var midErr error
		var midWG sync.WaitGroup
		midWG.Go(func() {
			_, midErr = s.Do(midCtx, func() (string, error) { return "", nil })
		})
		synctest.Wait()
		midCancel()
		midWG.Wait()
		if !errors.Is(midErr, context.Canceled) {
			t.Errorf("mid-flight waiter Do error = %v, want context.Canceled", midErr)
		}
	})
}

func TestSingleCancelledLeaderDoesNotRun(t *testing.T) {
	t.Parallel()

	var s coalesce.Single[int]
	ctx, cancel := context.WithCancel(t.Context())
	cancel()

	var ran atomic.Bool
	_, err := s.Do(ctx, func() (int, error) {
		ran.Store(true)
		return 1, nil
	})
	if !errors.Is(err, context.Canceled) {
		t.Errorf("Do(cancelled) error = %v, want context.Canceled", err)
	}
	if ran.Load() {
		t.Error("Do(cancelled) ran fn")
	}
}

func TestSinglePanicUnblocksWaitersAndAllowsRetry(t *testing.T) {
	t.Parallel()

	synctest.Test(t, func(t *testing.T) {
		var s coalesce.Single[string]
		triggerPanic := make(chan struct{})

		var leaderWG sync.WaitGroup
		var panicked atomic.Bool
		leaderWG.Go(func() {
			defer func() {
				if recover() != nil {
					panicked.Store(true)
				}
			}()
			_, _ = s.Do(t.Context(), func() (string, error) { //nolint:errcheck // panics before returning
				<-triggerPanic
				panic("boom")
			})
		})
		synctest.Wait()

		var waiterErr error
		var waiterWG sync.WaitGroup
		waiterWG.Go(func() {
			_, waiterErr = s.Do(t.Context(), func() (string, error) { return "should-not-run", nil })
		})
		synctest.Wait()

		close(triggerPanic)
		leaderWG.Wait()
		waiterWG.Wait()

		if !panicked.Load() {
			t.Fatal("leader did not panic")
		}
		if !errors.Is(waiterErr, coalesce.ErrPanicked) {
			t.Errorf("waiter error = %v, want ErrPanicked", waiterErr)
		}

		got, err := s.Do(t.Context(), func() (string, error) { return "recovered", nil })
		if err != nil || got != "recovered" {
			t.Fatalf("subsequent Do = (%q, %v), want (%q, nil)", got, err, "recovered")
		}
	})
}
