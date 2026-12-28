package httpserver

import (
	"context"
	"encoding/json/v2"
	"errors"
	"log/slog"
	"math"
	"net/http"
	"strconv"
	"unicode/utf8"

	"go.opentelemetry.io/otel/codes"
	"go.opentelemetry.io/otel/trace"

	"github.com/sideral-dev/garrison/backend/internal/gen/api"
	"github.com/sideral-dev/garrison/backend/internal/platform/apierror"
	"github.com/sideral-dev/garrison/backend/internal/platform/telemetry"
)

// statusClientClosedRequest is logged when the client went away before the response.
const statusClientClosedRequest = 499

// maxProblemInstanceBytes matches Problem.instance maxLength in api/openapi.yaml.
const maxProblemInstanceBytes = 2048

// StatusFor maps every error code of the contract to its HTTP status.
// The exhaustive linter fails the build when a new code is not mapped here.
func StatusFor(code api.ErrorCode) int {
	switch code {
	case api.ErrorCodeInvalidRequest, api.ErrorCodeInvalidCode, api.ErrorCodeOidcFailed:
		return http.StatusBadRequest
	case api.ErrorCodeInvalidCredentials, api.ErrorCodeUnauthenticated:
		return http.StatusUnauthorized
	case api.ErrorCodeForbidden:
		return http.StatusForbidden
	case api.ErrorCodeNotFound:
		return http.StatusNotFound
	case api.ErrorCodeMethodNotAllowed:
		return http.StatusMethodNotAllowed
	case api.ErrorCodeConflict, api.ErrorCodeUsernameTaken:
		return http.StatusConflict
	case api.ErrorCodePayloadTooLarge:
		return http.StatusRequestEntityTooLarge
	case api.ErrorCodeUnsupportedMediaType:
		return http.StatusUnsupportedMediaType
	case api.ErrorCodeRateLimited:
		return http.StatusTooManyRequests
	case api.ErrorCodeUnavailable:
		return http.StatusServiceUnavailable
	case api.ErrorCodeInternal:
		return http.StatusInternalServerError
	}
	return http.StatusInternalServerError
}

// Problems turns errors into RFC 9457 responses. It is the only place that writes
// an error body; handlers return errors and never write one themselves.
type Problems struct {
	logger *slog.Logger
}

// NewProblems returns a Problems that logs server-side failures to logger.
func NewProblems(logger *slog.Logger) *Problems {
	return &Problems{logger: logger}
}

// Write sends err to the client as application/problem+json.
//
// An *apierror.Error is sent as it is. Anything else is a bug or an outage: it is logged
// with its cause and the client only learns "internal" or "unavailable".
func (p *Problems) Write(w http.ResponseWriter, r *http.Request, err error) {
	ctx := r.Context()
	apiErr := p.classify(err)
	status := StatusFor(apiErr.Code)

	if errors.Is(err, context.Canceled) && errors.Is(ctx.Err(), context.Canceled) {
		// The client disconnected; nobody reads the response.
		w.WriteHeader(statusClientClosedRequest)
		return
	}

	if status >= http.StatusInternalServerError {
		trace.SpanFromContext(ctx).SetStatus(codes.Error, string(apiErr.Code))
		p.logger.ErrorContext(ctx, "request failed",
			slog.String("code", string(apiErr.Code)),
			slog.String("error", err.Error()),
		)
	}

	problem := api.Problem{
		Type:   "about:blank",
		Title:  http.StatusText(status),
		Status: int32(status), //nolint:gosec // HTTP status codes fit in int32
		Code:   apiErr.Code,
	}
	if apiErr.Detail != "" {
		problem.Detail = &apiErr.Detail
	}
	if r.URL.Path != "" {
		problem.Instance = new(boundedInstance(r.URL.Path))
	}
	if traceID := telemetry.TraceID(ctx); traceID != "" {
		problem.TraceId = &traceID
	}
	if len(apiErr.Fields) > 0 {
		problem.Errors = &apiErr.Fields
	}

	header := w.Header()
	// Clear representation headers a handler may have set before failing or panicking.
	header.Del("Content-Encoding")
	header.Del("Content-Length")
	header.Del("ETag")
	header.Del("Last-Modified")
	header.Set("Cache-Control", "no-store")
	header.Set("Content-Type", "application/problem+json")
	switch apiErr.Code { //nolint:exhaustive // only two codes carry an extra header
	case api.ErrorCodeRateLimited:
		seconds := max(int(math.Ceil(apiErr.RetryAfter.Seconds())), 1)
		header.Set("Retry-After", strconv.Itoa(seconds))
	case api.ErrorCodeUnauthenticated:
		header.Set("WWW-Authenticate", "Bearer")
	}
	w.WriteHeader(status)
	if err := json.MarshalWrite(w, problem); err != nil {
		p.logger.DebugContext(ctx, "writing the problem response failed", slog.String("error", err.Error()))
	}
}

// classify finds the client-facing error for err.
func (p *Problems) classify(err error) *apierror.Error {
	if apiErr, ok := apierror.As(err); ok && apiErr != nil {
		return apiErr
	}
	_, tooLarge := errors.AsType[*http.MaxBytesError](err)
	switch {
	case tooLarge:
		return apierror.New(api.ErrorCodePayloadTooLarge, "the request body is too large")
	case errors.Is(err, context.DeadlineExceeded):
		return apierror.New(api.ErrorCodeUnavailable, "the request took too long")
	default:
		return apierror.New(api.ErrorCodeInternal, "an internal error occurred")
	}
}

func boundedInstance(rawPath string) string {
	if utf8.RuneCountInString(rawPath) <= maxProblemInstanceBytes && len(rawPath) <= maxProblemInstanceBytes {
		return rawPath
	}
	// Truncate on a rune boundary so the value stays valid UTF-8 and within maxLength.
	limit := min(len(rawPath), maxProblemInstanceBytes)
	for limit > 0 && !utf8.RuneStart(rawPath[limit]) {
		limit--
	}
	return rawPath[:limit]
}
