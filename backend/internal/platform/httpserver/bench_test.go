package httpserver_test

import (
	"io"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"net/netip"
	"strings"
	"testing"
	"time"
	"uuid"

	"github.com/oapi-codegen/runtime"

	"github.com/sideral-dev/garrison/backend/internal/gen/api"
	"github.com/sideral-dev/garrison/backend/internal/platform/apierror"
	"github.com/sideral-dev/garrison/backend/internal/platform/clock"
	"github.com/sideral-dev/garrison/backend/internal/platform/httpserver"
)

// Benchmarks of what every request pays for in this package. `make bench` runs them;
// `make bench-compare` compares a change with its base.

const (
	benchOrigin    = "https://app.example.com"
	benchLoginBody = `{"username":"alice","password":"correct horse battery staple","sessionMode":"token"}`
)

// discardResponse is a response writer that keeps nothing, so a benchmark measures the
// handler and not httptest.ResponseRecorder.
type discardResponse struct {
	header http.Header
	status int
}

func newDiscardResponse() *discardResponse {
	return &discardResponse{header: http.Header{}}
}

func (d *discardResponse) Header() http.Header { return d.header }

func (d *discardResponse) WriteHeader(status int) { d.status = status }

func (d *discardResponse) Write(data []byte) (int, error) { return len(data), nil }

// reset makes the writer ready for the next request.
func (d *discardResponse) reset() *discardResponse {
	clear(d.header)
	d.status = 0
	return d
}

// jsonLogger encodes every line as the service does and throws it away.
func jsonLogger() *slog.Logger {
	return slog.New(slog.NewJSONHandler(io.Discard, nil)) //nolint:sloglint // slog.DiscardHandler would skip the encoding, which is the cost measured
}

// loginRequest returns a sign-in request and a function that gives it a fresh body:
// the validator replaces the body of the request it is given.
func loginRequest(b *testing.B) (request *http.Request, rewind func()) {
	b.Helper()
	request = httptest.NewRequestWithContext(b.Context(), http.MethodPost, "/v1/auth/login", strings.NewReader(benchLoginBody))
	request.Header.Set("Content-Type", "application/json")
	return request, func() { request.Body = io.NopCloser(strings.NewReader(benchLoginBody)) }
}

// The middlewares of this package in the order internal/app applies them, around a
// handler that does nothing.
func BenchmarkMiddlewareChain(b *testing.B) {
	logger := jsonLogger()
	problems := httpserver.NewProblems(logger)
	crossOrigin, err := httpserver.CrossOrigin([]string{benchOrigin}, problems)
	if err != nil {
		b.Fatalf("CrossOrigin: %v", err)
	}
	reached := 0
	handler := httpserver.Chain(
		http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
			reached++
			w.WriteHeader(http.StatusNoContent)
		}),
		httpserver.TraceIDHeader(),
		httpserver.AccessLog(logger, clock.System{}),
		httpserver.Recover(logger, problems),
		httpserver.SecurityHeaders(true, true),
		httpserver.CORS([]string{benchOrigin}),
		httpserver.BodyLimit(1<<20, nil),
		httpserver.Deadline(15*time.Second),
		httpserver.WithClientIP(nil),
		crossOrigin,
	)
	request := httptest.NewRequestWithContext(b.Context(), http.MethodPost, "/v1/auth/logout", http.NoBody)
	request.Header.Set("Origin", benchOrigin)
	response := newDiscardResponse()

	for b.Loop() {
		handler.ServeHTTP(response.reset(), request)
	}
	if reached != b.N || response.status != http.StatusNoContent {
		b.Fatalf("the handler ran %d times in %d requests, last status %d", reached, b.N, response.status)
	}
}

func BenchmarkValidateRequests(b *testing.B) {
	handler := validator(b)

	b.Run("no body", func(b *testing.B) {
		request := httptest.NewRequestWithContext(b.Context(), http.MethodGet, "/v1/me", http.NoBody)
		response := newDiscardResponse()
		for b.Loop() {
			handler.ServeHTTP(response.reset(), request)
		}
		if response.status != http.StatusNoContent {
			b.Fatalf("status = %d, want the request to pass", response.status)
		}
	})

	b.Run("json body", func(b *testing.B) {
		request, rewind := loginRequest(b)
		response := newDiscardResponse()
		for b.Loop() {
			rewind()
			handler.ServeHTTP(response.reset(), request)
		}
		if response.status != http.StatusNoContent {
			b.Fatalf("status = %d, want the request to pass", response.status)
		}
	})

	// What every batch of the app's spans pays before it is relayed.
	b.Run("trace export", func(b *testing.B) {
		request := httptest.NewRequestWithContext(b.Context(), http.MethodPost, "/v1/diagnostics/traces", strings.NewReader(traceExport))
		request.Header.Set("Content-Type", "application/json")
		response := newDiscardResponse()
		for b.Loop() {
			request.Body = io.NopCloser(strings.NewReader(traceExport))
			handler.ServeHTTP(response.reset(), request)
		}
		if response.status != http.StatusNoContent {
			b.Fatalf("status = %d, want the request to pass", response.status)
		}
	})
}

// A JSON body on its way in (validated, then bound to the generated request type, as
// the generated server does) and on its way out (a generated response).
func BenchmarkJSONBody(b *testing.B) {
	httpserver.UseJSONv2()

	b.Run("read", func(b *testing.B) {
		spec, err := api.GetSpec()
		if err != nil {
			b.Fatalf("load spec: %v", err)
		}
		var decoded api.LoginRequest
		bind := http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			if err := runtime.BindJSONBody(r, &decoded); err != nil {
				w.WriteHeader(http.StatusBadRequest)
				return
			}
			w.WriteHeader(http.StatusNoContent)
		})
		handler := httpserver.ValidateRequests(spec, httpserver.NewProblems(discardLogger()))(bind)
		request, rewind := loginRequest(b)
		response := newDiscardResponse()

		for b.Loop() {
			rewind()
			handler.ServeHTTP(response.reset(), request)
		}
		if response.status != http.StatusNoContent || decoded.Username != "alice" || decoded.SessionMode != api.Token {
			b.Fatalf("status = %d, decoded user %q in mode %q", response.status, decoded.Username, decoded.SessionMode)
		}
	})

	b.Run("write", func(b *testing.B) {
		created := time.Date(2026, 3, 4, 5, 6, 7, 0, time.UTC)
		session := api.Login200JSONResponse{Body: api.Session{
			ExpiresAt: created.Add(720 * time.Hour),
			Token:     new(strings.Repeat("t", 43)),
			User: api.User{
				CreatedAt:   created,
				DisplayName: "Alice Example",
				Id:          uuid.New(),
				Role:        api.RoleUser,
				Username:    new("alice"),
			},
		}}
		response := newDiscardResponse()

		for b.Loop() {
			if err := session.VisitLoginResponse(response.reset()); err != nil {
				b.Fatalf("VisitLoginResponse: %v", err)
			}
		}
		if response.status != http.StatusOK {
			b.Fatalf("status = %d", response.status)
		}
	})
}

func BenchmarkProblemsWrite(b *testing.B) {
	problems := httpserver.NewProblems(jsonLogger())
	invalid := apierror.New(api.ErrorCodeInvalidRequest, "the request does not match the API contract")
	invalid.Fields = []api.FieldError{{Field: "/username", Code: "min_length"}, {Field: "/password", Code: "required"}}

	for _, tt := range []struct {
		name       string
		err        error
		wantStatus int
	}{
		{name: "unauthenticated", err: apierror.New(api.ErrorCodeUnauthenticated, "sign in to continue"), wantStatus: http.StatusUnauthorized},
		{name: "invalid request with fields", err: invalid, wantStatus: http.StatusBadRequest},
		{name: "rate limited", err: apierror.RateLimited(1500 * time.Millisecond), wantStatus: http.StatusTooManyRequests},
	} {
		b.Run(tt.name, func(b *testing.B) {
			request := httptest.NewRequestWithContext(b.Context(), http.MethodGet, "/v1/me", http.NoBody)
			response := newDiscardResponse()
			for b.Loop() {
				problems.Write(response.reset(), request, tt.err)
			}
			if response.status != tt.wantStatus {
				b.Fatalf("status = %d, want %d", response.status, tt.wantStatus)
			}
		})
	}
}

func BenchmarkClientIP(b *testing.B) {
	proxies := []netip.Prefix{netip.MustParsePrefix("10.0.0.0/8"), netip.MustParsePrefix("192.168.0.0/16")}

	for _, tt := range []struct {
		name      string
		peer      string
		forwarded string
		trusted   []netip.Prefix
		want      string
	}{
		{name: "direct", peer: "203.0.113.7:51234", want: "203.0.113.7"},
		{name: "behind two proxies", peer: "10.0.0.2:51234", forwarded: "198.51.100.9, 203.0.113.7, 192.168.1.1", trusted: proxies, want: "203.0.113.7"},
	} {
		b.Run(tt.name, func(b *testing.B) {
			request := httptest.NewRequestWithContext(b.Context(), http.MethodGet, "/v1/me", http.NoBody)
			request.RemoteAddr = tt.peer
			if tt.forwarded != "" {
				request.Header.Set("X-Forwarded-For", tt.forwarded)
			}
			var got netip.Addr
			for b.Loop() {
				got = httpserver.ClientIP(request, tt.trusted)
			}
			if got != netip.MustParseAddr(tt.want) {
				b.Fatalf("ClientIP = %v, want %s", got, tt.want)
			}
		})
	}
}
