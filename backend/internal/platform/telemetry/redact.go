package telemetry

import (
	"context"

	"go.opentelemetry.io/otel/attribute"
	sdktrace "go.opentelemetry.io/otel/sdk/trace"
)

// droppedSpanAttributes are set by the HTTP instrumentation and must not leave the
// process: addresses and user agents are personal data, a query string can carry
// one-time codes (the OIDC callback does), and raw request paths can contain user input
// or identifiers on 404 or parameterized routes (http.route carries the low-cardinality pattern).
var droppedSpanAttributes = map[attribute.Key]struct{}{
	"client.address":       {},
	"client.port":          {},
	"network.peer.address": {},
	"network.peer.port":    {},
	"user_agent.original":  {},
	"url.query":            {},
	"url.path":             {},
	"url.full":             {},
}

// redactingExporter removes droppedSpanAttributes from every span before export.
type redactingExporter struct {
	sdktrace.SpanExporter
}

func (e redactingExporter) ExportSpans(ctx context.Context, spans []sdktrace.ReadOnlySpan) error {
	redacted := make([]sdktrace.ReadOnlySpan, len(spans))
	for i, span := range spans {
		redacted[i] = redactedSpan{ReadOnlySpan: span}
	}
	return e.SpanExporter.ExportSpans(ctx, redacted)
}

// redactedSpan is a read-only view of a span without the dropped attributes.
type redactedSpan struct {
	sdktrace.ReadOnlySpan
}

func (s redactedSpan) Attributes() []attribute.KeyValue {
	return filterAttributes(s.ReadOnlySpan.Attributes())
}

func (s redactedSpan) Events() []sdktrace.Event {
	original := s.ReadOnlySpan.Events()
	if len(original) == 0 {
		return original
	}
	cleaned := make([]sdktrace.Event, len(original))
	for i, event := range original {
		event.Attributes = filterAttributes(event.Attributes)
		cleaned[i] = event
	}
	return cleaned
}

func filterAttributes(original []attribute.KeyValue) []attribute.KeyValue {
	kept := make([]attribute.KeyValue, 0, len(original))
	for _, attr := range original {
		if _, dropped := droppedSpanAttributes[attr.Key]; !dropped {
			kept = append(kept, attr)
		}
	}
	return kept
}
