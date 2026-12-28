import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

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

  // Captures the real TLS ClientHello emitted by the app's native HTTP client and
  // verifies it matches Chrome's hybrid post-quantum key exchange (X25519MLKEM768)
  // over TLS 1.3 with no TLS 1.2 downgrade offered.
  test(
    'offers TLS 1.3 only and sends X25519MLKEM768 first with key share',
    () async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final record = Completer<Uint8List>();
      final buffer = BytesBuilder(copy: false);
      StreamSubscription<Socket>? acceptSub;
      acceptSub = server.listen(
        (socket) {
          late final StreamSubscription<Uint8List> dataSub;
          dataSub = socket.listen(
            (chunk) {
              buffer.add(chunk);
              final bytes = buffer.toBytes();
              if (bytes.length >= 5) {
                final recordLength = (bytes[3] << 8) | bytes[4];
                if (bytes.length >= 5 + recordLength && !record.isCompleted) {
                  record.complete(bytes.sublist(0, 5 + recordLength));
                  unawaited(dataSub.cancel());
                  socket.destroy();
                }
              }
            },
            onError: (Object error, StackTrace stack) {
              if (!record.isCompleted) {
                record.completeError(error, stack);
              }
            },
          );
        },
        onError: (Object error, StackTrace stack) {
          if (!record.isCompleted) {
            record.completeError(error, stack);
          }
        },
      );

      final httpClient = platform.createApiHttpClient();
      addTearDown(() async {
        httpClient.close();
        await acceptSub?.cancel();
        await server.close();
      });

      // The capture server closes right after reading ClientHello, so the request fails
      // as a ClientException while we inspect the wire bytes it sent.
      await expectLater(
        httpClient.send(
          http.Request(
            'GET',
            Uri.parse('https://127.0.0.1:${server.port}/v1/me'),
          ),
        ),
        throwsA(isA<http.ClientException>()),
      );

      final hello = _parseClientHello(await record.future);
      // TLS 1.3 (0x0304) only: TLS 1.2 (0x0303) must not be offered.
      expect(hello.supportedVersions, [0x0304]);
      // X25519MLKEM768 (0x11EC, RFC 10024) must be the first non-GREASE group.
      expect(hello.supportedGroups, isNotEmpty);
      expect(hello.supportedGroups.first, 0x11ec);
      // The initial ClientHello carries the 1216-byte X25519MLKEM768 key share
      // (1184-byte ML-KEM-768 encapsulation key + 32-byte X25519 public key).
      expect(hello.keyShares[0x11ec], 1216);
    },
  );
}

const _tlsContentTypeHandshake = 0x16;
const _tlsHandshakeClientHello = 0x01;
const _extSupportedGroups = 0x000a;
const _extSupportedVersions = 0x002b;
const _extKeyShare = 0x0033;

bool _isGrease(int value) =>
    (value & 0x0f0f) == 0x0a0a && (value >> 8) == (value & 0xff);

({
  List<int> supportedVersions,
  List<int> supportedGroups,
  Map<int, int> keyShares,
})
_parseClientHello(Uint8List record) {
  final view = ByteData.sublistView(record);
  if (record.length < 9 ||
      record[0] != _tlsContentTypeHandshake ||
      record[5] != _tlsHandshakeClientHello) {
    throw StateError('expected a TLS ClientHello handshake record');
  }
  var offset = 9;
  offset += 2; // legacy_version
  offset += 32; // random
  offset += 1 + record[offset]; // session_id
  offset += 2 + view.getUint16(offset); // cipher_suites
  offset += 1 + record[offset]; // compression_methods

  final extensionsLength = view.getUint16(offset);
  offset += 2;
  final extensionsEnd = offset + extensionsLength;

  final supportedVersions = <int>[];
  final supportedGroups = <int>[];
  final keyShares = <int, int>{};

  while (offset + 4 <= extensionsEnd) {
    final type = view.getUint16(offset);
    final length = view.getUint16(offset + 2);
    offset += 4;
    final end = offset + length;
    switch (type) {
      case _extSupportedVersions:
        final listLength = record[offset];
        for (var i = offset + 1; i + 2 <= offset + 1 + listLength; i += 2) {
          final version = view.getUint16(i);
          if (!_isGrease(version)) supportedVersions.add(version);
        }
      case _extSupportedGroups:
        final listLength = view.getUint16(offset);
        for (var i = offset + 2; i + 2 <= offset + 2 + listLength; i += 2) {
          final group = view.getUint16(i);
          if (!_isGrease(group)) supportedGroups.add(group);
        }
      case _extKeyShare:
        final sharesLength = view.getUint16(offset);
        var i = offset + 2;
        final sharesEnd = i + sharesLength;
        while (i + 4 <= sharesEnd) {
          final group = view.getUint16(i);
          final keyLength = view.getUint16(i + 2);
          i += 4 + keyLength;
          if (!_isGrease(group)) keyShares[group] = keyLength;
        }
    }
    offset = end;
  }

  return (
    supportedVersions: supportedVersions,
    supportedGroups: supportedGroups,
    keyShares: keyShares,
  );
}

final class _ClosableClient extends http.BaseClient {
  bool closed = false;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) =>
      throw UnimplementedError();

  @override
  void close() => closed = true;
}
