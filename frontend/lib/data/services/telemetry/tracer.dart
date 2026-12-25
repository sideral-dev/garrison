import 'dart:math';

import 'package:garrison/data/services/telemetry/span_exporter.dart';
import 'package:garrison/data/services/telemetry/trace_ids.dart';

/// A tracer that creates the app's spans: one per API request and one per route change.
///
/// Every request gets a trace ID and a `traceparent` header, so the backend continues
/// the client's trace. Spans are handed to the [exporter] when there is one. A span
/// carries the route pattern, the method and the status, never a concrete URL, user
/// input, a token or personal data.
final class Tracer({
  this.exporter,
  Random? random,
  DateTime Function() now = DateTime.now,
}) {
  /// The receiver for finished spans.
  ///
  /// It can be set after the tracer is made: the exporter of the app sends through
  /// the API client, which needs the tracer first.
  SpanExporter? exporter;

  final Random _random = random ?? Random.secure();
  final DateTime Function() _now = now;

  /// Starts the span of one API request to [route], the path as the spec writes it.
  ///
  /// A span that is not [recorded] only names the request in its `traceparent`
  /// header: it is never exported. The requests that carry spans are not recorded,
  /// or each batch of spans would add a span to the next.
  RequestSpan startRequest(
    String method,
    String route, {
    bool recorded = true,
  }) => RequestSpan._(
    this,
    recorded: recorded,
    name: '$method $route',
    traceId: randomTraceId(_random, bytes: 16),
    spanId: randomTraceId(_random, bytes: 8),
    start: _now(),
    attributes: {'http.request.method': method, 'url.template': route},
  );

  /// Sends the spans that are waiting, for example before the app is hidden.
  Future<void> flush() async => exporter?.flush();

  /// Records that the app moved to [route], a route pattern.
  void recordNavigation(String route) {
    final at = _now();
    exporter?.add(
      SpanData(
        traceId: randomTraceId(_random, bytes: 16),
        spanId: randomTraceId(_random, bytes: 8),
        name: 'navigate $route',
        kind: SpanKind.internal,
        start: at,
        end: at,
        attributes: {'app.route': route},
        failed: false,
      ),
    );
  }
}

/// The span of one API request in flight.
final class RequestSpan {
  new _(
    this._tracer, {
    required this._recorded,
    required this._name,
    required this.traceId,
    required this._spanId,
    required this._start,
    required this._attributes,
  });

  final Tracer _tracer;
  final bool _recorded;
  final String _name;
  final String _spanId;
  final DateTime _start;
  final Stopwatch _elapsed = Stopwatch()..start();
  final Map<String, Object> _attributes;
  bool _ended = false;

  /// The trace ID, to show the user or attach to an error report.
  final String traceId;

  /// The value of the `traceparent` request header.
  String get header => traceparent(traceId, _spanId);

  /// Ends the span with the response [status], or null when no response arrived.
  void end(int? status) {
    if (_ended || !_recorded) return;
    _ended = true;
    _elapsed.stop();
    // Clamp wall-clock end to at least start + monotonic elapsed so NTP jumps never
    // produce end < start, while still honoring fake clocks in tests.
    final now = _tracer._now();
    final monotonicEnd = _start.add(_elapsed.elapsed);
    final end = now.isBefore(monotonicEnd) ? monotonicEnd : now;
    _tracer.exporter?.add(
      SpanData(
        traceId: traceId,
        spanId: _spanId,
        name: _name,
        kind: SpanKind.client,
        start: _start,
        end: end,
        attributes: {
          ..._attributes,
          'http.response.status_code': ?status,
          if (status == null) 'error.type': 'network',
        },
        failed: status == null || status >= 500,
      ),
    );
  }
}
