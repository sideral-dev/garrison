import 'dart:math';

/// A random W3C trace ID (16 bytes) or span ID (8 bytes) in hex, never all zeros.
String randomTraceId(Random random, {required int bytes}) {
  while (true) {
    final id = [
      for (var i = 0; i < bytes; i++)
        random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ].join();
    if (id.replaceAll('0', '').isNotEmpty) return id;
  }
}

/// The W3C `traceparent` header value of a sampled span.
String traceparent(String traceId, String spanId) => '00-$traceId-$spanId-01';
