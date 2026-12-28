package user

import (
	"context"

	"github.com/sideral-dev/garrison/backend/internal/gen/api"
	"github.com/sideral-dev/garrison/backend/internal/platform/apierror"
	"github.com/sideral-dev/garrison/backend/internal/platform/authz"
)

// Handler implements the user operations of the API.
type Handler struct {
	store *Store
	// diagnosticsAvailable says whether this server relays diagnostics (User.diagnostics).
	diagnosticsAvailable bool
}

// NewHandler returns a Handler on the given store. diagnosticsAvailable says whether
// the server relays the app's diagnostics; every user it returns carries it.
func NewHandler(store *Store, diagnosticsAvailable bool) *Handler {
	return &Handler{store: store, diagnosticsAvailable: diagnosticsAvailable}
}

// GetMe returns the signed-in user.
func (h *Handler) GetMe(ctx context.Context, _ api.GetMeRequestObject) (api.GetMeResponseObject, error) {
	principal, err := authz.Require(ctx, api.RoleUser)
	if err != nil {
		return nil, err
	}
	found, err := h.store.Get(ctx, principal.UserID)
	if apierror.IsCode(err, api.ErrorCodeNotFound) {
		// The session outlived its user.
		return nil, apierror.New(api.ErrorCodeUnauthenticated, "sign in to continue")
	}
	if err != nil {
		return nil, err
	}
	if found.Disabled {
		return nil, apierror.New(api.ErrorCodeUnauthenticated, "sign in to continue")
	}
	return api.GetMe200JSONResponse{Body: found.API(h.diagnosticsAvailable)}, nil
}

// UpdateMe changes the settings of the signed-in user that the request names.
func (h *Handler) UpdateMe(ctx context.Context, request api.UpdateMeRequestObject) (api.UpdateMeResponseObject, error) {
	principal, err := authz.Require(ctx, api.RoleUser)
	if err != nil {
		return nil, err
	}
	changed, err := h.store.UpdateSettings(ctx, principal.UserID, Settings{DiagnosticsOptIn: request.Body.DiagnosticsOptIn})
	if apierror.IsCode(err, api.ErrorCodeNotFound) {
		// The session outlived its user or the account was disabled.
		return nil, apierror.New(api.ErrorCodeUnauthenticated, "sign in to continue")
	}
	if err != nil {
		return nil, err
	}
	return api.UpdateMe200JSONResponse{Body: changed.API(h.diagnosticsAvailable)}, nil
}
