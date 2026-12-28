// Package user owns user records: the users and oidc_identities tables.
package user

import (
	"context"
	"errors"
	"fmt"
	"strings"
	"time"
	"uuid"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgconn"
	"github.com/jackc/pgx/v5/pgxpool"
	"github.com/oapi-codegen/runtime/types"

	"github.com/sideral-dev/garrison/backend/internal/gen/api"
	"github.com/sideral-dev/garrison/backend/internal/gen/db"
	"github.com/sideral-dev/garrison/backend/internal/platform/apierror"
	"github.com/sideral-dev/garrison/backend/internal/platform/clock"
	"github.com/sideral-dev/garrison/backend/internal/platform/secret"
)

// uniqueViolation is the Postgres error code for a broken unique constraint.
const uniqueViolation = "23505"

const (
	usernameConstraint     = "users_username_key"
	oidcIdentityConstraint = "oidc_identities_pkey"
)

// User is a user account.
type User struct {
	ID          uuid.UUID
	Username    *string
	DisplayName string
	Email       *string
	Role        api.Role
	// PasswordHash is empty for accounts without a password. It never leaves the service.
	PasswordHash secret.Value
	CreatedAt    time.Time
	Disabled     bool
	// DiagnosticsOptIn is the person's choice to let the app send its traces and error
	// reports through the API. False until they say otherwise.
	DiagnosticsOptIn bool
}

// API converts the user to its representation in the API contract.
// diagnosticsAvailable says whether this server relays diagnostics at all; it is a
// property of the server, sent with the user so the app learns both in one answer.
func (u User) API(diagnosticsAvailable bool) api.User {
	result := api.User{
		Id:          u.ID,
		Username:    u.Username,
		DisplayName: u.DisplayName,
		Role:        u.Role,
		CreatedAt:   u.CreatedAt,
		Diagnostics: api.Diagnostics{Available: diagnosticsAvailable, OptIn: u.DiagnosticsOptIn},
	}
	if u.Email != nil {
		result.Email = new(types.Email(*u.Email))
	}
	return result
}

// NormalizeUsername returns the stored form of a username: trimmed, lower case.
func NormalizeUsername(username string) string {
	return strings.ToLower(strings.TrimSpace(username))
}

// NewUser describes an account to create.
type NewUser struct {
	Username     *string
	DisplayName  string
	Email        *string
	Role         api.Role
	PasswordHash *string
}

// Identity is an account at an OIDC provider.
type Identity struct {
	Issuer  string
	Subject string
}

// Store reads and writes user records.
type Store struct {
	pool  *pgxpool.Pool
	clock clock.Clock
}

// NewStore returns a Store on the given pool.
func NewStore(pool *pgxpool.Pool, clk clock.Clock) *Store {
	return &Store{pool: pool, clock: clk}
}

// Create inserts a user. It fails with username_taken when the username exists.
func (s *Store) Create(ctx context.Context, newUser NewUser) (User, error) {
	return create(ctx, db.New(s.pool), newUser, s.clock.Now())
}

// CreateWithIdentity inserts a user and links it to an OIDC identity, atomically.
func (s *Store) CreateWithIdentity(ctx context.Context, newUser NewUser, identity Identity) (_ User, err error) {
	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return User{}, fmt.Errorf("user: begin: %w", err)
	}
	defer func() {
		// After a successful Commit, Rollback does nothing and returns ErrTxClosed.
		rollbackErr := tx.Rollback(context.WithoutCancel(ctx))
		if rollbackErr != nil && !errors.Is(rollbackErr, pgx.ErrTxClosed) {
			err = errors.Join(err, fmt.Errorf("user: rollback: %w", rollbackErr))
		}
	}()

	now := s.clock.Now()
	queries := db.New(tx)
	created, err := create(ctx, queries, newUser, now)
	if err != nil {
		return User{}, err
	}
	err = queries.CreateOIDCIdentity(ctx, db.CreateOIDCIdentityParams{
		Issuer:  identity.Issuer,
		Subject: identity.Subject,
		UserID:  created.ID,
		Now:     now,
	})
	if err != nil {
		if isUniqueViolation(err, oidcIdentityConstraint) {
			return User{}, apierror.Wrap(err, api.ErrorCodeConflict, "this identity is already linked to an account")
		}
		return User{}, fmt.Errorf("user: link identity: %w", err)
	}
	if err := tx.Commit(ctx); err != nil {
		return User{}, fmt.Errorf("user: commit: %w", err)
	}
	return created, nil
}

func create(ctx context.Context, queries *db.Queries, newUser NewUser, now time.Time) (User, error) {
	row, err := queries.CreateUser(ctx, db.CreateUserParams{
		Username:     newUser.Username,
		DisplayName:  newUser.DisplayName,
		Email:        newUser.Email,
		Role:         string(newUser.Role),
		PasswordHash: newUser.PasswordHash,
		Now:          now,
	})
	if err != nil {
		if isUniqueViolation(err, usernameConstraint) {
			return User{}, apierror.Wrap(err, api.ErrorCodeUsernameTaken, "this username is taken")
		}
		return User{}, fmt.Errorf("user: create: %w", err)
	}
	return fromRow(row), nil
}

// Get returns the user with the given ID, or a not_found error.
func (s *Store) Get(ctx context.Context, id uuid.UUID) (User, error) {
	row, err := db.New(s.pool).GetUser(ctx, id)
	return one(row, err)
}

// GetByUsername returns the user with the given username, or a not_found error.
// The username is normalized first.
func (s *Store) GetByUsername(ctx context.Context, username string) (User, error) {
	row, err := db.New(s.pool).GetUserByUsername(ctx, new(NormalizeUsername(username)))
	return one(row, err)
}

// GetByIdentity returns the user linked to the OIDC identity, or a not_found error.
func (s *Store) GetByIdentity(ctx context.Context, identity Identity) (User, error) {
	row, err := db.New(s.pool).GetUserByOIDCIdentity(ctx, db.GetUserByOIDCIdentityParams{
		Issuer:  identity.Issuer,
		Subject: identity.Subject,
	})
	return one(row, err)
}

// RecordIdentityLogin refreshes the profile from the provider's claims and stamps the
// identity's last sign-in, atomically.
func (s *Store) RecordIdentityLogin(ctx context.Context, userID uuid.UUID, identity Identity, displayName string, email *string) (err error) {
	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return fmt.Errorf("user: begin: %w", err)
	}
	defer func() {
		rollbackErr := tx.Rollback(context.WithoutCancel(ctx))
		if rollbackErr != nil && !errors.Is(rollbackErr, pgx.ErrTxClosed) {
			err = errors.Join(err, fmt.Errorf("user: rollback: %w", rollbackErr))
		}
	}()

	now := s.clock.Now()
	queries := db.New(tx)
	err = queries.UpdateUserProfile(ctx, db.UpdateUserProfileParams{
		ID:          userID,
		DisplayName: displayName,
		Email:       email,
		Now:         now,
	})
	if err != nil {
		return fmt.Errorf("user: update profile: %w", err)
	}
	err = queries.TouchOIDCIdentity(ctx, db.TouchOIDCIdentityParams{
		Issuer:  identity.Issuer,
		Subject: identity.Subject,
		Now:     now,
	})
	if err != nil {
		return fmt.Errorf("user: touch identity: %w", err)
	}
	if err := tx.Commit(ctx); err != nil {
		return fmt.Errorf("user: commit: %w", err)
	}
	return nil
}

// SetPasswordHash replaces the stored password hash of a user.
func (s *Store) SetPasswordHash(ctx context.Context, id uuid.UUID, hash string) error {
	err := db.New(s.pool).SetUserPasswordHash(ctx, db.SetUserPasswordHashParams{
		ID:           id,
		PasswordHash: new(hash),
		Now:          s.clock.Now(),
	})
	if err != nil {
		return fmt.Errorf("user: set password hash: %w", err)
	}
	return nil
}

// Settings are the settings a user changes for themselves. A nil field keeps its value.
type Settings struct {
	DiagnosticsOptIn *bool
}

// UpdateSettings changes the given settings of a user and returns the user after the
// change, or a not_found error.
func (s *Store) UpdateSettings(ctx context.Context, id uuid.UUID, settings Settings) (User, error) {
	row, err := db.New(s.pool).UpdateUserSettings(ctx, db.UpdateUserSettingsParams{
		ID:               id,
		DiagnosticsOptIn: settings.DiagnosticsOptIn,
		Now:              s.clock.Now(),
	})
	return one(row, err)
}

// DiagnosticsOptIn reports whether the user agreed to send diagnostics. It fails with
// not_found when there is no such user.
func (s *Store) DiagnosticsOptIn(ctx context.Context, id uuid.UUID) (bool, error) {
	optIn, err := db.New(s.pool).GetUserDiagnosticsOptIn(ctx, id)
	if errors.Is(err, pgx.ErrNoRows) {
		return false, apierror.New(api.ErrorCodeNotFound, "no such user")
	}
	if err != nil {
		return false, fmt.Errorf("user: query: %w", err)
	}
	return optIn, nil
}

// HasAny reports whether at least one user exists.
func (s *Store) HasAny(ctx context.Context) (bool, error) {
	exists, err := db.New(s.pool).HasAnyUsers(ctx)
	if err != nil {
		return false, fmt.Errorf("user: check users: %w", err)
	}
	return exists, nil
}

// CreateIfEmpty inserts newUser only when the users table is empty, serialized across
// replicas with a transaction-scoped advisory lock. It reports whether the user was created.
func (s *Store) CreateIfEmpty(ctx context.Context, newUser NewUser) (_ User, created bool, err error) {
	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return User{}, false, fmt.Errorf("user: begin: %w", err)
	}
	defer func() {
		rollbackErr := tx.Rollback(context.WithoutCancel(ctx))
		if rollbackErr != nil && !errors.Is(rollbackErr, pgx.ErrTxClosed) {
			err = errors.Join(err, fmt.Errorf("user: rollback: %w", rollbackErr))
		}
	}()

	queries := db.New(tx)
	if err := queries.LockBootstrapAdmin(ctx); err != nil {
		return User{}, false, fmt.Errorf("user: lock bootstrap: %w", err)
	}
	hasAny, err := queries.HasAnyUsers(ctx)
	if err != nil {
		return User{}, false, fmt.Errorf("user: check users: %w", err)
	}
	if hasAny {
		return User{}, false, nil
	}
	inserted, err := create(ctx, queries, newUser, s.clock.Now())
	if err != nil {
		return User{}, false, err
	}
	if err := tx.Commit(ctx); err != nil {
		return User{}, false, fmt.Errorf("user: commit: %w", err)
	}
	return inserted, true, nil
}

func one(row db.User, err error) (User, error) {
	if errors.Is(err, pgx.ErrNoRows) {
		return User{}, apierror.New(api.ErrorCodeNotFound, "no such user")
	}
	if err != nil {
		return User{}, fmt.Errorf("user: query: %w", err)
	}
	return fromRow(row), nil
}

func fromRow(row db.User) User {
	result := User{
		ID:          row.ID,
		Username:    row.Username,
		DisplayName: row.DisplayName,
		Email:       row.Email,
		Role:        api.Role(row.Role),
		CreatedAt:   row.CreatedAt.UTC(),
		Disabled:    row.DisabledAt != nil,

		DiagnosticsOptIn: row.DiagnosticsOptIn,
	}
	if row.PasswordHash != nil {
		result.PasswordHash = secret.New(*row.PasswordHash)
	}
	return result
}

func isUniqueViolation(err error, constraint string) bool {
	pgErr, ok := errors.AsType[*pgconn.PgError](err)
	return ok && pgErr.Code == uniqueViolation && pgErr.ConstraintName == constraint
}
