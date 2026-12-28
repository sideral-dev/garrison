package auth

import (
	"errors"
	"testing"
	"time"
	"uuid"

	"github.com/sideral-dev/garrison/backend/internal/gen/api"
)

// Benchmarks of the session token, which every signed-in request pays for, and of the
// password hash, whose cost is a setting: a change of the argon2 parameters shows here.
// `make bench` runs them; `make bench-compare` compares a change with its base.

func BenchmarkNewToken(b *testing.B) {
	var token string
	for b.Loop() {
		var err error
		if token, err = newToken(); err != nil {
			b.Fatalf("newToken: %v", err)
		}
	}
	if len(token) != tokenLength {
		b.Fatalf("token of %d characters, want %d", len(token), tokenLength)
	}
}

func BenchmarkHashToken(b *testing.B) {
	token, err := newToken()
	if err != nil {
		b.Fatalf("newToken: %v", err)
	}
	var ok bool
	for b.Loop() {
		_, ok = hashToken(token)
	}
	if !ok {
		b.Fatal("hashToken refused a token of this service")
	}
}

// openConnections makes the Valkey client open all its connections. It sends each
// command on one of four, picked at random and opened on first use; without this the
// set-up of a connection would be counted in whichever iteration met it first.
func openConnections(b *testing.B, sessions *Sessions) {
	b.Helper()
	unknown, err := newToken()
	if err != nil {
		b.Fatalf("newToken: %v", err)
	}
	for range 64 {
		if _, err := sessions.Lookup(b.Context(), unknown); !errors.Is(err, errNoSession) {
			b.Fatalf("Lookup of an unknown token: %v, want errNoSession", err)
		}
	}
}

func BenchmarkSessionsCreate(b *testing.B) {
	sessions, _ := newSessions(b, time.Hour, 24*time.Hour)
	ctx := b.Context()
	userID := uuid.New()
	openConnections(b, sessions)

	for b.Loop() {
		if _, err := sessions.Create(ctx, userID, api.RoleUser); err != nil {
			b.Fatalf("Create: %v", err)
		}
	}
}

// The look-up of a session that was seen less than a minute ago: one read, no write.
func BenchmarkSessionsLookup(b *testing.B) {
	sessions, _ := newSessions(b, time.Hour, 24*time.Hour)
	ctx := b.Context()
	userID := uuid.New()
	created, err := sessions.Create(ctx, userID, api.RoleUser)
	if err != nil {
		b.Fatalf("Create: %v", err)
	}
	token := created.Token.Reveal()
	openConnections(b, sessions)

	for b.Loop() {
		found, err := sessions.Lookup(ctx, token)
		if err != nil || found.UserID != userID {
			b.Fatalf("Lookup = %v, %v; want the session of %v", found.UserID, err, userID)
		}
	}
}

func BenchmarkHasherHash(b *testing.B) {
	hasher := newHasher(b)
	ctx := b.Context()

	for b.Loop() {
		if _, err := hasher.Hash(ctx, "correct horse battery staple"); err != nil {
			b.Fatalf("Hash: %v", err)
		}
	}
}
