package auth

import (
	"context"
	"net/http"

	"github.com/sideral-dev/garrison/backend/internal/feature/user"
	"github.com/sideral-dev/garrison/backend/internal/gen/api"
	"github.com/sideral-dev/garrison/backend/internal/platform/apierror"
	"github.com/sideral-dev/garrison/backend/internal/platform/clock"
	"github.com/sideral-dev/garrison/backend/internal/platform/httpserver"
	"github.com/sideral-dev/garrison/backend/internal/platform/secret"
)

// Handler implements the auth operations of the API.
type Handler struct {
	service *Service
	oidc    *OIDC
	clock   clock.Clock
}

// NewHandler returns the auth handler. oidc is nil when OIDC sign-in is disabled.
func NewHandler(service *Service, oidc *OIDC, clk clock.Clock) *Handler {
	return &Handler{service: service, oidc: oidc, clock: clk}
}

// GetAuthMethods tells the client which sign-in methods to offer.
func (h *Handler) GetAuthMethods(context.Context, api.GetAuthMethodsRequestObject) (api.GetAuthMethodsResponseObject, error) {
	settings := h.service.settings
	return api.GetAuthMethods200JSONResponse{
		Body: api.AuthMethods{
			Password: api.PasswordMethod{
				Enabled:       settings.PasswordEnabled,
				SignupEnabled: settings.PasswordEnabled && settings.SignupEnabled,
			},
			Oidc: api.OidcMethod{Enabled: settings.OIDCEnabled},
		},
	}, nil
}

// delivered shapes a new session for the client: as a cookie for web, in the body
// for native and desktop.
func (h *Handler) delivered(account user.User, session Session, mode api.SessionMode) (body api.Session, setCookie *string) {
	body = api.Session{User: account.API(h.service.settings.DiagnosticsAvailable), ExpiresAt: session.ExpiresAt}
	if mode == api.Cookie {
		return body, new(sessionCookie(session.Token.Reveal(), session.ExpiresAt.Sub(h.clock.Now())))
	}
	body.Token = new(session.Token.Reveal())
	return body, nil
}

// Login signs in with a username and password.
func (h *Handler) Login(ctx context.Context, request api.LoginRequestObject) (api.LoginResponseObject, error) {
	account, session, err := h.service.Login(ctx,
		request.Body.Username, secret.New(request.Body.Password), httpserver.ClientIPFrom(ctx))
	if err != nil {
		return nil, err
	}
	body, cookie := h.delivered(account, session, request.Body.SessionMode)
	return api.Login200JSONResponse{Body: body, Headers: api.Login200ResponseHeaders{SetCookie: cookie}}, nil
}

// Signup creates an account and signs it in.
func (h *Handler) Signup(ctx context.Context, request api.SignupRequestObject) (api.SignupResponseObject, error) {
	account, session, err := h.service.Signup(ctx,
		request.Body.Username, secret.New(request.Body.Password), httpserver.ClientIPFrom(ctx))
	if err != nil {
		return nil, err
	}
	body, cookie := h.delivered(account, session, request.Body.SessionMode)
	return api.Signup201JSONResponse{Body: body, Headers: api.Signup201ResponseHeaders{SetCookie: cookie}}, nil
}

// Logout ends the current session and clears the cookie.
// Logout accepts any authenticated session regardless of role (sessionFrom instead of
// authz.Require) so a user can always end their own session.
func (h *Handler) Logout(ctx context.Context, _ api.LogoutRequestObject) (api.LogoutResponseObject, error) {
	session, ok := sessionFrom(ctx)
	if !ok {
		return nil, apierror.New(api.ErrorCodeUnauthenticated, "sign in to continue")
	}
	if err := h.service.Logout(ctx, session); err != nil {
		return nil, err
	}
	return api.Logout204Response{Headers: api.Logout204ResponseHeaders{SetCookie: new(clearedCookie())}}, nil
}

// StartOidc begins OIDC sign-in.
func (h *Handler) StartOidc(ctx context.Context, request api.StartOidcRequestObject) (api.StartOidcResponseObject, error) {
	if h.oidc == nil {
		return nil, apierror.New(api.ErrorCodeNotFound, "OIDC sign-in is disabled")
	}
	result, err := h.oidc.Start(ctx, request.Params, httpserver.ClientIPFrom(ctx))
	if err != nil {
		return nil, err
	}
	headers := api.StartOidc302ResponseHeaders{Location: result.Location}
	if result.BindingCookie != "" {
		headers.SetCookie = new(oidcBindingCookie(result.BindingCookie, stateTTL))
	}
	return api.StartOidc302Response{Headers: headers}, nil
}

// CompleteOidc finishes OIDC sign-in and sends the browser back to the client.
func (h *Handler) CompleteOidc(ctx context.Context, request api.CompleteOidcRequestObject) (api.CompleteOidcResponseObject, error) {
	if h.oidc == nil {
		return nil, apierror.New(api.ErrorCodeNotFound, "OIDC sign-in is disabled")
	}
	result, err := h.oidc.Complete(ctx, request.Params, oidcBindingFrom(ctx))
	if err != nil {
		return nil, err
	}
	var cookies []string
	if result.Session != nil {
		cookies = append(cookies, sessionCookie(result.Session.Token.Reveal(), result.Session.ExpiresAt.Sub(h.clock.Now())))
	}
	if result.ClearBindingCookie {
		cookies = append(cookies, clearedOIDCBindingCookie())
	}
	return completeOIDCRedirect{location: result.Location, cookies: cookies}, nil
}

// completeOIDCRedirect writes a 302 with Location and zero or more Set-Cookie headers
// (oapi-codegen's generated struct only supports a single Set-Cookie value).
type completeOIDCRedirect struct {
	location string
	cookies  []string
}

func (r completeOIDCRedirect) VisitCompleteOidcResponse(w http.ResponseWriter) error {
	header := w.Header()
	header.Set("Location", r.location)
	for _, cookie := range r.cookies {
		header.Add("Set-Cookie", cookie)
	}
	w.WriteHeader(http.StatusFound)
	return nil
}

// ExchangeSession trades the one-time code from the OIDC redirect for a session token.
func (h *Handler) ExchangeSession(ctx context.Context, request api.ExchangeSessionRequestObject) (api.ExchangeSessionResponseObject, error) {
	if h.oidc == nil {
		return nil, apierror.New(api.ErrorCodeNotFound, "OIDC sign-in is disabled")
	}
	account, session, err := h.oidc.Exchange(ctx, request.Body.Code, request.Body.CodeVerifier, httpserver.ClientIPFrom(ctx))
	if err != nil {
		return nil, err
	}
	body, _ := h.delivered(account, session, api.Token)
	return api.ExchangeSession200JSONResponse{Body: body}, nil
}
