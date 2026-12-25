package auth

import (
	"context"
	"crypto/rand"
	"crypto/subtle"
	"encoding/base64"
	"errors"
	"fmt"
	"strings"

	"golang.org/x/crypto/argon2"
)

// argon2id parameters, from the OWASP Password Storage Cheat Sheet
// (19 MiB of memory, 2 iterations, 1 degree of parallelism).
const (
	argonMemoryKiB   = 19 * 1024
	argonIterations  = 2
	argonParallelism = 1
	argonSaltLength  = 16
	argonKeyLength   = 32
)

// Upper bounds accepted when parsing a stored hash, so a corrupt row cannot make
// verification allocate gigabytes or run for minutes.
const (
	argonMaxMemoryKiB   = 1024 * 1024
	argonMaxIterations  = 16
	argonMaxParallelism = 16
	argonMaxSaltLength  = 64
	argonMaxKeyLength   = 128
)

// hashingSlots caps how many hashes are computed at once. Each one holds 19 MiB, so a
// flood of sign-in attempts queues here instead of exhausting memory.
const hashingSlots = 4

var errMalformedHash = errors.New("auth: malformed password hash")

// Hasher hashes and verifies passwords with argon2id. It is safe for concurrent use.
type Hasher struct {
	slots chan struct{}
	// dummy is verified against when the username does not exist, so that case takes
	// as long as a wrong password and cannot be told apart by timing.
	dummy string
}

// NewHasher returns a Hasher.
func NewHasher(ctx context.Context) (*Hasher, error) {
	h := &Hasher{slots: make(chan struct{}, hashingSlots)}
	dummy, err := h.Hash(ctx, "a placeholder that is never a real password")
	if err != nil {
		return nil, err
	}
	h.dummy = dummy
	return h, nil
}

// Hash returns the PHC-formatted argon2id hash of password, with a fresh random salt.
func (h *Hasher) Hash(ctx context.Context, password string) (string, error) {
	salt := make([]byte, argonSaltLength)
	if _, err := rand.Read(salt); err != nil {
		return "", fmt.Errorf("auth: random salt: %w", err)
	}
	params := argonParams{memoryKiB: argonMemoryKiB, iterations: argonIterations, parallelism: argonParallelism}
	key, err := h.derive(ctx, password, salt, params, argonKeyLength)
	if err != nil {
		return "", err
	}
	return fmt.Sprintf("$argon2id$v=%d$m=%d,t=%d,p=%d$%s$%s",
		argon2.Version, params.memoryKiB, params.iterations, params.parallelism,
		base64.RawStdEncoding.EncodeToString(salt),
		base64.RawStdEncoding.EncodeToString(key),
	), nil
}

// Verify reports whether password matches the stored hash. The comparison is constant-time.
func (h *Hasher) Verify(ctx context.Context, password, encoded string) (bool, error) {
	params, salt, want, err := parseHash(encoded)
	if err != nil {
		return false, err
	}
	got, err := h.derive(ctx, password, salt, params, uint32(len(want))) //nolint:gosec // parseHash bounds the length
	if err != nil {
		return false, err
	}
	return subtle.ConstantTimeCompare(got, want) == 1, nil
}

// VerifyDummy spends the time of one verification and never matches. Call it when there
// is no stored hash to compare with. It fails when Verify would, such as when no hashing
// slot frees up before the deadline, so the caller's answer does not depend on whether
// a hash was stored.
func (h *Hasher) VerifyDummy(ctx context.Context, password string) error {
	_, err := h.Verify(ctx, password, h.dummy)
	return err
}

// NeedsRehash reports whether the stored hash was made with other parameters than the
// current ones and should be replaced at the next successful sign-in.
func (h *Hasher) NeedsRehash(encoded string) bool {
	params, salt, key, err := parseHash(encoded)
	if err != nil {
		return true
	}
	current := argonParams{memoryKiB: argonMemoryKiB, iterations: argonIterations, parallelism: argonParallelism}
	return params != current || len(salt) != argonSaltLength || len(key) != argonKeyLength
}

func (h *Hasher) derive(ctx context.Context, password string, salt []byte, params argonParams, keyLength uint32) ([]byte, error) {
	select {
	case h.slots <- struct{}{}:
		defer func() { <-h.slots }()
	case <-ctx.Done():
		return nil, fmt.Errorf("auth: waiting for a hashing slot: %w", ctx.Err())
	}
	return argon2.IDKey([]byte(password), salt, params.iterations, params.memoryKiB, params.parallelism, keyLength), nil
}

type argonParams struct {
	memoryKiB   uint32
	iterations  uint32
	parallelism uint8
}

// parseHash reads "$argon2id$v=19$m=<KiB>,t=<iterations>,p=<parallelism>$<salt>$<key>".
func parseHash(encoded string) (params argonParams, salt, key []byte, err error) {
	parts := strings.Split(encoded, "$")
	if len(parts) != 6 || parts[0] != "" || parts[1] != "argon2id" {
		return argonParams{}, nil, nil, errMalformedHash
	}

	if parts[2] != fmt.Sprintf("v=%d", argon2.Version) {
		return argonParams{}, nil, nil, errMalformedHash
	}
	// Sscanf accepts trailing input; re-format and compare to reject it.
	_, scanErr := fmt.Sscanf(parts[3], "m=%d,t=%d,p=%d", &params.memoryKiB, &params.iterations, &params.parallelism)
	reformatted := fmt.Sprintf("m=%d,t=%d,p=%d", params.memoryKiB, params.iterations, params.parallelism)
	if scanErr != nil || parts[3] != reformatted {
		return argonParams{}, nil, nil, errMalformedHash
	}
	invalidParams := params.memoryKiB < 8 || params.memoryKiB > argonMaxMemoryKiB ||
		params.iterations < 1 || params.iterations > argonMaxIterations ||
		params.parallelism < 1 || params.parallelism > argonMaxParallelism
	if invalidParams {
		return argonParams{}, nil, nil, errMalformedHash
	}

	salt, saltErr := base64.RawStdEncoding.Strict().DecodeString(parts[4])
	key, keyErr := base64.RawStdEncoding.Strict().DecodeString(parts[5])
	invalidDecoded := saltErr != nil || keyErr != nil ||
		len(salt) < 8 || len(salt) > argonMaxSaltLength ||
		len(key) < 16 || len(key) > argonMaxKeyLength
	if invalidDecoded {
		return argonParams{}, nil, nil, errMalformedHash
	}
	return params, salt, key, nil
}
