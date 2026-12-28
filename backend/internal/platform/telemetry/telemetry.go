// Package telemetry sets up OpenTelemetry traces, metrics and logs, and the slog logger.
//
// slog is the only logging API in the service. Every record goes to stdout as JSON with
// trace_id and span_id, and to the OTLP log exporter when export is on.
package telemetry

import (
	"context"
	"errors"
	"fmt"
	"io"
	"log/slog"

	"go.opentelemetry.io/contrib/bridges/otelslog"
	"go.opentelemetry.io/contrib/instrumentation/runtime"
	"go.opentelemetry.io/otel"
	"go.opentelemetry.io/otel/attribute"
	"go.opentelemetry.io/otel/exporters/otlp/otlplog/otlploghttp"
	"go.opentelemetry.io/otel/exporters/otlp/otlpmetric/otlpmetrichttp"
	"go.opentelemetry.io/otel/exporters/otlp/otlptrace/otlptracehttp"
	"go.opentelemetry.io/otel/propagation"
	sdklog "go.opentelemetry.io/otel/sdk/log"
	sdkmetric "go.opentelemetry.io/otel/sdk/metric"
	"go.opentelemetry.io/otel/sdk/resource"
	sdktrace "go.opentelemetry.io/otel/sdk/trace"
)

// Scope is the instrumentation scope name used by this service's own spans and metrics.
const Scope = "github.com/sideral-dev/garrison/backend"

// Options configures Setup.
type Options struct {
	// ServiceName is used unless OTEL_SERVICE_NAME is set.
	ServiceName string
	// ServiceVersion is the build version.
	ServiceVersion string
	// LogLevel is the minimum level written to stdout and exported.
	LogLevel slog.Level
	// LogOutput receives the JSON log lines; normally os.Stdout.
	LogOutput io.Writer
	// ExportTraces, ExportMetrics and ExportLogs turn on the OTLP/HTTP exporter of each
	// signal. The exporters read their endpoint, headers and TLS certificates from the
	// standard OTEL_* variables and inherit Go's default TLS key exchange order
	// (X25519MLKEM768 first; set GODEBUG=tlskex=pq to reject classical-only collectors).
	ExportTraces  bool
	ExportMetrics bool
	ExportLogs    bool
}

// Telemetry holds what Setup created.
type Telemetry struct {
	// Logger is the service logger. Pass it down; do not use slog's default logger.
	Logger *slog.Logger

	shutdowns []func(context.Context) error
}

// Setup installs the global tracer, meter and logger providers and the W3C trace context
// propagator. Call Shutdown on the returned Telemetry to flush buffered data on exit.
// A tracer provider is always installed, with or without export, so every request has a
// trace ID for logs and error responses.
func Setup(ctx context.Context, opts Options) (*Telemetry, error) {
	stdout := slog.Handler(traceHandler{Handler: slog.NewJSONHandler(opts.LogOutput, &slog.HandlerOptions{Level: opts.LogLevel})})
	stdoutLogger := slog.New(stdout)

	res, err := resource.New(ctx,
		resource.WithAttributes(
			attribute.String("service.name", opts.ServiceName),
			attribute.String("service.version", opts.ServiceVersion),
		),
		resource.WithFromEnv(),
		resource.WithTelemetrySDK(),
	)
	if err != nil && !errors.Is(err, resource.ErrPartialResource) {
		return nil, fmt.Errorf("telemetry: resource: %w", err)
	}

	t := &Telemetry{}

	// Export failures (collector down, for example) must not reach the OTLP log pipeline,
	// or they would loop. They go to stdout only.
	// The SDK calls the handler from its own goroutines, long after Setup returned.
	handlerCtx := context.WithoutCancel(ctx)
	otel.SetErrorHandler(otel.ErrorHandlerFunc(func(err error) {
		stdoutLogger.LogAttrs(handlerCtx, slog.LevelWarn, "telemetry export failed",
			slog.String("error", err.Error()))
	}))

	traceOpts := []sdktrace.TracerProviderOption{sdktrace.WithResource(res)}
	if opts.ExportTraces {
		exporter, err := otlptracehttp.New(ctx)
		if err != nil {
			return nil, fmt.Errorf("telemetry: trace exporter: %w", err)
		}
		traceOpts = append(traceOpts, sdktrace.WithBatcher(redactingExporter{exporter}))
	}
	tracerProvider := sdktrace.NewTracerProvider(traceOpts...)
	t.shutdowns = append(t.shutdowns, tracerProvider.Shutdown)
	otel.SetTracerProvider(tracerProvider)
	otel.SetTextMapPropagator(propagation.TraceContext{})

	metricOpts := []sdkmetric.Option{sdkmetric.WithResource(res)}
	if opts.ExportMetrics {
		exporter, err := otlpmetrichttp.New(ctx)
		if err != nil {
			return nil, errors.Join(fmt.Errorf("telemetry: metric exporter: %w", err), t.Shutdown(ctx))
		}
		metricOpts = append(metricOpts, sdkmetric.WithReader(sdkmetric.NewPeriodicReader(exporter)))
	}
	meterProvider := sdkmetric.NewMeterProvider(metricOpts...)
	t.shutdowns = append(t.shutdowns, meterProvider.Shutdown)
	otel.SetMeterProvider(meterProvider)
	if err := runtime.Start(runtime.WithMeterProvider(meterProvider)); err != nil {
		return nil, errors.Join(fmt.Errorf("telemetry: runtime metrics: %w", err), t.Shutdown(ctx))
	}

	handler := stdout
	if opts.ExportLogs {
		exporter, err := otlploghttp.New(ctx)
		if err != nil {
			return nil, errors.Join(fmt.Errorf("telemetry: log exporter: %w", err), t.Shutdown(ctx))
		}
		loggerProvider := sdklog.NewLoggerProvider(
			sdklog.WithResource(res),
			sdklog.WithProcessor(sdklog.NewBatchProcessor(exporter)),
		)
		t.shutdowns = append(t.shutdowns, loggerProvider.Shutdown)
		otel.SetLoggerProvider(loggerProvider)
		exported := levelHandler{
			level:   opts.LogLevel,
			Handler: otelslog.NewHandler(Scope, otelslog.WithLoggerProvider(loggerProvider)),
		}
		handler = slog.NewMultiHandler(stdout, exported)
	}

	t.Logger = slog.New(handler)
	return t, nil
}

// Shutdown flushes and stops every provider. Call it once, before the process exits.
func (t *Telemetry) Shutdown(ctx context.Context) error {
	errs := make([]error, 0, len(t.shutdowns))
	for _, shutdown := range t.shutdowns {
		errs = append(errs, shutdown(ctx))
	}
	t.shutdowns = nil
	return errors.Join(errs...)
}
