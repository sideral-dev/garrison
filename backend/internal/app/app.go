// Package app is the composition root: the only package that knows every feature.
// It wires features and platform packages into one http.Handler.
package app

import (
	"context"
	"errors"
	"fmt"
	"log/slog"
	"net/http"
	"slices"
	"strings"
	"unicode/utf8"

	"github.com/jackc/pgx/v5/pgxpool"
	valkeygo "github.com/valkey-io/valkey-go"
	"go.opentelemetry.io/contrib/instrumentation/net/http/otelhttp"

	"github.com/sideral-dev/garrison/backend/internal/feature/auth"
	"github.com/sideral-dev/garrison/backend/internal/feature/diagnostics"
	"github.com/sideral-dev/garrison/backend/internal/feature/health"
	"github.com/sideral-dev/garrison/backend/internal/feature/user"
	"github.com/sideral-dev/garrison/backend/internal/gen/api"
	"github.com/sideral-dev/garrison/backend/internal/platform/apierror"
	"github.com/sideral-dev/garrison/backend/internal/platform/clock"
	"github.com/sideral-dev/garrison/backend/internal/platform/config"
	"github.com/sideral-dev/garrison/backend/internal/platform/httpserver"
	"github.com/sideral-dev/garrison/backend/internal/platform/ratelimit"
	"github.com/sideral-dev/garrison/backend/internal/platform/valkey"
	"github.com/sideral-dev/garrison/backend/internal/platform/webfiles"
)

// maxBodyBytes caps normal JSON request bodies (auth, user settings). Larger operations
// declare their own cap in bodyLimits below.
const maxBodyBytes = 32 << 10

// bodyLimits are the operations whose body is read up to a limit of their own, by
// router pattern.
//
// The contract bounds an error report as a string of 262144 characters, and a character
// takes up to four bytes. Reading that far lets the validator tell a report with too
// many characters, which it refuses as invalid_request like every other string of the
// API, from one the contract allows. Traces get 1 MiB before validation so contract
// violations over 256 KiB still return invalid_request, while valid bodies over 256 KiB
// return payload_too_large in ValidatedBodyLimit.
var bodyLimits = map[string]int64{
	"POST /v1/diagnostics/traces": 1 << 20,
	"POST /v1/diagnostics/errors": utf8.UTFMax * diagnostics.MaxBodyBytes,
}

// validatedLimits are limits applied after validation, by router pattern: a body that
// breaks the contract is invalid_request whatever its size, and only one the contract
// allows is too large. The relay of traces gets its 256 KiB here, because its handler
// is handed the decoded export, not the bytes; the relay of error reports reads the
// bytes and holds them to the limit itself.
var validatedLimits = map[string]int64{
	"POST /v1/diagnostics/traces": diagnostics.MaxBodyBytes,
}

// Deps is everything the application needs from the outside.
type Deps struct {
	Config   config.Config
	Logger   *slog.Logger
	Clock    clock.Clock
	Postgres *pgxpool.Pool
	Valkey   valkeygo.Client
	// OIDCHTTPClient calls the OIDC provider. Nil builds one from the configuration.
	OIDCHTTPClient *http.Client
	// Version is the build version. The diagnostics relays name themselves with it.
	Version string
}

// App is the wired application.
type App struct {
	// Handler serves the whole API.
	Handler http.Handler

	config      config.Config
	health      *health.Handler
	auth        *auth.Service
	diagnostics *diagnostics.Handler
	// webFiles is nil unless WEB_DIR is set.
	webFiles *webfiles.Handler
}

// Close releases what the application holds besides Postgres and Valkey: the relays'
// connections to their targets and the folder of the web build.
func (a *App) Close() error {
	a.diagnostics.Close()
	if a.webFiles == nil {
		return nil
	}
	return a.webFiles.Close()
}

// SetDraining makes the readiness probe fail. Call it when shutdown starts.
func (a *App) SetDraining() {
	a.health.SetDraining()
}

// BootstrapAdmin creates the configured first admin when there are no users yet.
// It reports whether it created one.
func (a *App) BootstrapAdmin(ctx context.Context) (bool, error) {
	return a.auth.BootstrapAdmin(ctx, a.config.AuthBootstrapAdminUsername, a.config.AuthBootstrapAdminPassword)
}

// Every feature calls its handler type Handler; the aliases give the embedded fields
// distinct names.
type (
	healthAPI      = health.Handler
	userAPI        = user.Handler
	authAPI        = auth.Handler
	diagnosticsAPI = diagnostics.Handler
)

// server implements api.StrictServerInterface by embedding one handler per feature.
// The compiler reports a missing or doubly implemented operation.
type server struct {
	*healthAPI
	*userAPI
	*authAPI
	*diagnosticsAPI
}

// New wires the application. Call Close on the returned App when it is no longer used.
func New(ctx context.Context, deps Deps) (*App, error) {
	httpserver.UseJSONv2()

	spec, err := api.GetSpec()
	if err != nil {
		return nil, fmt.Errorf("app: load the embedded OpenAPI spec: %w", err)
	}

	cfg := deps.Config
	problems := httpserver.NewProblems(deps.Logger)
	limiter := ratelimit.New(deps.Valkey)

	healthHandler := health.NewHandler(deps.Logger, deps.Clock,
		deps.Postgres.Ping,
		func(ctx context.Context) error { return valkey.Ping(ctx, deps.Valkey) },
	)

	users := user.NewStore(deps.Postgres, deps.Clock)
	sessions := auth.NewSessions(deps.Valkey, deps.Clock, cfg.SessionIdleTTL, cfg.SessionAbsoluteTTL)
	hasher, err := auth.NewHasher(ctx)
	if err != nil {
		return nil, err
	}
	authService, err := auth.NewService(auth.Settings{
		PasswordEnabled: cfg.AuthPasswordEnabled,
		SignupEnabled:   cfg.AuthPasswordSignupEnabled,
		OIDCEnabled:     cfg.AuthOIDCEnabled,
		LoginLimit:      cfg.RateLimitLogin,

		DiagnosticsAvailable: cfg.DiagnosticsAvailable(),
	}, users, sessions, hasher, limiter, deps.Logger)
	if err != nil {
		return nil, err
	}
	oidcFlow, err := newOIDC(deps, authService)
	if err != nil {
		return nil, err
	}

	errorsTarget, errorsOK := cfg.ErrorsTarget()
	if !errorsOK {
		errorsTarget = config.ErrorsTarget{}
	}
	diagnosticsHandler := diagnostics.NewHandler(diagnostics.Settings{
		TracesURL: cfg.DiagnosticsTracesURL,
		ErrorsURL: errorsTarget.EnvelopeURL,
		ErrorsKey: errorsTarget.Key,
		ErrorsDSN: errorsTarget.DSN,
		Version:   deps.Version,
	}, users, deps.Logger)

	handlers := &server{
		healthAPI:      healthHandler,
		userAPI:        user.NewHandler(users, cfg.DiagnosticsAvailable()),
		authAPI:        auth.NewHandler(authService, oidcFlow, deps.Clock),
		diagnosticsAPI: diagnosticsHandler,
	}
	strict := api.NewStrictHandlerWithOptions(handlers, nil, api.StrictHTTPServerOptions{
		RequestErrorHandlerFunc: func(w http.ResponseWriter, r *http.Request, err error) {
			problems.Write(w, r, apierror.Wrap(err, api.ErrorCodeInvalidRequest, "the request could not be decoded"))
		},
		ResponseErrorHandlerFunc: problems.Write,
	})

	base := cfg.PublicBaseURL
	trustedOrigins := append(slices.Clone(cfg.CORSAllowedOrigins), base.Scheme+"://"+base.Host)
	crossOrigin, err := httpserver.CrossOrigin(trustedOrigins, problems)
	if err != nil {
		return nil, err
	}

	// Runs for every matched operation, first to last.
	operation := []httpserver.Middleware{
		httpserver.BodyLimit(maxBodyBytes, bodyLimits),
		auth.RequireAuth(auth.PublicOperations(spec), problems),
		httpserver.ValidateRequests(spec, problems),
		httpserver.ValidatedBodyLimit(validatedLimits, problems),
	}

	mux := http.NewServeMux()
	api.HandlerWithOptions(strict, api.StdHTTPServerOptions{
		BaseRouter:  mux,
		Middlewares: reversed(operation), // the generated router applies its list last to first
		// The generated router reads the parameters into their Go types before the
		// operation middlewares run. One that is missing or not of its type (a port that
		// is no number) is refused here by its name, never with its value.
		ErrorHandlerFunc: func(w http.ResponseWriter, r *http.Request, err error) {
			if malformed, ok := errors.AsType[*api.InvalidParamFormatError](err); ok {
				problems.Write(w, r, apierror.Invalid(malformed.ParamName, "invalid", "the parameter is not of its type"))
				return
			}
			if missing, ok := errors.AsType[*api.RequiredParamError](err); ok {
				problems.Write(w, r, apierror.Invalid(missing.ParamName, "required", "the parameter is required"))
				return
			}
			problems.Write(w, r, apierror.Wrap(err, api.ErrorCodeInvalidRequest, "a request parameter is invalid"))
		},
	})

	// Runs for every API request, first to last. Deadline, WithClientIP, CrossOrigin,
	// Authenticate and RateLimit run before Fallback and generated parameter binding so
	// unmatched routes and malformed parameters are bounded and cross-site requests are
	// rejected before touching sessions or rate-limit quotas.
	handler := httpserver.Chain(httpserver.Fallback(mux, problems),
		otelhttp.NewMiddleware("http.server",
			otelhttp.WithFilter(func(r *http.Request) bool { return !httpserver.IsProbe(r) }),
		),
		httpserver.RoutePattern(mux),
		httpserver.TraceIDHeader(),
		httpserver.AccessLog(deps.Logger, deps.Clock),
		httpserver.Recover(deps.Logger, problems),
		httpserver.SecurityHeaders(cfg.ServedOverHTTPS(), len(cfg.CORSAllowedOrigins) > 0),
		httpserver.CORS(cfg.CORSAllowedOrigins),
		httpserver.Deadline(cfg.RequestTimeout),
		httpserver.WithClientIP(cfg.TrustedProxies()),
		crossOrigin,
		auth.Authenticate(sessions, problems),
		httpserver.RateLimit(limiter, cfg.RateLimitAPI, auth.RateLimitSubject, problems),
	)

	// The web build answers what is not the API's. Its files are no API requests: no
	// trace, no access log line, no rate limit. The folder is opened last, when nothing
	// can fail any more that would leave it open.
	var webFiles *webfiles.Handler
	if cfg.WebDir != "" {
		webFiles, err = webfiles.Open(cfg.WebDir, webfiles.Options{
			Logger: deps.Logger,
			HTTPS:  cfg.ServedOverHTTPS(),
		})
		if err != nil {
			return nil, err
		}
		handler = webfiles.Split(httpserver.Chain(webFiles, httpserver.Recover(deps.Logger, problems)), handler)
	}

	return &App{
		Handler:     handler,
		config:      cfg,
		health:      healthHandler,
		auth:        authService,
		diagnostics: diagnosticsHandler,
		webFiles:    webFiles,
	}, nil
}

// newOIDC returns the OIDC flow, or nil when OIDC sign-in is disabled.
func newOIDC(deps Deps, service *auth.Service) (*auth.OIDC, error) {
	cfg := deps.Config
	if !cfg.AuthOIDCEnabled {
		return nil, nil //nolint:nilnil // nil is the documented "disabled" value of auth.NewHandler
	}

	client := deps.OIDCHTTPClient
	if client == nil {
		var err error
		if client, err = auth.NewOIDCHTTPClient(cfg.OIDCCACertFile); err != nil {
			return nil, err
		}
	}

	// A cookie-mode flow may only return to a web origin; app:// and the like are not.
	webOrigins := slices.DeleteFunc(slices.Clone(cfg.CORSAllowedOrigins), func(origin string) bool {
		return !strings.HasPrefix(origin, "http://") && !strings.HasPrefix(origin, "https://")
	})

	base := cfg.PublicBaseURL
	// The web app served from the API's own origin (WEB_DIR, or a static host behind the
	// same origin) returns there; it is in no CORS list because it needs none.
	webOrigins = append(webOrigins, base.Scheme+"://"+base.Host)
	return auth.NewOIDC(auth.OIDCSettings{
		IssuerURL:            cfg.OIDCIssuerURL,
		ClientID:             cfg.OIDCClientID,
		ClientSecret:         cfg.OIDCClientSecret,
		Scopes:               cfg.OIDCScopes,
		RedirectURL:          base.Scheme + "://" + base.Host + "/v1/auth/oidc/callback",
		AutoProvision:        cfg.OIDCAutoProvision,
		ReturnOrigins:        webOrigins,
		NativeRedirectScheme: cfg.OIDCNativeRedirectScheme,
		HTTPClient:           client,
	}, service, deps.Valkey), nil
}

func reversed(middlewares []httpserver.Middleware) []api.MiddlewareFunc {
	result := make([]api.MiddlewareFunc, 0, len(middlewares))
	for _, middleware := range slices.Backward(middlewares) {
		result = append(result, api.MiddlewareFunc(middleware))
	}
	return result
}
