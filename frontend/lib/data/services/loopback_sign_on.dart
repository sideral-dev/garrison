import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:garrison/data/services/api/api_models.g.dart';
import 'package:garrison/data/services/pkce.dart';
import 'package:garrison/data/services/platform/loopback_listener.dart';
import 'package:garrison/data/services/platform/system_browser.dart';
import 'package:garrison/data/services/single_sign_on.dart';

/// What the browser shows when it has handed the answer to the app.
typedef ReturnPage = ({String languageTag, String title, String message});

/// Linux and Windows: the provider's page opens in the system browser, and the server
/// sends the browser back to a listener of the app on the loopback interface,
/// `http://127.0.0.1:<port>/auth/callback` (RFC 8252, section 7.3).
///
/// Each attempt gets a listener of its own on a free port, which the server is told
/// as `loopbackPort`. The listener answers one `GET /auth/callback` with a short page
/// that says the window can be closed, and closes. It also closes when a newer
/// attempt starts and on [dispose]. Only the newest attempt can be answered, once,
/// and only while the server it was started at is still the chosen one.
final class LoopbackSingleSignOn({
  /// Says where the chosen server is, asked at every attempt and at every answer.
  required final Uri? Function() _server,
  required final SystemBrowser _browser,

  /// The texts of the page the browser ends on, in the app's language now.
  required final ReturnPage Function() _page,
  final ListenForCallback _listen = listenForCallback,
  Random? random,
}) implements SingleSignOn {
  final Random _random = random ?? Random.secure();
  final StreamController<SingleSignOnResult> _results =
      StreamController.broadcast();

  /// The listener of the attempt that waits for its answer.
  LoopbackCallback? _listener;
  int _attempt = 0;

  @override
  bool get isAvailable => true;

  @override
  Future<bool> start() async {
    final server = _server();
    if (server == null || _results.isClosed) return false;
    final attempt = ++_attempt;
    // A newer attempt ends the one before: its port is given back.
    await _close();
    final listener = await _listen(path: callbackPath, page: pageHtml(_page()));
    if (listener == null) return false;
    // Another attempt began while this one opened its port, or cancel/dispose ran:
    // this one is not the newest.
    if (attempt != _attempt || _results.isClosed) {
      await listener.close();
      return false;
    }
    _listener = listener;
    final pkce = Pkce.generate(_random);
    // The listener is open before the browser is: a fast answer is not missed.
    unawaited(_wait(attempt, listener, server, pkce.verifier));
    final opened = await _browser.open(
      startUrl(server, {
        'sessionMode': SessionMode.token.wire,
        'codeChallenge': pkce.challenge,
        'loopbackPort': '${listener.port}',
      }),
    );
    if (!opened && attempt == _attempt && identical(_listener, listener)) {
      await _close();
    }
    return opened;
  }

  Future<void> _wait(
    int attempt,
    LoopbackCallback listener,
    Uri server,
    String verifier,
  ) async {
    final query = await listener.answer;
    // Closed without an answer, or no longer the newest attempt.
    if (query == null ||
        attempt != _attempt ||
        !identical(_listener, listener)) {
      return;
    }
    _listener = null;
    // The person chose another server meanwhile: the answer is not for that one.
    if (_server() != server || _results.isClosed) return;
    _results.add(readCallback(query, verifier));
  }

  Future<void> _close() async {
    final listener = _listener;
    _listener = null;
    await listener?.close();
  }

  @override
  Stream<SingleSignOnResult> get results => _results.stream;

  @override
  Future<void> cancel() {
    _attempt++;
    return _close();
  }

  @override
  Future<void> dispose() async {
    _attempt++;
    await _close();
    await _results.close();
  }

  /// The page as HTML that needs nothing from outside: no script, no image, no font,
  /// and no colour of its own, so it follows the browser's light or dark scheme.
  static String pageHtml(ReturnPage page) {
    const escape = HtmlEscape();
    final title = escape.convert(page.title);
    return '<!DOCTYPE html>\n'
        '<html lang="${escape.convert(page.languageTag)}">\n'
        '<head>\n'
        '<meta charset="utf-8">\n'
        '<meta name="viewport" content="width=device-width, initial-scale=1">\n'
        '<meta name="color-scheme" content="light dark">\n'
        '<title>$title</title>\n'
        '<style>body{font-family:system-ui,sans-serif;margin:0;'
        'min-height:100vh;'
        'display:flex;align-items:center;justify-content:center}'
        'main{padding:2rem;max-width:28rem;text-align:center}'
        'h1{font-size:1.25rem}</style>\n'
        '</head>\n'
        '<body><main><h1>$title</h1>'
        '<p>${escape.convert(page.message)}</p></main></body>\n'
        '</html>\n';
  }
}
