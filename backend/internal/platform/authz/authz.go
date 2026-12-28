// Package authz answers "who is calling, and may they do this?".
// Every authorization check in the service goes through Require; the default is to deny.
package authz

import (
	"context"
	"uuid"

	"github.com/sideral-dev/garrison/backend/internal/gen/api"
	"github.com/sideral-dev/garrison/backend/internal/platform/apierror"
)

// Principal is the authenticated caller of a request.
type Principal struct {
	UserID uuid.UUID
	Role   api.Role
	// SessionKey identifies the session the request came in on. It is not the token.
	SessionKey string
}

type contextKey struct{}

// WithPrincipal returns a context that carries the caller. Only the auth middleware calls it.
func WithPrincipal(ctx context.Context, principal Principal) context.Context {
	return context.WithValue(ctx, contextKey{}, principal)
}

// PrincipalFrom returns the caller, if the request is authenticated.
func PrincipalFrom(ctx context.Context) (Principal, bool) {
	principal, ok := ctx.Value(contextKey{}).(Principal)
	return principal, ok
}

// rank orders the roles. A role that is not listed has rank 0 and passes no check.
func rank(role api.Role) int {
	switch role {
	case api.RoleUser:
		return 1
	case api.RoleAdmin:
		return 2
	}
	return 0
}

// Require returns the caller when they are signed in and hold at least the minimum role.
// It fails with unauthenticated when nobody is signed in, and with forbidden otherwise.
func Require(ctx context.Context, minimum api.Role) (Principal, error) {
	principal, ok := PrincipalFrom(ctx)
	if !ok {
		return Principal{}, apierror.New(api.ErrorCodeUnauthenticated, "sign in to continue")
	}
	if needed := rank(minimum); needed == 0 || rank(principal.Role) < needed {
		return Principal{}, apierror.New(api.ErrorCodeForbidden, "this action needs more permissions")
	}
	return principal, nil
}
