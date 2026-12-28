package diagnostics

import (
	"cmp"
	"context"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"net"
	"net/http"
	"time"

	"go.opentelemetry.io/contrib/instrumentation/net/http/otelhttp"
	"go.opentelemetry.io/otel/propagation"

	"github.com/sideral-dev/garrison/backend/internal/gen/api"
	"github.com/sideral-dev/garrison/backend/internal/platform/apierror"
	"github.com/sideral-dev/garrison/backend/internal/platform/tlsconfig"
)

// maxAnswerBytes is how much of a target's answer is read before the connection is
// given back. The answer is never used; reading it lets the connection be reused.
const maxAnswerBytes = 64 << 10

// forwarder sends what the relays accepted to their targets, with an HTTP client of its
// own: nothing of the incoming request travels on, no proxy of the environment sits in
// between, and a redirect is an answer, not an instruction.
type forwarder struct {
	client    *http.Client
	transport *http.Transport
	userAgent string
	logger    *slog.Logger
}

func newForwarder(settings Settings, logger *slog.Logger) *forwarder {
	timeout := cmp.Or(settings.Timeout, ForwardTimeout)
	transport := &http.Transport{
		// The targets are the operator's own services, named in the configuration.
		// HTTP_PROXY and its relatives are for other traffic.
		Proxy:                 nil,
		DialContext:           (&net.Dialer{Timeout: timeout, KeepAlive: 30 * time.Second}).DialContext,
		ForceAttemptHTTP2:     true,
		TLSClientConfig:       tlsconfig.Client(),
		TLSHandshakeTimeout:   timeout,
		ResponseHeaderTimeout: timeout,
		// Two targets at most. A burst waits for a connection instead of opening more,
		// and gives up with the request's timeout.
		MaxConnsPerHost:     8,
		MaxIdleConns:        16,
		MaxIdleConnsPerHost: 8,
		IdleConnTimeout:     90 * time.Second,
		// The answer is thrown away, so asking for a compressed one buys nothing.
		DisableCompression: true,
	}
	return &forwarder{
		client: &http.Client{
			// A span for the call, and no trace header on it: the targets get the app's
			// data, not a link to the API request that carried it.
			Transport: otelhttp.NewTransport(transport,
				otelhttp.WithPropagators(propagation.NewCompositeTextMapPropagator())),
			Timeout: timeout,
			CheckRedirect: func(*http.Request, []*http.Request) error {
				return http.ErrUseLastResponse
			},
		},
		transport: transport,
		userAgent: clientName(settings.Version),
		logger:    logger,
	}
}

func (f *forwarder) close() {
	f.transport.CloseIdleConnections()
}

// post sends body to target and fails with unavailable unless the target answers 2xx.
// The request carries the content type, the relay's name and, when given, the Sentry
// auth header; nothing else. The error names the kind and the target's status or the
// transport failure, never the body.
func (f *forwarder) post(ctx context.Context, kind, target, contentType, sentryAuth string, body io.Reader, contentLength int64) error {
	request, err := http.NewRequestWithContext(ctx, http.MethodPost, target, body)
	if err != nil {
		return fmt.Errorf("diagnostics: build the %s request: %w", kind, err)
	}
	request.ContentLength = contentLength
	request.Header.Set("Content-Type", contentType)
	request.Header.Set("User-Agent", f.userAgent)
	if sentryAuth != "" {
		request.Header.Set("X-Sentry-Auth", sentryAuth)
	}

	response, err := f.client.Do(request)
	if err != nil {
		return apierror.Wrap(fmt.Errorf("diagnostics: reach %s target: %w", kind, err),
			api.ErrorCodeUnavailable, "the diagnostics target could not be reached")
	}
	_, err = io.Copy(io.Discard, io.LimitReader(response.Body, maxAnswerBytes))
	if err := errors.Join(err, response.Body.Close()); err != nil {
		// The status line is the answer; what follows it is not used.
		f.logger.DebugContext(ctx, "reading the diagnostics target's answer failed",
			slog.String("kind", kind),
			slog.String("error", err.Error()),
		)
	}
	if response.StatusCode < 200 || response.StatusCode > 299 {
		return apierror.Wrap(fmt.Errorf("diagnostics: the %s target answered %d", kind, response.StatusCode),
			api.ErrorCodeUnavailable, "the diagnostics target did not take the data")
	}
	return nil
}
