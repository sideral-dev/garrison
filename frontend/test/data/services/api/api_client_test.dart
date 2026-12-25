import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:garrison/data/services/api/api_client.dart';
import 'package:garrison/data/services/api/api_error.dart';
import 'package:garrison/data/services/api/api_models.g.dart';
import 'package:garrison/data/services/api/slow_requests.dart';
import 'package:garrison/data/services/telemetry/span_exporter.dart';
import 'package:garrison/data/services/telemetry/tracer.dart';
import 'package:garrison/utils/result.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import '../../../../testing/fake_api.dart';
import '../../../../testing/fakes.dart';

void main() {
  late FakeApi api;
  late FakeTokenStore tokens;
  late RecordingSpanExporter spans;
  late SlowRequestTracker slowRequests;

  ApiClient client({
    http.Client? httpClient,
    String baseUrl = 'https://api.test',
    Duration timeout = const Duration(seconds: 30),
  }) => ApiClient(
    httpClient: httpClient ?? api.client,
    tokens: tokens,
    tracer: Tracer(exporter: spans),
    slowRequests: slowRequests,
    timeout: timeout,
    retryDelays: const [Duration.zero, Duration.zero],
  )..chosenServer = () => Uri.parse(baseUrl);

  setUp(() {
    api = FakeApi();
    tokens = FakeTokenStore();
    spans = RecordingSpanExporter();
    slowRequests = SlowRequestTracker();
    addTearDown(slowRequests.dispose);
  });

  ApiError errorOf(Result<Object?> result) => switch (result) {
    Failure(error: final ApiError error) => error,
    _ => fail('expected a failure with an ApiError, got $result'),
  };

  test('a JSON answer is parsed', () async {
    api.json(ApiOperation.getMe, adminJson);

    final result = await client().send(
      ApiOperation.getMe,
      parse: User.fromJson,
    );

    expect(result, isA<Ok<User>>());
    expect((result as Ok<User>).value.displayName, 'admin');
    final request = api.requests.single;
    expect(request.url.toString(), 'https://api.test/v1/me');
    expect(request.headers['accept'], 'application/json');
    expect(request.body, isEmpty);
  });

  test('the path is added to a base URL that has a path', () async {
    final seen = <Uri>[];
    final recording = MockClient((request) async {
      seen.add(request.url);
      return jsonResponse(authMethodsJson());
    });

    await client(
      httpClient: recording,
      baseUrl: 'https://example.test/api',
    ).send(ApiOperation.getAuthMethods, parse: AuthMethods.fromJson).whenSent;

    expect(seen.single.toString(), 'https://example.test/api/v1/auth/methods');
  });

  group('server', () {
    test('without a chosen server a call fails and nothing is sent', () async {
      api.json(ApiOperation.getMe, adminJson);
      tokens.token = 'secret-token';
      final nobodySays = client()..chosenServer = null;
      final nobodyChose = client()..chosenServer = () => null;

      for (final apiClient in [nobodySays, nobodyChose]) {
        final error = errorOf(
          await apiClient.send(ApiOperation.getMe, parse: User.fromJson),
        );

        expect(error.isOffline, isTrue);
        expect(error.code, ErrorCode.unavailable);
      }
      expect(api.requests, isEmpty);
      expect(spans.spans, isEmpty);
      expect(slowRequests.isSlow, isFalse);
    });

    test('the chosen server is asked at every call', () async {
      api.json(ApiOperation.getAuthMethods, authMethodsJson());
      var server = Uri.parse('https://first.test');
      final apiClient = client()..chosenServer = () => server;

      await apiClient
          .send(ApiOperation.getAuthMethods, parse: AuthMethods.fromJson)
          .whenSent;
      server = Uri.parse('https://second.test');
      await apiClient
          .send(ApiOperation.getAuthMethods, parse: AuthMethods.fromJson)
          .whenSent;

      expect(api.requests.map((request) => '${request.url}'), [
        'https://first.test/v1/auth/methods',
        'https://second.test/v1/auth/methods',
      ]);
    });

    test(
      'a call can name another server, with or without a chosen one',
      () async {
        api.json(ApiOperation.getAuthMethods, authMethodsJson());
        final other = Uri.parse('https://other.test');

        for (final apiClient in [client(), client()..chosenServer = null]) {
          final result = await apiClient.send(
            ApiOperation.getAuthMethods,
            parse: AuthMethods.fromJson,
            server: other,
          );

          expect(result, isA<Ok<AuthMethods>>());
        }
        expect(api.requests.map((request) => '${request.url}'), [
          'https://other.test/v1/auth/methods',
          'https://other.test/v1/auth/methods',
        ]);
      },
    );

    test('a call to another server never carries the session, and its refusal '
        'does not end the session', () async {
      api.problem(ApiOperation.getMe, 401, ErrorCode.unauthenticated);
      tokens.token = 'secret-token';
      var refused = 0;
      final apiClient = client()..onSessionRefused = () => refused++;

      final error = errorOf(
        await apiClient.send(
          ApiOperation.getMe,
          parse: User.fromJson,
          server: Uri.parse('https://other.test'),
        ),
      );

      expect(error.code, ErrorCode.unauthenticated);
      expect(api.requests.single.url.host, 'other.test');
      expect(api.requests.single.headers, isNot(contains('authorization')));
      expect(refused, 0);
    });
  });

  test('a body is sent as UTF-8 JSON', () async {
    api.json(ApiOperation.login, sessionJson());

    await client()
        .send(
          ApiOperation.login,
          body: {'username': 'zoë', 'password': 'pässword'},
          parse: Session.fromJson,
        )
        .whenSent;

    final request = api.requests.single;
    expect(request.headers['content-type'], 'application/json');
    expect(jsonDecode(utf8.decode(request.bodyBytes)), {
      'username': 'zoë',
      'password': 'pässword',
    });
  });

  test('an answer without a body reaches the parser as null', () async {
    api.on(ApiOperation.logout, (_) => http.Response('', 204));
    Object? seen = 'unset';

    final result = await client().send(
      ApiOperation.logout,
      parse: (json) => seen = json,
    );

    expect(result, isA<Ok<Object?>>());
    expect(seen, isNull);
  });

  group('session', () {
    test('the token goes to operations that need a session', () async {
      tokens.token = 'secret-token';
      api.json(ApiOperation.getMe, adminJson);

      await client().send(ApiOperation.getMe, parse: User.fromJson).whenSent;

      expect(
        api.requests.single.headers['authorization'],
        'Bearer secret-token',
      );
    });

    test('no token is sent without one, or to a public operation', () async {
      api
        ..json(ApiOperation.getMe, adminJson)
        ..json(ApiOperation.getAuthMethods, authMethodsJson());

      await client().send(ApiOperation.getMe, parse: User.fromJson).whenSent;
      tokens.token = 'secret-token';
      await client()
          .send(ApiOperation.getAuthMethods, parse: AuthMethods.fromJson)
          .whenSent;

      expect(api.requests.map((request) => request.headers['authorization']), [
        null,
        null,
      ]);
    });

    test('a refused session is reported once the retries are over', () async {
      api.problem(ApiOperation.getMe, 401, ErrorCode.unauthenticated);
      var refused = 0;
      final apiClient = client()..onSessionRefused = () => refused++;

      final result = await apiClient.send(
        ApiOperation.getMe,
        parse: User.fromJson,
      );

      expect(errorOf(result).code, ErrorCode.unauthenticated);
      expect(refused, 1);
    });

    test('a 401 from a public operation is not a refused session', () async {
      api.problem(ApiOperation.login, 401, ErrorCode.invalidCredentials);
      var refused = 0;
      final apiClient = client()..onSessionRefused = () => refused++;

      await apiClient
          .send(ApiOperation.login, parse: Session.fromJson)
          .whenSent;

      expect(refused, 0);
    });
  });

  group('failures', () {
    test('a problem document becomes an ApiError', () async {
      api.problem(
        ApiOperation.login,
        429,
        ErrorCode.rateLimited,
        traceId: '0123456789abcdef0123456789abcdef',
        headers: {'retry-after': '12'},
      );

      final error = errorOf(
        await client().send(ApiOperation.login, parse: Session.fromJson),
      );

      expect(error.code, ErrorCode.rateLimited);
      expect(error.status, 429);
      expect(error.traceId, '0123456789abcdef0123456789abcdef');
      expect(error.retryAfter, const Duration(seconds: 12));
    });

    test('an error without a trace ID gets the one the app sent', () async {
      api.on(ApiOperation.login, (_) => http.Response('nope', 500));

      final error = errorOf(
        await client().send(ApiOperation.login, parse: Session.fromJson),
      );

      final sent = api.requests.single.headers['traceparent']!.split('-')[1];
      expect(error.traceId, sent);
    });

    test('a success that breaks the contract is an internal error', () async {
      api
        ..json(ApiOperation.getMe, {'id': 7})
        ..on(ApiOperation.login, (_) => http.Response('{not json', 200));

      final wrongShape = errorOf(
        await client().send(ApiOperation.getMe, parse: User.fromJson),
      );
      final notJson = errorOf(
        await client().send(ApiOperation.login, parse: Session.fromJson),
      );

      expect(wrongShape.code, ErrorCode.internal);
      expect(wrongShape.status, 200);
      expect(wrongShape.traceId, isNotNull);
      expect(notJson.code, ErrorCode.internal);
    });

    test('an unreachable server is unavailable with status 0', () async {
      api.unreachable(ApiOperation.login);

      final error = errorOf(
        await client().send(ApiOperation.login, parse: Session.fromJson),
      );

      expect(error.isOffline, isTrue);
      expect(error.code, ErrorCode.unavailable);
      expect(error.traceId, isNotNull);
    });

    test('an answer that takes too long is unavailable', () async {
      api.on(ApiOperation.login, (_) => Completer<http.Response>().future);

      final error = errorOf(
        await client(timeout: const Duration(milliseconds: 20))
            .send(ApiOperation.login, parse: Session.fromJson),
      );

      expect(error.isOffline, isTrue);
    });

    test('a request that ran out of time is ended, not left open', () async {
      final sent = <http.BaseRequest>[];
      final never = _HangingClient(sent);

      await client(
        httpClient: never,
        timeout: const Duration(milliseconds: 20),
      ).send(ApiOperation.login, parse: Session.fromJson).whenSent;

      final request = sent.single as http.AbortableRequest;
      // Completes only because the client ended the request.
      await expectLater(request.abortTrigger, completes);
    });

    // What `package:http` does with `followRedirects = false`: the `dart:io` client
    // hands over the 3xx answer, the browser's makes `fetch` fail the request, which
    // arrives as a `ClientException` like an unreachable server above.
    test('a redirect is not followed: it is a failure, and not tried '
        'again', () async {
      final sent = <http.BaseRequest>[];
      final redirecting = MockClient((request) async {
        sent.add(request);
        return http.Response(
          '<a href="https://elsewhere.test/v1/me">Found</a>',
          302,
          headers: {'location': 'https://elsewhere.test/v1/me'},
        );
      });

      final error = errorOf(
        await client(httpClient: redirecting)
            .send(ApiOperation.getMe, parse: User.fromJson),
      );

      expect(error.status, 302);
      expect(error.code, ErrorCode.internal);
      expect(sent.single.followRedirects, isFalse);
    });

    test('a failure the HTTP client does not name is not swallowed', () async {
      api.on(ApiOperation.getMe, (_) => throw const FormatException('a bug'));

      await expectLater(
        client().send(ApiOperation.getMe, parse: User.fromJson),
        throwsFormatException,
      );
      // The request no longer counts as in flight.
      expect(slowRequests.isSlow, isFalse);
    });
  });

  group('relay', () {
    test('the body is sent as it is, with its content type and the '
        'session', () async {
      api.on(ApiOperation.relayErrors, (_) => http.Response('', 204));
      tokens.token = 'secret-token';

      final result = await client().relay(
        ApiOperation.relayErrors,
        body: utf8.encode('{"event_id":"1"}\n{"type":"event"}\n{}\n'),
        contentType: 'application/x-sentry-envelope',
      );

      expect(result, isA<Ok<void>>());
      final request = api.requests.single;
      expect(request.method, 'POST');
      expect('${request.url}', 'https://api.test/v1/diagnostics/errors');
      expect(request.headers['content-type'], 'application/x-sentry-envelope');
      expect(request.headers['authorization'], 'Bearer secret-token');
      expect(request.body, '{"event_id":"1"}\n{"type":"event"}\n{}\n');
      expect(request.followRedirects, isFalse);
    });

    test('it leaves no span, yet the request names its trace', () async {
      api
        ..on(ApiOperation.relayTraces, (_) => http.Response('', 204))
        ..problem(ApiOperation.relayErrors, 503, ErrorCode.unavailable);
      final apiClient = client();

      await apiClient
          .relay(
            ApiOperation.relayTraces,
            body: utf8.encode('{}'),
            contentType: 'application/json',
          )
          .whenSent;
      final failed = errorOf(
        await apiClient.relay(
          ApiOperation.relayErrors,
          body: const [],
          contentType: 'application/x-sentry-envelope',
        ),
      );

      expect(spans.spans, isEmpty);
      for (final request in api.requests) {
        expect(
          request.headers['traceparent'],
          matches(RegExp(r'^00-[0-9a-f]{32}-[0-9a-f]{16}-01$')),
        );
      }
      // The trace ID of a failure is still there to quote.
      expect(failed.code, ErrorCode.unavailable);
      expect(
        failed.traceId,
        api.requests.last.headers['traceparent']!.split('-')[1],
      );
    });

    test('it is sent once, whatever the answer', () async {
      api
        ..problem(ApiOperation.relayTraces, 500, ErrorCode.internal)
        ..unreachable(ApiOperation.relayErrors);
      final apiClient = client();

      for (final operation in [
        ApiOperation.relayTraces,
        ApiOperation.relayErrors,
      ]) {
        final error = errorOf(
          await apiClient.relay(
            operation,
            body: const [],
            contentType: 'application/json',
          ),
        );
        expect(error.code, isNot(ErrorCode.unauthenticated));
      }

      expect(api.requests, hasLength(2));
    });

    test('it does not count as a slow request', () async {
      final gate = Completer<http.Response>();
      api.on(ApiOperation.relayTraces, (_) => gate.future);
      final fast = SlowRequestTracker(
        threshold: const Duration(milliseconds: 10),
      );
      addTearDown(fast.dispose);
      final apiClient = ApiClient(
        httpClient: api.client,
        tokens: tokens,
        tracer: Tracer(),
        slowRequests: fast,
      )..chosenServer = () => Uri.parse('https://api.test');

      final pending = apiClient.relay(
        ApiOperation.relayTraces,
        body: const [],
        contentType: 'application/json',
      );
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(fast.isSlow, isFalse);

      gate.complete(http.Response('', 204));
      expect(await pending, isA<Ok<void>>());
    });

    test('a refused session is reported, as for any request', () async {
      api.problem(ApiOperation.relayTraces, 401, ErrorCode.unauthenticated);
      var refused = 0;
      final apiClient = client()..onSessionRefused = () => refused++;

      await apiClient
          .relay(
            ApiOperation.relayTraces,
            body: const [],
            contentType: 'application/json',
          )
          .whenSent;

      expect(refused, 1);
    });

    test('without a chosen server nothing is sent', () async {
      final result = await (client()..chosenServer = null).relay(
        ApiOperation.relayTraces,
        body: const [],
        contentType: 'application/json',
      );

      expect(errorOf(result).isOffline, isTrue);
      expect(api.requests, isEmpty);
    });
  });

  group('retries', () {
    test('a GET is tried again after a 5xx or a network failure', () async {
      var calls = 0;
      api.on(ApiOperation.getMe, (_) {
        calls++;
        return switch (calls) {
          1 => throw http.ClientException('reset'),
          2 => problemResponse(503, ErrorCode.unavailable),
          _ => jsonResponse(adminJson),
        };
      });

      final result = await client().send(
        ApiOperation.getMe,
        parse: User.fromJson,
      );

      expect(result, isA<Ok<User>>());
      expect(calls, 3);
    });

    test('a GET gives up after two retries', () async {
      api.problem(ApiOperation.getMe, 500, ErrorCode.internal);

      final error = errorOf(
        await client().send(ApiOperation.getMe, parse: User.fromJson),
      );

      expect(error.status, 500);
      expect(api.requests, hasLength(3));
    });

    test('a GET that ran out of time is not tried again', () async {
      var calls = 0;
      api.on(ApiOperation.getMe, (_) {
        calls++;
        return Completer<http.Response>().future;
      });

      final error = errorOf(
        await client(timeout: const Duration(milliseconds: 20))
            .send(ApiOperation.getMe, parse: User.fromJson),
      );

      expect(error.isOffline, isTrue);
      expect(calls, 1);
    });

    test('a 4xx is not tried again', () async {
      api.problem(ApiOperation.getMe, 403, ErrorCode.forbidden);

      await client().send(ApiOperation.getMe, parse: User.fromJson).whenSent;

      expect(api.requests, hasLength(1));
    });

    test('a POST is never tried again', () async {
      api.problem(ApiOperation.login, 500, ErrorCode.internal);

      await client().send(ApiOperation.login, parse: Session.fromJson).whenSent;

      expect(api.requests, hasLength(1));
    });
  });

  group('telemetry', () {
    test('every request carries a traceparent and ends a span', () async {
      api.json(ApiOperation.getMe, adminJson);

      await client().send(ApiOperation.getMe, parse: User.fromJson).whenSent;

      final header = api.requests.single.headers['traceparent']!;
      expect(header, matches(RegExp(r'^00-[0-9a-f]{32}-[0-9a-f]{16}-01$')));
      final span = spans.spans.single;
      expect(span.name, 'GET /v1/me');
      expect(span.kind, SpanKind.client);
      expect(header, '00-${span.traceId}-${span.spanId}-01');
      expect(span.attributes, {
        'http.request.method': 'GET',
        'url.template': '/v1/me',
        'http.response.status_code': 200,
      });
      expect(span.failed, isFalse);
    });

    test(
      'a 5xx and a network failure are failed spans, a 4xx is not',
      () async {
        api
          ..problem(ApiOperation.login, 500, ErrorCode.internal)
          ..problem(ApiOperation.logout, 401, ErrorCode.unauthenticated)
          ..unreachable(ApiOperation.exchangeSession);
        final apiClient = client();

        await apiClient
            .send(ApiOperation.login, parse: Session.fromJson)
            .whenSent;
        await apiClient.send(ApiOperation.logout, parse: (_) {}).whenSent;
        await apiClient
            .send(ApiOperation.exchangeSession, parse: Session.fromJson)
            .whenSent;

        expect(spans.spans.map((span) => span.failed), [true, false, true]);
        expect(spans.spans.last.attributes['error.type'], 'network');
        expect(
          spans.spans.last.attributes,
          isNot(contains('http.response.status_code')),
        );
      },
    );

    test('a request in flight is timed and released when it ends', () async {
      final gate = Completer<http.Response>();
      api.on(ApiOperation.login, (_) => gate.future);
      final fast = SlowRequestTracker(
        threshold: const Duration(milliseconds: 10),
      );
      addTearDown(fast.dispose);
      final apiClient = ApiClient(
        httpClient: api.client,
        tokens: tokens,
        tracer: Tracer(),
        slowRequests: fast,
      )..chosenServer = () => Uri.parse('https://api.test');

      final pending = apiClient.send(
        ApiOperation.login,
        parse: Session.fromJson,
      );
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(fast.isSlow, isTrue);

      gate.complete(jsonResponse(sessionJson()));
      await pending;
      expect(fast.isSlow, isFalse);
    });

    test('an oversized response body is rejected as malformed without '
        'buffering indefinitely', () async {
      final streaming = _OversizedClient();
      final error = errorOf(
        await client(httpClient: streaming)
            .send(ApiOperation.getMe, parse: User.fromJson),
      );
      expect(error.code, ErrorCode.internal);
      expect(error.status, 200);
    });
  });
}

final class _OversizedClient extends http.BaseClient {
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final chunk = List<int>.filled(1024 * 1024, 65);
    return http.StreamedResponse(
      Stream.fromIterable([chunk, chunk, chunk, chunk, chunk]),
      200,
    );
  }
}

/// An HTTP client whose requests never get an answer.
final class _HangingClient(final List<http.BaseRequest> _sent)
    extends http.BaseClient {
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    _sent.add(request);
    return Completer<http.StreamedResponse>().future;
  }
}
