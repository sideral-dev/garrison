package user_test

import (
	"context"
	"strings"
	"testing"
	"time"
	"uuid"

	"github.com/sideral-dev/garrison/backend/internal/feature/user"
	"github.com/sideral-dev/garrison/backend/internal/gen/api"
	"github.com/sideral-dev/garrison/backend/internal/platform/apierror"
	"github.com/sideral-dev/garrison/backend/internal/platform/authz"
	"github.com/sideral-dev/garrison/backend/internal/platform/clock/clocktest"
	"github.com/sideral-dev/garrison/backend/internal/testenv"
)

func TestMain(m *testing.M) { testenv.Run(m) }

var testNow = time.Date(2026, 3, 4, 5, 6, 7, 0, time.UTC)

func newStore(t *testing.T) (*user.Store, *clocktest.Fake) {
	t.Helper()
	fake := clocktest.NewFake(testNow)
	return user.NewStore(testenv.Postgres(t), fake), fake
}

func TestNormalizeUsername(t *testing.T) {
	t.Parallel()

	for input, want := range map[string]string{
		"alice":     "alice",
		"Alice":     "alice",
		"  ALICE  ": "alice",
		"a.B-c_1":   "a.b-c_1",
	} {
		if got := user.NormalizeUsername(input); got != want {
			t.Errorf("NormalizeUsername(%q) = %q, want %q", input, got, want)
		}
	}
}

func TestUserAPI(t *testing.T) {
	t.Parallel()

	id := uuid.New()
	full := user.User{
		ID: id, Username: new("alice"), DisplayName: "Alice", Email: new("alice@example.com"),
		Role: api.RoleAdmin, CreatedAt: testNow,
	}
	got := full.API(false)
	matchesFull := got.Id == id && *got.Username == "alice" && got.DisplayName == "Alice" &&
		string(*got.Email) == "alice@example.com" && got.Role == api.RoleAdmin && got.CreatedAt.Equal(testNow)
	if !matchesFull {
		t.Errorf("API() = %+v", got)
	}

	minimal := user.User{ID: id, DisplayName: "SSO user", Role: api.RoleUser, CreatedAt: testNow}.API(false)
	if minimal.Username != nil || minimal.Email != nil {
		t.Errorf("absent fields must stay absent, got %+v", minimal)
	}

	// `available` is the server's, `optIn` the person's; neither follows the other.
	for _, tt := range []struct{ available, optIn bool }{
		{available: false, optIn: false},
		{available: true, optIn: false},
		{available: false, optIn: true},
		{available: true, optIn: true},
	} {
		account := user.User{ID: id, DisplayName: "Alice", Role: api.RoleUser, CreatedAt: testNow, DiagnosticsOptIn: tt.optIn}
		want := api.Diagnostics{Available: tt.available, OptIn: tt.optIn}
		if got := account.API(tt.available).Diagnostics; got != want {
			t.Errorf("API(%t) of a user with opt-in %t: diagnostics = %+v, want %+v", tt.available, tt.optIn, got, want)
		}
	}
}

func TestStoreCreateAndGet(t *testing.T) {
	t.Parallel()
	store, _ := newStore(t)
	ctx := t.Context()

	created, err := store.Create(ctx, user.NewUser{
		Username:     new("alice"),
		DisplayName:  "Alice",
		Email:        new("alice@example.com"),
		Role:         api.RoleAdmin,
		PasswordHash: new("$argon2id$fake"),
	})
	if err != nil {
		t.Fatalf("Create: %v", err)
	}
	// The UUID version is the top four bits of byte 6 (RFC 9562).
	if version := created.ID[6] >> 4; version != 7 {
		t.Errorf("ID version = %d, want a UUIDv7 from Postgres", version)
	}
	if !created.CreatedAt.Equal(testNow) {
		t.Errorf("CreatedAt = %v, want the injected clock time %v", created.CreatedAt, testNow)
	}
	if created.PasswordHash.Reveal() != "$argon2id$fake" || created.Disabled {
		t.Errorf("created = %+v", created)
	}

	byID, err := store.Get(ctx, created.ID)
	if err != nil {
		t.Fatalf("Get: %v", err)
	}
	byName, err := store.GetByUsername(ctx, "  ALICE ")
	if err != nil {
		t.Fatalf("GetByUsername must normalize its input: %v", err)
	}
	for name, got := range map[string]user.User{"Get": byID, "GetByUsername": byName} {
		if got.ID != created.ID || *got.Username != "alice" || got.Role != api.RoleAdmin || *got.Email != "alice@example.com" {
			t.Errorf("%s = %+v", name, got)
		}
	}

	hasAny, err := store.HasAny(ctx)
	if err != nil || !hasAny {
		t.Errorf("HasAny = %t, %v; want true", hasAny, err)
	}
}

func TestStoreNotFound(t *testing.T) {
	t.Parallel()
	store, _ := newStore(t)
	ctx := t.Context()

	if _, err := store.Get(ctx, uuid.New()); !apierror.IsCode(err, api.ErrorCodeNotFound) {
		t.Errorf("Get: error = %v, want not_found", err)
	}
	if _, err := store.GetByUsername(ctx, "nobody"); !apierror.IsCode(err, api.ErrorCodeNotFound) {
		t.Errorf("GetByUsername: error = %v, want not_found", err)
	}
	if _, err := store.GetByIdentity(ctx, user.Identity{Issuer: "https://idp", Subject: "x"}); !apierror.IsCode(err, api.ErrorCodeNotFound) {
		t.Errorf("GetByIdentity: error = %v, want not_found", err)
	}
	if hasAny, err := store.HasAny(ctx); err != nil || hasAny {
		t.Errorf("HasAny on an empty table = %t, %v", hasAny, err)
	}
}

func TestStoreUsernameIsUnique(t *testing.T) {
	t.Parallel()
	store, _ := newStore(t)
	ctx := t.Context()

	newUser := user.NewUser{Username: new("alice"), DisplayName: "Alice", Role: api.RoleUser}
	if _, err := store.Create(ctx, newUser); err != nil {
		t.Fatalf("Create: %v", err)
	}
	if _, err := store.Create(ctx, newUser); !apierror.IsCode(err, api.ErrorCodeUsernameTaken) {
		t.Errorf("second Create: error = %v, want username_taken", err)
	}

	// Accounts without a username do not collide with each other.
	for range 2 {
		if _, err := store.Create(ctx, user.NewUser{DisplayName: "SSO user", Role: api.RoleUser}); err != nil {
			t.Fatalf("Create without username: %v", err)
		}
	}
}

func TestStoreRejectsInvalidRows(t *testing.T) {
	t.Parallel()
	store, _ := newStore(t)
	ctx := t.Context()

	tests := map[string]user.NewUser{
		"upper case username": {Username: new("Alice"), DisplayName: "Alice", Role: api.RoleUser},
		"username too short":  {Username: new("al"), DisplayName: "Alice", Role: api.RoleUser},
		"username with space": {Username: new("al ice"), DisplayName: "Alice", Role: api.RoleUser},
		"empty display name":  {Username: new("alice"), DisplayName: "", Role: api.RoleUser},
		"display name too long": {
			Username: new("alice"), DisplayName: strings.Repeat("x", 129), Role: api.RoleUser,
		},
		"unknown role": {Username: new("alice"), DisplayName: "Alice", Role: "superuser"},
	}
	for name, newUser := range tests {
		if _, err := store.Create(ctx, newUser); err == nil {
			t.Errorf("%s: the database must reject the row", name)
		} else if apiErr, ok := apierror.As(err); ok {
			t.Errorf("%s: a broken invariant is a server bug, not a client error: %v", name, apiErr)
		}
	}
}

func TestStoreOIDCIdentity(t *testing.T) {
	t.Parallel()
	store, fake := newStore(t)
	ctx := t.Context()
	identity := user.Identity{Issuer: "https://idp.example.com", Subject: "subject-1"}

	created, err := store.CreateWithIdentity(ctx,
		user.NewUser{DisplayName: "Alice", Email: new("alice@example.com"), Role: api.RoleUser}, identity)
	if err != nil {
		t.Fatalf("CreateWithIdentity: %v", err)
	}

	found, err := store.GetByIdentity(ctx, identity)
	if err != nil || found.ID != created.ID {
		t.Fatalf("GetByIdentity = %+v, %v", found, err)
	}
	if _, err := store.GetByIdentity(ctx, user.Identity{Issuer: "https://other", Subject: identity.Subject}); !apierror.IsCode(err, api.ErrorCodeNotFound) {
		t.Errorf("the same subject at another issuer must not match: %v", err)
	}

	// Linking the same identity again fails and leaves no orphan user behind.
	_, err = store.CreateWithIdentity(ctx, user.NewUser{DisplayName: "Impostor", Role: api.RoleUser}, identity)
	if !apierror.IsCode(err, api.ErrorCodeConflict) {
		t.Errorf("duplicate identity: error = %v, want conflict", err)
	}
	if hasAny, err := store.HasAny(ctx); err != nil || !hasAny {
		t.Errorf("HasAny = %t, %v after a failed CreateWithIdentity, want true", hasAny, err)
	}
	if _, err := store.CreateWithIdentity(ctx, user.NewUser{DisplayName: "EmptySub", Role: api.RoleUser}, user.Identity{Issuer: "https://idp.example.com", Subject: ""}); err == nil {
		t.Error("empty OIDC subject must be rejected by the database constraint")
	}

	fake.Advance(time.Hour)
	if err := store.RecordIdentityLogin(ctx, created.ID, identity, "Alice Renamed", nil); err != nil {
		t.Fatalf("RecordIdentityLogin: %v", err)
	}
	updated, err := store.Get(ctx, created.ID)
	if err != nil {
		t.Fatalf("Get: %v", err)
	}
	if updated.DisplayName != "Alice Renamed" || updated.Email != nil {
		t.Errorf("profile not refreshed from the provider: %+v", updated)
	}
}

func TestApplicationRoleCannotChangeTheSchema(t *testing.T) {
	t.Parallel()
	pool := testenv.Postgres(t)

	for _, statement := range []string{
		"CREATE TABLE intruder (id int)",
		"DROP TABLE users",
		"ALTER TABLE users ADD COLUMN extra text",
		"TRUNCATE users",
		"SELECT * FROM migrations.goose_db_version",
		"DELETE FROM migrations.goose_db_version",
	} {
		if _, err := pool.Exec(t.Context(), statement); err == nil {
			t.Errorf("the application role must not be allowed to run %q", statement)
		}
	}
}

func TestGetMe(t *testing.T) {
	t.Parallel()
	store, _ := newStore(t)
	handler := user.NewHandler(store, false)

	created, err := store.Create(t.Context(), user.NewUser{Username: new("alice"), DisplayName: "Alice", Role: api.RoleUser})
	if err != nil {
		t.Fatalf("Create: %v", err)
	}
	as := func(id uuid.UUID) context.Context {
		return authz.WithPrincipal(t.Context(), authz.Principal{UserID: id, Role: api.RoleUser})
	}

	res, err := handler.GetMe(as(created.ID), api.GetMeRequestObject{})
	if err != nil {
		t.Fatalf("GetMe: %v", err)
	}
	if got, ok := res.(api.GetMe200JSONResponse); !ok || got.Body.Id != created.ID || got.Body.DisplayName != "Alice" {
		t.Errorf("GetMe = %#v", res)
	}

	if _, err := handler.GetMe(t.Context(), api.GetMeRequestObject{}); !apierror.IsCode(err, api.ErrorCodeUnauthenticated) {
		t.Errorf("anonymous: error = %v, want unauthenticated", err)
	}
	if _, err := handler.GetMe(as(uuid.New()), api.GetMeRequestObject{}); !apierror.IsCode(err, api.ErrorCodeUnauthenticated) {
		t.Errorf("session of a deleted user: error = %v, want unauthenticated", err)
	}
}

func TestStoreDiagnosticsOptIn(t *testing.T) {
	t.Parallel()
	store, fake := newStore(t)

	created, err := store.Create(t.Context(), user.NewUser{Username: new("alice"), DisplayName: "Alice", Role: api.RoleUser})
	if err != nil {
		t.Fatalf("Create: %v", err)
	}
	if created.DiagnosticsOptIn {
		t.Fatal("a new user must not have opted in")
	}
	if optIn, err := store.DiagnosticsOptIn(t.Context(), created.ID); err != nil || optIn {
		t.Fatalf("DiagnosticsOptIn of a new user = %t, %v; want false", optIn, err)
	}

	fake.Advance(time.Hour)
	changed, err := store.UpdateSettings(t.Context(), created.ID, user.Settings{DiagnosticsOptIn: new(true)})
	if err != nil || !changed.DiagnosticsOptIn || changed.ID != created.ID || changed.DisplayName != "Alice" {
		t.Fatalf("UpdateSettings(true) = %+v, %v", changed, err)
	}
	if optIn, err := store.DiagnosticsOptIn(t.Context(), created.ID); err != nil || !optIn {
		t.Errorf("DiagnosticsOptIn after opting in = %t, %v; want true", optIn, err)
	}
	if fetched, err := store.Get(t.Context(), created.ID); err != nil || !fetched.DiagnosticsOptIn {
		t.Errorf("Get after opting in = %+v, %v", fetched, err)
	}

	// A setting that is not sent keeps its value.
	kept, err := store.UpdateSettings(t.Context(), created.ID, user.Settings{})
	if err != nil || !kept.DiagnosticsOptIn {
		t.Errorf("UpdateSettings with nothing to change = %+v, %v; the opt-in must stay", kept, err)
	}

	back, err := store.UpdateSettings(t.Context(), created.ID, user.Settings{DiagnosticsOptIn: new(false)})
	if err != nil || back.DiagnosticsOptIn {
		t.Errorf("UpdateSettings(false) = %+v, %v", back, err)
	}

	// One user's choice is not another's.
	other, err := store.Create(t.Context(), user.NewUser{Username: new("bob"), DisplayName: "Bob", Role: api.RoleUser})
	if err != nil {
		t.Fatalf("Create: %v", err)
	}
	if _, err := store.UpdateSettings(t.Context(), other.ID, user.Settings{DiagnosticsOptIn: new(true)}); err != nil {
		t.Fatalf("UpdateSettings: %v", err)
	}
	if optIn, err := store.DiagnosticsOptIn(t.Context(), created.ID); err != nil || optIn {
		t.Errorf("another user's opt-in changed this one's: %t, %v", optIn, err)
	}

	missing := uuid.New()
	if _, err := store.UpdateSettings(t.Context(), missing, user.Settings{DiagnosticsOptIn: new(true)}); !apierror.IsCode(err, api.ErrorCodeNotFound) {
		t.Errorf("UpdateSettings of nobody: error = %v, want not_found", err)
	}
	if _, err := store.DiagnosticsOptIn(t.Context(), missing); !apierror.IsCode(err, api.ErrorCodeNotFound) {
		t.Errorf("DiagnosticsOptIn of nobody: error = %v, want not_found", err)
	}
}

func TestUpdateMe(t *testing.T) {
	t.Parallel()
	store, _ := newStore(t)
	handler := user.NewHandler(store, true)

	created, err := store.Create(t.Context(), user.NewUser{Username: new("alice"), DisplayName: "Alice", Role: api.RoleUser})
	if err != nil {
		t.Fatalf("Create: %v", err)
	}
	as := func(id uuid.UUID) context.Context {
		return authz.WithPrincipal(t.Context(), authz.Principal{UserID: id, Role: api.RoleUser})
	}
	optIn := func(value bool) api.UpdateMeRequestObject {
		return api.UpdateMeRequestObject{Body: &api.UpdateMeRequest{DiagnosticsOptIn: &value}}
	}

	res, err := handler.UpdateMe(as(created.ID), optIn(true))
	if err != nil {
		t.Fatalf("UpdateMe: %v", err)
	}
	got, ok := res.(api.UpdateMe200JSONResponse)
	if !ok || got.Body.Id != created.ID || got.Body.Diagnostics != (api.Diagnostics{Available: true, OptIn: true}) {
		t.Errorf("UpdateMe = %#v", res)
	}
	me, err := handler.GetMe(as(created.ID), api.GetMeRequestObject{})
	if current, ok := me.(api.GetMe200JSONResponse); err != nil || !ok || !current.Body.Diagnostics.OptIn || !current.Body.Diagnostics.Available {
		t.Errorf("GetMe after opting in = %#v, %v", me, err)
	}

	if _, err := handler.UpdateMe(t.Context(), optIn(true)); !apierror.IsCode(err, api.ErrorCodeUnauthenticated) {
		t.Errorf("anonymous: error = %v, want unauthenticated", err)
	}
	if _, err := handler.UpdateMe(as(uuid.New()), optIn(true)); !apierror.IsCode(err, api.ErrorCodeUnauthenticated) {
		t.Errorf("session of a deleted user: error = %v, want unauthenticated", err)
	}
}
