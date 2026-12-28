package app_test

import (
	"context"
	"encoding/json/v2"
	"fmt"
	"log/slog"
	"maps"
	"net"
	"net/http"
	"net/url"
	"regexp"
	"slices"
	"strings"
	"sync"
	"testing"
	"time"

	"golang.org/x/sync/errgroup"

	"github.com/sideral-dev/garrison/backend/internal/gen/api"
	"github.com/sideral-dev/garrison/backend/internal/platform/httpserver"
	"github.com/sideral-dev/garrison/backend/internal/testenv"
)

func TestProbes(t *testing.T) {
	t.Parallel()
	h := start(t, nil)

	health, err := h.api.GetHealthWithResponse(contextWithTimeout(t))
	if err != nil || health.JSON200 == nil || health.JSON200.Status != api.HealthStatusOk {
		t.Fatalf("healthz: %+v, %v", health, err)
	}
	ready, err := h.api.GetReadinessWithResponse(contextWithTimeout(t))
	if err != nil || ready.JSON200 == nil || ready.JSON200.Checks.Postgres != api.CheckStatusOk || ready.JSON200.Checks.Valkey != api.CheckStatusOk {
		t.Fatalf("readyz: %+v, %v", ready, err)
	}

	// Probes are not traced and not logged.
	if got := health.HTTPResponse.Header.Get("Trace-Id"); got != "" {
		t.Errorf("a probe must not start a trace, got Trace-Id %q", got)
	}
	if strings.Contains(h.logs.String(), "/healthz") || strings.Contains(h.logs.String(), "/readyz") {
		t.Error("probes must not appear in the access log")
	}

	h.app.SetDraining()
	if r := h.call(http.MethodGet, "/readyz", nil); r.status != http.StatusServiceUnavailable {
		t.Errorf("readyz while draining = %d, want 503", r.status)
	}
	if r := h.call(http.MethodGet, "/healthz", nil); r.status != http.StatusOK {
		t.Errorf("healthz while draining = %d, want 200", r.status)
	}
}

func TestErrorsAreProblemsWithATraceID(t *testing.T) {
	t.Parallel()
	h := start(t, nil)

	for name, r := range map[string]reply{
		"unknown route":   h.expect(h.call(http.MethodGet, "/nope", nil), http.StatusNotFound, api.ErrorCodeNotFound),
		"wrong method":    h.expect(h.call(http.MethodDelete, "/v1/me", nil), http.StatusMethodNotAllowed, api.ErrorCodeMethodNotAllowed),
		"no session":      h.expect(h.call(http.MethodGet, "/v1/me", nil), http.StatusUnauthorized, api.ErrorCodeUnauthenticated),
		"invalid request": h.expect(h.call(http.MethodPost, "/v1/auth/login", map[string]any{"username": "a"}), http.StatusBadRequest, api.ErrorCodeInvalidRequest),
	} {
		traceID := r.header.Get("Trace-Id")
		if len(traceID) != 32 {
			t.Errorf("%s: Trace-Id header = %q, want 32 hex characters", name, traceID)
		}
		if r.problem.TraceId == nil || *r.problem.TraceId != traceID {
			t.Errorf("%s: problem.traceId = %v, want the Trace-Id header %q", name, r.problem.TraceId, traceID)
		}
		if got := r.header.Get("Cache-Control"); got != "no-store" {
			t.Errorf("%s: Cache-Control = %q", name, got)
		}
	}
}

func TestClientTraceContextIsContinued(t *testing.T) {
	t.Parallel()
	h := start(t, nil)

	const clientTrace = "4bf92f3577b34da6a3ce929d0e0e4736"
	r := h.call(http.MethodGet, "/v1/auth/methods", nil, header("traceparent", "00-"+clientTrace+"-00f067aa0ba902b7-01"))
	if got := r.header.Get("Trace-Id"); got != clientTrace {
		t.Errorf("Trace-Id = %q, want the client's trace %q", got, clientTrace)
	}
}

// TestEveryOperationNeedsASessionUnlessPublic walks the spec, so a new operation is
// covered the day it is added.
func TestEveryOperationNeedsASessionUnlessPublic(t *testing.T) {
	t.Parallel()
	h := start(t, nil)

	spec, err := api.GetSpec()
	if err != nil {
		t.Fatalf("load spec: %v", err)
	}
	checked := 0
	for path, item := range spec.Paths.Map() {
		for method, operation := range item.Operations() {
			public := operation.Security != nil && len(*operation.Security) == 0
			target := strings.NewReplacer("{id}", "00000000-0000-7000-8000-000000000000").Replace(path)
			r := h.call(method, target, nil)
			checked++
			if public && r.status == http.StatusUnauthorized {
				t.Errorf("%s %s is public in the spec but answered 401", method, path)
			}
			if !public && (r.status != http.StatusUnauthorized || r.problem.Code != api.ErrorCodeUnauthenticated) {
				t.Errorf("%s %s needs a session but answered %d %q without one", method, path, r.status, r.problem.Code)
			}
		}
	}
	if checked < 10 {
		t.Fatalf("only %d operations checked; the spec walk is broken", checked)
	}
}

func TestSignInMethodsFollowTheConfiguration(t *testing.T) {
	t.Parallel()

	off := "false"
	tests := []struct {
		name         string
		overrides    map[string]string
		wantPassword bool
		wantSignup   bool
		wantOIDC     bool
	}{
		{name: "both methods", wantPassword: true, wantSignup: true, wantOIDC: true},
		{name: "password only", overrides: map[string]string{"AUTH_OIDC_ENABLED": off}, wantPassword: true, wantSignup: true},
		{name: "password without signup", overrides: map[string]string{"AUTH_PASSWORD_SIGNUP_ENABLED": off}, wantPassword: true, wantOIDC: true},
		{
			name: "oidc only",
			overrides: map[string]string{
				"AUTH_PASSWORD_ENABLED": off, "AUTH_PASSWORD_SIGNUP_ENABLED": off,
				"AUTH_BOOTSTRAP_ADMIN_USERNAME": "", "AUTH_BOOTSTRAP_ADMIN_PASSWORD": "",
			},
			wantOIDC: true,
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			t.Parallel()
			h := start(t, tt.overrides)

			methods, err := h.api.GetAuthMethodsWithResponse(contextWithTimeout(t))
			if err != nil || methods.JSON200 == nil {
				t.Fatalf("methods: %+v, %v", methods, err)
			}
			got := *methods.JSON200
			if got.Password.Enabled != tt.wantPassword || got.Password.SignupEnabled != tt.wantSignup || got.Oidc.Enabled != tt.wantOIDC {
				t.Errorf("methods = %+v", got)
			}

			// The routes of a disabled method answer 404, those of an enabled one do not.
			credentials := map[string]any{"username": adminUsername, "password": adminPassword, "sessionMode": "token"}
			newAccount := map[string]any{"username": "newcomer", "password": "a-long-enough-password", "sessionMode": "token"}
			_, challenge := pkce("a")
			h.remember("a-long-enough-password")

			login := h.call(http.MethodPost, "/v1/auth/login", credentials)
			signup := h.call(http.MethodPost, "/v1/auth/signup", newAccount)
			oidcStart := h.call(http.MethodGet, "/v1/auth/oidc/start?sessionMode=token&codeChallenge="+challenge, nil)
			exchange := h.call(http.MethodPost, "/v1/auth/session/exchange",
				map[string]any{"code": strings.Repeat("c", 43), "codeVerifier": strings.Repeat("v", 43)})
			callback := h.call(http.MethodGet, "/v1/auth/oidc/callback?state=unknown", nil)
			for _, session := range []reply{login, signup} {
				var body api.Session
				if session.status < 300 {
					session.decode(t, &body)
					h.remember(*body.Token)
				}
			}

			for route, check := range map[string]struct {
				enabled bool
				got     reply
				want    int
			}{
				"login":    {tt.wantPassword, login, http.StatusOK},
				"signup":   {tt.wantSignup, signup, http.StatusCreated},
				"start":    {tt.wantOIDC, oidcStart, http.StatusFound},
				"exchange": {tt.wantOIDC, exchange, http.StatusBadRequest},
				"callback": {tt.wantOIDC, callback, http.StatusBadRequest},
			} {
				want := check.want
				if !check.enabled {
					want = http.StatusNotFound
				}
				if check.got.status != want {
					t.Errorf("%s answered %d, want %d; body: %s", route, check.got.status, want, check.got.body)
				}
			}
		})
	}
}

func TestPasswordSignInWithAToken(t *testing.T) {
	t.Parallel()
	h := start(t, nil)

	// Usernames are case-insensitive.
	session := h.login("ADMIN", adminPassword)
	if session.User.Role != api.RoleAdmin || *session.User.Username != adminUsername {
		t.Errorf("signed in as %+v, want the bootstrap admin", session.User)
	}
	if want := testNow.Add(30 * 24 * time.Hour); !session.ExpiresAt.Equal(want) {
		t.Errorf("expiresAt = %v, want %v", session.ExpiresAt, want)
	}

	me, err := h.api.GetMeWithResponse(contextWithTimeout(t), func(_ context.Context, r *http.Request) error {
		r.Header.Set("Authorization", "Bearer "+*session.Token)
		return nil
	})
	if err != nil || me.JSON200 == nil || me.JSON200.Id != session.User.Id {
		t.Fatalf("me: %+v, %v", me, err)
	}

	// Each sign-in gets its own session.
	other := h.login(adminUsername, adminPassword)
	if *other.Token == *session.Token {
		t.Fatal("two sign-ins returned the same token")
	}

	if r := h.call(http.MethodPost, "/v1/auth/logout", nil, bearer(*session.Token)); r.status != http.StatusNoContent {
		t.Fatalf("logout = %d: %s", r.status, r.body)
	}
	h.expect(h.call(http.MethodGet, "/v1/me", nil, bearer(*session.Token)), http.StatusUnauthorized, api.ErrorCodeUnauthenticated)
	h.expect(h.call(http.MethodPost, "/v1/auth/logout", nil, bearer(*session.Token)), http.StatusUnauthorized, api.ErrorCodeUnauthenticated)
	if r := h.call(http.MethodGet, "/v1/me", nil, bearer(*other.Token)); r.status != http.StatusOK {
		t.Errorf("signing out one session must not end the other, got %d", r.status)
	}
}

func TestWrongCredentialsAreIndistinguishable(t *testing.T) {
	t.Parallel()
	h := start(t, nil)
	h.remember("definitely-wrong-password")

	wrongPassword := h.expect(h.call(http.MethodPost, "/v1/auth/login", api.LoginRequest{
		Username: adminUsername, Password: "definitely-wrong-password", SessionMode: api.Token,
	}), http.StatusUnauthorized, api.ErrorCodeInvalidCredentials)
	unknownUser := h.expect(h.call(http.MethodPost, "/v1/auth/login", api.LoginRequest{
		Username: "nobody", Password: "definitely-wrong-password", SessionMode: api.Token,
	}), http.StatusUnauthorized, api.ErrorCodeInvalidCredentials)

	if *wrongPassword.problem.Detail != *unknownUser.problem.Detail || wrongPassword.problem.Title != unknownUser.problem.Title {
		t.Errorf("the two failures differ, which reveals whether a username exists:\n%s\n%s", wrongPassword.body, unknownUser.body)
	}

	for _, malformed := range []string{"", "short", strings.Repeat("x", 43), strings.Repeat("x", 500)} {
		h.expect(h.call(http.MethodGet, "/v1/me", nil, bearer(malformed)), http.StatusUnauthorized, api.ErrorCodeUnauthenticated)
	}
	h.expect(h.call(http.MethodGet, "/v1/me", nil, header("Authorization", "Basic YWRtaW46YWRtaW4=")), http.StatusUnauthorized, api.ErrorCodeUnauthenticated)
}

func TestPasswordSignInWithACookie(t *testing.T) {
	t.Parallel()
	h := start(t, nil)

	r := h.expect(h.call(http.MethodPost, "/v1/auth/login", api.LoginRequest{
		Username: adminUsername, Password: adminPassword, SessionMode: api.Cookie,
	}), http.StatusOK, "")
	var body api.Session
	r.decode(t, &body)
	if body.Token != nil {
		t.Error("cookie mode must not put the token in the body, where scripts could read it")
	}

	session := r.cookie()
	if session == nil {
		t.Fatal("cookie mode must set the session cookie")
	}
	if !session.HttpOnly || !session.Secure || session.SameSite != http.SameSiteLaxMode || session.Path != "/" || session.Domain != "" {
		t.Errorf("cookie attributes = %+v, want HttpOnly, Secure, SameSite=Lax, Path=/, no Domain", session)
	}
	if session.MaxAge <= 0 || time.Duration(session.MaxAge)*time.Second > 30*24*time.Hour {
		t.Errorf("cookie Max-Age = %d, want it bounded by the session's absolute lifetime", session.MaxAge)
	}

	if me := h.call(http.MethodGet, "/v1/me", nil, cookie(session)); me.status != http.StatusOK {
		t.Fatalf("me with the cookie = %d: %s", me.status, me.body)
	}

	// A page on another site makes the browser send the cookie; the request must be refused.
	forged := h.call(http.MethodPost, "/v1/auth/logout", nil, cookie(session),
		header("Origin", "https://evil.example"), header("Sec-Fetch-Site", "cross-site"))
	h.expect(forged, http.StatusForbidden, api.ErrorCodeForbidden)
	if me := h.call(http.MethodGet, "/v1/me", nil, cookie(session)); me.status != http.StatusOK {
		t.Fatal("the forged sign-out must not have ended the session")
	}

	// The web app's own origin may.
	out := h.call(http.MethodPost, "/v1/auth/logout", nil, cookie(session),
		header("Origin", webOrigin), header("Sec-Fetch-Site", "cross-site"))
	if out.status != http.StatusNoContent {
		t.Fatalf("logout from the web origin = %d: %s", out.status, out.body)
	}
	if cleared := out.cookie(); cleared == nil || cleared.MaxAge >= 0 || cleared.Value != "" {
		t.Errorf("logout must clear the cookie, got %+v", cleared)
	}
	h.expect(h.call(http.MethodGet, "/v1/me", nil, cookie(session)), http.StatusUnauthorized, api.ErrorCodeUnauthenticated)
}

func TestCORS(t *testing.T) {
	t.Parallel()
	h := start(t, nil)

	preflight := h.call(http.MethodOptions, "/v1/me", nil,
		header("Origin", webOrigin),
		header("Access-Control-Request-Method", http.MethodGet),
		header("Access-Control-Request-Headers", "authorization,traceparent"))
	if preflight.header.Get("Access-Control-Allow-Origin") != webOrigin || preflight.header.Get("Access-Control-Allow-Credentials") != "true" {
		t.Errorf("preflight from the web origin: %v", preflight.header)
	}

	foreign := h.call(http.MethodGet, "/v1/auth/methods", nil, header("Origin", "https://evil.example"))
	if got := foreign.header.Get("Access-Control-Allow-Origin"); got != "" {
		t.Errorf("a foreign origin got Access-Control-Allow-Origin %q", got)
	}

	allowed := h.call(http.MethodGet, "/v1/auth/methods", nil, header("Origin", webOrigin))
	if got := allowed.header.Get("Access-Control-Expose-Headers"); !strings.Contains(got, "Trace-Id") {
		t.Errorf("Trace-Id must be readable by the web app, Expose-Headers = %q", got)
	}
}

func TestSignup(t *testing.T) {
	t.Parallel()
	h := start(t, nil)
	const password = "a-brand-new-password"
	h.remember(password)

	created := h.expect(h.call(http.MethodPost, "/v1/auth/signup", api.SignupRequest{
		Username: "Newcomer", Password: password, SessionMode: api.Token,
	}), http.StatusCreated, "")
	var session api.Session
	created.decode(t, &session)
	h.remember(*session.Token)
	if session.User.Role != api.RoleUser || *session.User.Username != "newcomer" {
		t.Errorf("created %+v, want a lower-case username and the user role", session.User)
	}
	if r := h.call(http.MethodGet, "/v1/me", nil, bearer(*session.Token)); r.status != http.StatusOK {
		t.Errorf("the new account is not signed in: %d", r.status)
	}

	h.expect(h.call(http.MethodPost, "/v1/auth/signup", api.SignupRequest{
		Username: "NEWCOMER", Password: password, SessionMode: api.Token,
	}), http.StatusConflict, api.ErrorCodeUsernameTaken)

	tooShort := h.expect(h.call(http.MethodPost, "/v1/auth/signup", api.SignupRequest{
		Username: "another", Password: "short", SessionMode: api.Token,
	}), http.StatusBadRequest, api.ErrorCodeInvalidRequest)
	if tooShort.problem.Errors == nil || (*tooShort.problem.Errors)[0].Field != "/password" {
		t.Errorf("the problem must name the invalid field: %s", tooShort.body)
	}

	if again := h.login("newcomer", password); again.User.Id != session.User.Id {
		t.Error("the new account cannot sign in with its password")
	}
}

func TestSignInAttemptsAreRateLimited(t *testing.T) {
	t.Parallel()
	h := start(t, map[string]string{"RATE_LIMIT_LOGIN": "3/1m"})
	h.remember("wrong-password-1")

	attempt := func(username string) reply {
		return h.call(http.MethodPost, "/v1/auth/login", api.LoginRequest{
			Username: username, Password: "wrong-password-1", SessionMode: api.Token,
		})
	}
	for range 3 {
		h.expect(attempt(adminUsername), http.StatusUnauthorized, api.ErrorCodeInvalidCredentials)
	}

	limited := h.expect(attempt(adminUsername), http.StatusTooManyRequests, api.ErrorCodeRateLimited)
	if retry := limited.header.Get("Retry-After"); retry == "" || retry == "0" {
		t.Errorf("Retry-After = %q, want a positive number of seconds", retry)
	}

	// The right password does not get through either, and neither does another username
	// from the same address.
	h.expect(h.call(http.MethodPost, "/v1/auth/login", api.LoginRequest{
		Username: adminUsername, Password: adminPassword, SessionMode: api.Token,
	}), http.StatusTooManyRequests, api.ErrorCodeRateLimited)
	h.expect(attempt("someone-else"), http.StatusTooManyRequests, api.ErrorCodeRateLimited)
}

func TestRequestsAreRateLimited(t *testing.T) {
	t.Parallel()
	h := start(t, map[string]string{"RATE_LIMIT_API": "5/1m"})

	for i := range 5 {
		if r := h.call(http.MethodGet, "/v1/auth/methods", nil); r.status != http.StatusOK {
			t.Fatalf("request %d = %d", i+1, r.status)
		}
	}
	h.expect(h.call(http.MethodGet, "/v1/auth/methods", nil), http.StatusTooManyRequests, api.ErrorCodeRateLimited)

	// Probes are never limited: the kubelet must always get an answer.
	for range 10 {
		if r := h.call(http.MethodGet, "/readyz", nil); r.status != http.StatusOK {
			t.Fatalf("readyz = %d under rate limiting", r.status)
		}
	}
}

func TestSessionsExpire(t *testing.T) {
	t.Parallel()
	h := start(t, map[string]string{"SESSION_IDLE_TTL": "1h", "SESSION_ABSOLUTE_TTL": "3h"})
	session := h.login(adminUsername, adminPassword)
	me := func() int { return h.call(http.MethodGet, "/v1/me", nil, bearer(*session.Token)).status }

	// Activity keeps the session alive past the idle limit...
	for range 5 {
		h.clock.Advance(40 * time.Minute)
		if h.clock.Now().Sub(testNow) < 3*time.Hour && me() != http.StatusOK {
			t.Fatalf("an active session ended after %v", h.clock.Now().Sub(testNow))
		}
	}
	// ...but not past the absolute limit.
	if got := me(); got != http.StatusUnauthorized {
		t.Errorf("after the absolute lifetime: %d, want 401", got)
	}

	idle := h.login(adminUsername, adminPassword)
	h.clock.Advance(61 * time.Minute)
	if r := h.call(http.MethodGet, "/v1/me", nil, bearer(*idle.Token)); r.status != http.StatusUnauthorized {
		t.Errorf("after the idle lifetime: %d, want 401", r.status)
	}
}

func TestBootstrapAdminRunsOnce(t *testing.T) {
	t.Parallel()
	h := start(t, nil) // start already ran it once

	created, err := h.app.BootstrapAdmin(t.Context())
	if err != nil || created {
		t.Errorf("second BootstrapAdmin = %v, %v; want false, nil", created, err)
	}
	if !strings.Contains(h.logs.String(), `"event":"bootstrap_admin"`) {
		t.Error("creating the bootstrap admin must be an audit event")
	}
}

func TestAuthEventsAreAudited(t *testing.T) {
	t.Parallel()
	h := start(t, nil)
	h.remember("wrong-password-2")

	session := h.login(adminUsername, adminPassword)
	h.call(http.MethodPost, "/v1/auth/login", api.LoginRequest{Username: adminUsername, Password: "wrong-password-2", SessionMode: api.Token})
	h.call(http.MethodPost, "/v1/auth/logout", nil, bearer(*session.Token))

	var audit []logEntry
	for _, line := range h.logLines() {
		var entry logEntry
		if err := json.Unmarshal(line, &entry, readLogs); err != nil {
			t.Fatalf("decode %s: %v", line, err)
		}
		if entry.Msg != "auth event" {
			continue
		}
		audit = append(audit, entry)
		// Audit lines identify people by ID only.
		if slices.Contains(h.stringsIn(line), adminUsername) {
			t.Errorf("an audit line contains the username: %s", line)
		}
	}

	adminID := session.User.Id.String()
	for _, want := range []logEntry{
		{Msg: "auth event", Event: "login", Method: "password", Outcome: "success", UserID: adminID},
		{Msg: "auth event", Event: "login", Method: "password", Outcome: "wrong_password", UserID: adminID},
		{Msg: "auth event", Event: "logout", Method: "session", Outcome: "success", UserID: adminID},
	} {
		if !slices.Contains(audit, want) {
			t.Errorf("no audit line %+v in %+v", want, audit)
		}
	}
}

func TestOIDCSignInWithAToken(t *testing.T) {
	t.Parallel()
	h := start(t, nil)
	verifier, challenge := pkce("v")

	callback, native := h.oidcSignIn(url.Values{"sessionMode": {"token"}, "codeChallenge": {challenge}})
	if native == nil || native.Scheme != "dev.sideral.garrison" || native.Host != "" || native.Path != "/auth/callback" {
		t.Fatalf("the callback redirected to %v, want the app's scheme, dev.sideral.garrison:/auth/callback", native)
	}
	code := native.Query().Get("code")
	if !oneTimeCode.MatchString(code) {
		t.Fatalf("no one-time code in %s", native)
	}
	h.remember(code)
	// The whole address, as the app receives it.
	if got, want := callback.header.Get("Location"), "dev.sideral.garrison:/auth/callback?code="+code; got != want {
		t.Errorf("Location = %q, want %q", got, want)
	}

	exchanged := h.expect(h.call(http.MethodPost, "/v1/auth/session/exchange",
		api.SessionExchangeRequest{Code: code, CodeVerifier: verifier}), http.StatusOK, "")
	var session api.Session
	exchanged.decode(t, &session)
	h.remember(*session.Token)

	provisionedOK := session.User.DisplayName == "Alice Example" && string(*session.User.Email) == "alice@example.com" &&
		session.User.Role == api.RoleUser && session.User.Username == nil
	if !provisionedOK {
		t.Errorf("provisioned user = %+v", session.User)
	}
	if r := h.call(http.MethodGet, "/v1/me", nil, bearer(*session.Token)); r.status != http.StatusOK {
		t.Errorf("me = %d", r.status)
	}

	// The code works once.
	h.expect(h.call(http.MethodPost, "/v1/auth/session/exchange",
		api.SessionExchangeRequest{Code: code, CodeVerifier: verifier}), http.StatusBadRequest, api.ErrorCodeInvalidCode)
}

func TestOIDCSignInWithCustomNativeRedirectScheme(t *testing.T) {
	t.Parallel()
	const customScheme = "com.acme.garrison"
	h := start(t, map[string]string{"OIDC_NATIVE_REDIRECT_SCHEME": customScheme})
	verifier, challenge := pkce("custom")

	callback, native := h.oidcSignIn(url.Values{"sessionMode": {"token"}, "codeChallenge": {challenge}})
	if native == nil || native.Scheme != customScheme || native.Host != "" || native.Path != "/auth/callback" {
		t.Fatalf("the callback redirected to %v, want %s:/auth/callback", native, customScheme)
	}
	code := native.Query().Get("code")
	if !oneTimeCode.MatchString(code) {
		t.Fatalf("no one-time code in %s", native)
	}
	h.remember(code)
	if got, want := callback.header.Get("Location"), customScheme+":/auth/callback?code="+code; got != want {
		t.Errorf("Location = %q, want %q", got, want)
	}

	exchanged := h.expect(h.call(http.MethodPost, "/v1/auth/session/exchange",
		api.SessionExchangeRequest{Code: code, CodeVerifier: verifier}), http.StatusOK, "")
	var session api.Session
	exchanged.decode(t, &session)
	h.remember(*session.Token)
	if r := h.call(http.MethodGet, "/v1/me", nil, bearer(*session.Token)); r.status != http.StatusOK {
		t.Errorf("me = %d", r.status)
	}
}

// oneTimeCode is the form of the code a token-mode flow hands to the app.
var oneTimeCode = regexp.MustCompile(`^[A-Za-z0-9_-]{43}$`)

// The app on Linux and Windows listens on the loopback interface, on a port it picks.
// The flow ends there, at an address the server builds from that number alone.
func TestOIDCSignInOnTheLoopbackInterface(t *testing.T) {
	t.Parallel()
	h := start(t, nil)

	for _, port := range []string{"1024", "8080", "49152", "65535"} {
		verifier, challenge := pkce("p" + port)
		callback, loopback := h.oidcSignIn(url.Values{"sessionMode": {"token"}, "codeChallenge": {challenge}, "loopbackPort": {port}})
		if loopback == nil {
			t.Errorf("port %s: the callback answered %d instead of redirecting: %s", port, callback.status, callback.body)
			continue
		}
		code := loopback.Query().Get("code")
		if !oneTimeCode.MatchString(code) {
			t.Errorf("port %s: no one-time code in %s", port, loopback)
			continue
		}
		h.remember(code)
		if got, want := callback.header.Get("Location"), "http://127.0.0.1:"+port+"/auth/callback?code="+code; got != want {
			t.Errorf("port %s: Location = %q, want %q", port, got, want)
			continue
		}
		if callback.cookie() != nil {
			t.Errorf("port %s: a token-mode flow set a session cookie", port)
		}

		// The rest is as on every other platform: the code is traded once, with the verifier.
		exchanged := h.expect(h.call(http.MethodPost, "/v1/auth/session/exchange",
			api.SessionExchangeRequest{Code: code, CodeVerifier: verifier}), http.StatusOK, "")
		var session api.Session
		exchanged.decode(t, &session)
		h.remember(*session.Token)
		if session.User.DisplayName != "Alice Example" {
			t.Errorf("port %s: signed in as %+v", port, session.User)
		}
		h.expect(h.call(http.MethodGet, "/v1/me", nil, bearer(*session.Token)), http.StatusOK, "")
		h.expect(h.call(http.MethodPost, "/v1/auth/session/exchange",
			api.SessionExchangeRequest{Code: code, CodeVerifier: verifier}), http.StatusBadRequest, api.ErrorCodeInvalidCode)
	}
}

// Where a token-mode flow ends is decided by the server and by one number. Nothing else
// a client, or a page that sends a browser to the API, puts in a request moves it: not
// the Host header, not what a proxy would add, not a page to return to.
func TestTheRequestDecidesNothingOfTheAppsRedirectButThePort(t *testing.T) {
	t.Parallel()
	h := start(t, nil)

	hostile := []requestOption{
		func(r *http.Request) { r.Host = "evil.example:8443" },
		header("X-Forwarded-Host", "evil.example"),
		header("X-Forwarded-Proto", "https"),
		header("X-Forwarded-Port", "8443"),
		header("X-Forwarded-For", "203.0.113.7"),
		header("Forwarded", "for=203.0.113.7;host=evil.example;proto=https"),
		header("X-Original-URL", "https://evil.example/auth/callback"),
		header("Origin", "https://evil.example"),
		header("Referer", "https://evil.example/start"),
	}
	for name, tt := range map[string]struct {
		extra url.Values
		want  string
	}{
		"a port":                     {extra: url.Values{"loopbackPort": {"50123"}}, want: "http://127.0.0.1:50123/auth/callback?code="},
		"a port and a foreign page":  {extra: url.Values{"loopbackPort": {"50123"}, "returnTo": {"https://evil.example/"}}, want: "http://127.0.0.1:50123/auth/callback?code="},
		"a port and an allowed page": {extra: url.Values{"loopbackPort": {"50123"}, "returnTo": {webOrigin + "/after"}}, want: "http://127.0.0.1:50123/auth/callback?code="},
		"a port and parameters nobody knows": {
			extra: url.Values{"loopbackPort": {"50123"}, "loopbackHost": {"evil.example"}, "host": {"evil.example"}, "redirect_uri": {"https://evil.example/"}, "scheme": {"https"}},
			want:  "http://127.0.0.1:50123/auth/callback?code=",
		},
		"no port":                     {want: "dev.sideral.garrison:/auth/callback?code="},
		"no port and a foreign page":  {extra: url.Values{"returnTo": {"https://evil.example/"}}, want: "dev.sideral.garrison:/auth/callback?code="},
		"no port and an allowed page": {extra: url.Values{"returnTo": {webOrigin + "/after"}}, want: "dev.sideral.garrison:/auth/callback?code="},
	} {
		_, challenge := pkce("h")
		query := url.Values{"sessionMode": {"token"}, "codeChallenge": {challenge}}
		maps.Copy(query, tt.extra)

		callback, back := h.oidcSignIn(query, hostile...)
		if back == nil {
			t.Errorf("%s: the callback answered %d instead of redirecting: %s", name, callback.status, callback.body)
			continue
		}
		code := back.Query().Get("code")
		h.remember(code)
		if got := callback.header.Get("Location"); !oneTimeCode.MatchString(code) || got != tt.want+code {
			t.Errorf("%s: Location = %q, want %q and a code", name, got, tt.want)
		}
		if strings.Contains(callback.header.Get("Location"), "evil") || strings.Contains(callback.header.Get("Location"), "8443") {
			t.Errorf("%s: the request reached the redirect: %s", name, callback.header.Get("Location"))
		}
	}
}

func TestOIDCExchangeNeedsTheVerifier(t *testing.T) {
	t.Parallel()
	h := start(t, nil)
	verifier, challenge := pkce("v")
	wrongVerifier, _ := pkce("w")

	_, native := h.oidcSignIn(url.Values{"sessionMode": {"token"}, "codeChallenge": {challenge}})
	code := native.Query().Get("code")
	h.remember(code)

	// Whoever intercepts the redirect has the code but not the verifier.
	h.expect(h.call(http.MethodPost, "/v1/auth/session/exchange",
		api.SessionExchangeRequest{Code: code, CodeVerifier: wrongVerifier}), http.StatusBadRequest, api.ErrorCodeInvalidCode)
	// And the failed attempt burned the code.
	h.expect(h.call(http.MethodPost, "/v1/auth/session/exchange",
		api.SessionExchangeRequest{Code: code, CodeVerifier: verifier}), http.StatusBadRequest, api.ErrorCodeInvalidCode)
}

func TestOIDCSignInWithACookie(t *testing.T) {
	t.Parallel()
	h := start(t, nil)
	returnTo := webOrigin + "/after?tab=boards"

	callback, landed := h.oidcSignIn(url.Values{"sessionMode": {"cookie"}, "returnTo": {returnTo}})
	if landed == nil || landed.String() != returnTo {
		t.Fatalf("the callback redirected to %v, want %s", landed, returnTo)
	}
	session := callback.cookie()
	if session == nil || !session.HttpOnly || !session.Secure {
		t.Fatalf("the callback must set the session cookie, got %+v", session)
	}

	me := h.call(http.MethodGet, "/v1/me", nil, cookie(session))
	var account api.User
	me.decode(t, &account)
	if me.status != http.StatusOK || account.DisplayName != "Alice Example" {
		t.Errorf("me = %d %s", me.status, me.body)
	}
}

func TestOIDCStartRejectsBadTargets(t *testing.T) {
	t.Parallel()
	h := start(t, nil)
	_, challenge := pkce("a")

	for name, query := range map[string]url.Values{
		"cookie mode without returnTo":          {"sessionMode": {"cookie"}},
		"returnTo on a foreign origin":          {"sessionMode": {"cookie"}, "returnTo": {"https://evil.example/"}},
		"returnTo that only looks right":        {"sessionMode": {"cookie"}, "returnTo": {webOrigin + ".evil.example/"}},
		"returnTo with credentials":             {"sessionMode": {"cookie"}, "returnTo": {"https://user@app.example.com/"}},
		"returnTo with another scheme":          {"sessionMode": {"cookie"}, "returnTo": {"javascript://app.example.com/%0aalert(1)"}},
		"returnTo to an allowed non-web origin": {"sessionMode": {"cookie"}, "returnTo": {"app://garrison/"}},
		"token mode without a challenge":        {"sessionMode": {"token"}},
		"token mode with a bad challenge":       {"sessionMode": {"token"}, "codeChallenge": {"too-short"}},
		"cookie mode with a challenge only":     {"sessionMode": {"cookie"}, "codeChallenge": {challenge}},
		"cookie mode with an empty returnTo":    {"sessionMode": {"cookie"}, "returnTo": {""}},
		// An empty string is not a URI (`format: uri`), whatever the mode.
		"token mode with an empty returnTo": {"sessionMode": {"token"}, "codeChallenge": {challenge}, "returnTo": {""}},
	} {
		r := h.call(http.MethodGet, "/v1/auth/oidc/start?"+query.Encode(), nil)
		if r.status != http.StatusBadRequest || r.problem.Code != api.ErrorCodeInvalidRequest {
			t.Errorf("%s: got %d %q, want 400 invalid_request", name, r.status, r.problem.Code)
		}
	}

	// The loopback port: a number from 1024 to 65535, and for token mode only.
	for name, tt := range map[string]struct {
		query    url.Values
		wantCode string
	}{
		"a port in cookie mode":                   {query: url.Values{"sessionMode": {"cookie"}, "returnTo": {webOrigin + "/after"}, "loopbackPort": {"50123"}}, wantCode: "not_allowed"},
		"a port in cookie mode, with a challenge": {query: url.Values{"sessionMode": {"cookie"}, "returnTo": {webOrigin + "/after"}, "codeChallenge": {challenge}, "loopbackPort": {"50123"}}, wantCode: "not_allowed"},
		"a privileged port":                       {query: url.Values{"sessionMode": {"token"}, "codeChallenge": {challenge}, "loopbackPort": {"443"}}, wantCode: "minimum"},
		"the port below the lowest":               {query: url.Values{"sessionMode": {"token"}, "codeChallenge": {challenge}, "loopbackPort": {"1023"}}, wantCode: "minimum"},
		"port zero":                               {query: url.Values{"sessionMode": {"token"}, "codeChallenge": {challenge}, "loopbackPort": {"0"}}, wantCode: "minimum"},
		"a negative port":                         {query: url.Values{"sessionMode": {"token"}, "codeChallenge": {challenge}, "loopbackPort": {"-8080"}}, wantCode: "minimum"},
		"the port above the highest":              {query: url.Values{"sessionMode": {"token"}, "codeChallenge": {challenge}, "loopbackPort": {"65536"}}, wantCode: "maximum"},
		"a number no port can be":                 {query: url.Values{"sessionMode": {"token"}, "codeChallenge": {challenge}, "loopbackPort": {"4294975376"}}},
		"a port with a fraction":                  {query: url.Values{"sessionMode": {"token"}, "codeChallenge": {challenge}, "loopbackPort": {"8080.5"}}},
		"a port that is a host":                   {query: url.Values{"sessionMode": {"token"}, "codeChallenge": {challenge}, "loopbackPort": {"evil.example"}}},
		"a port with a host":                      {query: url.Values{"sessionMode": {"token"}, "codeChallenge": {challenge}, "loopbackPort": {"8080@evil.example"}}},
		"a port with a path":                      {query: url.Values{"sessionMode": {"token"}, "codeChallenge": {challenge}, "loopbackPort": {"8080/../x"}}},
		"a port in another notation":              {query: url.Values{"sessionMode": {"token"}, "codeChallenge": {challenge}, "loopbackPort": {"0x1F90"}}},
		"an empty port":                           {query: url.Values{"sessionMode": {"token"}, "codeChallenge": {challenge}, "loopbackPort": {""}}},
		"two ports":                               {query: url.Values{"sessionMode": {"token"}, "codeChallenge": {challenge}, "loopbackPort": {"8080", "9090"}}},
	} {
		r := h.call(http.MethodGet, "/v1/auth/oidc/start?"+tt.query.Encode(), nil)
		if r.status != http.StatusBadRequest || r.problem.Code != api.ErrorCodeInvalidRequest {
			t.Errorf("%s: got %d %q (Location %q), want 400 invalid_request", name, r.status, r.problem.Code, r.header.Get("Location"))
			continue
		}
		// The answer names the parameter and the rule, never the value.
		if r.problem.Errors == nil || !slices.ContainsFunc(*r.problem.Errors, func(e api.FieldError) bool {
			return e.Field == "loopbackPort" && (tt.wantCode == "" || e.Code == tt.wantCode)
		}) {
			t.Errorf("%s: errors = %s, want loopbackPort %s", name, r.body, tt.wantCode)
		}
		if strings.Contains(string(r.body), "evil") {
			t.Errorf("%s: the answer quotes the value: %s", name, r.body)
		}
	}
}

func TestOIDCFailuresReturnToTheClientWithAnErrorCode(t *testing.T) {
	t.Parallel()

	tests := []struct {
		name      string
		overrides map[string]string
		sabotage  func(*harness)
		wantError api.ErrorCode
	}{
		{
			name:      "the user refuses at the provider",
			sabotage:  func(h *harness) { h.oidc.Set(func(f *testenv.FakeOIDC) { f.DenyConsent = true }) },
			wantError: api.ErrorCodeOidcFailed,
		},
		{
			name:      "the ID token has another nonce",
			sabotage:  func(h *harness) { h.oidc.Set(func(f *testenv.FakeOIDC) { f.WrongNonce = true }) },
			wantError: api.ErrorCodeOidcFailed,
		},
		{
			name:      "UserInfo is about someone else",
			sabotage:  func(h *harness) { h.oidc.Set(func(f *testenv.FakeOIDC) { f.UserInfoSubject = "subject-mallory" }) },
			wantError: api.ErrorCodeOidcFailed,
		},
		{
			name:      "the client secret is wrong",
			sabotage:  func(h *harness) { h.oidc.Set(func(f *testenv.FakeOIDC) { f.ClientSecret = "rotated-at-the-provider" }) },
			wantError: api.ErrorCodeOidcFailed,
		},
		{
			name:      "unknown identities are not provisioned",
			overrides: map[string]string{"OIDC_AUTO_PROVISION": "false"},
			sabotage:  func(*harness) {},
			wantError: api.ErrorCodeForbidden,
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			t.Parallel()
			_, challenge := pkce("a")

			for mode, query := range map[string]url.Values{
				"token":    {"sessionMode": {"token"}, "codeChallenge": {challenge}},
				"loopback": {"sessionMode": {"token"}, "codeChallenge": {challenge}, "loopbackPort": {"50123"}},
				"cookie":   {"sessionMode": {"cookie"}, "returnTo": {webOrigin + "/after"}},
			} {
				h := start(t, tt.overrides)
				tt.sabotage(h)

				callback, back := h.oidcSignIn(query)
				if back == nil {
					t.Fatalf("%s mode: the callback answered %d instead of redirecting: %s", mode, callback.status, callback.body)
				}
				if got := back.Query().Get("error"); got != string(tt.wantError) {
					t.Errorf("%s mode: redirected to %s, want error=%s", mode, back, tt.wantError)
				}
				if back.Query().Get("code") != "" || callback.cookie() != nil {
					t.Errorf("%s mode: a failed sign-in handed out a code or a cookie", mode)
				}
				// A failure returns to exactly where a success would have: the whole address.
				want := map[string]string{
					"token":    "dev.sideral.garrison:/auth/callback",
					"loopback": "http://127.0.0.1:50123/auth/callback",
					"cookie":   webOrigin + "/after",
				}[mode] + "?error=" + string(tt.wantError)
				if got := callback.header.Get("Location"); got != want {
					t.Errorf("%s mode: Location = %q, want %q", mode, got, want)
				}
				if !strings.Contains(h.logs.String(), `"event":"login","method":"oidc","outcome":"`) {
					t.Errorf("%s mode: the failed sign-in was not audited", mode)
				}
			}
		})
	}
}

func TestOIDCStateIsSingleUseAndUnguessable(t *testing.T) {
	t.Parallel()
	h := start(t, nil)
	_, challenge := pkce("a")

	h.expect(h.call(http.MethodGet, "/v1/auth/oidc/callback?state=made-up&code=anything", nil),
		http.StatusBadRequest, api.ErrorCodeInvalidRequest)

	_, provider := h.follow("/v1/auth/oidc/start?sessionMode=token&codeChallenge=" + challenge)
	_, callback := h.follow(provider.String())
	if first, _ := h.follow(callback.String()); first.status != http.StatusFound {
		t.Fatalf("first callback = %d", first.status)
	}
	// Replaying the provider's redirect does nothing.
	h.expect(h.call(http.MethodGet, callback.String(), nil), http.StatusBadRequest, api.ErrorCodeInvalidRequest)
}

func TestOIDCSecondSignInReusesTheAccount(t *testing.T) {
	t.Parallel()
	h := start(t, nil)

	signIn := func() api.User {
		verifier, challenge := pkce("v")
		_, native := h.oidcSignIn(url.Values{"sessionMode": {"token"}, "codeChallenge": {challenge}})
		code := native.Query().Get("code")
		h.remember(code)
		var session api.Session
		h.expect(h.call(http.MethodPost, "/v1/auth/session/exchange",
			api.SessionExchangeRequest{Code: code, CodeVerifier: verifier}), http.StatusOK, "").decode(t, &session)
		h.remember(*session.Token)
		return session.User
	}

	first := signIn()

	// The person changes their name and loses the verified address at the provider.
	h.oidc.Set(func(f *testenv.FakeOIDC) {
		f.User.Name = "Alice Renamed"
		f.User.EmailVerified = false
	})
	second := signIn()
	if second.Id != first.Id {
		t.Fatalf("the second sign-in created another account: %s and %s", first.Id, second.Id)
	}
	if second.DisplayName != "Alice Renamed" || second.Email != nil {
		t.Errorf("the profile was not refreshed from the provider: %+v", second)
	}

	// Someone else with the same e-mail address is a different account: no linking by e-mail.
	h.oidc.Set(func(f *testenv.FakeOIDC) {
		f.User.Subject = "subject-mallory"
		f.User.EmailVerified = true
	})
	if third := signIn(); third.Id == first.Id {
		t.Error("another subject with the same e-mail address took over the account")
	}
}

func TestPasswordAndOIDCAccountsAreSeparate(t *testing.T) {
	t.Parallel()
	h := start(t, nil)
	_, challenge := pkce("a")

	// alice signs in through OIDC; her account has no password.
	_, native := h.oidcSignIn(url.Values{"sessionMode": {"token"}, "codeChallenge": {challenge}})
	h.remember(native.Query().Get("code"))

	h.remember("guess-guess-guess")
	h.expect(h.call(http.MethodPost, "/v1/auth/login", api.LoginRequest{
		Username: "alice", Password: "guess-guess-guess", SessionMode: api.Token,
	}), http.StatusUnauthorized, api.ErrorCodeInvalidCredentials)
}

func TestOversizedBodyIsRefused(t *testing.T) {
	t.Parallel()
	h := start(t, nil)

	huge := api.LoginRequest{Username: adminUsername, Password: strings.Repeat("x", 2<<20), SessionMode: api.Token}
	r := h.call(http.MethodPost, "/v1/auth/login", huge)
	if r.status != http.StatusRequestEntityTooLarge || r.problem.Code != api.ErrorCodePayloadTooLarge {
		t.Errorf("a 2 MiB body got %d %q, want 413 payload_too_large", r.status, r.problem.Code)
	}
}

// A body that JSON readers could understand differently is refused, not read the lenient
// way. Read leniently, the first would sign in as whichever username came last, and the
// second would check a password in which invalid UTF-8 became U+FFFD.
func TestAmbiguousBodiesAreRefused(t *testing.T) {
	t.Parallel()
	h := start(t, nil)

	for name, body := range map[string]rawJSON{
		"a member named twice": rawJSON(`{"username":"nobody","username":"` + adminUsername +
			`","password":"` + adminPassword + `","sessionMode":"token"}`),
		"invalid UTF-8": rawJSON(`{"username":"` + adminUsername + `","password":"` + adminPassword +
			"\xff" + `","sessionMode":"token"}`),
	} {
		r := h.call(http.MethodPost, "/v1/auth/login", body)
		if r.status != http.StatusBadRequest || r.problem.Code != api.ErrorCodeInvalidRequest {
			t.Errorf("%s: got %d %q, want 400 invalid_request", name, r.status, r.problem.Code)
		}
	}
}

func TestManySignInsAtOnce(t *testing.T) {
	t.Parallel()
	h := start(t, nil)

	const clients = 8
	var grp errgroup.Group
	for range clients {
		grp.Go(func() error {
			r, err := h.tryCall(t.Context(), http.MethodPost, "/v1/auth/login", api.LoginRequest{
				Username: adminUsername, Password: adminPassword, SessionMode: api.Cookie,
			})
			if err != nil {
				return err
			}
			if r.status != http.StatusOK {
				return fmt.Errorf("status %d: %s", r.status, r.body)
			}
			return nil
		})
	}
	if err := grp.Wait(); err != nil {
		t.Error(err)
	}
}

// A request line longer than net/http lets it be is answered by net/http itself, in
// plain text and with a status the contract does not have. The server's limit must be
// far above what the contract allows, so that the API answers. This is the request the
// API fuzzer found: every parameter of the OIDC callback one character over its limit,
// in characters that take twelve bytes each in a URL.
func TestALongRequestLineIsAnsweredByTheAPI(t *testing.T) {
	t.Parallel()
	h := start(t, nil)

	// The harness serves through httptest, with its own limits. This is the service's server.
	ctx, stop := context.WithCancel(t.Context())
	ready := make(chan net.Addr, 1)
	runDone := make(chan struct{})
	var runErr error
	var runWG sync.WaitGroup
	runWG.Go(func() {
		defer close(runDone)
		runErr = httpserver.Run(ctx, httpserver.Options{
			Addr:            "127.0.0.1:0",
			Handler:         h.app.Handler,
			Logger:          slog.New(slog.DiscardHandler),
			RequestTimeout:  15 * time.Second,
			ShutdownTimeout: 5 * time.Second,
			Ready:           func(addr net.Addr) { ready <- addr },
		})
	})
	t.Cleanup(func() {
		stop()
		runWG.Wait()
		if runErr != nil {
			t.Errorf("Run: %v", runErr)
		}
	})
	var base string
	select {
	case addr := <-ready:
		base = "http://" + addr.String()
	case <-runDone:
		t.Fatalf("Run: %v", runErr)
	}

	const fourBytes = "\U000907ab"
	query := url.Values{
		"state":             {"W"},
		"error":             {strings.Repeat(fourBytes, 257)},
		"code":              {strings.Repeat(fourBytes, 4097)},
		"error_description": {strings.Repeat(fourBytes, 2049)},
	}
	target := base + "/v1/auth/oidc/callback?" + query.Encode()
	if len(target) < 70<<10 {
		t.Fatalf("the request line has %d bytes, want it over the 64 KiB the server once allowed", len(target))
	}
	r := h.expect(h.call(http.MethodGet, target, nil), http.StatusBadRequest, api.ErrorCodeInvalidRequest)
	if r.problem.Errors == nil {
		t.Fatalf("no field errors: %s", r.body)
	}
	for _, field := range []string{"error", "code", "error_description"} {
		if !slices.Contains(*r.problem.Errors, api.FieldError{Field: field, Code: "max_length"}) {
			t.Errorf("the answer does not name %s as too long: %+v", field, *r.problem.Errors)
		}
	}
	if strings.Contains(h.logs.String(), "%F2%90%9E%AB") || strings.Contains(h.logs.String(), fourBytes) {
		t.Error("the log holds the query of the request")
	}

	// The same holds for a request the contract allows: at their longest, the four
	// parameters make a line of 78 KiB. It is an unknown state, not a request too large.
	longest := url.Values{
		"state":             {strings.Repeat(fourBytes, 128)},
		"error":             {strings.Repeat(fourBytes, 256)},
		"error_description": {strings.Repeat(fourBytes, 2048)},
		"code":              {strings.Repeat(fourBytes, 4096)},
	}
	h.expect(h.call(http.MethodGet, base+"/v1/auth/oidc/callback?"+longest.Encode(), nil), http.StatusBadRequest, api.ErrorCodeInvalidRequest)
}

func TestCookieOIDCLoginCSRFIsRefused(t *testing.T) {
	t.Parallel()
	h := start(t, nil)

	// Start a cookie-mode OIDC flow and follow through the provider, then replay the callback
	// without the __Host-garrison-oidc browser-binding cookie (Login CSRF).
	startQuery := url.Values{"sessionMode": {"cookie"}, "returnTo": {webOrigin + "/"}}
	started, provider := h.follow("/v1/auth/oidc/start?" + startQuery.Encode())
	if provider == nil {
		t.Fatalf("start did not redirect: %d %s", started.status, started.body)
	}
	binding := started.namedCookie("__Host-garrison-oidc")
	if binding == nil || binding.Value == "" || !binding.HttpOnly || !binding.Secure {
		t.Fatalf("expected HttpOnly Secure __Host-garrison-oidc cookie, got %+v", binding)
	}
	h.remember(binding.Value)

	_, callback := h.follow(provider.String())
	if callback == nil {
		t.Fatal("provider did not redirect to callback")
	}

	// Missing binding cookie must be refused and must set no session cookie.
	missing := h.expect(h.call(http.MethodGet, callback.String(), nil), http.StatusBadRequest, api.ErrorCodeInvalidRequest)
	if missing.cookie() != nil {
		t.Fatal("CSRF callback without binding cookie set a session cookie")
	}

	// Wrong binding cookie on a second flow must also be refused.
	started2, provider2 := h.follow("/v1/auth/oidc/start?" + startQuery.Encode())
	if provider2 == nil {
		t.Fatalf("second start did not redirect: %d %s", started2.status, started2.body)
	}
	_, callback2 := h.follow(provider2.String())
	wrong := h.expect(
		h.call(http.MethodGet, callback2.String(), nil, cookie(&http.Cookie{Name: "__Host-garrison-oidc", Value: "wrong-browser-binding-token-value-123456789"})),
		http.StatusBadRequest, api.ErrorCodeInvalidRequest,
	)
	if wrong.cookie() != nil {
		t.Fatal("CSRF callback with wrong binding cookie set a session cookie")
	}

	// Valid flow clears the binding cookie on completion.
	completed, _ := h.oidcSignIn(startQuery)
	if completed.status != http.StatusFound || completed.cookie() == nil {
		t.Fatalf("valid cookie OIDC flow failed: %d", completed.status)
	}
	cleared := completed.namedCookie("__Host-garrison-oidc")
	if cleared == nil || cleared.MaxAge >= 0 || cleared.Value != "" {
		t.Errorf("completed OIDC callback must clear __Host-garrison-oidc, got %+v", cleared)
	}
}

func TestDisabledUserIsRefusedOnProtectedRoutes(t *testing.T) {
	t.Parallel()
	h := start(t, nil)

	session := h.login(adminUsername, adminPassword)
	token := *session.Token

	if _, err := h.postgres.Exec(t.Context(), "UPDATE users SET disabled_at = $2 WHERE id = $1", session.User.Id, h.clock.Now()); err != nil {
		t.Fatalf("disable user: %v", err)
	}

	h.expect(h.call(http.MethodGet, "/v1/me", nil, bearer(token)), http.StatusUnauthorized, api.ErrorCodeUnauthenticated)
	h.expect(h.call(http.MethodPatch, "/v1/me", api.UpdateMeRequest{DiagnosticsOptIn: new(true)}, bearer(token)), http.StatusUnauthorized, api.ErrorCodeUnauthenticated)
}

func TestAuthenticatedRateLimitIsSharedPerUser(t *testing.T) {
	t.Parallel()
	h := start(t, map[string]string{
		"RATE_LIMIT_API": "3/1m",
	})

	// Two distinct sessions for the same user share one per-user API quota.
	first := *h.login(adminUsername, adminPassword).Token
	second := *h.login(adminUsername, adminPassword).Token

	h.expect(h.call(http.MethodGet, "/v1/me", nil, bearer(first)), http.StatusOK, "")
	h.expect(h.call(http.MethodGet, "/v1/me", nil, bearer(first)), http.StatusOK, "")
	h.expect(h.call(http.MethodGet, "/v1/me", nil, bearer(second)), http.StatusOK, "")
	h.expect(h.call(http.MethodGet, "/v1/me", nil, bearer(second)), http.StatusTooManyRequests, api.ErrorCodeRateLimited)
}

func TestCrossOriginAndUnknownRoutesOrder(t *testing.T) {
	t.Parallel()
	h := start(t, map[string]string{
		"RATE_LIMIT_API": "2/1m",
	})

	// Cross-site POST to a protected route is rejected 403 before session checks.
	h.expect(
		h.call(http.MethodPost, "/v1/auth/logout", nil, header("Sec-Fetch-Site", "cross-site")),
		http.StatusForbidden, api.ErrorCodeForbidden,
	)

	// Unknown paths still pass through the API rate limiter.
	h.expect(h.call(http.MethodGet, "/v1/does-not-exist", nil), http.StatusNotFound, api.ErrorCodeNotFound)
	h.expect(h.call(http.MethodGet, "/v1/does-not-exist", nil), http.StatusNotFound, api.ErrorCodeNotFound)
	h.expect(h.call(http.MethodGet, "/v1/does-not-exist", nil), http.StatusTooManyRequests, api.ErrorCodeRateLimited)
}
