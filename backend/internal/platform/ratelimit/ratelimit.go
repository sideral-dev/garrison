// Package ratelimit counts events per key in Valkey and says when a limit is passed.
package ratelimit

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"strconv"
	"strings"
	"time"

	valkeygo "github.com/valkey-io/valkey-go"

	"github.com/sideral-dev/garrison/backend/internal/platform/valkey"
)

// Limit allows Count events per Window.
type Limit struct {
	Count  int
	Window time.Duration
}

// maxWindow matches RetryAfter maximum (86400 seconds) in api/openapi.yaml.
const maxWindow = 24 * time.Hour

// UnmarshalText parses "<count>/<window>", for example "10/1m".
func (l *Limit) UnmarshalText(text []byte) error {
	count, window, found := strings.Cut(string(text), "/")
	if !found {
		return errors.New(`want "<count>/<window>", for example 10/1m`)
	}
	parsedCount, err := strconv.Atoi(strings.TrimSpace(count))
	if err != nil || parsedCount < 1 {
		return errors.New("the count must be a positive integer")
	}
	parsedWindow, err := time.ParseDuration(strings.TrimSpace(window))
	if err != nil || parsedWindow < time.Second || parsedWindow > maxWindow {
		return errors.New("the window must be a duration from 1s to 24h, for example 1m")
	}
	l.Count = parsedCount
	l.Window = parsedWindow
	return nil
}

// String formats the limit the way UnmarshalText reads it.
func (l Limit) String() string {
	return fmt.Sprintf("%d/%s", l.Count, l.Window)
}

// Result is the outcome of one Allow call.
type Result struct {
	// Allowed is false when the limit is passed.
	Allowed bool
	// RetryAfter is how long until the window ends. Set when Allowed is false.
	RetryAfter time.Duration
}

// hit counts one event in a fixed window, atomically: the first event starts the window.
// It returns the count and the milliseconds left in the window.
var hit = valkeygo.NewLuaScript(`
local count = redis.call('INCR', KEYS[1])
if count == 1 then
  redis.call('PEXPIRE', KEYS[1], ARGV[1])
end
local ttl = redis.call('PTTL', KEYS[1])
if ttl < 0 then
  redis.call('PEXPIRE', KEYS[1], ARGV[1])
  ttl = tonumber(ARGV[1])
end
return {count, ttl}
`)

// Limiter is a fixed-window rate limiter backed by Valkey, so every replica shares the counts.
type Limiter struct {
	client valkeygo.Client
}

// New returns a Limiter on the given client.
func New(client valkeygo.Client) *Limiter {
	return &Limiter{client: client}
}

// Allow counts one event for subject within scope and reports whether it is within the limit.
//
// scope names what is limited ("login-ip", "api"); subject is who (an address, a username,
// a session). The subject is hashed before it becomes a key, so Valkey holds no personal data.
// An error means Valkey could not be asked; callers must then refuse the request.
func (l *Limiter) Allow(ctx context.Context, scope, subject string, limit Limit) (Result, error) {
	digest := sha256.Sum256([]byte(subject))
	var hexBuf [32]byte
	hex.Encode(hexBuf[:], digest[:16])
	key := valkey.Key("ratelimit", scope, string(hexBuf[:]))

	var windowBuf [20]byte
	windowArg := string(strconv.AppendInt(windowBuf[:0], limit.Window.Milliseconds(), 10))
	reply, err := hit.Exec(ctx, l.client, []string{key}, []string{windowArg}).AsIntSlice()
	if err != nil {
		return Result{}, fmt.Errorf("ratelimit: %w", err)
	}
	if len(reply) != 2 {
		return Result{}, fmt.Errorf("ratelimit: unexpected reply of %d values", len(reply))
	}
	if reply[0] <= int64(limit.Count) {
		return Result{Allowed: true}, nil
	}
	return Result{RetryAfter: time.Duration(reply[1]) * time.Millisecond}, nil
}
