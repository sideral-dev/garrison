import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:garrison/data/services/telemetry/span_exporter.dart';
import 'package:garrison/data/services/telemetry/trace_ids.dart';
import 'package:garrison/data/services/telemetry/tracer.dart';

import '../../../../testing/fakes.dart';

void main() {
  test('IDs are lower-case hex of the right length', () {
    final random = Random(3);
    expect(
      randomTraceId(random, bytes: 16),
      matches(RegExp(r'^[0-9a-f]{32}$')),
    );
    expect(randomTraceId(random, bytes: 8), matches(RegExp(r'^[0-9a-f]{16}$')));
  });

  test('an all-zero ID is never returned', () {
    // Zeros for the first 8 bytes, then a one.
    final random = _Scripted([...List.filled(8, 0), 1, ...List.filled(7, 0)]);
    expect(randomTraceId(random, bytes: 8), '0100000000000000');
  });

  test('traceparent has the W3C shape', () {
    expect(traceparent('a' * 32, 'b' * 16), '00-${'a' * 32}-${'b' * 16}-01');
  });

  test('a request span is exported once, with its times', () {
    final exporter = RecordingSpanExporter();
    var now = DateTime.utc(2026, 12, 19, 10);
    final tracer = Tracer(exporter: exporter, now: () => now);

    final span = tracer.startRequest('POST', '/v1/auth/login');
    now = now.add(const Duration(milliseconds: 250));
    span
      ..end(200)
      ..end(500);

    final exported = exporter.spans.single;
    expect(exported.name, 'POST /v1/auth/login');
    expect(exported.traceId, span.traceId);
    expect(span.header, '00-${exported.traceId}-${exported.spanId}-01');
    expect(exported.end.difference(exported.start).inMilliseconds, 250);
    expect(exported.attributes['http.response.status_code'], 200);
  });

  test('a navigation is a span named by the route pattern', () {
    final exporter = RecordingSpanExporter();
    Tracer(exporter: exporter).recordNavigation('/sign-in');

    final span = exporter.spans.single;
    expect(span.name, 'navigate /sign-in');
    expect(span.kind, SpanKind.internal);
    expect(span.attributes, {'app.route': '/sign-in'});
  });

  test('without an exporter requests still get trace IDs', () async {
    final tracer = Tracer();
    final span = tracer.startRequest('GET', '/v1/me');

    expect(span.header, contains(span.traceId));
    span.end(null);
    tracer.recordNavigation('/');
    await tracer.flush();
  });

  test('flush reaches the exporter', () async {
    final exporter = RecordingSpanExporter();
    await Tracer(exporter: exporter).flush();
    expect(exporter.flushes, 1);
  });
}

final class _Scripted(final List<int> _bytes) implements Random {
  int _next = 0;

  @override
  int nextInt(int max) => _bytes[_next++];

  @override
  bool nextBool() => throw UnimplementedError();

  @override
  double nextDouble() => throw UnimplementedError();
}
