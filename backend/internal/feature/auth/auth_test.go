package auth

import (
	"bytes"
	"context"
	"errors"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"net/netip"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"
	"uuid"

	valkeygo "github.com/valkey-io/valkey-go"

	"github.com/sideral-dev/garrison/backend/internal/feature/user"
	"github.com/sideral-dev/garrison/backend/internal/gen/api"
	"github.com/sideral-dev/garrison/backend/internal/platform/apierror"
	"github.com/sideral-dev/garrison/backend/internal/platform/clock/clocktest"
	"github.com/sideral-dev/garrison/backend/internal/platform/ratelimit"
	"github.com/sideral-dev/garrison/backend/internal/platform/secret"
	"github.com/sideral-dev/garrison/backend/internal/testenv"
)

func TestMain(m *testing.M) { testenv.Run(m) }

var testNow = time.Date(2026, 3, 4, 5, 6, 7, 0, time.UTC)

func newHasher(tb testing.TB) *Hasher {
	tb.Helper()
	hasher, err := NewHasher(tb.Context())
	if err != nil {
		tb.Fatalf("NewHasher: %v", err)
	}
	return hasher
}

func TestHasherHashAndVerify(t *testing.T) {
	t.Parallel()
	hasher := newHasher(t)

	const password = "correct horse battery staple"
	hash, err := hasher.Hash(t.Context(), password)
	if err != nil {
		t.Fatalf("Hash: %v", err)
	}
	if !strings.HasPrefix(hash, "$argon2id$v=19$m=19456,t=2,p=1$") {
		t.Errorf("hash = %q, want argon2id in PHC format with the OWASP parameters", hash)
	}
	if strings.Contains(hash, password) {
		t.Fatal("the hash contains the password")
	}

	other, err := hasher.Hash(t.Context(), password)
	if err != nil || other == hash {
		t.Errorf("two hashes of one password must differ (random salt): %v", err)
	}

	for candidate, want := range map[string]bool{
		password:                       true,
		password + " ":                 false,
		"":                             false,
		"Correct horse battery staple": false,
	} {
		got, err := hasher.Verify(t.Context(), candidate, hash)
		if err != nil || got != want {
			t.Errorf("Verify(%q) = %v, %v; want %v", candidate, got, err, want)
		}
	}

	if hasher.NeedsRehash(hash) {
		t.Error("a fresh hash must not need rehashing")
	}
	// A hash made with weaker parameters still verifies and is flagged for upgrade.
	const weaker = "$argon2id$v=19$m=4096,t=1,p=1$c29tZXNhbHRzb21lc2FsdA$kGcWIIL/VpNnh0KM0HHhEjfvAqSSGFfqpVwsJ4T2NNM"
	if !hasher.NeedsRehash(weaker) {
		t.Error("a hash with other parameters must need rehashing")
	}
	if !hasher.NeedsRehash("not a hash") {
		t.Error("an unreadable hash must need rehashing")
	}
}

func TestHasherRejectsMalformedHashes(t *testing.T) {
	t.Parallel()
	hasher := newHasher(t)

	valid, err := hasher.Hash(t.Context(), "password")
	if err != nil {
		t.Fatalf("Hash: %v", err)
	}
	parts := strings.Split(valid, "$")

	malformed := map[string]string{
		"empty":              "",
		"another algorithm":  strings.Replace(valid, "argon2id", "argon2i", 1),
		"another version":    strings.Replace(valid, "v=19", "v=16", 1),
		"version suffix":     strings.Replace(valid, "v=19", "v=19foo", 1),
		"missing field":      strings.Join(parts[:5], "$"),
		"extra field":        valid + "$extra",
		"trailing parameter": strings.Replace(valid, "p=1", "p=1,x=1", 1),
		"huge memory":        strings.Replace(valid, "m=19456", "m=4294967295", 1),
		"zero iterations":    strings.Replace(valid, "t=2", "t=0", 1),
		"huge iterations":    strings.Replace(valid, "t=2", "t=1000000", 1),
		"salt not base64":    strings.Join([]string{"", parts[1], parts[2], parts[3], "!!!!", parts[5]}, "$"),
		"padded base64":      strings.Join([]string{"", parts[1], parts[2], parts[3], parts[4] + "==", parts[5]}, "$"),
		"empty key":          strings.Join([]string{"", parts[1], parts[2], parts[3], parts[4], ""}, "$"),
		"bcrypt":             "$2a$10$N9qo8uLOickgx2ZMRZoMyeIjZAgcfl7p92ldGxad68LJZdL17lhWy",
	}
	for name, hash := range malformed {
		matches, err := hasher.Verify(t.Context(), "password", hash)
		if matches || !errors.Is(err, errMalformedHash) {
			t.Errorf("%s: Verify = %v, %v; want false and errMalformedHash", name, matches, err)
		}
	}
}

func TestHasherBoundsConcurrencyAndHonoursCancellation(t *testing.T) {
	t.Parallel()
	hasher := newHasher(t)

	// Take every slot, then ask for one more with a cancelled context.
	for range hashingSlots {
		hasher.slots <- struct{}{}
	}
	ctx, cancel := context.WithCancel(t.Context())
	cancel()
	if _, err := hasher.Hash(ctx, "password"); !errors.Is(err, context.Canceled) {
		t.Errorf("Hash with no free slot and a cancelled context = %v, want context.Canceled", err)
	}
	for range hashingSlots {
		<-hasher.slots
	}

	// Many callers at once all get an answer.
	var wg sync.WaitGroup
	for range hashingSlots * 3 {
		wg.Go(func() {
			if _, err := hasher.Hash(t.Context(), "password"); err != nil {
				t.Errorf("concurrent Hash: %v", err)
			}
		})
	}
	wg.Wait()

	if err := hasher.VerifyDummy(t.Context(), "anything"); err != nil {
		t.Errorf("VerifyDummy: %v", err)
	}
}

// Login checks a known account's password with Verify, and spends the same time with
// VerifyDummy when there is no account or no password. When the check cannot run, all
// of them must get the same answer, or the answer tells whether the account exists.
func TestLoginAnswersAlikeWhenThePasswordCheckCannotRun(t *testing.T) {
	t.Parallel()
	fake := clocktest.NewFake(testNow)
	users := user.NewStore(testenv.Postgres(t), fake)
	valkey := testenv.Valkey(t)
	hasher := newHasher(t)
	service, err := NewService(Settings{
		PasswordEnabled: true,
		LoginLimit:      ratelimit.Limit{Count: 100, Window: time.Minute},
	}, users, NewSessions(valkey, fake, time.Hour, 24*time.Hour), hasher, ratelimit.New(valkey), slog.New(slog.DiscardHandler))
	if err != nil {
		t.Fatalf("NewService: %v", err)
	}
	if _, err := service.BootstrapAdmin(t.Context(), "admin", secret.New("correct horse battery staple")); err != nil {
		t.Fatalf("BootstrapAdmin: %v", err)
	}
	_, err = users.CreateWithIdentity(t.Context(),
		user.NewUser{Username: new("oidc"), DisplayName: "OIDC only", Role: api.RoleUser},
		user.Identity{Issuer: "https://issuer.example", Subject: "subject"})
	if err != nil {
		t.Fatalf("CreateWithIdentity: %v", err)
	}

	// Every hashing slot stays busy until the request deadline passes.
	for range hashingSlots {
		hasher.slots <- struct{}{}
	}
	tests := map[string]string{
		"an account with a password":    "admin",
		"an account without a password": "oidc",
		"no account":                    "nobody",
	}
	for name, username := range tests {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			ctx, cancel := context.WithTimeout(t.Context(), time.Second)
			defer cancel()
			_, _, err := service.Login(ctx, username, secret.New("wrong password"), netip.MustParseAddr("192.0.2.1"))
			if !errors.Is(err, context.DeadlineExceeded) {
				t.Errorf("Login = %v, want the deadline error, as for every other account", err)
			}
		})
	}
}

func TestHashToken(t *testing.T) {
	t.Parallel()

	token, err := newToken()
	if err != nil {
		t.Fatalf("newToken: %v", err)
	}
	if len(token) != tokenLength {
		t.Fatalf("token length = %d, want %d", len(token), tokenLength)
	}
	hash, ok := hashToken(token)
	if !ok || len(hash) != 64 || strings.Contains(hash, token) {
		t.Errorf("hashToken = %q, %v", hash, ok)
	}

	for name, malformed := range map[string]string{
		"empty":            "",
		"too short":        token[:42],
		"too long":         token + "A",
		"not base64url":    strings.Repeat("!", tokenLength),
		"standard base64":  strings.Repeat("+", tokenLength),
		"with whitespace":  " " + token[:42],
		"multi-byte runes": strings.Repeat("é", 21) + "a",
	} {
		if hash, ok := hashToken(malformed); ok || hash != "" {
			t.Errorf("%s: hashToken accepted %q", name, malformed)
		}
	}
}

func newSessions(tb testing.TB, idle, absolute time.Duration) (*Sessions, *clocktest.Fake) {
	tb.Helper()
	fake := clocktest.NewFake(testNow)
	return NewSessions(testenv.Valkey(tb), fake, idle, absolute), fake
}

func TestSessionsCreateAndLookup(t *testing.T) {
	t.Parallel()
	sessions, _ := newSessions(t, time.Hour, 24*time.Hour)
	userID := uuid.New()

	created, err := sessions.Create(t.Context(), userID, api.RoleAdmin)
	if err != nil {
		t.Fatalf("Create: %v", err)
	}
	if !created.ExpiresAt.Equal(testNow.Add(24 * time.Hour)) {
		t.Errorf("ExpiresAt = %v", created.ExpiresAt)
	}

	found, err := sessions.Lookup(t.Context(), created.Token.Reveal())
	if err != nil {
		t.Fatalf("Lookup: %v", err)
	}
	if found.UserID != userID || found.Role != api.RoleAdmin || found.Key != created.Key || !found.Token.IsZero() {
		t.Errorf("Lookup = %+v; want the same user and key, and no token", found)
	}

	// Valkey holds the hash, never the token.
	client := sessions.client
	_, err = client.Do(t.Context(), client.B().Get().Key("garrison:session:"+created.Token.Reveal()).Build()).ToString()
	if !valkeygo.IsValkeyNil(err) {
		t.Errorf("the session is stored under its token or lookup failed (err=%v)", err)
	}
	raw, err := client.Do(t.Context(), client.B().Get().Key(sessionKey(created.Key)).Build()).ToString()
	if err != nil || strings.Contains(raw, created.Token.Reveal()) {
		t.Errorf("the stored record contains the token (%v)", err)
	}

	other, err := newToken()
	if err != nil {
		t.Fatalf("newToken: %v", err)
	}
	for _, unknown := range []string{other, "", "garbage"} {
		if _, err := sessions.Lookup(t.Context(), unknown); !errors.Is(err, errNoSession) {
			t.Errorf("Lookup(%q) = %v, want errNoSession", unknown, err)
		}
	}
}

func TestSessionsIdleAndAbsoluteLifetime(t *testing.T) {
	t.Parallel()
	sessions, fake := newSessions(t, time.Hour, 3*time.Hour)
	ctx := t.Context()

	active, err := sessions.Create(ctx, uuid.New(), api.RoleUser)
	if err != nil {
		t.Fatalf("Create: %v", err)
	}
	// Used every 50 minutes, the session survives until its absolute lifetime ends.
	for elapsed := 50 * time.Minute; elapsed < 3*time.Hour; elapsed += 50 * time.Minute {
		fake.Advance(50 * time.Minute)
		if _, err := sessions.Lookup(ctx, active.Token.Reveal()); err != nil {
			t.Fatalf("after %v of activity: %v", elapsed, err)
		}
	}
	fake.Advance(50 * time.Minute)
	if _, err := sessions.Lookup(ctx, active.Token.Reveal()); !errors.Is(err, errNoSession) {
		t.Errorf("past the absolute lifetime: %v, want errNoSession", err)
	}
	// An expired session is deleted, not just refused.
	if _, err := sessions.client.Do(ctx, sessions.client.B().Get().Key(sessionKey(active.Key)).Build()).ToString(); err == nil {
		t.Error("the expired session is still stored")
	}

	idle, err := sessions.Create(ctx, uuid.New(), api.RoleUser)
	if err != nil {
		t.Fatalf("Create: %v", err)
	}
	fake.Advance(59 * time.Minute)
	if _, err := sessions.Lookup(ctx, idle.Token.Reveal()); err != nil {
		t.Fatalf("just inside the idle lifetime: %v", err)
	}
	fake.Advance(time.Hour)
	if _, err := sessions.Lookup(ctx, idle.Token.Reveal()); !errors.Is(err, errNoSession) {
		t.Errorf("past the idle lifetime: %v, want errNoSession", err)
	}

	// Sub-millisecond remaining absolute lifetime must expire cleanly (never send PX 0).
	nearEnd, err := sessions.Create(ctx, uuid.New(), api.RoleUser)
	if err != nil {
		t.Fatalf("Create: %v", err)
	}
	fake.Advance(3*time.Hour - 500*time.Microsecond)
	if _, err := sessions.Lookup(ctx, nearEnd.Token.Reveal()); !errors.Is(err, errNoSession) {
		t.Errorf("sub-millisecond remaining lifetime = %v, want errNoSession", err)
	}

	// Creating a new session prunes already-expired entries from the user's session index.
	owner := uuid.New()
	oldSession, err := sessions.Create(ctx, owner, api.RoleUser)
	if err != nil {
		t.Fatalf("Create old: %v", err)
	}
	fake.Advance(3*time.Hour + time.Minute)
	if _, err := sessions.Create(ctx, owner, api.RoleUser); err != nil {
		t.Fatalf("Create fresh: %v", err)
	}
	count, err := sessions.client.Do(ctx, sessions.client.B().Zcard().Key(userSessionsKey(owner)).Build()).AsInt64()
	if err != nil {
		t.Fatalf("ZCARD: %v", err)
	}
	if count != 1 {
		t.Errorf("user session index size = %d after pruning expired %s, want 1", count, oldSession.Key)
	}
}

func TestSessionsRevoke(t *testing.T) {
	t.Parallel()
	sessions, fake := newSessions(t, time.Hour, 24*time.Hour)
	ctx := t.Context()
	alice, bob := uuid.New(), uuid.New()

	var aliceSessions []Session
	for range 3 {
		session, err := sessions.Create(ctx, alice, api.RoleUser)
		if err != nil {
			t.Fatalf("Create: %v", err)
		}
		aliceSessions = append(aliceSessions, session)
	}
	bobSession, err := sessions.Create(ctx, bob, api.RoleUser)
	if err != nil {
		t.Fatalf("Create: %v", err)
	}

	if err := sessions.Revoke(ctx, aliceSessions[0].Key, alice); err != nil {
		t.Fatalf("Revoke: %v", err)
	}
	if _, err := sessions.Lookup(ctx, aliceSessions[0].Token.Reveal()); !errors.Is(err, errNoSession) {
		t.Errorf("a revoked session still works: %v", err)
	}
	if _, err := sessions.Lookup(ctx, aliceSessions[1].Token.Reveal()); err != nil {
		t.Errorf("revoking one session ended another: %v", err)
	}

	// A lookup that refreshes the session must not bring a revoked one back.
	fake.Advance(2 * touchInterval)
	revoked, err := sessions.RevokeAll(ctx, alice)
	if err != nil || revoked != 2 {
		t.Errorf("RevokeAll = %d, %v; want 2", revoked, err)
	}
	for _, session := range aliceSessions {
		if _, err := sessions.Lookup(ctx, session.Token.Reveal()); !errors.Is(err, errNoSession) {
			t.Errorf("a session survived RevokeAll: %v", err)
		}
	}
	if _, err := sessions.Lookup(ctx, bobSession.Token.Reveal()); err != nil {
		t.Errorf("RevokeAll for one user ended another user's session: %v", err)
	}
	if again, err := sessions.RevokeAll(ctx, alice); err != nil || again != 0 {
		t.Errorf("second RevokeAll = %d, %v; want 0", again, err)
	}
}

func TestSessionsMultiDeviceAndActiveCap(t *testing.T) {
	t.Parallel()
	sessions, fake := newSessions(t, time.Hour, 24*time.Hour)
	sessions.maxSessions = 3
	ctx := t.Context()
	alice := uuid.New()

	// Multiple simultaneous devices (e.g. Android, desktop, web) all stay signed in.
	devices := make([]Session, 0, 3)
	for range 3 {
		session, err := sessions.Create(ctx, alice, api.RoleUser)
		if err != nil {
			t.Fatalf("Create: %v", err)
		}
		devices = append(devices, session)
		fake.Advance(time.Second)
	}
	for i, device := range devices {
		if _, err := sessions.Lookup(ctx, device.Token.Reveal()); err != nil {
			t.Errorf("device %d must stay signed in: %v", i, err)
		}
	}

	// Exceeding the per-user cap evicts only the oldest session and keeps the rest.
	fourth, err := sessions.Create(ctx, alice, api.RoleUser)
	if err != nil {
		t.Fatalf("Create fourth: %v", err)
	}
	if _, err := sessions.Lookup(ctx, devices[0].Token.Reveal()); !errors.Is(err, errNoSession) {
		t.Errorf("oldest session must be evicted past cap, got %v", err)
	}
	for i, kept := range []Session{devices[1], devices[2], fourth} {
		if _, err := sessions.Lookup(ctx, kept.Token.Reveal()); err != nil {
			t.Errorf("kept session %d must stay signed in: %v", i, err)
		}
	}
	count, err := sessions.client.Do(ctx, sessions.client.B().Zcard().Key(userSessionsKey(alice)).Build()).AsInt64()
	if err != nil {
		t.Fatalf("ZCARD: %v", err)
	}
	if count != 3 {
		t.Errorf("active session index size = %d, want 3", count)
	}
}

func TestSessionLogValueHidesTheToken(t *testing.T) {
	t.Parallel()
	sessions, _ := newSessions(t, time.Hour, 24*time.Hour)
	session, err := sessions.Create(t.Context(), uuid.New(), api.RoleUser)
	if err != nil {
		t.Fatalf("Create: %v", err)
	}
	if got := session.LogValue().String(); strings.Contains(got, session.Token.Reveal()) {
		t.Errorf("LogValue leaks the token: %s", got)
	}
}

func TestCredential(t *testing.T) {
	t.Parallel()

	request := func(authorization, cookie string) *http.Request {
		r := httptest.NewRequestWithContext(t.Context(), http.MethodGet, "/", http.NoBody)
		if authorization != "" {
			r.Header.Set("Authorization", authorization)
		}
		if cookie != "" {
			r.AddCookie(&http.Cookie{Name: CookieName, Value: cookie})
		}
		return r
	}

	tests := []struct {
		name          string
		authorization string
		cookie        string
		want          string
	}{
		{name: "nothing"},
		{name: "bearer", authorization: "Bearer abc", want: "abc"},
		{name: "scheme is case-insensitive", authorization: "bearer abc", want: "abc"},
		{name: "extra spaces", authorization: "Bearer   abc  ", want: "abc"},
		{name: "cookie", cookie: "xyz", want: "xyz"},
		{name: "the header wins over the cookie", authorization: "Bearer abc", cookie: "xyz", want: "abc"},
		{name: "another scheme is not a session, and hides the cookie", authorization: "Basic abc", cookie: "xyz"},
		{name: "scheme without a token", authorization: "Bearer"},
	}
	for _, tt := range tests {
		if got := credential(request(tt.authorization, tt.cookie)); got != tt.want {
			t.Errorf("%s: credential = %q, want %q", tt.name, got, tt.want)
		}
	}
}

func TestPublicOperationsComeFromTheSpec(t *testing.T) {
	t.Parallel()

	spec, err := api.GetSpec()
	if err != nil {
		t.Fatalf("load spec: %v", err)
	}
	public := PublicOperations(spec)

	for _, pattern := range []string{"GET /healthz", "GET /readyz", "GET /v1/auth/methods", "POST /v1/auth/login", "GET /v1/auth/oidc/callback"} {
		if !public[pattern] {
			t.Errorf("%s must be public", pattern)
		}
	}
	for _, pattern := range []string{"GET /v1/me", "POST /v1/auth/logout", "GET /v1/unknown"} {
		if public[pattern] {
			t.Errorf("%s must need a session", pattern)
		}
	}
}

func TestClaimsToProfile(t *testing.T) {
	t.Parallel()

	long := strings.Repeat("ñ", 200)
	names := map[string]identityClaims{
		"Alice Example":          {Name: " Alice Example ", PreferredUsername: "alice"},
		"alice":                  {PreferredUsername: "alice"},
		"User":                   {},
		strings.Repeat("ñ", 128): {Name: long},
	}
	for want, claims := range names {
		if got := displayNameFrom(claims); got != want {
			t.Errorf("displayNameFrom(%+v) = %q, want %q", claims, got, want)
		}
	}
	if got := displayNameFrom(identityClaims{Name: "\xff\xfe", PreferredUsername: "fallback"}); got != "fallback" {
		t.Errorf("invalid UTF-8 must be skipped, got %q", got)
	}

	if got := emailFrom(identityClaims{Email: "alice@example.com", EmailVerified: true}); got == nil || *got != "alice@example.com" {
		t.Errorf("verified e-mail = %v", got)
	}
	for name, claims := range map[string]identityClaims{
		"unverified":        {Email: "alice@example.com"},
		"empty":             {EmailVerified: true},
		"no at sign":        {Email: "alice", EmailVerified: true},
		"multi-byte 2 char": {Email: "@é", EmailVerified: true},
		"display name":      {Email: "Alice <alice@example.com>", EmailVerified: true},
		"too long":          {Email: strings.Repeat("a", 250) + "@example.com", EmailVerified: true},
	} {
		if got := emailFrom(claims); got != nil {
			t.Errorf("%s: emailFrom = %q, want none", name, *got)
		}
	}
}

func FuzzParseHash(f *testing.F) {
	f.Add("$argon2id$v=19$m=19456,t=2,p=1$c29tZXNhbHRzb21lc2FsdA$kGcWIIL/VpNnh0KM0HHhEjfvAqSSGFfqpVwsJ4T2NNM")
	f.Add("$argon2id$v=19$m=4294967295,t=4294967295,p=255$AAAA$AAAA")
	f.Add("$$$$$")
	f.Add("")

	f.Fuzz(func(t *testing.T, encoded string) {
		params, salt, key, err := parseHash(encoded)
		if err != nil {
			return
		}
		// Whatever parses must be safe to hand to argon2.
		outOfBounds := params.memoryKiB > argonMaxMemoryKiB || params.iterations > argonMaxIterations ||
			params.parallelism > argonMaxParallelism || params.parallelism == 0 || params.iterations == 0 ||
			len(salt) > argonMaxSaltLength || len(key) > argonMaxKeyLength || len(key) == 0
		if outOfBounds {
			t.Fatalf("parseHash accepted out-of-bounds parameters: %+v salt=%d key=%d", params, len(salt), len(key))
		}
	})
}

func FuzzHashToken(f *testing.F) {
	token, err := newToken()
	if err != nil {
		f.Fatalf("newToken: %v", err)
	}
	f.Add(token)
	f.Add("")
	f.Add(strings.Repeat("A", tokenLength))
	f.Add(strings.Repeat("=", tokenLength))

	f.Fuzz(func(t *testing.T, candidate string) {
		hash, ok := hashToken(candidate)
		if !ok {
			if hash != "" {
				t.Fatalf("a rejected token produced a hash %q", hash)
			}
			return
		}
		if len(candidate) != tokenLength || len(hash) != 64 {
			t.Fatalf("hashToken accepted %q (hash %q)", candidate, hash)
		}
	})
}

func FuzzCredential(f *testing.F) {
	f.Add("Bearer abc")
	f.Add("bearer")
	f.Add("Basic abc")
	f.Add(" ")

	f.Fuzz(func(t *testing.T, authorization string) {
		r := httptest.NewRequestWithContext(t.Context(), http.MethodGet, "/", http.NoBody)
		r.Header.Set("Authorization", authorization)
		token := credential(r)
		if token != strings.TrimSpace(token) {
			t.Fatalf("credential returned untrimmed token %q", token)
		}
	})
}

type panicOnceRoundTripper struct {
	calls atomic.Int64
}

func (rt *panicOnceRoundTripper) RoundTrip(*http.Request) (*http.Response, error) {
	if rt.calls.Add(1) == 1 {
		panic("transport boom")
	}
	return nil, errors.New("provider down")
}

func TestOIDCDiscoverPanicDoesNotWedgeFutureCalls(t *testing.T) {
	t.Parallel()

	rt := &panicOnceRoundTripper{}
	flow := NewOIDC(OIDCSettings{
		IssuerURL:  "https://idp.example.com",
		ClientID:   "garrison",
		HTTPClient: &http.Client{Transport: rt},
	}, nil, nil)

	func() {
		defer func() {
			if recover() == nil {
				t.Fatal("expected first discover call to panic")
			}
		}()
		if _, err := flow.discover(t.Context()); err != nil {
			t.Errorf("unexpected error before panic: %v", err)
		}
	}()

	ctx, cancel := context.WithTimeout(t.Context(), 200*time.Millisecond)
	defer cancel()
	_, err := flow.discover(ctx)
	if err == nil {
		t.Fatal("expected provider error")
	}
	if rt.calls.Load() != 2 {
		t.Errorf("round trips = %d, want 2 (in-flight slot must clear after leader panic)", rt.calls.Load())
	}
}

func TestRateLimitOutageReturnsUnavailableAndIsNotAuditedAsRateLimited(t *testing.T) {
	t.Parallel()
	client := testenv.Valkey(t)
	client.Close()

	var logBuf bytes.Buffer
	logger := slog.New(slog.NewJSONHandler(&logBuf, nil))
	service, err := NewService(Settings{
		PasswordEnabled: true,
		SignupEnabled:   true,
		LoginLimit:      ratelimit.Limit{Count: 10, Window: time.Minute},
	}, nil, NewSessions(client, clocktest.NewFake(testNow), time.Hour, 24*time.Hour), nil, ratelimit.New(client), logger)
	if err != nil {
		t.Fatalf("NewService: %v", err)
	}

	ip := netip.MustParseAddr("192.0.2.1")
	if _, _, err := service.Login(t.Context(), "alice", secret.New("password-123456"), ip); !apierror.IsCode(err, api.ErrorCodeUnavailable) {
		t.Errorf("Login error = %v, want unavailable", err)
	}
	if _, _, err := service.Signup(t.Context(), "alice", secret.New("password-123456"), ip); !apierror.IsCode(err, api.ErrorCodeUnavailable) {
		t.Errorf("Signup error = %v, want unavailable", err)
	}
	if strings.Contains(logBuf.String(), `"rate_limited"`) {
		t.Errorf("Valkey outage must not be audited as rate_limited: %s", logBuf.String())
	}
}

func TestOIDCCompleteAndExchangeAuditUnknownAndDisabled(t *testing.T) {
	t.Parallel()
	client := testenv.Valkey(t)
	fake := clocktest.NewFake(testNow)
	users := user.NewStore(testenv.Postgres(t), fake)

	var logBuf bytes.Buffer
	logger := slog.New(slog.NewJSONHandler(&logBuf, nil))
	service, err := NewService(Settings{
		OIDCEnabled: true,
		LoginLimit:  ratelimit.Limit{Count: 100, Window: time.Minute},
	}, users, NewSessions(client, fake, time.Hour, 24*time.Hour), nil, ratelimit.New(client), logger)
	if err != nil {
		t.Fatalf("NewService: %v", err)
	}
	flow := NewOIDC(OIDCSettings{IssuerURL: "https://idp.example.com"}, service, client)
	ip := netip.MustParseAddr("192.0.2.1")

	if _, err := flow.Complete(t.Context(), api.CompleteOidcParams{State: "missing-state"}, ""); !apierror.IsCode(err, api.ErrorCodeInvalidRequest) {
		t.Errorf("Complete unknown state = %v, want invalid_request", err)
	}
	if _, _, err := flow.Exchange(t.Context(), "missing-code", "verifier", ip); !apierror.IsCode(err, api.ErrorCodeInvalidCode) {
		t.Errorf("Exchange unknown code = %v, want invalid_code", err)
	}

	logs := logBuf.String()
	for _, want := range []string{`"outcome":"unknown_state"`, `"outcome":"unknown_code"`} {
		if !strings.Contains(logs, want) {
			t.Errorf("expected %s in audit logs, got:\n%s", want, logs)
		}
	}
}

func TestOIDCStartAndExchangeAuditRateLimited(t *testing.T) {
	t.Parallel()
	client := testenv.Valkey(t)
	fake := clocktest.NewFake(testNow)
	var logBuf bytes.Buffer
	logger := slog.New(slog.NewJSONHandler(&logBuf, nil))
	service, err := NewService(Settings{
		OIDCEnabled: true,
		LoginLimit:  ratelimit.Limit{Count: 1, Window: time.Minute},
	}, nil, NewSessions(client, fake, time.Hour, 24*time.Hour), nil, ratelimit.New(client), logger)
	if err != nil {
		t.Fatalf("NewService: %v", err)
	}
	flow := NewOIDC(OIDCSettings{IssuerURL: "https://idp.example.com", ReturnOrigins: []string{"https://app.example.com"}}, service, client)
	ip := netip.MustParseAddr("192.0.2.99")

	// Consume the single allowed login attempt for this IP.
	if err := service.limitAttempt(t.Context(), ip, ""); err != nil {
		t.Fatalf("prime limitAttempt: %v", err)
	}
	challenge := strings.Repeat("a", 43)
	if _, err := flow.Start(t.Context(), api.StartOidcParams{SessionMode: api.Token, CodeChallenge: &challenge}, ip); !apierror.IsCode(err, api.ErrorCodeRateLimited) {
		t.Errorf("Start = %v, want rate_limited", err)
	}
	if _, _, err := flow.Exchange(t.Context(), "code", "verifier", ip); !apierror.IsCode(err, api.ErrorCodeRateLimited) {
		t.Errorf("Exchange = %v, want rate_limited", err)
	}
	logs := logBuf.String()
	if !strings.Contains(logs, `"event":"login","method":"oidc","outcome":"rate_limited"`) {
		t.Errorf("expected Start rate_limited audit in logs:\n%s", logs)
	}
	if !strings.Contains(logs, `"event":"session_exchange","method":"oidc","outcome":"rate_limited"`) {
		t.Errorf("expected Exchange rate_limited audit in logs:\n%s", logs)
	}
}
