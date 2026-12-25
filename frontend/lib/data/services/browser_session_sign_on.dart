import 'dart:async';
import 'dart:math';

import 'package:flutter/services.dart';
import 'package:flutter_web_auth_2/flutter_web_auth_2.dart';
import 'package:garrison/data/services/api/api_models.g.dart';
import 'package:garrison/data/services/pkce.dart';
import 'package:garrison/data/services/single_sign_on.dart';
import 'package:garrison/utils/safe_uri.dart';

/// Android, iOS and macOS: the provider's page opens in a browser session that hands
/// the answer back to the app that opened it, and to no other.
///
/// The only file that uses `flutter_web_auth_2`. What the package does there:
/// - Android: an Auth Tab when the browser has them, which returns the answer to the
///   calling activity. Otherwise a Custom Tab, whose answer arrives through the
///   configured callback scheme (the package's callback activity in the manifest);
/// - iOS, macOS: `ASWebAuthenticationSession`.
/// The page is always shown by the system's browser, never by a view inside the app.
///
/// Nothing waits for the person: [start] says the attempt began, and its end arrives
/// on [results]. A person who closes the browser ends the attempt, and nothing is
/// said. Only the newest attempt can be answered, once, and only while the server it
/// was started at is still the chosen one.
final class BrowserSessionSingleSignOn({
  /// Says where the chosen server is, asked at every attempt and at every answer.
  required final Uri? Function() _server,

  /// Custom URI scheme for the callback (RFC 8252, section 7.1).
  ///
  /// The server redirects to `<scheme>:/auth/callback`.
  final String _scheme = defaultScheme,
  Random? random,
}) implements SingleSignOn {
  /// Default reverse-domain scheme when none is passed.
  static const defaultScheme = 'dev.sideral.garrison';

  /// What the package's platform code says when the person closed the browser.
  static const _closedByThePerson = 'CANCELED';

  static const _options = FlutterWebAuth2Options(
    // Linux and Windows do not come here. Should they ever, the package would open
    // a web view inside the app by default: never.
    useWebview: false,
    // Android: an Auth Tab where the browser has one. The answer then returns to
    // this app's activity, not to whoever claims the scheme.
    preferAuthTabs: true,
    // The browser's own session with the provider is used: somebody who is signed
    // in there is not asked again. That is what single sign-on means.
    preferEphemeral: false,
    // Android: coming back to the app without an answer ends the attempt.
    cancelOnResume: true,
  );

  final Random _random = random ?? Random.secure();
  final StreamController<SingleSignOnResult> _results =
      StreamController.broadcast();

  /// The number of the newest attempt.
  ///
  /// An answer for another one is dropped.
  int _attempt = 0;

  @override
  bool get isAvailable => true;

  @override
  Future<bool> start() async {
    final server = _server();
    if (server == null || _results.isClosed) return false;
    final pkce = Pkce.generate(_random);
    final attempt = ++_attempt;
    // The session lasts as long as the person takes: nobody waits for it here.
    unawaited(_run(attempt, server, pkce));
    return true;
  }

  Future<void> _run(int attempt, Uri server, Pkce pkce) async {
    SingleSignOnResult result;
    try {
      final answer = await FlutterWebAuth2.authenticate(
        url: startUrl(server, {
          'sessionMode': SessionMode.token.wire,
          'codeChallenge': pkce.challenge,
        }).toString(),
        callbackUrlScheme: _scheme,
        options: _options,
      );
      result = _read(answer, pkce.verifier);
    } on PlatformException catch (error) {
      if (error.code == _closedByThePerson) return;
      // No browser, a browser that refused, a session the system ended.
      result = const SingleSignOnRefused(ErrorCode.oidcFailed);
    } on MissingPluginException {
      // A platform without the plugin: nothing opened.
      result = const SingleSignOnRefused(ErrorCode.oidcFailed);
    }
    if (attempt != _attempt || _results.isClosed) return;
    // The person chose another server meanwhile: the answer is not for that one.
    if (_server() != server) return;
    _results.add(result);
  }

  /// Reads the address the browser session ended at.
  ///
  /// Only `<scheme>:/auth/callback` carries an answer.
  SingleSignOnResult _read(String answer, String verifier) {
    final link = Uri.tryParse(answer);
    if (link == null ||
        link.scheme != _scheme ||
        link.hasAuthority ||
        link.path != callbackPath) {
      return const SingleSignOnRefused(ErrorCode.oidcFailed);
    }
    final query = safeQueryParameters(link);
    if (query == null) {
      return const SingleSignOnRefused(ErrorCode.oidcFailed);
    }
    return readCallback(query, verifier);
  }

  @override
  Stream<SingleSignOnResult> get results => _results.stream;

  @override
  Future<void> cancel() async {
    _attempt++;
  }

  @override
  Future<void> dispose() async {
    // An attempt that is still open ends unheard.
    _attempt++;
    await _results.close();
  }
}
