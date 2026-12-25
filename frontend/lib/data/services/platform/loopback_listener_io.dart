import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:garrison/data/services/platform/loopback_listener.dart';
import 'package:garrison/utils/safe_uri.dart';

Future<LoopbackCallback?> listenForCallback({
  required String path,
  required String page,
}) async {
  try {
    // Port 0: the system picks a free one. Only this machine can reach it.
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    return _IOLoopbackCallback(server, path, page);
  } on SocketException {
    // No loopback interface, or no port left.
    return null;
  }
}

final class _IOLoopbackCallback(
  final HttpServer _server,
  final String _path,
  final String _page,
) implements LoopbackCallback {
  this {
    _requests = _server.listen(
      (request) => unawaited(_handle(request)),
      // A connection that broke before it sent a request: nothing to answer.
      onError: (Object _) {},
    );
    // Do not leave a loopback port open forever if the person abandons sign-in.
    _idleTimer = Timer(_attemptTimeout, () => unawaited(close()));
  }

  static const _attemptTimeout = Duration(minutes: 10);
  static const _responseTimeout = Duration(seconds: 10);

  final Completer<Map<String, String>?> _answer = Completer();
  Future<void>? _closing;
  StreamSubscription<HttpRequest>? _requests;
  Timer? _idleTimer;

  // Read now: a closed server no longer says which port it had.
  @override
  final int port = _server.port;

  @override
  Future<Map<String, String>?> get answer => _answer.future;

  bool _validHost(HttpRequest request) {
    final host = request.headers.value(HttpHeaders.hostHeader);
    return host == '127.0.0.1:$port' || host == '127.0.0.1';
  }

  Future<void> _handle(HttpRequest request) async {
    final response = request.response..persistentConnection = false;
    response.headers
      ..set(HttpHeaders.cacheControlHeader, 'no-store')
      ..set('x-content-type-options', 'nosniff')
      ..set('referrer-policy', 'no-referrer')
      // The page loads nothing, runs nothing, cannot be framed and submits nothing.
      ..set(
        'content-security-policy',
        "default-src 'none'; style-src 'unsafe-inline'; "
            "frame-ancestors 'none'; form-action 'none'",
      );
    final isCallback =
        !_answer.isCompleted &&
        request.method == 'GET' &&
        _validHost(request) &&
        request.uri.path == _path;
    try {
      if (!isCallback) {
        response
          ..statusCode = HttpStatus.notFound
          ..headers.contentType = ContentType.text;
        await response.close().timeout(_responseTimeout);
        return;
      }
      final query = safeQueryParameters(request.uri);
      if (query == null) {
        response
          ..statusCode = HttpStatus.badRequest
          ..headers.contentType = ContentType.text;
        await response.close().timeout(_responseTimeout);
        return;
      }
      // Taken before the page is sent: a second request meanwhile is not an answer.
      _answer.complete(query);
      response
        ..statusCode = HttpStatus.ok
        ..headers.contentType = ContentType.html
        ..add(utf8.encode(_page));
      await response.close().timeout(_responseTimeout);
    } on IOException {
      // The browser went away before it read the answer. The answer stands.
    } on TimeoutException {
      // Slow or wedged local peer: close the listener below anyway.
    }
    if (isCallback && _answer.isCompleted) await close();
  }

  @override
  Future<void> close() => _closing ??= _close();

  Future<void> _close() async {
    _idleTimer?.cancel();
    _idleTimer = null;
    if (!_answer.isCompleted) _answer.complete(null);
    await _requests?.cancel();
    // Open connections are cut: nothing more is said on this port.
    await _server.close(force: true);
  }
}
