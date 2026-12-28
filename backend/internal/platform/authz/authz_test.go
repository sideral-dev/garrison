package authz_test

import (
	"context"
	"testing"
	"uuid"

	"github.com/sideral-dev/garrison/backend/internal/gen/api"
	"github.com/sideral-dev/garrison/backend/internal/platform/apierror"
	"github.com/sideral-dev/garrison/backend/internal/platform/authz"
)

func TestRequire(t *testing.T) {
	t.Parallel()

	as := func(role api.Role) context.Context {
		return authz.WithPrincipal(t.Context(), authz.Principal{UserID: uuid.New(), Role: role})
	}

	tests := []struct {
		name          string
		authenticated bool
		callerRole    api.Role
		minimum       api.Role
		wantCode      api.ErrorCode
	}{
		{name: "anonymous", minimum: api.RoleUser, wantCode: api.ErrorCodeUnauthenticated},
		{name: "user needs user", authenticated: true, callerRole: api.RoleUser, minimum: api.RoleUser},
		{name: "admin needs user", authenticated: true, callerRole: api.RoleAdmin, minimum: api.RoleUser},
		{name: "admin needs admin", authenticated: true, callerRole: api.RoleAdmin, minimum: api.RoleAdmin},
		{name: "user needs admin", authenticated: true, callerRole: api.RoleUser, minimum: api.RoleAdmin, wantCode: api.ErrorCodeForbidden},
		{name: "unknown caller role is denied", authenticated: true, callerRole: "superuser", minimum: api.RoleUser, wantCode: api.ErrorCodeForbidden},
		{name: "unknown required role denies everyone", authenticated: true, callerRole: api.RoleAdmin, minimum: "owner", wantCode: api.ErrorCodeForbidden},
		{name: "empty required role denies everyone", authenticated: true, callerRole: api.RoleAdmin, wantCode: api.ErrorCodeForbidden},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			t.Parallel()

			ctx := t.Context()
			if tt.authenticated {
				ctx = as(tt.callerRole)
			}
			principal, err := authz.Require(ctx, tt.minimum)
			if tt.wantCode == "" {
				if err != nil {
					t.Fatalf("Require: %v", err)
				}
				if want, _ := authz.PrincipalFrom(ctx); principal != want {
					t.Errorf("principal = %+v, want %+v", principal, want)
				}
				return
			}
			if !apierror.IsCode(err, tt.wantCode) {
				t.Fatalf("error = %v, want code %s", err, tt.wantCode)
			}
			if principal != (authz.Principal{}) {
				t.Errorf("a denied check must not return a principal, got %+v", principal)
			}
		})
	}
}
