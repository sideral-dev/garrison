import 'dart:async';
import 'dart:convert';

import 'package:garrison/data/services/api/api_client.dart';
import 'package:garrison/data/services/api/api_error.dart';
import 'package:garrison/data/services/api/api_models.g.dart' hide Diagnostics;
import 'package:garrison/data/services/telemetry/diagnostics.dart';
import 'package:garrison/utils/result.dart';

/// The OpenTelemetry span kinds the app uses, with their OTLP numbers.
enum const SpanKind(final int otlp) {
  internal(1),
  client(3),
}

/// A finished span.
final class const SpanData({
  required final String traceId,
  required final String spanId,
  required final String name,
  required final SpanKind kind,
  required final DateTime start,
  required final DateTime end,

  /// String and int values only.
  required final Map<String, Object> attributes,
  required final bool failed,
});

/// A receiver for finished spans.
abstract interface class SpanExporter {
  void add(SpanData span);

  /// Sends what is waiting, for example before the app goes to the background.
  Future<void> flush();
}

/// An exporter that hands spans to the server's relay (`POST /v1/diagnostics/traces`)
/// as an OTLP export in batches.
///
/// The app knows no collector: the server forwards them. Nothing is kept or sent while
/// the [Diagnostics] gate is closed, and closing it throws away what was waiting.
/// Telemetry must never disturb the app: a batch that cannot be sent is dropped, and
/// at most [maxQueue] spans wait at a time.
final class RelaySpanExporter({
  required final ApiClient _api,
  required final Diagnostics _gate,

  /// `garrison-` and the platform: the relay refuses spans under another name.
  required final String _serviceName,
  final Duration interval = const Duration(seconds: 5),
  final int maxBatch = 64,
  final int maxQueue = 512,
}) implements SpanExporter {
  this {
    _gate.addListener(_gateChanged);
  }

  final List<SpanData> _queue = [];
  Timer? _timer;
  bool _flushing = false;
  bool _disposed = false;
  int _gateGeneration = 0;

  /// Whether the server said it takes no spans from this person or relays none at all.
  ///
  /// Nothing more is sent until the gate changes.
  bool _refused = false;

  @override
  void add(SpanData span) {
    if (_disposed || !_gate.isOpen || _refused || _queue.length >= maxQueue) {
      return;
    }
    _queue.add(span);
    if (_queue.length >= maxBatch) {
      unawaited(flush());
    } else {
      _timer ??= Timer(interval, () => unawaited(flush()));
    }
  }

  @override
  Future<void> flush() async {
    _timer?.cancel();
    _timer = null;
    if (_disposed || !_gate.isOpen || _refused || _flushing || _queue.isEmpty) {
      return;
    }
    _flushing = true;
    try {
      while (!_disposed && _gate.isOpen && !_refused && _queue.isNotEmpty) {
        final count = _queue.length < maxBatch ? _queue.length : maxBatch;
        final batch = _queue.sublist(0, count);
        _queue.removeRange(0, count);
        final generation = _gateGeneration;
        final result = await _api.relay(
          ApiOperation.relayTraces,
          body: utf8.encode(jsonEncode(_export(batch).toJson())),
          contentType: 'application/json',
        );
        if (_disposed || generation != _gateGeneration) return;
        switch (result) {
          case Failure(
            error: ApiError(code: ErrorCode.forbidden || ErrorCode.notFound),
          ):
            _refused = true;
            _drop();
            return;
          case Ok() || Failure():
          // Sent, or dropped: spans are not worth a retry storm or an error on screen.
        }
      }
    } finally {
      _flushing = false;
    }
  }

  void _gateChanged() {
    _gateGeneration++;
    _refused = false;
    if (!_gate.isOpen) _drop();
  }

  void _drop() {
    _timer?.cancel();
    _timer = null;
    _queue.clear();
  }

  /// Stops timers and unsubscribes from the diagnostics gate.
  void dispose() {
    _disposed = true;
    _gateGeneration++;
    _gate.removeListener(_gateChanged);
    _drop();
  }

  TraceExport _export(List<SpanData> spans) => TraceExport(
    resourceSpans: [
      TraceResourceSpans(
        resource: TraceResource(
          attributes: [_attribute('service.name', _serviceName)],
        ),
        scopeSpans: [
          TraceScopeSpans(
            scope: const TraceScope(name: 'garrison'),
            spans: [for (final span in spans) _span(span)],
          ),
        ],
      ),
    ],
  );

  static TraceSpan _span(SpanData span) => TraceSpan(
    traceId: span.traceId,
    spanId: span.spanId,
    name: span.name,
    kind: span.kind.otlp,
    startTimeUnixNano: _nanos(span.start),
    endTimeUnixNano: _nanos(span.end),
    attributes: [
      for (final MapEntry(:key, :value) in span.attributes.entries)
        _attribute(key, value),
    ],
    // OTLP status code 2 is ERROR.
    status: span.failed ? const TraceStatus(code: 2) : null,
  );

  static TraceAttribute _attribute(String key, Object value) => TraceAttribute(
    key: key,
    value: switch (value) {
      // OTLP JSON writes 64-bit integers as strings.
      final int number => TraceAttributeValue(intValue: '$number'),
      _ => TraceAttributeValue(stringValue: '$value'),
    },
  );

  // Built from a string: microseconds times 1000 does not fit a JavaScript integer.
  static String _nanos(DateTime time) => '${time.microsecondsSinceEpoch}000';
}
