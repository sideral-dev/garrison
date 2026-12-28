// Package diagnostics relays the app's traces and error reports to the server's
// collector and error tracker, for people who opted in. The app knows neither target
// and holds no credentials for them; the relay adds nothing about the person who sent
// them: no user ID, no address, no header of the request.
package diagnostics

import (
	"bytes"
	"cmp"
	"context"
	"encoding/json/v2"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"strings"
	"time"

	"github.com/sideral-dev/garrison/backend/internal/feature/user"
	"github.com/sideral-dev/garrison/backend/internal/gen/api"
	"github.com/sideral-dev/garrison/backend/internal/platform/apierror"
	"github.com/sideral-dev/garrison/backend/internal/platform/authz"
	"github.com/sideral-dev/garrison/backend/internal/platform/httpserver"
	"github.com/sideral-dev/garrison/backend/internal/platform/secret"
)

// MaxBodyBytes caps the body of both relays, as the API contract says (256 KiB).
const MaxBodyBytes = 256 << 10

// ForwardTimeout is how long a target gets to take what the relay forwards.
const ForwardTimeout = 5 * time.Second

// The two kinds of diagnostics, as they appear in log lines and error texts.
const (
	kindTraces = "traces"
	kindErrors = "errors"
)

// Settings is the configuration of the relays. An empty target turns its relay off.
type Settings struct {
	// TracesURL is the OTLP/HTTP traces endpoint the app's spans go to.
	TracesURL string
	// ErrorsURL is the envelope endpoint of the GlitchTip (or Sentry) project the app's
	// error reports go to. It holds no credential.
	ErrorsURL string
	// ErrorsKey is the public key of that project's DSN: what the relay authenticates with.
	ErrorsKey secret.Value
	// ErrorsDSN is the whole DSN. It replaces the one in every envelope's header.
	ErrorsDSN secret.Value
	// Version is the build version of the API. The targets see it as the client's name.
	Version string
	// Timeout bounds one forwarded request. Zero means ForwardTimeout.
	Timeout time.Duration
}

// Handler implements the diagnostics operations of the API.
type Handler struct {
	settings Settings
	users    *user.Store
	forward  *forwarder
	logger   *slog.Logger
}

// NewHandler returns the diagnostics handler. Call Close when it is no longer used.
func NewHandler(settings Settings, users *user.Store, logger *slog.Logger) *Handler {
	return &Handler{
		settings: settings,
		users:    users,
		forward:  newForwarder(settings, logger),
		logger:   logger,
	}
}

// Close drops the connections the relay keeps open to its targets.
func (h *Handler) Close() {
	h.forward.close()
}

// RelayTraces forwards the app's spans to the collector.
func (h *Handler) RelayTraces(ctx context.Context, request api.RelayTracesRequestObject) (api.RelayTracesResponseObject, error) {
	if err := h.admit(ctx, kindTraces, h.settings.TracesURL != ""); err != nil {
		return nil, err
	}
	if reason, err := checkTraceExport(request.Body); err != nil {
		h.refused(ctx, kindTraces, reason)
		return nil, err
	}
	// The body went through the spec validator, which refuses every member the contract
	// does not name; encoding the decoded value again forwards exactly what was checked.
	body, err := json.Marshal(request.Body)
	if err != nil {
		return nil, fmt.Errorf("diagnostics: encode the trace export: %w", err)
	}
	if err := h.forward.post(ctx, kindTraces, h.settings.TracesURL, "application/json", "", bytes.NewReader(body), int64(len(body))); err != nil {
		return nil, err
	}
	return api.RelayTraces204Response{}, nil
}

// RelayErrors forwards one error report of the app, a Sentry envelope, to the error
// tracker, under the server's DSN.
func (h *Handler) RelayErrors(ctx context.Context, request api.RelayErrorsRequestObject) (api.RelayErrorsResponseObject, error) {
	if err := h.admit(ctx, kindErrors, h.settings.ErrorsURL != ""); err != nil {
		return nil, err
	}
	// The validator has held the envelope to the contract's length, which counts
	// characters. The relay's limit is in bytes, and nothing longer is read.
	envelope, err := io.ReadAll(io.LimitReader(request.Body, MaxBodyBytes+1))
	if err != nil {
		return nil, fmt.Errorf("diagnostics: read the envelope: %w", err)
	}
	if len(envelope) > MaxBodyBytes {
		return nil, apierror.New(api.ErrorCodePayloadTooLarge, "the request body is too large")
	}
	rewrittenHeader, items, hasItems, err := prepareEnvelope(envelope, h.settings.ErrorsDSN.Reveal())
	switch {
	case errors.Is(err, errEnvelopeHeader):
		h.refused(ctx, kindErrors, "envelope_header")
		return nil, apierror.Invalid("body", "envelope_header", "the first line of the envelope must be a JSON object")
	case errors.Is(err, errEnvelopeItems):
		h.refused(ctx, kindErrors, "envelope_items")
		return nil, apierror.Invalid("body", "envelope_items", "the envelope items are malformed or unsupported")
	case err != nil:
		return nil, err
	}
	var body io.Reader = bytes.NewReader(rewrittenHeader)
	contentLength := int64(len(rewrittenHeader))
	if hasItems {
		body = io.MultiReader(bytes.NewReader(rewrittenHeader), bytes.NewReader([]byte{'\n'}), bytes.NewReader(items))
		contentLength += 1 + int64(len(items))
	}
	auth := sentryAuth(h.settings.ErrorsKey, h.settings.Version)
	if err := h.forward.post(ctx, kindErrors, h.settings.ErrorsURL, httpserver.EnvelopeMediaType, auth, body, contentLength); err != nil {
		return nil, err
	}
	return api.RelayErrors204Response{}, nil
}

// admit decides whether the caller may use a relay: signed in, the server relays this
// kind, and the person opted in.
func (h *Handler) admit(ctx context.Context, kind string, configured bool) error {
	principal, err := authz.Require(ctx, api.RoleUser)
	if err != nil {
		return err
	}
	if !configured {
		h.refused(ctx, kind, "not_configured")
		return apierror.New(api.ErrorCodeNotFound, "this server does not relay these diagnostics")
	}
	optIn, err := h.users.DiagnosticsOptIn(ctx, principal.UserID)
	if apierror.IsCode(err, api.ErrorCodeNotFound) {
		// The session outlived its user.
		return apierror.New(api.ErrorCodeUnauthenticated, "sign in to continue")
	}
	if err != nil {
		return err
	}
	if !optIn {
		h.refused(ctx, kind, "not_opted_in")
		return apierror.New(api.ErrorCodeForbidden, "diagnostics are off for this account")
	}
	return nil
}

// refused records why a relay turned a request down. It never logs the body, and
// nothing that tells who sent it.
func (h *Handler) refused(ctx context.Context, kind, reason string) {
	h.logger.LogAttrs(ctx, slog.LevelInfo, "diagnostics relay refused",
		slog.String("kind", kind),
		slog.String("reason", reason),
	)
}

// sentryAuth is the X-Sentry-Auth header of the Sentry protocol, version 7: the key of
// the server's DSN and the relay's name. GlitchTip and Sentry read sentry_key from it.
func sentryAuth(key secret.Value, version string) string {
	return "Sentry sentry_version=7, sentry_key=" + key.Reveal() + ", sentry_client=" + clientName(version)
}

// clientName is how the relay names itself to its targets: one token, because the auth
// header is split on commas and spaces.
func clientName(version string) string {
	token := strings.Map(func(r rune) rune {
		switch {
		case r >= 'a' && r <= 'z', r >= 'A' && r <= 'Z', r >= '0' && r <= '9', r == '.', r == '-', r == '_':
			return r
		}
		return '-'
	}, version)
	return "garrison-relay/" + cmp.Or(token, "dev")
}
