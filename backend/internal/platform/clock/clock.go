// Package clock is the only place allowed to read the wall clock.
// Everything else takes a Clock, so tests control time.
package clock

import "time"

// Clock tells the time. Implementations must be safe for concurrent use.
type Clock interface {
	Now() time.Time
}

// System reads the wall clock in UTC. It is safe for concurrent use.
type System struct{}

// Now returns the current time in UTC.
func (System) Now() time.Time {
	return time.Now().UTC() //nolint:forbidigo // the one sanctioned call site
}
