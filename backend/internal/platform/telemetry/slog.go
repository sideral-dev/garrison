package telemetry

import (
	"context"
	"log/slog"
	"slices"

	"go.opentelemetry.io/otel/trace"
)

type handlerOp struct {
	group string
	attrs []slog.Attr
}

// traceHandler adds trace_id and span_id of the active span at the root of every record,
// even when callers open groups with WithGroup.
type traceHandler struct {
	slog.Handler

	base slog.Handler
	ops  []handlerOp
}

func (h traceHandler) Handle(ctx context.Context, record slog.Record) error {
	spanContext := trace.SpanContextFromContext(ctx)
	if !spanContext.IsValid() {
		return h.Handler.Handle(ctx, record)
	}
	traceAttrs := []slog.Attr{
		slog.String("trace_id", spanContext.TraceID().String()),
		slog.String("span_id", spanContext.SpanID().String()),
	}
	if len(h.ops) == 0 {
		record = record.Clone()
		record.AddAttrs(traceAttrs...)
		return h.Handler.Handle(ctx, record)
	}
	// Replay attrs and groups on top of the root-level trace attributes so trace_id and
	// span_id never get nested inside a caller's group.
	target := h.base.WithAttrs(traceAttrs)
	for _, op := range h.ops {
		if op.group != "" {
			target = target.WithGroup(op.group)
		} else {
			target = target.WithAttrs(op.attrs)
		}
	}
	return target.Handle(ctx, record)
}

func (h traceHandler) WithAttrs(attrs []slog.Attr) slog.Handler {
	base := h.base
	if base == nil {
		base = h.Handler
	}
	return traceHandler{
		Handler: h.Handler.WithAttrs(attrs),
		base:    base,
		ops:     append(slices.Clone(h.ops), handlerOp{attrs: slices.Clone(attrs)}),
	}
}

func (h traceHandler) WithGroup(name string) slog.Handler {
	if name == "" {
		return h
	}
	base := h.base
	if base == nil {
		base = h.Handler
	}
	return traceHandler{
		Handler: h.Handler.WithGroup(name),
		base:    base,
		ops:     append(slices.Clone(h.ops), handlerOp{group: name}),
	}
}

// levelHandler drops records below level before they reach the wrapped handler.
type levelHandler struct {
	slog.Handler

	level slog.Level
}

func (h levelHandler) Enabled(ctx context.Context, level slog.Level) bool {
	return level >= h.level && h.Handler.Enabled(ctx, level)
}

func (h levelHandler) WithAttrs(attrs []slog.Attr) slog.Handler {
	return levelHandler{Handler: h.Handler.WithAttrs(attrs), level: h.level}
}

func (h levelHandler) WithGroup(name string) slog.Handler {
	return levelHandler{Handler: h.Handler.WithGroup(name), level: h.level}
}

// TraceID returns the trace ID of the span in ctx, or "" when there is none.
func TraceID(ctx context.Context) string {
	if spanContext := trace.SpanContextFromContext(ctx); spanContext.HasTraceID() {
		return spanContext.TraceID().String()
	}
	return ""
}
