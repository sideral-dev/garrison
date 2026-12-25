// Package coalesce shares one in-flight call among concurrent callers without
// holding a mutex across I/O.
package coalesce

import (
	"context"
	"errors"
	"sync"
)

// ErrPanicked is returned to waiting callers when the leading caller panics.
var ErrPanicked = errors.New("coalesce: leader panicked")

// Single coalesces concurrent calls into one in-flight execution. The zero value
// is ready to use and safe for concurrent use.
//
// The leading caller runs fn inline on its own goroutine so panics propagate to
// the caller (and any recovery middleware) while waiting callers are unblocked
// with ErrPanicked and future calls proceed normally. Waiting callers stop
// waiting if their own context is cancelled.
type Single[T any] struct {
	mu       sync.Mutex
	inflight *flight[T]
}

type flight[T any] struct {
	done  chan struct{}
	value T
	err   error
}

// Do runs fn or joins the currently in-flight call. If ctx is already cancelled
// on entry, Do returns ctx.Err() without starting or joining a call.
func (s *Single[T]) Do(ctx context.Context, fn func() (T, error)) (T, error) {
	var zero T
	if err := ctx.Err(); err != nil {
		return zero, err
	}

	s.mu.Lock()
	if call := s.inflight; call != nil {
		s.mu.Unlock()
		select {
		case <-call.done:
			return call.value, call.err
		case <-ctx.Done():
			return zero, ctx.Err()
		}
	}
	call := &flight[T]{done: make(chan struct{})}
	s.inflight = call
	s.mu.Unlock()

	completed := false
	defer func() {
		if completed {
			return
		}
		s.mu.Lock()
		call.err = ErrPanicked
		if s.inflight == call {
			s.inflight = nil
		}
		close(call.done)
		s.mu.Unlock()
	}()

	value, err := fn()

	s.mu.Lock()
	call.value = value
	call.err = err
	s.inflight = nil
	close(call.done)
	completed = true
	s.mu.Unlock()

	return value, err
}
