package httpserver_test

import (
	"bytes"
	"cmp"
	"context"
	"encoding/json/v2"
	"errors"
	"io"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"net/netip"
	"strings"
	"testing"
	"time"

	"github.com/sideral-dev/garrison/backend/internal/gen/api"
	"github.com/sideral-dev/garrison/backend/internal/platform/apierror"
	"github.com/sideral-dev/garrison/backend/internal/platform/clock/clocktest"
	"github.com/sideral-dev/garrison/backend/internal/platform/httpserver"
)

func discardLogger() *slog.Logger {
	return slog.New(slog.DiscardHandler)
}

func decodeProblem(t *testing.T, res *httptest.ResponseRecorder) api.Problem {
	t.Helper()
	if got := res.Header().Get("Content-Type"); got != "application/problem+json" {
		t.Fatalf("Content-Type = %q, want application/problem+json", got)
	}
	var problem api.Problem
	if err := json.Unmarshal(res.Body.Bytes(), &problem); err != nil {
		t.Fatalf("decode problem: %v", err)
	}
	if int(problem.Status) != res.Code {
		t.Errorf("problem.status = %d, response status = %d", problem.Status, res.Code)
	}
	return problem
}

func serve(handler http.Handler, r *http.Request) *httptest.ResponseRecorder {
	recorder := httptest.NewRecorder()
	handler.ServeHTTP(recorder, r)
	return recorder
}

func newRequest(t *testing.T, method, target string, body io.Reader) *http.Request {
	t.Helper()
	return httptest.NewRequestWithContext(t.Context(), method, target, cmp.Or[io.Reader](body, http.NoBody))
}

func TestStatusForMapsEveryCodeInTheSpec(t *testing.T) {
	t.Parallel()

	spec, err := api.GetSpec()
	if err != nil {
		t.Fatalf("load spec: %v", err)
	}
	codes := spec.Components.Schemas["ErrorCode"].Value.Enum
	if len(codes) == 0 {
		t.Fatal("ErrorCode has no values in the spec")
	}
	for _, raw := range codes {
		name, ok := raw.(string)
		if !ok {
			t.Fatalf("ErrorCode value %v is not a string", raw)
		}
		code := api.ErrorCode(name)
		status := httpserver.StatusFor(code)
		if status < 400 || status > 599 {
			t.Errorf("StatusFor(%q) = %d, want an error status", code, status)
		}
		if status == http.StatusInternalServerError && code != api.ErrorCodeInternal {
			t.Errorf("StatusFor(%q) fell through to 500: map the new code in problem.go", code)
		}
	}
}

func TestProblemsWrite(t *testing.T) {
	t.Parallel()

	tests := []struct {
		name       string
		err        error
		wantStatus int
		wantCode   api.ErrorCode
		wantHeader map[string]string
	}{
		{
			name:       "api error",
			err:        apierror.New(api.ErrorCodeUsernameTaken, "taken"),
			wantStatus: http.StatusConflict,
			wantCode:   api.ErrorCodeUsernameTaken,
		},
		{
			name:       "wrapped api error",
			err:        errors.Join(errors.New("context"), apierror.New(api.ErrorCodeForbidden, "no")),
			wantStatus: http.StatusForbidden,
			wantCode:   api.ErrorCodeForbidden,
		},
		{
			name:       "rate limited rounds Retry-After up",
			err:        apierror.RateLimited(1500 * time.Millisecond),
			wantStatus: http.StatusTooManyRequests,
			wantCode:   api.ErrorCodeRateLimited,
			wantHeader: map[string]string{"Retry-After": "2"},
		},
		{
			name:       "unauthenticated advertises the scheme",
			err:        apierror.New(api.ErrorCodeUnauthenticated, "sign in"),
			wantStatus: http.StatusUnauthorized,
			wantCode:   api.ErrorCodeUnauthenticated,
			wantHeader: map[string]string{"WWW-Authenticate": "Bearer"},
		},
		{
			name:       "unknown error is internal",
			err:        errors.New("pq: password authentication failed for user secret-user"),
			wantStatus: http.StatusInternalServerError,
			wantCode:   api.ErrorCodeInternal,
		},
		{
			name:       "deadline is unavailable",
			err:        context.DeadlineExceeded,
			wantStatus: http.StatusServiceUnavailable,
			wantCode:   api.ErrorCodeUnavailable,
		},
		{
			name:       "oversized body",
			err:        &http.MaxBytesError{Limit: 1},
			wantStatus: http.StatusRequestEntityTooLarge,
			wantCode:   api.ErrorCodePayloadTooLarge,
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			t.Parallel()

			problems := httpserver.NewProblems(discardLogger())
			res := httptest.NewRecorder()
			problems.Write(res, newRequest(t, http.MethodGet, "/v1/things?secret=1", nil), tt.err)

			if res.Code != tt.wantStatus {
				t.Errorf("status = %d, want %d", res.Code, tt.wantStatus)
			}
			for key, want := range tt.wantHeader {
				if got := res.Header().Get(key); got != want {
					t.Errorf("header %s = %q, want %q", key, got, want)
				}
			}
			if body := res.Body.String(); strings.Contains(body, "secret") {
				t.Errorf("the response leaks internals: %s", body)
			}
			problem := decodeProblem(t, res)
			if problem.Code != tt.wantCode {
				t.Errorf("code = %q, want %q", problem.Code, tt.wantCode)
			}
			if problem.Instance == nil || *problem.Instance != "/v1/things" {
				t.Errorf("instance = %v, want the path without the query", problem.Instance)
			}
		})
	}
}

func TestProblemsWriteLogsServerErrorsOnly(t *testing.T) {
	t.Parallel()

	var logged bytes.Buffer
	problems := httpserver.NewProblems(slog.New(slog.NewJSONHandler(&logged, nil)))

	problems.Write(httptest.NewRecorder(), newRequest(t, http.MethodGet, "/", nil),
		apierror.New(api.ErrorCodeNotFound, "nope"))
	if logged.Len() != 0 {
		t.Errorf("a 404 must not be logged as an error: %s", logged.String())
	}

	problems.Write(httptest.NewRecorder(), newRequest(t, http.MethodGet, "/", nil),
		errors.New("database exploded"))
	if !strings.Contains(logged.String(), "database exploded") {
		t.Errorf("a 500 must be logged with its cause, got: %s", logged.String())
	}
}

func TestRecover(t *testing.T) {
	t.Parallel()

	var logged bytes.Buffer
	logger := slog.New(slog.NewJSONHandler(&logged, nil))
	handler := httpserver.Recover(logger, httpserver.NewProblems(logger))(
		http.HandlerFunc(func(http.ResponseWriter, *http.Request) { panic("boom") }),
	)

	res := serve(handler, newRequest(t, http.MethodGet, "/", nil))
	if res.Code != http.StatusInternalServerError {
		t.Fatalf("status = %d, want 500", res.Code)
	}
	if problem := decodeProblem(t, res); problem.Code != api.ErrorCodeInternal {
		t.Errorf("code = %q, want internal", problem.Code)
	}
	if !strings.Contains(logged.String(), "boom") || !strings.Contains(logged.String(), "stack") {
		t.Errorf("the panic and its stack must be logged, got: %s", logged.String())
	}
}

func TestFallback(t *testing.T) {
	t.Parallel()

	mux := http.NewServeMux()
	mux.HandleFunc("GET /v1/things", func(w http.ResponseWriter, _ *http.Request) { w.WriteHeader(http.StatusNoContent) })
	handler := httpserver.Fallback(mux, httpserver.NewProblems(discardLogger()))

	if res := serve(handler, newRequest(t, http.MethodGet, "/v1/things", nil)); res.Code != http.StatusNoContent {
		t.Errorf("matched route: status = %d, want 204", res.Code)
	}

	res := serve(handler, newRequest(t, http.MethodGet, "/nope", nil))
	if problem := decodeProblem(t, res); res.Code != http.StatusNotFound || problem.Code != api.ErrorCodeNotFound {
		t.Errorf("unknown route: status = %d code = %q", res.Code, problem.Code)
	}

	res = serve(handler, newRequest(t, http.MethodDelete, "/v1/things", nil))
	if problem := decodeProblem(t, res); res.Code != http.StatusMethodNotAllowed || problem.Code != api.ErrorCodeMethodNotAllowed {
		t.Errorf("wrong method: status = %d code = %q", res.Code, problem.Code)
	}
	if allow := res.Header().Get("Allow"); !strings.Contains(allow, http.MethodGet) {
		t.Errorf("Allow = %q, want it to list GET", allow)
	}
}

func TestSecurityHeaders(t *testing.T) {
	t.Parallel()

	ok := http.HandlerFunc(func(http.ResponseWriter, *http.Request) {})

	res := serve(httpserver.SecurityHeaders(true, false)(ok), newRequest(t, http.MethodGet, "/", nil))
	for key, want := range map[string]string{
		"Cache-Control":                "no-store",
		"X-Content-Type-Options":       "nosniff",
		"X-Frame-Options":              "DENY",
		"Referrer-Policy":              "no-referrer",
		"Content-Security-Policy":      "default-src 'none'; frame-ancestors 'none'",
		"Cross-Origin-Resource-Policy": "same-origin",
	} {
		if got := res.Header().Get(key); got != want {
			t.Errorf("%s = %q, want %q", key, got, want)
		}
	}
	if res.Header().Get("Strict-Transport-Security") == "" {
		t.Error("HSTS must be set when served over https")
	}

	res = serve(httpserver.SecurityHeaders(false, true)(ok), newRequest(t, http.MethodGet, "/", nil))
	if res.Header().Get("Strict-Transport-Security") != "" {
		t.Error("HSTS must not be set over plain http")
	}
	if res.Header().Get("Cross-Origin-Resource-Policy") != "" {
		t.Error("CORP must not block configured cross-origin callers")
	}
}

func TestCORS(t *testing.T) {
	t.Parallel()

	ok := http.HandlerFunc(func(http.ResponseWriter, *http.Request) {})
	request := func(origin string) *http.Request {
		r := newRequest(t, http.MethodGet, "/", nil)
		r.Header.Set("Origin", origin)
		return r
	}

	allowed := httpserver.CORS([]string{"https://app.example.com"})(ok)
	res := serve(allowed, request("https://app.example.com"))
	if got := res.Header().Get("Access-Control-Allow-Origin"); got != "https://app.example.com" {
		t.Errorf("allowed origin: Allow-Origin = %q", got)
	}
	if got := res.Header().Get("Access-Control-Allow-Credentials"); got != "true" {
		t.Errorf("allowed origin: Allow-Credentials = %q", got)
	}
	if got := serve(allowed, request("https://evil.example")).Header().Get("Access-Control-Allow-Origin"); got != "" {
		t.Errorf("other origin: Allow-Origin = %q, want none", got)
	}

	none := httpserver.CORS(nil)(ok)
	if got := serve(none, request("https://app.example.com")).Header().Get("Access-Control-Allow-Origin"); got != "" {
		t.Errorf("no origins configured: Allow-Origin = %q, want none", got)
	}
}

func TestCrossOrigin(t *testing.T) {
	t.Parallel()

	middleware, err := httpserver.CrossOrigin([]string{"https://app.example.com"}, httpserver.NewProblems(discardLogger()))
	if err != nil {
		t.Fatalf("CrossOrigin: %v", err)
	}
	handler := middleware(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) { w.WriteHeader(http.StatusNoContent) }))

	tests := []struct {
		name       string
		method     string
		headers    map[string]string
		wantStatus int
	}{
		{name: "non-browser client", method: http.MethodPost, wantStatus: http.StatusNoContent},
		{name: "same origin", method: http.MethodPost, headers: map[string]string{"Sec-Fetch-Site": "same-origin"}, wantStatus: http.StatusNoContent},
		{name: "trusted origin", method: http.MethodPost, headers: map[string]string{"Sec-Fetch-Site": "cross-site", "Origin": "https://app.example.com"}, wantStatus: http.StatusNoContent},
		{name: "other site", method: http.MethodPost, headers: map[string]string{"Sec-Fetch-Site": "cross-site", "Origin": "https://evil.example"}, wantStatus: http.StatusForbidden},
		{name: "other site, safe method", method: http.MethodGet, headers: map[string]string{"Sec-Fetch-Site": "cross-site", "Origin": "https://evil.example"}, wantStatus: http.StatusNoContent},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			t.Parallel()
			r := newRequest(t, tt.method, "/", nil)
			for key, value := range tt.headers {
				r.Header.Set(key, value)
			}
			res := serve(handler, r)
			if res.Code != tt.wantStatus {
				t.Fatalf("status = %d, want %d", res.Code, tt.wantStatus)
			}
			if tt.wantStatus == http.StatusForbidden {
				if problem := decodeProblem(t, res); problem.Code != api.ErrorCodeForbidden {
					t.Errorf("code = %q, want forbidden", problem.Code)
				}
			}
		})
	}

	if _, err := httpserver.CrossOrigin([]string{"not an origin"}, httpserver.NewProblems(discardLogger())); err == nil {
		t.Error("an invalid trusted origin must be rejected")
	}
}

func TestAccessLog(t *testing.T) {
	t.Parallel()

	var logged bytes.Buffer
	logger := slog.New(slog.NewJSONHandler(&logged, nil))
	fake := clocktest.NewFake(time.Date(2026, 1, 2, 3, 4, 5, 0, time.UTC))

	mux := http.NewServeMux()
	mux.HandleFunc("GET /v1/users/{id}", func(w http.ResponseWriter, _ *http.Request) {
		fake.Advance(250 * time.Millisecond)
		w.WriteHeader(http.StatusTeapot)
		if _, err := w.Write([]byte("hello")); err != nil {
			t.Errorf("write: %v", err)
		}
	})
	mux.HandleFunc("GET /healthz", func(http.ResponseWriter, *http.Request) {})
	handler := httpserver.AccessLog(logger, fake)(mux)

	serve(handler, newRequest(t, http.MethodGet, "/healthz", nil))
	if logged.Len() != 0 {
		t.Fatalf("probes must not be logged: %s", logged.String())
	}

	r := newRequest(t, http.MethodGet, "/v1/users/42?email=alice@example.com", nil)
	r.Header.Set("Authorization", "Bearer top-secret")
	serve(handler, r)

	var entry map[string]any
	if err := json.Unmarshal(logged.Bytes(), &entry); err != nil {
		t.Fatalf("log line is not JSON: %v: %s", err, logged.String())
	}
	want := map[string]any{
		"method":      "GET",
		"route":       "GET /v1/users/{id}",
		"status":      float64(http.StatusTeapot),
		"bytes":       float64(5),
		"duration_ms": float64(250),
	}
	for key, value := range want {
		if entry[key] != value {
			t.Errorf("%s = %v, want %v", key, entry[key], value)
		}
	}
	for _, forbidden := range []string{"alice@example.com", "top-secret", "/v1/users/42"} {
		if strings.Contains(logged.String(), forbidden) {
			t.Errorf("the access log leaks %q: %s", forbidden, logged.String())
		}
	}
}

func TestBodyLimitAndDeadline(t *testing.T) {
	t.Parallel()

	problems := httpserver.NewProblems(discardLogger())
	handler := httpserver.Chain(
		http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			if _, ok := r.Context().Deadline(); !ok {
				t.Error("the request context has no deadline")
			}
			if _, err := io.ReadAll(r.Body); err != nil {
				problems.Write(w, r, err)
			}
		}),
		httpserver.BodyLimit(8, nil),
		httpserver.Deadline(time.Minute),
	)

	if res := serve(handler, newRequest(t, http.MethodPost, "/", strings.NewReader("small"))); res.Code != http.StatusOK {
		t.Errorf("small body: status = %d, want 200", res.Code)
	}
	res := serve(handler, newRequest(t, http.MethodPost, "/", strings.NewReader("much too large")))
	if problem := decodeProblem(t, res); problem.Code != api.ErrorCodePayloadTooLarge {
		t.Errorf("large body: code = %q, want payload_too_large", problem.Code)
	}
}

func TestClientIP(t *testing.T) {
	t.Parallel()

	trusted := []netip.Prefix{netip.MustParsePrefix("10.0.0.0/8")}
	tests := []struct {
		name       string
		remoteAddr string
		forwarded  []string
		want       string
	}{
		{name: "direct client", remoteAddr: "203.0.113.7:1234", want: "203.0.113.7"},
		{name: "direct client cannot spoof", remoteAddr: "203.0.113.7:1234", forwarded: []string{"1.2.3.4"}, want: "203.0.113.7"},
		{name: "behind one proxy", remoteAddr: "10.0.0.1:1234", forwarded: []string{"198.51.100.9"}, want: "198.51.100.9"},
		{name: "client-supplied entry is ignored", remoteAddr: "10.0.0.1:1234", forwarded: []string{"1.2.3.4, 198.51.100.9"}, want: "198.51.100.9"},
		{name: "behind two proxies", remoteAddr: "10.0.0.1:1234", forwarded: []string{"198.51.100.9, 10.0.0.2"}, want: "198.51.100.9"},
		{name: "several header lines", remoteAddr: "10.0.0.1:1234", forwarded: []string{"1.2.3.4", "198.51.100.9"}, want: "198.51.100.9"},
		{name: "only proxies in the chain", remoteAddr: "10.0.0.1:1234", forwarded: []string{"10.0.0.3"}, want: "10.0.0.1"},
		{name: "multiple trusted proxies only", remoteAddr: "10.0.0.1:1234", forwarded: []string{"10.0.0.3, 10.0.0.2"}, want: "10.0.0.1"},
		{name: "malformed entry stops the walk", remoteAddr: "10.0.0.1:1234", forwarded: []string{"198.51.100.9, garbage, 10.0.0.2"}, want: "10.0.0.1"},
		{name: "trusted proxy without header", remoteAddr: "10.0.0.1:1234", want: "10.0.0.1"},
		{name: "ipv6", remoteAddr: "[2001:db8::1]:1234", want: "2001:db8::1"},
		{name: "ipv4-mapped ipv6", remoteAddr: "[::ffff:203.0.113.7]:1234", want: "203.0.113.7"},
		{name: "forwarded with port", remoteAddr: "10.0.0.1:1234", forwarded: []string{"198.51.100.9:54321"}, want: "198.51.100.9"},
		{name: "forwarded ipv6 with port", remoteAddr: "10.0.0.1:1234", forwarded: []string{"[2001:db8::5]:54321"}, want: "2001:db8::5"},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			t.Parallel()
			r := newRequest(t, http.MethodGet, "/", nil)
			r.RemoteAddr = tt.remoteAddr
			for _, value := range tt.forwarded {
				r.Header.Add("X-Forwarded-For", value)
			}
			if got := httpserver.ClientIP(r, trusted).String(); got != tt.want {
				t.Errorf("ClientIP = %s, want %s", got, tt.want)
			}
		})
	}

	r := newRequest(t, http.MethodGet, "/", nil)
	r.RemoteAddr = "not-an-address"
	if got := httpserver.ClientIP(r, trusted); got.IsValid() {
		t.Errorf("unparsable peer: got %s, want the zero address", got)
	}
}

func TestRateLimitIPNormalizesIPv6To64(t *testing.T) {
	t.Parallel()

	a := httpserver.RateLimitIP(netip.MustParseAddr("2001:db8:abcd:1234::1"))
	b := httpserver.RateLimitIP(netip.MustParseAddr("2001:db8:abcd:1234:ffff:ffff:ffff:ffff"))
	if a != b || a != "2001:db8:abcd:1234::/64" {
		t.Errorf("RateLimitIP IPv6 = %q / %q, want 2001:db8:abcd:1234::/64", a, b)
	}
	if got := httpserver.RateLimitIP(netip.MustParseAddr("203.0.113.7")); got != "203.0.113.7" {
		t.Errorf("RateLimitIP IPv4 = %q, want 203.0.113.7", got)
	}
}

func TestRecoverAfterCommittedHeadersDoesNotCorruptBody(t *testing.T) {
	t.Parallel()

	problems := httpserver.NewProblems(discardLogger())
	handler := httpserver.Recover(discardLogger(), problems)(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		w.WriteHeader(http.StatusOK)
		if _, err := w.Write([]byte("partial-ok")); err != nil {
			t.Errorf("write partial response: %v", err)
		}
		panic("late failure")
	}))

	res := serve(handler, newRequest(t, http.MethodGet, "/", nil))
	if res.Code != http.StatusOK || res.Body.String() != "partial-ok" {
		t.Errorf("late panic corrupted response: status=%d body=%q", res.Code, res.Body.String())
	}
}

func TestProblemsClearsStaleHeadersAndCapsInstance(t *testing.T) {
	t.Parallel()

	problems := httpserver.NewProblems(discardLogger())
	longPath := "/" + strings.Repeat("a", 3000)
	req := newRequest(t, http.MethodGet, longPath, nil)
	rec := httptest.NewRecorder()
	rec.Header().Set("Content-Encoding", "gzip")
	rec.Header().Set("ETag", `"abc"`)
	rec.Header().Set("Cache-Control", "public, max-age=3600")

	problems.Write(rec, req, apierror.New(api.ErrorCodeNotFound, "missing"))

	if rec.Header().Get("Content-Encoding") != "" || rec.Header().Get("ETag") != "" {
		t.Errorf("stale headers survived error write: %v", rec.Header())
	}
	if got := rec.Header().Get("Cache-Control"); got != "no-store" {
		t.Errorf("Cache-Control = %q, want no-store", got)
	}
	problem := decodeProblem(t, rec)
	if problem.Instance == nil || len(*problem.Instance) > 2048 {
		t.Errorf("Problem.Instance = %v, want non-nil length <= 2048", problem.Instance)
	}
}

func TestFallbackRejectsNonCanonicalPathsAsProblemJSON(t *testing.T) {
	t.Parallel()

	mux := http.NewServeMux()
	mux.HandleFunc("GET /v1/me", func(w http.ResponseWriter, _ *http.Request) { w.WriteHeader(http.StatusOK) })
	handler := httpserver.Fallback(mux, httpserver.NewProblems(discardLogger()))

	res := serve(handler, newRequest(t, http.MethodGet, "//v1/me", nil))
	if res.Code != http.StatusNotFound {
		t.Fatalf("non-canonical path status = %d, want 404", res.Code)
	}
	if problem := decodeProblem(t, res); problem.Code != api.ErrorCodeNotFound {
		t.Errorf("code = %q, want not_found", problem.Code)
	}
}
