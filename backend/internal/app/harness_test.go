package app_test

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/base64"
	"encoding/json/jsontext"
	"encoding/json/v2"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"maps"
	"net/http"
	"net/http/httptest"
	"net/url"
	"slices"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/getkin/kin-openapi/openapi3filter"
	"github.com/getkin/kin-openapi/routers"
	"github.com/getkin/kin-openapi/routers/gorillamux"
	"github.com/jackc/pgx/v5/pgxpool"
	"go.opentelemetry.io/otel"
	"go.opentelemetry.io/otel/propagation"
	sdktrace "go.opentelemetry.io/otel/sdk/trace"

	"github.com/sideral-dev/garrison/backend/internal/app"
	"github.com/sideral-dev/garrison/backend/internal/gen/api"
	"github.com/sideral-dev/garrison/backend/internal/platform/clock/clocktest"
	"github.com/sideral-dev/garrison/backend/internal/platform/config"
	"github.com/sideral-dev/garrison/backend/internal/testenv"
)

func TestMain(m *testing.M) {
	// A real tracer and propagator, as telemetry.Setup installs in production, so
	// responses carry trace IDs and client traces are continued.
	otel.SetTracerProvider(sdktrace.NewTracerProvider())
	otel.SetTextMapPropagator(propagation.TraceContext{})
	testenv.Run(m)
}

const (
	adminUsername = "admin"
	adminPassword = "bootstrap-admin-password"
	webOrigin     = "https://app.example.com"
	buildVersion  = "1.2.3-test"
)

var testNow = time.Date(2026, 3, 4, 5, 6, 7, 0, time.UTC)

// harness is one running API on its own Postgres database and Valkey database.
// Tests drive it over HTTP only, as a client would.
type harness struct {
	t        *testing.T
	baseURL  string
	app      *app.App
	clock    *clocktest.Fake
	postgres *pgxpool.Pool
	oidc     *testenv.FakeOIDC
	// http sends requests without following redirects and checks every response
	// against the OpenAPI spec.
	http *http.Client
	api  *api.ClientWithResponses
	logs *syncBuffer

	mu      sync.Mutex
	secrets []string
}

type syncBuffer struct {
	mu  sync.Mutex
	buf bytes.Buffer
}

func (b *syncBuffer) Write(p []byte) (int, error) {
	b.mu.Lock()
	defer b.mu.Unlock()
	return b.buf.Write(p)
}

func (b *syncBuffer) String() string {
	b.mu.Lock()
	defer b.mu.Unlock()
	return b.buf.String()
}

// start runs the API with password and OIDC sign-in enabled. overrides replaces
// individual settings; an empty value removes one.
func start(t *testing.T, overrides map[string]string) *harness {
	t.Helper()

	h := &harness{
		t:     t,
		clock: clocktest.NewFake(testNow),
		oidc:  testenv.NewFakeOIDC(t),
		logs:  &syncBuffer{},
	}
	h.remember(adminPassword, h.oidc.ClientSecret)

	server := httptest.NewUnstartedServer(nil)
	h.baseURL = "http://" + server.Listener.Addr().String()

	environment := map[string]string{
		"PUBLIC_BASE_URL":               h.baseURL,
		"CORS_ALLOWED_ORIGINS":          webOrigin + ",app://garrison",
		"DATABASE_URL":                  "postgres://unused@127.0.0.1:5432/unused",
		"VALKEY_URL":                    "redis://127.0.0.1:6379/0",
		"AUTH_PASSWORD_ENABLED":         "true",
		"AUTH_PASSWORD_SIGNUP_ENABLED":  "true",
		"AUTH_BOOTSTRAP_ADMIN_USERNAME": adminUsername,
		"AUTH_BOOTSTRAP_ADMIN_PASSWORD": adminPassword,
		"AUTH_OIDC_ENABLED":             "true",
		"OIDC_ISSUER_URL":               h.oidc.URL,
		"OIDC_CLIENT_ID":                h.oidc.ClientID,
		"OIDC_CLIENT_SECRET":            h.oidc.ClientSecret,
		"RATE_LIMIT_LOGIN":              "1000/1m",
		"RATE_LIMIT_API":                "10000/1m",
	}
	maps.Copy(environment, overrides)
	maps.DeleteFunc(environment, func(_, value string) bool { return value == "" })

	cfg, err := config.FromEnvironment(environment)
	if err != nil {
		t.Fatalf("configuration: %v", err)
	}

	h.postgres = testenv.Postgres(t)
	h.app, err = app.New(t.Context(), app.Deps{
		Config:   cfg,
		Logger:   slog.New(slog.NewJSONHandler(h.logs, &slog.HandlerOptions{Level: slog.LevelDebug})),
		Clock:    h.clock,
		Postgres: h.postgres,
		Valkey:   testenv.Valkey(t),
		Version:  buildVersion,
	})
	if err != nil {
		t.Fatalf("app.New: %v", err)
	}
	t.Cleanup(func() {
		if err := h.app.Close(); err != nil {
			t.Errorf("app.Close: %v", err)
		}
	})
	if _, err := h.app.BootstrapAdmin(t.Context()); err != nil {
		t.Fatalf("BootstrapAdmin: %v", err)
	}

	server.Config.Handler = h.app.Handler
	server.Start()
	t.Cleanup(server.Close)

	h.http = &http.Client{
		Transport:     &contractTransport{t: t, router: specRouter(t), base: &http.Transport{}},
		CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse },
		Timeout:       30 * time.Second,
	}
	h.api, err = api.NewClientWithResponses(h.baseURL, api.WithHTTPClient(h.http))
	if err != nil {
		t.Fatalf("api client: %v", err)
	}

	// No test may leave a credential in the logs. Strings are compared unescaped, so a
	// secret that JSON escapes (a quote, a backslash, <) is still found.
	t.Cleanup(func() {
		var logged []string
		for _, line := range h.logLines() {
			logged = append(logged, h.stringsIn(line)...)
		}
		h.mu.Lock()
		defer h.mu.Unlock()
		for _, secret := range h.secrets {
			if secret != "" && slices.ContainsFunc(logged, func(s string) bool { return strings.Contains(s, secret) }) {
				t.Errorf("the logs contain a secret (%d characters, starts with %q)", len(secret), secret[:4])
			}
		}
	})
	return h
}

// readLogs is how tests read slog's output, which may repeat a key in one line.
var readLogs = jsontext.AllowDuplicateNames(true)

// logEntry holds the fields of an audit log line that tests read.
type logEntry struct {
	Msg     string `json:"msg"`
	Event   string `json:"event"`
	Method  string `json:"method"`
	Outcome string `json:"outcome"`
	UserID  string `json:"user_id"`
}

// requestLog holds the fields of the other log lines that tests read: the access log,
// failed requests, and what the relays and the web files report.
type requestLog struct {
	Level  string `json:"level"`
	Msg    string `json:"msg"`
	Method string `json:"method"`
	Route  string `json:"route"`
	Status int    `json:"status"`
	Kind   string `json:"kind"`
	Reason string `json:"reason"`
	Code   string `json:"code"`
	Error  string `json:"error"`
}

// requestLogs decodes every log line written so far.
func (h *harness) requestLogs() []requestLog {
	h.t.Helper()
	lines := h.logLines()
	entries := make([]requestLog, 0, len(lines))
	for _, line := range lines {
		var entry requestLog
		if err := json.Unmarshal(line, &entry, readLogs); err != nil {
			h.t.Fatalf("decode the log line %s: %v", line, err)
		}
		entries = append(entries, entry)
	}
	return entries
}

// logLines returns every log line written so far, one JSON value each.
func (h *harness) logLines() []jsontext.Value {
	h.t.Helper()
	var lines []jsontext.Value
	decoder := jsontext.NewDecoder(strings.NewReader(h.logs.String()), readLogs)
	for {
		line, err := decoder.ReadValue()
		if errors.Is(err, io.EOF) {
			return lines
		}
		if err != nil {
			h.t.Fatalf("read the logs: %v", err)
		}
		lines = append(lines, line.Clone())
	}
}

// stringsIn returns every string in a JSON value, unescaped, object names included.
func (h *harness) stringsIn(value jsontext.Value) []string {
	h.t.Helper()
	var found []string
	decoder := jsontext.NewDecoder(bytes.NewReader(value), readLogs)
	for {
		token, err := decoder.ReadToken()
		if errors.Is(err, io.EOF) {
			return found
		}
		if err != nil {
			h.t.Fatalf("read a log line: %v", err)
		}
		if token.Kind() == jsontext.KindString {
			found = append(found, token.String())
		}
	}
}

// remember registers values that must never show up in the logs.
func (h *harness) remember(secrets ...string) {
	h.mu.Lock()
	defer h.mu.Unlock()
	h.secrets = append(h.secrets, secrets...)
}

func specRouter(t *testing.T) routers.Router {
	t.Helper()
	spec, err := api.GetSpec()
	if err != nil {
		t.Fatalf("load spec: %v", err)
	}
	spec.Servers = nil
	router, err := gorillamux.NewRouter(spec)
	if err != nil {
		t.Fatalf("spec router: %v", err)
	}
	return router
}

// contractTransport fails the test when a response does not match the OpenAPI spec:
// an undocumented status, a missing required field, a wrong type or content type.
type contractTransport struct {
	t      *testing.T
	router routers.Router
	base   http.RoundTripper
}

func (c *contractTransport) RoundTrip(request *http.Request) (*http.Response, error) {
	response, err := c.base.RoundTrip(request)
	if err != nil {
		return nil, err
	}
	route, pathParams, err := c.router.FindRoute(request)
	if err != nil {
		// Not an operation of the API: the fake provider, or a test of unknown routes.
		return response, nil //nolint:nilerr // "no such route" only means there is no contract to check
	}

	body, err := io.ReadAll(response.Body)
	if err := errors.Join(err, response.Body.Close()); err != nil {
		return nil, err
	}
	response.Body = io.NopCloser(bytes.NewReader(body))

	err = openapi3filter.ValidateResponse(request.Context(), &openapi3filter.ResponseValidationInput{
		RequestValidationInput: &openapi3filter.RequestValidationInput{
			Request:    request,
			PathParams: pathParams,
			Route:      route,
			Options:    &openapi3filter.Options{AuthenticationFunc: openapi3filter.NoopAuthenticationFunc},
		},
		Status:  response.StatusCode,
		Header:  response.Header,
		Body:    io.NopCloser(bytes.NewReader(body)),
		Options: &openapi3filter.Options{IncludeResponseStatus: true, MultiError: true},
	})
	if err != nil {
		c.t.Errorf("%s %s answered %d, which violates the API contract: %v",
			request.Method, request.URL.Path, response.StatusCode, err)
	}
	return response, nil
}

// reply is a decoded response.
type reply struct {
	status  int
	header  http.Header
	body    []byte
	problem api.Problem
}

func (r reply) decode(t *testing.T, target any) {
	t.Helper()
	if err := json.Unmarshal(r.body, target); err != nil {
		t.Fatalf("decode %s: %v", r.body, err)
	}
}

// cookie returns the session cookie set by the response, if any.
func (r reply) cookie() *http.Cookie {
	return r.namedCookie("__Host-garrison-session")
}

// namedCookie returns the named Set-Cookie from the response, if any.
func (r reply) namedCookie(name string) *http.Cookie {
	cookies := (&http.Response{Header: r.header}).Cookies()
	if i := slices.IndexFunc(cookies, func(cookie *http.Cookie) bool {
		return cookie.Name == name
	}); i >= 0 {
		return cookies[i]
	}
	return nil
}

type requestOption func(*http.Request)

func bearer(token string) requestOption {
	return func(r *http.Request) { r.Header.Set("Authorization", "Bearer "+token) }
}

func cookie(c *http.Cookie) requestOption {
	return func(r *http.Request) { r.AddCookie(&http.Cookie{Name: c.Name, Value: c.Value}) }
}

func header(key, value string) requestOption {
	return func(r *http.Request) { r.Header.Set(key, value) }
}

// rawJSON is a request body sent as written, for input no JSON encoder would produce.
type rawJSON string

// envelopeBody is a request body sent as a Sentry envelope.
type envelopeBody string

// call sends one request and fails the test on a transport or encoding error.
// Callers running in a child goroutine must use tryCall instead.
func (h *harness) call(method, target string, body any, options ...requestOption) reply {
	h.t.Helper()
	result, err := h.tryCall(h.t.Context(), method, target, body, options...)
	if err != nil {
		h.t.Fatalf("%s %s: %v", method, target, err)
	}
	return result
}

// tryCall sends one request and returns any transport or decode error instead of calling
// t.Fatalf, so it is safe to call from concurrent goroutines.
func (h *harness) tryCall(ctx context.Context, method, target string, body any, options ...requestOption) (reply, error) {
	var reader io.Reader = http.NoBody
	contentType := "application/json"
	switch body := body.(type) {
	case nil:
	case rawJSON:
		reader = strings.NewReader(string(body))
	case envelopeBody:
		reader = strings.NewReader(string(body))
		contentType = "application/x-sentry-envelope"
	default:
		encoded, err := json.Marshal(body)
		if err != nil {
			return reply{}, fmt.Errorf("encode request: %w", err)
		}
		reader = bytes.NewReader(encoded)
	}
	if !strings.HasPrefix(target, "http") {
		target = h.baseURL + target
	}
	request, err := http.NewRequestWithContext(ctx, method, target, reader)
	if err != nil {
		return reply{}, fmt.Errorf("build request: %w", err)
	}
	if body != nil {
		request.Header.Set("Content-Type", contentType)
	}
	for _, option := range options {
		option(request)
	}

	response, err := h.http.Do(request)
	if err != nil {
		return reply{}, err
	}
	raw, err := io.ReadAll(response.Body)
	if err = errors.Join(err, response.Body.Close()); err != nil {
		return reply{}, fmt.Errorf("read response: %w", err)
	}

	result := reply{status: response.StatusCode, header: response.Header, body: raw}
	if strings.HasPrefix(response.Header.Get("Content-Type"), "application/problem+json") {
		if err := json.Unmarshal(result.body, &result.problem); err != nil {
			return reply{}, fmt.Errorf("decode %s: %w", result.body, err)
		}
	}
	if session := result.cookie(); session != nil {
		h.remember(session.Value)
	}
	return result, nil
}

// expect fails the test unless the reply has the status and, for errors, the code.
func (h *harness) expect(r reply, status int, code api.ErrorCode) reply {
	h.t.Helper()
	if r.status != status || r.problem.Code != code {
		h.t.Fatalf("got status %d code %q, want %d %q; body: %s", r.status, r.problem.Code, status, code, r.body)
	}
	return r
}

// login signs in with a password in token mode and returns the session.
func (h *harness) login(username, password string) api.Session {
	h.t.Helper()
	h.remember(password)
	r := h.expect(h.call(http.MethodPost, "/v1/auth/login", api.LoginRequest{
		Username: username, Password: password, SessionMode: api.Token,
	}), http.StatusOK, "")
	var session api.Session
	r.decode(h.t, &session)
	if session.Token == nil || len(*session.Token) != 43 {
		h.t.Fatalf("token mode must return a 43 character token, got %v", session.Token)
	}
	h.remember(*session.Token)
	return session
}

// pkce returns a verifier and its S256 challenge.
func pkce(seed string) (verifier, challenge string) {
	verifier = strings.Repeat(seed, 43)[:43]
	digest := sha256.Sum256([]byte(verifier))
	return verifier, base64.RawURLEncoding.EncodeToString(digest[:])
}

// follow sends a GET to a redirect target, the way a browser would, and returns where
// it is sent next. Requests to the fake provider skip the API contract check.
func (h *harness) follow(target string, options ...requestOption) (reply, *url.URL) {
	h.t.Helper()
	r := h.call(http.MethodGet, target, nil, options...)
	if r.status != http.StatusFound {
		return r, nil
	}
	next, err := url.Parse(r.header.Get("Location"))
	if err != nil {
		h.t.Fatalf("Location %q: %v", r.header.Get("Location"), err)
	}
	return r, next
}

// oidcSignIn walks the browser part of the OIDC flow: start, the provider, the callback.
// It returns the reply of the callback and where the callback sends the browser.
// The options are applied to the two requests to the API, not to the one to the provider.
func (h *harness) oidcSignIn(startQuery url.Values, options ...requestOption) (reply, *url.URL) {
	h.t.Helper()
	started, provider := h.follow("/v1/auth/oidc/start?"+startQuery.Encode(), options...)
	if provider == nil {
		h.t.Fatalf("start did not redirect: %d %s", started.status, started.body)
	}
	if !strings.HasPrefix(provider.String(), h.oidc.URL+"/authorize?") {
		h.t.Fatalf("start redirected to %s, want the provider's authorization endpoint", provider)
	}
	if provider.Query().Get("code_challenge_method") != "S256" || provider.Query().Get("nonce") == "" {
		h.t.Fatalf("the authorization request must use PKCE S256 and a nonce: %s", provider)
	}

	_, callback := h.follow(provider.String())
	if callback == nil || !strings.HasPrefix(callback.String(), h.baseURL+"/v1/auth/oidc/callback?") {
		h.t.Fatalf("the provider redirected to %v, want the API callback", callback)
	}
	callbackOpts := slices.Clone(options)
	if binding := started.namedCookie("__Host-garrison-oidc"); binding != nil && binding.Value != "" {
		h.remember(binding.Value)
		callbackOpts = append(callbackOpts, cookie(binding))
	}
	return h.follow(callback.String(), callbackOpts...)
}

func contextWithTimeout(t *testing.T) context.Context {
	t.Helper()
	ctx, cancel := context.WithTimeout(t.Context(), 30*time.Second)
	t.Cleanup(cancel)
	return ctx
}
