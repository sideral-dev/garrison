import 'package:garrison/data/services/platform/loopback_listener_io.dart'
    if (dart.library.js_interop) 'package:garrison/data/services/platform/loopback_listener_web.dart'
    as platform;

/// A listener of the app on the loopback interface, open for one answer of a
/// browser on this machine (RFC 8252, section 7.3).
abstract interface class LoopbackCallback {
  /// The port it listens on, chosen by the system among the free ones.
  int get port;

  /// The query of the first `GET` for the callback path, or null when the listener
  /// was closed before one came.
  ///
  /// It never fails.
  Future<Map<String, String>?> get answer;

  /// Stops listening.
  ///
  /// Completes when the port is given back, however often and by whomever it is
  /// called.
  Future<void> close();
}

/// A function that opens a [LoopbackCallback] on `127.0.0.1`.
typedef ListenForCallback = Future<LoopbackCallback?> Function({
  required String path,
  required String page,
});

/// Listens on a free port of `127.0.0.1` for one `GET` of [path], answers it with
/// [page] (HTML that needs nothing from outside) and closes.
///
/// Every other request gets a 404. Returns null when this platform cannot listen: in
/// a browser, or when the system refuses.
Future<LoopbackCallback?> listenForCallback({
  required String path,
  required String page,
}) => platform.listenForCallback(path: path, page: page);
