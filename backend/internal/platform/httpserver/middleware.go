package httpserver

import (
	"cmp"
	"context"
	"fmt"
	"log/slog"
	"net/http"
	"path"
	"runtime/debug"
	"slices"
	"time"

	"github.com/rs/cors"

	"github.com/sideral-dev/garrison/backend/internal/gen/api"
	"github.com/sideral-dev/garrison/backend/internal/platform/apierror"
	"github.com/sideral-dev/garrison/backend/internal/platform/clock"
	"github.com/sideral-dev/garrison/backend/internal/platform/ratelimit"
	"github.com/sideral-dev/garrison/backend/internal/platform/telemetry"
)

// Middleware wraps an http.Handler.
type Middleware = func(http.Handler) http.Handler

// Chain applies middlewares so that the first one listed runs first.
func Chain(handler http.Handler, middlewares ...Middleware) http.Handler {
	for _, middleware := range slices.Backward(middlewares) {
		handler = middleware(handler)
	}
	return handler
}

// IsProbe reports whether the request is a liveness or readiness probe.
// Probes are left out of traces, access logs and rate limits.
func IsProbe(r *http.Request) bool {
	return r.URL.Path == "/healthz" || r.URL.Path == "/readyz"
}

// Recover turns a panic into a 500 problem response and logs the stack.
// If headers were already committed before the panic, it logs and leaves the response
// untouched rather than corrupting a partial body.
func Recover(logger *slog.Logger, problems *Problems) Middleware {
	return func(next http.Handler) http.Handler {
		return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			ctx := r.Context()
			tracker := &commitTracker{ResponseWriter: w}
			defer func() {
				recovered := recover()
				if recovered == nil {
					return
				}
				if recovered == http.ErrAbortHandler { //nolint:errorlint // sentinel compared by identity, as net/http does
					panic(recovered)
				}
				logger.ErrorContext(ctx, "panic in handler",
					slog.String("panic", fmt.Sprint(recovered)),
					slog.String("stack", string(debug.Stack())),
				)
				if tracker.committed {
					return
				}
				problems.Write(w, r, apierror.New(api.ErrorCodeInternal, "an internal error occurred"))
			}()
			next.ServeHTTP(tracker, r)
		})
	}
}

type commitTracker struct {
	http.ResponseWriter

	committed bool
}

func (c *commitTracker) WriteHeader(status int) {
	if status < http.StatusContinue || status >= http.StatusOK {
		c.committed = true
	}
	c.ResponseWriter.WriteHeader(status)
}

func (c *commitTracker) Write(data []byte) (int, error) {
	c.committed = true
	return c.ResponseWriter.Write(data)
}

func (c *commitTracker) Unwrap() http.ResponseWriter {
	return c.ResponseWriter
}

// TraceIDHeader puts the trace ID of the request on the response, so any response,
// failed or not, can be matched to its trace and logs.
func TraceIDHeader() Middleware {
	return func(next http.Handler) http.Handler {
		return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			if traceID := telemetry.TraceID(r.Context()); traceID != "" {
				w.Header().Set("Trace-Id", traceID)
			}
			next.ServeHTTP(w, r)
		})
	}
}

// AccessLog writes one line per request. It records the route pattern, never the raw
// path, query, headers, address or body, so no personal data reaches the logs.
func AccessLog(logger *slog.Logger, clk clock.Clock) Middleware {
	return func(next http.Handler) http.Handler {
		return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			if IsProbe(r) {
				next.ServeHTTP(w, r)
				return
			}
			start := clk.Now()
			recorder := &statusRecorder{ResponseWriter: w, status: http.StatusOK}
			next.ServeHTTP(recorder, r)

			level := slog.LevelInfo
			if recorder.status >= http.StatusInternalServerError {
				level = slog.LevelWarn
			}
			logger.LogAttrs(r.Context(), level, "request",
				slog.String("method", r.Method),
				slog.String("route", r.Pattern),
				slog.Int("status", recorder.status),
				slog.Int64("bytes", recorder.bytes),
				slog.Float64("duration_ms", float64(clk.Now().Sub(start).Microseconds())/1000),
			)
		})
	}
}

type statusRecorder struct {
	http.ResponseWriter

	status      int
	bytes       int64
	wroteHeader bool
}

func (r *statusRecorder) WriteHeader(status int) {
	if status >= http.StatusContinue && status < http.StatusOK {
		r.ResponseWriter.WriteHeader(status)
		return
	}
	if !r.wroteHeader {
		r.status = status
		r.wroteHeader = true
	}
	r.ResponseWriter.WriteHeader(status)
}

func (r *statusRecorder) Write(data []byte) (int, error) {
	r.wroteHeader = true
	n, err := r.ResponseWriter.Write(data)
	r.bytes += int64(n)
	return n, err
}

// Unwrap lets http.ResponseController reach the underlying writer.
func (r *statusRecorder) Unwrap() http.ResponseWriter {
	return r.ResponseWriter
}

// StrictTransportSecurity is the Strict-Transport-Security value of every answer of a
// server whose public URL is https: two years, subdomains included.
const StrictTransportSecurity = "max-age=63072000; includeSubDomains"

// SecurityHeaders sets response headers suited to a JSON API: nothing is cacheable,
// framable or sniffable, and nothing may be loaded from a response.
func SecurityHeaders(https, allowCrossOrigin bool) Middleware {
	return func(next http.Handler) http.Handler {
		return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			header := w.Header()
			header.Set("Cache-Control", "no-store")
			header.Set("Content-Security-Policy", "default-src 'none'; frame-ancestors 'none'")
			header.Set("Referrer-Policy", "no-referrer")
			header.Set("X-Content-Type-Options", "nosniff")
			header.Set("X-Frame-Options", "DENY")
			if !allowCrossOrigin {
				header.Set("Cross-Origin-Resource-Policy", "same-origin")
			}
			if https {
				header.Set("Strict-Transport-Security", StrictTransportSecurity)
			}
			next.ServeHTTP(w, r)
		})
	}
}

// CORS allows the listed origins to call the API with credentials.
// With no origins, cross-origin browser requests are refused.
func CORS(allowedOrigins []string) Middleware {
	if len(allowedOrigins) == 0 {
		// rs/cors treats an empty list as "allow all"; an impossible origin allows none.
		allowedOrigins = []string{"null://none"}
	}
	return cors.New(cors.Options{
		AllowedOrigins:   allowedOrigins,
		AllowedMethods:   []string{http.MethodGet, http.MethodPost, http.MethodPut, http.MethodPatch, http.MethodDelete},
		AllowedHeaders:   []string{"Authorization", "Content-Type", "Traceparent", "Tracestate"},
		ExposedHeaders:   []string{"Trace-Id", "Retry-After"},
		AllowCredentials: true,
		MaxAge:           600,
	}).Handler
}

// BodyLimit caps the request body at maxBytes, or at the limit that routes gives the
// matched router pattern ("POST /v1/diagnostics/traces"). Reading past the limit fails
// with *http.MaxBytesError, which Problems reports as payload_too_large.
func BodyLimit(maxBytes int64, routes map[string]int64) Middleware {
	return func(next http.Handler) http.Handler {
		return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			r.Body = http.MaxBytesReader(w, r.Body, cmp.Or(routes[r.Pattern], maxBytes))
			next.ServeHTTP(w, r)
		})
	}
}

// ValidatedBodyLimit refuses a body over the limit that routes gives the matched router
// pattern, with payload_too_large. It belongs after ValidateRequests, which has read
// the body by then and knows its size: a body that breaks the contract has already been
// refused as invalid_request, whatever its size, and only one the contract allows is
// measured here. BodyLimit, before the validator, is the cap on what is read at all.
func ValidatedBodyLimit(routes map[string]int64, problems *Problems) Middleware {
	return func(next http.Handler) http.Handler {
		return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			if limit, limited := routes[r.Pattern]; limited {
				if r.ContentLength > limit {
					problems.Write(w, r, apierror.New(api.ErrorCodePayloadTooLarge, "the request body is too large"))
					return
				}
				if r.ContentLength < 0 && r.Body != nil && r.Body != http.NoBody {
					r.Body = http.MaxBytesReader(w, r.Body, limit)
				}
			}
			next.ServeHTTP(w, r)
		})
	}
}

// Deadline gives every request a deadline. Postgres and Valkey calls inherit it
// through the request context.
func Deadline(timeout time.Duration) Middleware {
	return func(next http.Handler) http.Handler {
		return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			ctx, cancel := context.WithTimeout(r.Context(), timeout)
			defer cancel()
			next.ServeHTTP(w, r.WithContext(ctx))
		})
	}
}

// RateLimit bounds how many requests one caller may send. subject names the caller:
// the user when signed in, the client address otherwise. Probes are never limited.
// When the limiter cannot be asked, the request is refused.
func RateLimit(limiter *ratelimit.Limiter, limit ratelimit.Limit, subject func(*http.Request) string, problems *Problems) Middleware {
	return func(next http.Handler) http.Handler {
		return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			if IsProbe(r) {
				next.ServeHTTP(w, r)
				return
			}
			result, err := limiter.Allow(r.Context(), "api", subject(r), limit)
			if err != nil {
				problems.Write(w, r, apierror.Wrap(err, api.ErrorCodeUnavailable, "the service is temporarily unavailable"))
				return
			}
			if !result.Allowed {
				problems.Write(w, r, apierror.RateLimited(result.RetryAfter))
				return
			}
			next.ServeHTTP(w, r)
		})
	}
}

// CrossOrigin rejects state-changing browser requests that come from another site
// (CSRF). Requests from the trusted origins and from non-browser clients pass.
func CrossOrigin(trustedOrigins []string, problems *Problems) (Middleware, error) {
	protection := http.NewCrossOriginProtection()
	for _, origin := range trustedOrigins {
		if err := protection.AddTrustedOrigin(origin); err != nil {
			return nil, fmt.Errorf("httpserver: trusted origin %q: %w", origin, err)
		}
	}
	protection.SetDenyHandler(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		problems.Write(w, r, apierror.New(api.ErrorCodeForbidden, "cross-origin request refused"))
	}))
	return protection.Handler, nil
}

// RoutePattern populates r.Pattern from mux before middlewares that clone the request via
// WithContext run, so AccessLog and OpenTelemetry spans record the matched route even when
// a request is rejected by CORS, CrossOrigin, Authenticate or RateLimit.
func RoutePattern(mux *http.ServeMux) Middleware {
	return func(next http.Handler) http.Handler {
		return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			if r.URL.Path == path.Clean(r.URL.Path) {
				_, r.Pattern = mux.Handler(r)
			}
			next.ServeHTTP(w, r)
		})
	}
}

// Fallback answers requests that match no route (including non-canonical paths that
// http.ServeMux would otherwise answer with an HTML redirect) with a 404 or 405 problem
// instead of the plain-text default of http.ServeMux.
func Fallback(mux *http.ServeMux, problems *Problems) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != path.Clean(r.URL.Path) {
			problems.Write(w, r, apierror.New(api.ErrorCodeNotFound, "no such route"))
			return
		}
		if _, pattern := mux.Handler(r); pattern != "" {
			mux.ServeHTTP(w, r)
			return
		}
		// Ask the mux what it would answer, without letting it write the body.
		probe := &discardWriter{header: http.Header{}}
		mux.ServeHTTP(probe, r)
		if probe.status == http.StatusMethodNotAllowed {
			w.Header().Set("Allow", probe.header.Get("Allow"))
			problems.Write(w, r, apierror.New(api.ErrorCodeMethodNotAllowed, "method not allowed"))
			return
		}
		problems.Write(w, r, apierror.New(api.ErrorCodeNotFound, "no such route"))
	})
}

type discardWriter struct {
	header http.Header
	status int
}

func (d *discardWriter) Header() http.Header { return d.header }

func (d *discardWriter) WriteHeader(status int) {
	d.status = cmp.Or(d.status, status)
}

func (d *discardWriter) Write(data []byte) (int, error) {
	d.status = cmp.Or(d.status, http.StatusOK)
	return len(data), nil
}
