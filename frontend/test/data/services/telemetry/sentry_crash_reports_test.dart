import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:garrison/data/services/api/api_client.dart';
import 'package:garrison/data/services/api/api_models.g.dart'
    show ApiOperation, ErrorCode;
import 'package:garrison/data/services/api/slow_requests.dart';
import 'package:garrison/data/services/telemetry/diagnostics.dart';
import 'package:garrison/data/services/telemetry/error_reporter.dart';
import 'package:garrison/data/services/telemetry/sentry_crash_reports.dart';
import 'package:garrison/data/services/telemetry/tracer.dart';
import 'package:garrison/domain/models/session_state.dart';
import 'package:garrison/domain/models/user.dart';
import 'package:http/http.dart' as http;
import 'package:sentry/sentry.dart';

import '../../../../testing/fake_api.dart';
import '../../../../testing/fakes.dart';

void main() {
  late FakeApi api;
  late RecordingSpanExporter spans;
  late ValueNotifier<SessionState> session;
  late CrashReports reports;

  SessionState signedIn({bool optIn = true}) => SignedIn(
    User(
      id: '0b0e7a1c-7d5a-4f6e-9c0a-3f1d2b4c5e6f',
      displayName: 'Alice Example',
      role: UserRole.user,
      diagnostics: UserDiagnostics(isAvailable: true, isOptedIn: optIn),
    ),
  );

  Future<void> start() async {
    final slowRequests = SlowRequestTracker();
    addTearDown(slowRequests.dispose);
    reports = await SentryCrashReports.start(
      api: ApiClient(
        httpClient: api.client,
        tokens: FakeTokenStore('session-token'),
        tracer: Tracer(exporter: spans),
        slowRequests: slowRequests,
      )..chosenServer = () => Uri.parse('https://garrison.example.com'),
      gate: Diagnostics(session: session, state: () => session.value),
      release: 'garrison@1.2.3',
      environment: 'test',
    );
    addTearDown(Sentry.close);
  }

  List<http.Request> sent() => api.requestsTo(ApiOperation.relayErrors);

  /// The JSON documents of an envelope: its header, then each item's header and body.
  List<Map<String, Object?>> envelope(http.Request request) => [
    for (final line in const LineSplitter().convert(request.body))
      jsonDecode(line) as Map<String, Object?>,
  ];

  Map<String, Object?> eventOf(http.Request request) =>
      envelope(request)
          .firstWhere((document) => document.containsKey('exception'));

  setUp(() {
    api = FakeApi()
      ..on(ApiOperation.relayErrors, (_) => http.Response('', 204));
    spans = RecordingSpanExporter();
    session = ValueNotifier(signedIn());
  });

  test('an error goes to the relay of the chosen server, with the session and '
      'where it was caught', () async {
    await start();

    await reports.send(
      StateError('the widget broke'),
      StackTrace.current,
      source: 'framework',
    );

    final request = sent().single;
    expect(request.method, 'POST');
    expect(
      '${request.url}',
      'https://garrison.example.com/v1/diagnostics/errors',
    );
    expect(request.headers['content-type'], 'application/x-sentry-envelope');
    expect(request.headers['authorization'], 'Bearer session-token');
    // The SDK's own way of signing a report is not used: it holds no key.
    expect(request.headers, isNot(contains('x-sentry-auth')));

    // The first line is the envelope's header, a JSON object, as the relay expects.
    expect(envelope(request).first, containsPair('event_id', isA<String>()));
    final event = eventOf(request);
    final exception =
        ((event['exception']! as Map<String, Object?>)['values']!
                    as List<Object?>)
                .single
            as Map<String, Object?>;
    expect(exception['type'], 'StateError');
    expect(exception['value'], contains('the widget broke'));
    expect(exception['stacktrace'], isNotNull);
    expect(event['tags'], {'source': 'framework'});
    expect(event['release'], 'garrison@1.2.3');
    expect(event['environment'], 'test');
  });

  test('the report says nothing else: no device, no locale, no memory, no '
      'address, no person', () async {
    await start();
    // A log line before the error must not become a breadcrumb.
    // ignore: avoid_print, the SDK can record what is printed; this proves it does not.
    print('a line that could hold anything');

    await reports.send(Exception('boom'), StackTrace.current, source: 'zone');

    final request = sent().single;
    final [header, item, event] = envelope(request);
    // Every field that travels is listed here: a new one fails this test.
    expect(header.keys, unorderedEquals(['event_id', 'sdk', 'trace', 'dsn']));
    expect(header['dsn'], SentryCrashReports.placeholderDsn);
    expect(
      (header['trace']! as Map<String, Object?>).keys,
      unorderedEquals(['trace_id', 'public_key', 'release', 'environment']),
    );
    expect(item.keys, unorderedEquals(['content_type', 'type', 'length']));
    expect(
      event.keys,
      unorderedEquals([
        'event_id',
        'timestamp',
        'platform',
        'release',
        'environment',
        'tags',
        'contexts',
        'sdk',
        'exception',
      ]),
    );
    // Of the device, the name of its operating system and (when the Sentry SDK
    // parses one, i.e. on macOS and Windows; on Linux and Android Dart only exposes
    // kernel/build strings, which `_onlyTheError` strips) its version only.
    expect(event['contexts'], {
      'os': {
        'name': isA<String>(),
        if (Platform.isMacOS || Platform.isWindows) 'version': isA<String>(),
      },
    });

    // And in the bytes: none of what the SDK collects by default.
    final bytes = request.body;
    for (final collected in [
      '"device"',
      'processor_count',
      'memory_size',
      '"app"',
      'app_memory',
      '"culture"',
      'locale',
      'timezone',
      '"runtime"',
      'dart_context',
      'package_config',
      'kernel_version',
      '"user"',
      '"request"',
      'server_name',
      'breadcrumbs',
      '"transaction"',
      '"dist"',
      Platform.localHostname,
      Platform.localeName,
      'Alice',
      'session-token',
      'a line that could hold anything',
    ]) {
      expect(bytes, isNot(contains(collected)), reason: collected);
    }
  });

  // `make test` runs with SENTRY_DSN, SENTRY_RELEASE, SENTRY_ENVIRONMENT and
  // SENTRY_DIST set: the SDK reads them, on desktop from the process itself.
  test('the environment of the process changes neither where a report goes nor '
      'what it says', () async {
    final hostile = Platform.environment['SENTRY_DIST'];
    if (hostile == null) {
      return markTestSkipped('needs the SENTRY_* variables of `make test`');
    }
    await start();

    await reports.send(Exception('boom'), null, source: 'zone');

    final request = sent().single;
    expect(request.url.host, 'garrison.example.com');
    expect(request.body, isNot(contains(hostile)));
    for (final name in ['SENTRY_DSN', 'SENTRY_RELEASE', 'SENTRY_ENVIRONMENT']) {
      final value = Platform.environment[name];
      expect(value, isNotNull, reason: '$name is not set');
      expect(request.body, isNot(contains(value ?? '')), reason: name);
    }
    expect(envelope(request).first['dsn'], SentryCrashReports.placeholderDsn);
    expect(eventOf(request)['release'], 'garrison@1.2.3');
    expect(eventOf(request)['environment'], 'test');
  });

  test('sending a report makes no span', () async {
    await start();

    await reports.send(Exception('boom'), null, source: 'zone');

    expect(sent(), hasLength(1));
    expect(spans.spans, isEmpty);
  });

  group('the gate', () {
    for (final (name, closed) in <(String, SessionState)>[
      ('nobody is signed in', const SignedOut()),
      ('the person did not agree', signedIn(optIn: false)),
      ('the session is not known', const SessionLoading()),
    ]) {
      test('while $name nothing is sent', () async {
        session.value = closed;
        await start();

        await reports.send(Exception('boom'), null, source: 'zone');

        expect(api.requests, isEmpty);
      });
    }

    test('while it is closed the SDK is not handed the error at all', () async {
      session.value = const SignedOut();
      await start();
      final error = StateError('met while nobody had agreed');

      await reports.send(error, null, source: 'zone');
      session.value = signedIn();
      await reports.send(error, null, source: 'zone');

      // The SDK drops an error it has seen before. It has not seen this one: nothing
      // was written about it, and nothing collected about the device, while closed.
      expect(sent(), hasLength(1));
    });

    test('it is asked at every error', () async {
      await start();

      session.value = const SignedOut();
      await reports.send(Exception('while closed'), null, source: 'zone');
      session.value = signedIn();
      await reports.send(Exception('while open'), null, source: 'zone');

      expect(sent().single.body, contains('while open'));
      expect(sent().single.body, isNot(contains('while closed')));
    });

    test('a report that was being written when it closed is thrown '
        'away', () async {
      await start();

      final sending = reports.send(Exception('boom'), null, source: 'zone');
      session.value = const SignedOut();
      await sending;

      expect(api.requests, isEmpty);
    });
  });

  for (final (name, answer) in <(String, void Function(FakeApi))>[
    (
      'fails',
      (api) =>
          api.problem(ApiOperation.relayErrors, 503, ErrorCode.unavailable),
    ),
    (
      'refuses',
      (api) => api.problem(ApiOperation.relayErrors, 403, ErrorCode.forbidden),
    ),
    ('cannot be reached', (api) => api.unreachable(ApiOperation.relayErrors)),
  ]) {
    test('a relay that $name does not make sending throw, and is asked '
        'once', () async {
      answer(api);
      await start();

      await reports.send(Exception('boom'), null, source: 'zone');

      expect(sent(), hasLength(1));
    });
  }

  test('a report the relay would not take for its size is not sent', () async {
    await start();

    await reports.send(
      Exception('x' * SentryCrashReports.maxEnvelopeBytes),
      null,
      source: 'zone',
    );

    expect(api.requests, isEmpty);
  });

  test('through the reporter, every source reaches the relay', () async {
    await start();
    final errors = ErrorReporter();
    await errors.connect(() async => reports);

    for (final source in ['framework', 'platform', 'zone', 'command']) {
      errors.report(Exception('from $source'), null, source: source);
    }
    await pumpEventQueue();

    expect([
      for (final request in sent())
        (eventOf(request)['tags']! as Map<String, Object?>)['source'],
    ], unorderedEquals(['framework', 'platform', 'zone', 'command']));
  });

  // The SDK would otherwise listen for the uncaught errors of the isolate, or of a
  // zone, and send them by itself: past the reporter, the device's log and the gate.
  test('the SDK catches nothing on its own: the reporter is the one '
      'path', () async {
    await start();

    await reports.send(Exception('boom'), null, source: 'zone');

    // Each integration that runs writes its name into every report.
    final running =
        (eventOf(sent().single)['sdk']!
            as Map<String, Object?>)['integrations'];
    expect(running, isNotEmpty);
    expect(running, isNot(contains('isolateErrorIntegration')));
    expect(running, isNot(contains('runZonedGuardedIntegration')));
  });
}
