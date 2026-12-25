import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:garrison/data/services/api/api_client.dart';
import 'package:garrison/data/services/api/api_error.dart';
import 'package:garrison/data/services/api/api_models.g.dart';
import 'package:garrison/data/services/api/slow_requests.dart';
import 'package:garrison/data/services/platform/http_client.dart' as platform;
import 'package:garrison/data/services/platform/http_client_io.dart';
import 'package:garrison/data/services/telemetry/tracer.dart';
import 'package:garrison/utils/result.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import '../../../../testing/fakes.dart';

void main() {
  final url = Uri.parse('https://api.test/v1/me');
  http.Request request() => http.Request('GET', url);

  // What `dart:io` throws that `package:http` does not turn into a ClientException.
  for (final failure in <IOException>[
    const HandshakeException('CERTIFICATE_VERIFY_FAILED'),
    const TlsException('bad record'),
    const FileSystemException('no certificate store'),
  ]) {
    test('${failure.runtimeType} becomes a ClientException', () async {
      final client = TransportErrorClient(MockClient((_) => throw failure));

      await expectLater(
        client.send(request()),
        throwsA(
          isA<http.ClientException>()
              .having((e) => e.uri, 'uri', url)
              // The cause can name the server: it stays out of the message.
              .having((e) => e.message, 'message', 'The connection failed'),
        ),
      );
    });
  }

  test('an answer and a ClientException pass through unchanged', () async {
    final failure = http.ClientException('reset');
    var fail = false;
    final client = TransportErrorClient(
      MockClient((_) async => fail ? throw failure : http.Response('ok', 200)),
    );

    expect((await client.send(request())).statusCode, 200);
    fail = true;
    await expectLater(client.send(request()), throwsA(same(failure)));
  });

  test('closing closes the client inside', () {
    final inner = _ClosableClient();
    TransportErrorClient(inner).close();
    expect(inner.closed, isTrue);
  });

  test('the app client for this platform is wrapped', () {
    final client = platform.createApiHttpClient();
    addTearDown(client.close);
    expect(client, isA<TransportErrorClient>());
  });

  test('a failed TLS handshake reaches the app as "offline", after the '
      'retries of a GET', () async {
    var calls = 0;
    final slowRequests = SlowRequestTracker();
    addTearDown(slowRequests.dispose);
    final api = ApiClient(
      httpClient: TransportErrorClient(
        MockClient((_) {
          calls++;
          throw const HandshakeException('CERTIFICATE_VERIFY_FAILED');
        }),
      ),
      tokens: FakeTokenStore(),
      tracer: Tracer(),
      slowRequests: slowRequests,
      retryDelays: const [Duration.zero, Duration.zero],
    )..chosenServer = () => Uri.parse('https://api.test');

    final result = await api.send(ApiOperation.getMe, parse: User.fromJson);

    expect(
      result,
      isA<Failure<User>>().having(
        (failure) => failure.error,
        'error',
        isA<ApiError>().having((e) => e.isOffline, 'isOffline', isTrue),
      ),
    );
    expect(calls, 3);
  });

  // The real client against a real server on this machine: what a mock cannot show.
  test('a redirect is not followed: the session token does not travel '
      'on', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final seen = <({String path, String? authorization})>[];
    server.listen((request) {
      seen.add((
        path: request.uri.path,
        authorization: request.headers.value('authorization'),
      ));
      if (request.uri.path == ApiOperation.getMe.path) {
        // A captive portal, or a proxy that moved the API.
        request.response.statusCode = HttpStatus.found;
        request.response.headers.set('location', '/elsewhere');
      } else {
        request.response.headers.contentType = ContentType.json;
        request.response.write('{"id": "stolen"}');
      }
      unawaited(request.response.close());
    });
    final httpClient = platform.createApiHttpClient();
    final slowRequests = SlowRequestTracker();
    addTearDown(() async {
      httpClient.close();
      slowRequests.dispose();
      await server.close(force: true);
    });
    final api = ApiClient(
      httpClient: httpClient,
      tokens: FakeTokenStore('secret-token'),
      tracer: Tracer(),
      slowRequests: slowRequests,
    )..chosenServer = () => Uri.parse('http://127.0.0.1:${server.port}');

    final result = await api.send(ApiOperation.getMe, parse: User.fromJson);

    expect(
      result,
      isA<Failure<User>>().having(
        (failure) => failure.error,
        'error',
        isA<ApiError>()
            .having((e) => e.status, 'status', 302)
            .having((e) => e.code, 'code', ErrorCode.internal),
      ),
    );
    // One request, to the API's path: nothing went to where the redirect points.
    expect(seen, [(path: '/v1/me', authorization: 'Bearer secret-token')]);
  });
}

final class _ClosableClient extends http.BaseClient {
  bool closed = false;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) =>
      throw UnimplementedError();

  @override
  void close() => closed = true;
}
