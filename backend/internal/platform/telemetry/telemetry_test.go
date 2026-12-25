package telemetry

import (
	"bytes"
	"context"
	"encoding/json/v2"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"slices"
	"strings"
	"testing"

	"go.opentelemetry.io/contrib/instrumentation/net/http/otelhttp"
	"go.opentelemetry.io/otel/attribute"
	sdktrace "go.opentelemetry.io/otel/sdk/trace"
	"go.opentelemetry.io/otel/sdk/trace/tracetest"
	"go.opentelemetry.io/otel/trace"
)

// shutdownWhenDone shuts the provider down when the test ends.
func shutdownWhenDone(t *testing.T, provider *sdktrace.TracerProvider) {
	t.Helper()
	t.Cleanup(func() {
		// t.Context() is already cancelled when cleanups run.
		if err := provider.Shutdown(context.WithoutCancel(t.Context())); err != nil {
			t.Errorf("shut down the tracer provider: %v", err)
		}
	})
}

func TestRedactingExporterDropsPersonalData(t *testing.T) {
	t.Parallel()

	recorded := tracetest.NewInMemoryExporter()
	provider := sdktrace.NewTracerProvider(sdktrace.WithSyncer(redactingExporter{recorded}))
	shutdownWhenDone(t, provider)

	// A real instrumented request, so the test follows whatever otelhttp records.
	handler := otelhttp.NewHandler(
		http.HandlerFunc(func(http.ResponseWriter, *http.Request) {}),
		"test",
		otelhttp.WithTracerProvider(provider),
	)
	request := httptest.NewRequestWithContext(t.Context(), http.MethodGet, "/v1/auth/oidc/callback?code=one-time-code&state=abc", http.NoBody)
	request.RemoteAddr = "203.0.113.7:4711"
	request.Header.Set("User-Agent", "secret-agent/1.0")
	request.Header.Set("X-Forwarded-For", "198.51.100.9")
	handler.ServeHTTP(httptest.NewRecorder(), request)

	spans := recorded.GetSpans()
	if len(spans) != 1 {
		t.Fatalf("got %d spans, want 1", len(spans))
	}
	attrs := spans[0].Attributes
	if len(attrs) == 0 {
		t.Fatal("the span has no attributes at all; the redaction dropped too much")
	}
	for _, attr := range attrs {
		value := attr.Value.String()
		for _, forbidden := range []string{"203.0.113.7", "198.51.100.9", "secret-agent", "one-time-code", "/v1/auth/oidc/callback"} {
			if strings.Contains(value, forbidden) {
				t.Errorf("span attribute %s leaks %q: %s", attr.Key, forbidden, value)
			}
		}
	}
	if !slices.ContainsFunc(attrs, func(attr attribute.KeyValue) bool { return attr.Key == "http.request.method" }) {
		t.Error("http.request.method must survive the redaction")
	}
}

func TestRedactedSpanKeepsOtherAttributes(t *testing.T) {
	t.Parallel()

	recorded := tracetest.NewInMemoryExporter()
	provider := sdktrace.NewTracerProvider(sdktrace.WithSyncer(redactingExporter{recorded}))
	shutdownWhenDone(t, provider)

	_, span := provider.Tracer("test").Start(t.Context(), "op", trace.WithAttributes(
		attribute.String("client.address", "203.0.113.7"),
		attribute.String("user.id", "0190a1b2"),
	))
	span.End()

	attrs := recorded.GetSpans()[0].Attributes
	if len(attrs) != 1 || attrs[0].Key != "user.id" {
		t.Errorf("attributes = %v, want only user.id", attrs)
	}
}

func TestTraceHandlerAddsTraceAndSpanID(t *testing.T) {
	t.Parallel()

	var out bytes.Buffer
	logger := slog.New(traceHandler{Handler: slog.NewJSONHandler(&out, nil)}).With(slog.String("component", "test"))

	provider := sdktrace.NewTracerProvider()
	shutdownWhenDone(t, provider)
	ctx, span := provider.Tracer("test").Start(t.Context(), "op")
	defer span.End()

	logger.InfoContext(ctx, "inside a span")
	logger.InfoContext(t.Context(), "outside a span")

	lines := strings.Split(strings.TrimSpace(out.String()), "\n")
	if len(lines) != 2 {
		t.Fatalf("got %d log lines, want 2", len(lines))
	}

	var inside, outside map[string]any
	if err := json.Unmarshal([]byte(lines[0]), &inside); err != nil {
		t.Fatalf("decode: %v", err)
	}
	if err := json.Unmarshal([]byte(lines[1]), &outside); err != nil {
		t.Fatalf("decode: %v", err)
	}

	spanContext := span.SpanContext()
	if inside["trace_id"] != spanContext.TraceID().String() || inside["span_id"] != spanContext.SpanID().String() {
		t.Errorf("inside a span: trace_id=%v span_id=%v, want %s / %s",
			inside["trace_id"], inside["span_id"], spanContext.TraceID(), spanContext.SpanID())
	}
	if inside["component"] != "test" {
		t.Errorf("WithAttrs must be kept, got component=%v", inside["component"])
	}
	if _, found := outside["trace_id"]; found {
		t.Error("outside a span there must be no trace_id")
	}
	if got := TraceID(ctx); got != spanContext.TraceID().String() {
		t.Errorf("TraceID(ctx) = %q", got)
	}
	if got := TraceID(t.Context()); got != "" {
		t.Errorf("TraceID without a span = %q, want empty", got)
	}
}

func TestLevelHandlerFilters(t *testing.T) {
	t.Parallel()

	var out bytes.Buffer
	handler := levelHandler{Handler: slog.NewJSONHandler(&out, &slog.HandlerOptions{Level: slog.LevelDebug}), level: slog.LevelWarn}
	logger := slog.New(handler).With(slog.String("k", "v")).WithGroup("g")

	logger.Info("dropped")
	logger.Warn("kept")

	if strings.Contains(out.String(), "dropped") || !strings.Contains(out.String(), "kept") {
		t.Errorf("unexpected output: %s", out.String())
	}
}

func TestTraceHandlerKeepsTraceIDAtRootWithGroup(t *testing.T) {
	t.Parallel()

	var out bytes.Buffer
	logger := slog.New(traceHandler{Handler: slog.NewJSONHandler(&out, nil)}).WithGroup("req")

	provider := sdktrace.NewTracerProvider()
	shutdownWhenDone(t, provider)
	ctx, span := provider.Tracer("test").Start(t.Context(), "op")
	defer span.End()

	logger.InfoContext(ctx, "grouped", slog.String("kind", "test"))

	var record map[string]any
	if err := json.Unmarshal(bytes.TrimSpace(out.Bytes()), &record); err != nil {
		t.Fatalf("decode: %v", err)
	}
	if record["trace_id"] != span.SpanContext().TraceID().String() {
		t.Errorf("trace_id must be at root, got record=%v", record)
	}
}

func TestLevelHandlerRespectsWrappedEnabled(t *testing.T) {
	t.Parallel()

	var out bytes.Buffer
	// Wrapped handler only accepts Error; levelHandler at Info must still respect Error.
	handler := levelHandler{Handler: slog.NewJSONHandler(&out, &slog.HandlerOptions{Level: slog.LevelError}), level: slog.LevelInfo}
	if handler.Enabled(t.Context(), slog.LevelWarn) {
		t.Error("levelHandler.Enabled must return false when wrapped handler rejects the level")
	}
}

func TestSetupWithoutExport(t *testing.T) {
	// Not parallel: Setup installs process-wide providers.
	var out bytes.Buffer
	tel, err := Setup(t.Context(), Options{
		ServiceName:    "garrison-test",
		ServiceVersion: "test",
		LogLevel:       slog.LevelInfo,
		LogOutput:      &out,
	})
	if err != nil {
		t.Fatalf("Setup: %v", err)
	}

	tel.Logger.Info("hello")
	if !strings.Contains(out.String(), `"msg":"hello"`) {
		t.Errorf("the logger must write JSON to LogOutput, got: %s", out.String())
	}
	if err := tel.Shutdown(t.Context()); err != nil {
		t.Errorf("Shutdown: %v", err)
	}
	if err := tel.Shutdown(t.Context()); err != nil {
		t.Errorf("second Shutdown must be a no-op, got: %v", err)
	}
}
