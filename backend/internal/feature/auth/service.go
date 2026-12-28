// Package auth signs users in and out: passwords, OIDC, sessions and the middleware
// that turns a session token into the caller of a request.
package auth

import (
	"context"
	"fmt"
	"log/slog"
	"net/netip"

	"go.opentelemetry.io/otel"
	"go.opentelemetry.io/otel/attribute"
	"go.opentelemetry.io/otel/metric"

	"github.com/sideral-dev/garrison/backend/internal/feature/user"
	"github.com/sideral-dev/garrison/backend/internal/gen/api"
	"github.com/sideral-dev/garrison/backend/internal/platform/apierror"
	"github.com/sideral-dev/garrison/backend/internal/platform/httpserver"
	"github.com/sideral-dev/garrison/backend/internal/platform/ratelimit"
	"github.com/sideral-dev/garrison/backend/internal/platform/secret"
	"github.com/sideral-dev/garrison/backend/internal/platform/telemetry"
)

// Sign-in methods, as they appear in audit events and metric labels.
const (
	methodPassword = "password"
	methodOIDC     = "oidc"
)

// Settings is the configuration of the auth feature.
type Settings struct {
	PasswordEnabled bool
	SignupEnabled   bool
	OIDCEnabled     bool
	// LoginLimit bounds sign-in attempts per address and per username.
	LoginLimit ratelimit.Limit
	// DiagnosticsAvailable says whether the server relays the app's diagnostics. The
	// user in every new session carries it (User.diagnostics.available).
	DiagnosticsAvailable bool
}

// Service holds the sign-in logic shared by the password and OIDC flows.
type Service struct {
	settings Settings
	users    *user.Store
	sessions *Sessions
	hasher   *Hasher
	limiter  *ratelimit.Limiter
	logger   *slog.Logger
	logins   metric.Int64Counter
}

// NewService returns the auth service.
func NewService(settings Settings, users *user.Store, sessions *Sessions, hasher *Hasher, limiter *ratelimit.Limiter, logger *slog.Logger) (*Service, error) {
	logins, err := otel.Meter(telemetry.Scope).Int64Counter("garrison.auth.logins",
		metric.WithDescription("Sign-in attempts, by method and outcome."),
		metric.WithUnit("{attempt}"),
	)
	if err != nil {
		return nil, fmt.Errorf("auth: create metric: %w", err)
	}
	return &Service{
		settings: settings,
		users:    users,
		sessions: sessions,
		hasher:   hasher,
		limiter:  limiter,
		logger:   logger,
		logins:   logins,
	}, nil
}

// audit writes one structured security event and counts sign-in outcomes.
// It records the user ID when known, and never a username, address or credential.
func (s *Service) audit(ctx context.Context, event, method, outcome string, attrs ...slog.Attr) {
	attrs = append([]slog.Attr{
		slog.String("event", event),
		slog.String("method", method),
		slog.String("outcome", outcome),
	}, attrs...)
	s.logger.LogAttrs(ctx, slog.LevelInfo, "auth event", attrs...)

	if event == "login" || event == "signup" {
		s.logins.Add(ctx, 1, metric.WithAttributes(
			attribute.String("method", method),
			attribute.String("outcome", outcome),
		))
	}
}

// limitAttempt counts one sign-in attempt against the normalized address first, then
// against the username when given. Checking the address first keeps an already-blocked
// IP from burning a victim's per-username quota.
func (s *Service) limitAttempt(ctx context.Context, clientIP netip.Addr, username string) error {
	checks := make([]struct{ scope, subject string }, 0, 2)
	checks = append(checks, struct{ scope, subject string }{"login-ip", httpserver.RateLimitIP(clientIP)})
	if username != "" {
		checks = append(checks, struct{ scope, subject string }{"login-user", username})
	}
	for _, check := range checks {
		result, err := s.limiter.Allow(ctx, check.scope, check.subject, s.settings.LoginLimit)
		if err != nil {
			return apierror.Wrap(err, api.ErrorCodeUnavailable, "the service is temporarily unavailable")
		}
		if !result.Allowed {
			return apierror.RateLimited(result.RetryAfter)
		}
	}
	return nil
}

// Login verifies a username and password and starts a session.
//
// Every failure the caller could cause returns the same invalid_credentials error, in
// about the same time, so the response does not reveal whether the username exists.
func (s *Service) Login(ctx context.Context, username string, password secret.Value, clientIP netip.Addr) (user.User, Session, error) {
	if !s.settings.PasswordEnabled {
		return user.User{}, Session{}, apierror.New(api.ErrorCodeNotFound, "password sign-in is disabled")
	}
	username = user.NormalizeUsername(username)
	if err := s.limitAttempt(ctx, clientIP, username); err != nil {
		if apierror.IsCode(err, api.ErrorCodeRateLimited) {
			s.audit(ctx, "login", methodPassword, "rate_limited")
		}
		return user.User{}, Session{}, err
	}

	invalid := apierror.New(api.ErrorCodeInvalidCredentials, "wrong username or password")

	found, err := s.users.GetByUsername(ctx, username)
	switch {
	case apierror.IsCode(err, api.ErrorCodeNotFound):
		if err := s.hasher.VerifyDummy(ctx, password.Reveal()); err != nil {
			return user.User{}, Session{}, err
		}
		s.audit(ctx, "login", methodPassword, "unknown_user")
		return user.User{}, Session{}, invalid
	case err != nil:
		return user.User{}, Session{}, err
	}

	stored := found.PasswordHash.Reveal()
	if stored == "" {
		// The account exists but only signs in through OIDC.
		if err := s.hasher.VerifyDummy(ctx, password.Reveal()); err != nil {
			return user.User{}, Session{}, err
		}
		s.audit(ctx, "login", methodPassword, "no_password", slog.String("user_id", found.ID.String()))
		return user.User{}, Session{}, invalid
	}
	matches, err := s.hasher.Verify(ctx, password.Reveal(), stored)
	if err != nil {
		return user.User{}, Session{}, err
	}
	if !matches {
		s.audit(ctx, "login", methodPassword, "wrong_password", slog.String("user_id", found.ID.String()))
		return user.User{}, Session{}, invalid
	}
	if found.Disabled {
		s.audit(ctx, "login", methodPassword, "disabled", slog.String("user_id", found.ID.String()))
		return user.User{}, Session{}, invalid
	}

	if s.hasher.NeedsRehash(stored) {
		s.rehash(ctx, found, password)
	}

	session, err := s.sessions.Create(ctx, found.ID, found.Role)
	if err != nil {
		return user.User{}, Session{}, err
	}
	s.audit(ctx, "login", methodPassword, "success", slog.String("user_id", found.ID.String()))
	return found, session, nil
}

// rehash replaces a hash made with outdated parameters. Failing to do so must not fail
// the sign-in; the next one tries again.
func (s *Service) rehash(ctx context.Context, account user.User, password secret.Value) {
	fresh, err := s.hasher.Hash(ctx, password.Reveal())
	if err == nil {
		err = s.users.SetPasswordHash(ctx, account.ID, fresh)
	}
	if err != nil {
		s.logger.WarnContext(ctx, "upgrading a password hash failed",
			slog.String("user_id", account.ID.String()),
			slog.String("error", err.Error()),
		)
	}
}

// Signup creates an account with the user role and starts a session.
func (s *Service) Signup(ctx context.Context, username string, password secret.Value, clientIP netip.Addr) (user.User, Session, error) {
	if !s.settings.PasswordEnabled || !s.settings.SignupEnabled {
		return user.User{}, Session{}, apierror.New(api.ErrorCodeNotFound, "sign-up is disabled")
	}
	username = user.NormalizeUsername(username)
	if err := s.limitAttempt(ctx, clientIP, ""); err != nil {
		if apierror.IsCode(err, api.ErrorCodeRateLimited) {
			s.audit(ctx, "signup", methodPassword, "rate_limited")
		}
		return user.User{}, Session{}, err
	}

	created, err := s.createWithPassword(ctx, username, password, api.RoleUser)
	if err != nil {
		if apierror.IsCode(err, api.ErrorCodeUsernameTaken) {
			s.audit(ctx, "signup", methodPassword, "username_taken")
		}
		return user.User{}, Session{}, err
	}

	session, err := s.sessions.Create(ctx, created.ID, created.Role)
	if err != nil {
		return user.User{}, Session{}, err
	}
	s.audit(ctx, "signup", methodPassword, "success", slog.String("user_id", created.ID.String()))
	return created, session, nil
}

func (s *Service) createWithPassword(ctx context.Context, username string, password secret.Value, role api.Role) (user.User, error) {
	hash, err := s.hasher.Hash(ctx, password.Reveal())
	if err != nil {
		return user.User{}, err
	}
	return s.users.Create(ctx, user.NewUser{
		Username:     &username,
		DisplayName:  username,
		Role:         role,
		PasswordHash: new(hash),
	})
}

// BootstrapAdmin creates the first admin account when the users table is empty.
// It reports whether it created one. It is safe to run on every replica at startup.
func (s *Service) BootstrapAdmin(ctx context.Context, username string, password secret.Value) (bool, error) {
	if username == "" {
		return false, nil
	}
	hasAny, err := s.users.HasAny(ctx)
	if err != nil {
		return false, err
	}
	if hasAny {
		return false, nil
	}

	hash, err := s.hasher.Hash(ctx, password.Reveal())
	if err != nil {
		return false, err
	}
	normalized := user.NormalizeUsername(username)
	created, inserted, err := s.users.CreateIfEmpty(ctx, user.NewUser{
		Username:     &normalized,
		DisplayName:  normalized,
		Role:         api.RoleAdmin,
		PasswordHash: new(hash),
	})
	if err != nil {
		return false, fmt.Errorf("auth: bootstrap admin: %w", err)
	}
	if !inserted {
		return false, nil
	}
	s.audit(ctx, "bootstrap_admin", methodPassword, "success", slog.String("user_id", created.ID.String()))
	return true, nil
}

// Logout ends the session the request came in on.
func (s *Service) Logout(ctx context.Context, session Session) error {
	if err := s.sessions.Revoke(ctx, session.Key, session.UserID); err != nil {
		return err
	}
	s.audit(ctx, "logout", "session", "success", slog.String("user_id", session.UserID.String()))
	return nil
}
