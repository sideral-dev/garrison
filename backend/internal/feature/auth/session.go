package auth

import (
	"context"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"encoding/json/v2"
	"errors"
	"fmt"
	"strconv"
	"time"
	"uuid"

	valkeygo "github.com/valkey-io/valkey-go"

	"github.com/sideral-dev/garrison/backend/internal/gen/api"
	"github.com/sideral-dev/garrison/backend/internal/platform/clock"
	"github.com/sideral-dev/garrison/backend/internal/platform/secret"
	"github.com/sideral-dev/garrison/backend/internal/platform/valkey"
)

// tokenBytes is the size of a session token before encoding: 256 bits of randomness.
const tokenBytes = 32

// tokenLength is the length of an encoded token (unpadded base64url of tokenBytes).
const tokenLength = 43

// touchInterval is how often an active session's last-seen time is written back.
// Reads in between cost one GET and no write.
const touchInterval = time.Minute

// defaultMaxSessions caps how many active sessions one user may hold at once.
// Generous enough for many simultaneous devices and browsers (phone, desktop, web),
// while bounding Valkey memory and RevokeAll Lua work.
const defaultMaxSessions = 128

// errNoSession means the token is unknown, expired or malformed.
var errNoSession = errors.New("auth: no such session")

// createSessionScript stores the session and indexes it in the user's sorted set
// atomically, pruning expired hashes and evicting the oldest active sessions when
// a user exceeds the per-user cap (before adding the new session so it is never evicted).
var createSessionScript = valkeygo.NewLuaScript(`
redis.call('SET', KEYS[1], ARGV[1], 'PX', ARGV[2])
redis.call('ZREMRANGEBYSCORE', KEYS[2], '-inf', ARGV[3])
local limit = tonumber(ARGV[7])
if limit and limit > 0 then
  local count = redis.call('ZCARD', KEYS[2])
  if count >= limit then
    local excess = redis.call('ZRANGE', KEYS[2], 0, count - limit)
    for i = 1, #excess do
      redis.call('UNLINK', ARGV[8] .. excess[i])
      redis.call('ZREM', KEYS[2], excess[i])
    end
  end
end
redis.call('ZADD', KEYS[2], ARGV[4], ARGV[5])
redis.call('PEXPIRE', KEYS[2], ARGV[6])
return 1
`)

// revokeAllSessionsScript removes every indexed session of a user and the index itself
// in one atomic step, so a concurrent Create can never leave an orphaned session behind.
var revokeAllSessionsScript = valkeygo.NewLuaScript(`
local hashes = redis.call('ZRANGE', KEYS[1], 0, -1)
local revoked = 0
for i = 1, #hashes do
  revoked = revoked + redis.call('UNLINK', ARGV[1] .. hashes[i])
end
redis.call('DEL', KEYS[1])
return revoked
`)

// deleteSessionScript removes a single session key and its index entry atomically.
var deleteSessionScript = valkeygo.NewLuaScript(`
redis.call('DEL', KEYS[1])
redis.call('ZREM', KEYS[2], ARGV[1])
return 1
`)

// Session is a signed-in session.
type Session struct {
	// Token is the bearer secret. It is only known right after sign-in.
	Token secret.Value
	// Key identifies the session without being a credential: the hash of the token.
	Key       string
	UserID    uuid.UUID
	Role      api.Role
	ExpiresAt time.Time
}

// sessionRecord is what Valkey stores under the session key.
type sessionRecord struct {
	UserID     uuid.UUID `json:"user_id"`
	Role       api.Role  `json:"role"`
	CreatedAt  time.Time `json:"created_at"`
	LastSeenAt time.Time `json:"last_seen_at"`
}

// Sessions stores sessions in Valkey.
//
// Only the SHA-256 of a token is stored, so reading Valkey does not yield usable tokens.
// A per-user sorted set of session keys (scored by absolute expiry) makes "sign out
// everywhere" atomic and keeps expired hashes pruned.
type Sessions struct {
	client      valkeygo.Client
	clock       clock.Clock
	idleTTL     time.Duration
	absoluteTTL time.Duration
	maxSessions int
}

// NewSessions returns a session store.
func NewSessions(client valkeygo.Client, clk clock.Clock, idleTTL, absoluteTTL time.Duration) *Sessions {
	return &Sessions{
		client:      client,
		clock:       clk,
		idleTTL:     idleTTL,
		absoluteTTL: absoluteTTL,
		maxSessions: defaultMaxSessions,
	}
}

// newToken returns a fresh random token.
func newToken() (string, error) {
	raw := make([]byte, tokenBytes)
	if _, err := rand.Read(raw); err != nil {
		return "", fmt.Errorf("auth: random token: %w", err)
	}
	return base64.RawURLEncoding.EncodeToString(raw), nil
}

// hashToken returns the storage key suffix of a token, or false when the token cannot
// be one this service issued. Malformed input is rejected before it reaches Valkey.
func hashToken(token string) (string, bool) {
	if len(token) != tokenLength {
		return "", false
	}
	raw, err := base64.RawURLEncoding.Strict().DecodeString(token)
	if err != nil || len(raw) != tokenBytes {
		return "", false
	}
	digest := sha256.Sum256([]byte(token))
	return hex.EncodeToString(digest[:]), true
}

func sessionKey(hash string) string       { return valkey.Key("session", hash) }
func sessionKeyPrefix() string            { return valkey.Key("session", "") }
func userSessionsKey(id uuid.UUID) string { return valkey.Key("user-sessions", id.String()) }

// Create starts a session for the user and returns it with its token.
func (s *Sessions) Create(ctx context.Context, userID uuid.UUID, role api.Role) (Session, error) {
	token, err := newToken()
	if err != nil {
		return Session{}, err
	}
	hash, ok := hashToken(token)
	if !ok {
		return Session{}, errors.New("auth: generated invalid token")
	}
	now := s.clock.Now()
	expiresAt := now.Add(s.absoluteTTL)

	record, err := json.Marshal(sessionRecord{UserID: userID, Role: role, CreatedAt: now, LastSeenAt: now})
	if err != nil {
		return Session{}, fmt.Errorf("auth: encode session: %w", err)
	}

	err = createSessionScript.Exec(ctx, s.client,
		[]string{sessionKey(hash), userSessionsKey(userID)},
		[]string{
			string(record),
			strconv.FormatInt(s.idleTTL.Milliseconds(), 10),
			strconv.FormatInt(now.UnixMilli(), 10),
			strconv.FormatInt(expiresAt.UnixMilli(), 10),
			hash,
			strconv.FormatInt(s.absoluteTTL.Milliseconds(), 10),
			strconv.Itoa(s.maxSessions),
			sessionKeyPrefix(),
		},
	).Error()
	if err != nil {
		return Session{}, fmt.Errorf("auth: store session: %w", err)
	}

	return Session{
		Token:     secret.New(token),
		Key:       hash,
		UserID:    userID,
		Role:      role,
		ExpiresAt: expiresAt,
	}, nil
}

// Lookup returns the session for a token. It returns an error when the token is
// unknown or the session has passed its idle or absolute lifetime.
func (s *Sessions) Lookup(ctx context.Context, token string) (Session, error) {
	hash, ok := hashToken(token)
	if !ok {
		return Session{}, errNoSession
	}

	raw, err := s.client.Do(ctx, s.client.B().Get().Key(sessionKey(hash)).Build()).ToString()
	if valkeygo.IsValkeyNil(err) {
		return Session{}, errNoSession
	}
	if err != nil {
		return Session{}, fmt.Errorf("auth: read session: %w", err)
	}
	var record sessionRecord
	if err := json.Unmarshal([]byte(raw), &record); err != nil {
		return Session{}, fmt.Errorf("auth: decode session: %w", err)
	}

	now := s.clock.Now()
	expiresAt := record.CreatedAt.Add(s.absoluteTTL)
	untilAbsolute := expiresAt.Sub(now)
	if untilAbsolute < time.Millisecond || !now.Before(record.LastSeenAt.Add(s.idleTTL)) {
		if err := s.delete(ctx, hash, record.UserID); err != nil {
			return Session{}, err
		}
		return Session{}, errNoSession
	}

	if now.Sub(record.LastSeenAt) >= touchInterval {
		record.LastSeenAt = now
		if err := s.touch(ctx, hash, record, untilAbsolute); err != nil {
			return Session{}, err
		}
	}

	return Session{Key: hash, UserID: record.UserID, Role: record.Role, ExpiresAt: expiresAt}, nil
}

// touch writes the new last-seen time and pushes the key's expiry forward, never past
// the absolute lifetime.
func (s *Sessions) touch(ctx context.Context, hash string, record sessionRecord, untilAbsolute time.Duration) error {
	encoded, err := json.Marshal(record)
	if err != nil {
		return fmt.Errorf("auth: encode session: %w", err)
	}
	ttl := min(s.idleTTL, untilAbsolute)
	// XX: do not resurrect a session that was revoked since it was read.
	err = s.client.Do(ctx, s.client.B().Set().Key(sessionKey(hash)).Value(string(encoded)).Xx().Px(ttl).Build()).Error()
	if valkeygo.IsValkeyNil(err) {
		return errNoSession
	}
	if err != nil {
		return fmt.Errorf("auth: refresh session: %w", err)
	}
	return nil
}

// Revoke ends one session, identified by its key (not its token).
func (s *Sessions) Revoke(ctx context.Context, key string, userID uuid.UUID) error {
	return s.delete(ctx, key, userID)
}

func (s *Sessions) delete(ctx context.Context, hash string, userID uuid.UUID) error {
	if err := deleteSessionScript.Exec(ctx, s.client,
		[]string{sessionKey(hash), userSessionsKey(userID)},
		[]string{hash},
	).Error(); err != nil {
		return fmt.Errorf("auth: delete session: %w", err)
	}
	return nil
}

// RevokeAll ends every session of the user and returns how many were ended.
// Call it when an account is disabled, loses a role or changes its password.
func (s *Sessions) RevokeAll(ctx context.Context, userID uuid.UUID) (int, error) {
	revoked, err := revokeAllSessionsScript.Exec(ctx, s.client,
		[]string{userSessionsKey(userID)},
		[]string{sessionKeyPrefix()},
	).AsInt64()
	if err != nil {
		return 0, fmt.Errorf("auth: revoke sessions: %w", err)
	}
	return int(revoked), nil
}
