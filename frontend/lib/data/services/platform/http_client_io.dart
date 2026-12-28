import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

/// Creates the `dart:io` HTTP client for API calls, enforcing TLS 1.3 so Dart's
/// vendored BoringSSL negotiates its default hybrid post-quantum key exchange
/// (`X25519MLKEM768`, RFC 10024) without silently downgrading to TLS 1.2.
http.Client createApiHttpClient() {
  final context = SecurityContext(withTrustedRoots: true)
    ..minimumTlsProtocolVersion = TlsProtocolVersion.tls1_3;
  return TransportErrorClient(IOClient(HttpClient(context: context)));
}

/// An [http.BaseClient] that turns every transport failure into an
/// [http.ClientException].
///
/// Covers both connection setup and mid-stream body reads. The `dart:io` client of
/// `package:http` translates only some socket and HTTP protocol errors; a failed TLS
/// handshake or a mid-stream [SocketException] / [IOException] would otherwise pass
/// through untranslated.
final class TransportErrorClient(final http.Client _inner)
    extends http.BaseClient {
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    try {
      final response = await _inner.send(request);
      final wrapped = response.stream.transform(
        StreamTransformer<List<int>, List<int>>.fromHandlers(
          handleError: (error, stack, sink) {
            if (error is IOException) {
              sink.addError(
                http.ClientException('The connection failed', request.url),
                stack,
              );
            } else {
              sink.addError(error, stack);
            }
          },
        ),
      );
      return http.StreamedResponse(
        wrapped,
        response.statusCode,
        contentLength: response.contentLength,
        request: response.request,
        headers: response.headers,
        isRedirect: response.isRedirect,
        persistentConnection: response.persistentConnection,
        reasonPhrase: response.reasonPhrase,
      );
    } on IOException catch (_, stack) {
      Error.throwWithStackTrace(
        http.ClientException('The connection failed', request.url),
        stack,
      );
    }
  }

  @override
  void close() => _inner.close();
}
