import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:garrison/data/services/api/api_client.dart';
import 'package:garrison/data/services/api/api_models.g.dart'
    show ApiOperation, ErrorCode, TraceExport;
import 'package:garrison/data/services/api/slow_requests.dart';
import 'package:garrison/data/services/telemetry/diagnostics.dart';
import 'package:garrison/data/services/telemetry/span_exporter.dart';
import 'package:garrison/data/services/telemetry/tracer.dart';
import 'package:garrison/domain/models/session_state.dart';
import 'package:garrison/domain/models/user.dart';
import 'package:http/http.dart' as http;

import '../../../../testing/fake_api.dart';
import '../../../../testing/fakes.dart';

void main() {
  late FakeApi api;
  late FakeTokenStore tokens;
  late ValueNotifier<SessionState> session;
  late Diagnostics gate;
  late Tracer tracer;

  SessionState signedIn({bool optIn = true}) => SignedIn(
    User(
      id: '0b0e7a1c-7d5a-4f6e-9c0a-3f1d2b4c5e6f',
      displayName: 'admin',
      role: UserRole.admin,
      diagnostics: UserDiagnostics(isAvailable: true, isOptedIn: optIn),
    ),
  );

  /// An exporter on the real API client, whose own requests are traced by [tracer].
  RelaySpanExporter exporter({
    int maxBatch = 64,
    int maxQueue = 512,
    Duration interval = const Duration(seconds: 5),
  }) {
    final slowRequests = SlowRequestTracker();
    addTearDown(slowRequests.dispose);
    final relay = RelaySpanExporter(
      api: ApiClient(
        httpClient: api.client,
        tokens: tokens,
        tracer: tracer,
        slowRequests: slowRequests,
      )..chosenServer = () => Uri.parse('https://api.test'),
      gate: gate,
      serviceName: 'garrison-linux',
      maxBatch: maxBatch,
      maxQueue: maxQueue,
      interval: interval,
    );
    // Closing the gate stops the timer of a batch that still waits.
    addTearDown(() => session.value = const SignedOut());
    return tracer.exporter = relay;
  }

  List<http.Request> posts() => api.requestsTo(ApiOperation.relayTraces);

  SpanData span({
    String name = 'GET /v1/me',
    bool failed = false,
    Map<String, Object> attributes = const {},
  }) => SpanData(
    traceId: 'a' * 32,
    spanId: 'b' * 16,
    name: name,
    kind: SpanKind.client,
    start: DateTime.utc(2026, 12, 19, 10),
    end: DateTime.utc(2026, 12, 19, 10, 0, 0, 250),
    attributes: attributes,
    failed: failed,
  );

  setUp(() {
    api = FakeApi()
      ..on(ApiOperation.relayTraces, (_) => http.Response('', 204));
    tokens = FakeTokenStore('session-token');
    session = ValueNotifier(signedIn());
    gate = Diagnostics(session: session, state: () => session.value);
    tracer = Tracer();
  });

  test('spans go to the relay as an OTLP export, with the session', () async {
    final otlp = exporter()
      ..add(
        span(
          attributes: {
            'http.request.method': 'GET',
            'http.response.status_code': 200,
          },
        ),
      )
      ..add(span(name: 'GET /v1/auth/methods', failed: true));
    await otlp.flush();

    final request = posts().single;
    expect('${request.url}', 'https://api.test/v1/diagnostics/traces');
    expect(request.headers['content-type'], 'application/json');
    expect(request.headers['authorization'], 'Bearer session-token');
    final body = jsonDecode(request.body) as Map<String, Object?>;
    // What the contract's own model reads is what was sent.
    expect(TraceExport.fromJson(body).toJson(), body);
    expect(body, {
      'resourceSpans': [
        {
          'resource': {
            'attributes': [
              {
                'key': 'service.name',
                'value': {'stringValue': 'garrison-linux'},
              },
            ],
          },
          'scopeSpans': [
            {
              'scope': {'name': 'garrison'},
              'spans': [
                {
                  'traceId': 'a' * 32,
                  'spanId': 'b' * 16,
                  'name': 'GET /v1/me',
                  'kind': 3,
                  'startTimeUnixNano': '1797674400000000000',
                  'endTimeUnixNano': '1797674400250000000',
                  'attributes': [
                    {
                      'key': 'http.request.method',
                      'value': {'stringValue': 'GET'},
                    },
                    {
                      'key': 'http.response.status_code',
                      'value': {'intValue': '200'},
                    },
                  ],
                },
                {
                  'traceId': 'a' * 32,
                  'spanId': 'b' * 16,
                  'name': 'GET /v1/auth/methods',
                  'kind': 3,
                  'startTimeUnixNano': '1797674400000000000',
                  'endTimeUnixNano': '1797674400250000000',
                  'attributes': <Object?>[],
                  'status': {'code': 2},
                },
              ],
            },
          ],
        },
      ],
    });
  });

  test('nothing is posted when nothing waits', () async {
    await exporter().flush();
    expect(posts(), isEmpty);
  });

  test('a full batch is sent at once', () async {
    final otlp = exporter(maxBatch: 2)
      ..add(span())
      ..add(span());
    await pumpEventQueue();

    expect(posts(), hasLength(1));
    await otlp.flush();
    expect(posts(), hasLength(1));
  });

  testWidgets('a partial batch is sent after the interval', (tester) async {
    await tester.runAsync(() async {
      exporter(interval: const Duration(milliseconds: 20)).add(span());
      expect(posts(), isEmpty);
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(posts(), hasLength(1));
    });
  });

  test('spans beyond the queue limit are dropped', () async {
    final otlp = exporter(maxQueue: 2);
    for (var i = 0; i < 5; i++) {
      otlp.add(span(name: 'span $i'));
    }
    await otlp.flush();

    expect(posts().single.body, contains('span 1'));
    expect(posts().single.body, isNot(contains('span 2')));
  });

  test('a relay that cannot be reached loses the batch, quietly', () async {
    api.unreachable(ApiOperation.relayTraces);
    final otlp = exporter()..add(span());

    await otlp.flush();
    await otlp.flush();

    expect(posts(), hasLength(1));
  });

  test('sending spans makes no spans: the export is not followed by '
      'another', () async {
    final otlp = exporter();
    // An ordinary request is traced, and its span is exported.
    tracer.startRequest('GET', '/v1/me').end(200);
    await otlp.flush();
    await otlp.flush();
    await pumpEventQueue();

    expect(posts(), hasLength(1));
    expect(posts().single.body, contains('GET /v1/me'));
    expect(posts().single.body, isNot(contains('/v1/diagnostics/traces')));
  });

  group('the gate', () {
    test('while it is closed nothing is kept and nothing is sent', () async {
      session.value = signedIn(optIn: false);
      final otlp = exporter()..add(span(name: 'before'));

      await otlp.flush();
      expect(posts(), isEmpty);

      // What came while it was closed does not leave once it opens.
      session.value = signedIn();
      otlp.add(span(name: 'after'));
      await otlp.flush();

      expect(posts().single.body, contains('after'));
      expect(posts().single.body, isNot(contains('before')));
    });

    for (final (name, closed) in <(String, SessionState)>[
      ('the person withdraws', signedIn(optIn: false)),
      ('the person signs out', const SignedOut()),
      ('the server changes', const SessionLoading()),
    ]) {
      test('what was waiting is thrown away when $name', () async {
        final otlp = exporter()..add(span());

        session.value = closed;
        await otlp.flush();
        session.value = signedIn();
        await otlp.flush();

        expect(posts(), isEmpty);
      });
    }

    testWidgets('closing it stops the timer of the batch that was '
        'waiting', (tester) async {
      exporter().add(span());

      session.value = const SignedOut();
      await tester.pump(const Duration(seconds: 6));

      // No timer is left for the test to trip over, and nothing was sent.
      expect(posts(), isEmpty);
    });

    for (final (status, code) in [
      (403, ErrorCode.forbidden),
      (404, ErrorCode.notFound),
    ]) {
      test('a relay that answers $status is not asked again until the gate '
          'changes', () async {
        api.problem(ApiOperation.relayTraces, status, code);
        final otlp = exporter()..add(span());
        await otlp.flush();
        otlp.add(span());
        await otlp.flush();
        expect(posts(), hasLength(1));

        // The person signs out and in again: the server may say otherwise now.
        session.value = const SignedOut();
        session.value = signedIn();
        otlp.add(span());
        await otlp.flush();

        expect(posts(), hasLength(2));
      });
    }

    test('a relay that fails for a moment is asked again', () async {
      api.problem(ApiOperation.relayTraces, 503, ErrorCode.unavailable);
      final otlp = exporter()..add(span());
      await otlp.flush();
      otlp.add(span());
      await otlp.flush();

      expect(posts(), hasLength(2));
    });
  });
}
