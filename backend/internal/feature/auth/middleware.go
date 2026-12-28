package auth

import (
	"context"
	"errors"
	"log/slog"
	"net/http"
	"strings"
	"time"

	"github.com/getkin/kin-openapi/openapi3"

	"github.com/sideral-dev/garrison/backend/internal/gen/api"
	"github.com/sideral-dev/garrison/backend/internal/platform/apierror"
	"github.com/sideral-dev/garrison/backend/internal/platform/authz"
	"github.com/sideral-dev/garrison/backend/internal/platform/httpserver"
)

// CookieName is the session cookie. The __Host- prefix makes browsers refuse it unless
// it is Secure, has Path=/ and no Domain, so a sibling subdomain cannot set or read it.
const CookieName = "__Host-garrison-session"

// OIDCCookieName binds a cookie-mode OIDC flow to the browser that started it, preventing
// login CSRF on GET /v1/auth/oidc/callback.
const OIDCCookieName = "__Host-garrison-oidc"

type (
	sessionContextKey     struct{}
	oidcBindingContextKey struct{}
)

// sessionFrom returns the session the request was authenticated with.
func sessionFrom(ctx context.Context) (Session, bool) {
	session, ok := ctx.Value(sessionContextKey{}).(Session)
	return session, ok
}

// oidcBindingFrom returns the cookie-mode OIDC binding token sent with the callback.
func oidcBindingFrom(ctx context.Context) string {
	token, ok := ctx.Value(oidcBindingContextKey{}).(string)
	if !ok {
		return ""
	}
	return token
}

// credential extracts the session token from a request: the Authorization header for
// native and desktop clients, the cookie for web. The header wins when both are sent.
func credential(r *http.Request) string {
	if header := r.Header.Get("Authorization"); header != "" {
		scheme, token, found := strings.Cut(header, " ")
		if found && strings.EqualFold(scheme, "Bearer") {
			return strings.TrimSpace(token)
		}
		return ""
	}
	if cookie, err := r.Cookie(CookieName); err == nil {
		return cookie.Value
	}
	return ""
}

// Authenticate resolves the session token of a request into the caller.
//
// It never rejects: a request without a valid session simply has no caller, and
// RequireAuth decides whether that is acceptable for the operation. A failure to reach
// Valkey is an outage, not "signed out", and is reported as such.
func Authenticate(sessions *Sessions, problems *httpserver.Problems) httpserver.Middleware {
	return func(next http.Handler) http.Handler {
		return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			ctx := r.Context()
			if r.URL.Path == "/v1/auth/oidc/callback" {
				if cookie, err := r.Cookie(OIDCCookieName); err == nil && cookie.Value != "" {
					ctx = context.WithValue(ctx, oidcBindingContextKey{}, cookie.Value)
				}
			}

			token := credential(r)
			if token == "" {
				next.ServeHTTP(w, r.WithContext(ctx))
				return
			}

			session, err := sessions.Lookup(ctx, token)
			if errors.Is(err, errNoSession) {
				next.ServeHTTP(w, r.WithContext(ctx))
				return
			}
			if err != nil {
				problems.Write(w, r, apierror.Wrap(err, api.ErrorCodeUnavailable, "the service is temporarily unavailable"))
				return
			}

			ctx = authz.WithPrincipal(ctx, authz.Principal{
				UserID:     session.UserID,
				Role:       session.Role,
				SessionKey: session.Key,
			})
			ctx = context.WithValue(ctx, sessionContextKey{}, session)
			next.ServeHTTP(w, r.WithContext(ctx))
		})
	}
}

// RateLimitSubject names the caller for the API rate limit: the user when signed in,
// the normalized client address otherwise. Use it after Authenticate and WithClientIP.
func RateLimitSubject(r *http.Request) string {
	if principal, ok := authz.PrincipalFrom(r.Context()); ok {
		return "user:" + principal.UserID.String()
	}
	return "ip:" + httpserver.RateLimitIP(httpserver.ClientIPFrom(r.Context()))
}

// PublicOperations lists the operations that the spec marks with "security: []",
// as router patterns ("GET /v1/auth/methods").
func PublicOperations(spec *openapi3.T) map[string]bool {
	public := map[string]bool{}
	for path, item := range spec.Paths.Map() {
		for method, operation := range item.Operations() {
			if operation.Security != nil && len(*operation.Security) == 0 {
				public[method+" "+path] = true
			}
		}
	}
	return public
}

// RequireAuth rejects requests without a caller, except on public operations.
// The list of public operations comes from the spec, so the contract and the server
// cannot disagree; an operation the list does not know needs a session.
func RequireAuth(public map[string]bool, problems *httpserver.Problems) httpserver.Middleware {
	return func(next http.Handler) http.Handler {
		return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			if public[r.Pattern] {
				next.ServeHTTP(w, r)
				return
			}
			if _, ok := authz.PrincipalFrom(r.Context()); !ok {
				problems.Write(w, r, apierror.New(api.ErrorCodeUnauthenticated, "sign in to continue"))
				return
			}
			next.ServeHTTP(w, r)
		})
	}
}

// sessionCookie builds the Set-Cookie value that stores a session in the browser.
func sessionCookie(token string, lifetime time.Duration) string {
	cookie := http.Cookie{
		Name:     CookieName,
		Value:    token,
		Path:     "/",
		MaxAge:   int(lifetime.Seconds()),
		Secure:   true,
		HttpOnly: true,
		SameSite: http.SameSiteLaxMode,
	}
	return cookie.String()
}

// clearedCookie builds the Set-Cookie value that removes the session cookie.
func clearedCookie() string {
	cookie := http.Cookie{
		Name:     CookieName,
		Value:    "",
		Path:     "/",
		MaxAge:   -1,
		Secure:   true,
		HttpOnly: true,
		SameSite: http.SameSiteLaxMode,
	}
	return cookie.String()
}

// oidcBindingCookie builds the Set-Cookie value that binds a cookie-mode OIDC flow to
// the initiating browser.
func oidcBindingCookie(token string, lifetime time.Duration) string {
	cookie := http.Cookie{
		Name:     OIDCCookieName,
		Value:    token,
		Path:     "/",
		MaxAge:   int(lifetime.Seconds()),
		Secure:   true,
		HttpOnly: true,
		SameSite: http.SameSiteLaxMode,
	}
	return cookie.String()
}

// clearedOIDCBindingCookie clears the OIDC flow binding cookie after callback handling.
func clearedOIDCBindingCookie() string {
	cookie := http.Cookie{
		Name:     OIDCCookieName,
		Value:    "",
		Path:     "/",
		MaxAge:   -1,
		Secure:   true,
		HttpOnly: true,
		SameSite: http.SameSiteLaxMode,
	}
	return cookie.String()
}

// LogValue keeps slog from ever printing a session's token.
func (s Session) LogValue() slog.Value {
	return slog.GroupValue(
		slog.String("user_id", s.UserID.String()),
		slog.String("role", string(s.Role)),
	)
}
