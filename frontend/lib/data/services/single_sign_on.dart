import 'dart:async';

import 'package:garrison/data/services/api/api_models.g.dart';
import 'package:garrison/data/services/platform/web_page.dart';

/// What the identity provider answered outside the web.
///
/// On Android, iOS and macOS answers arrive through a browser session
/// (`BrowserSessionSingleSignOn`); on Linux and Windows through the system browser
/// and a listener of the app on the loopback interface (`LoopbackSingleSignOn`).
/// Either way an answer is taken once, for the newest attempt, and only while the
/// server that attempt started at is still the chosen one: its code and its verifier
/// must not reach another server.
sealed class SingleSignOnResult {
  const new();
}

/// The provider sent a one-time code; trade it, with [verifier], for a session.
final class const SingleSignOnCode(final String code, final String verifier)
    extends SingleSignOnResult;

/// A refusal from the provider or the server.
///
/// [code] is an API error code.
final class const SingleSignOnRefused(final ErrorCode code)
    extends SingleSignOnResult;

/// A service that sends the person to the identity provider through the chosen server.
///
/// Nothing waits for the provider: the person may take minutes, or close the browser
/// and never come back, and the app has no way to tell. An answer, when one comes,
/// arrives on [results].
abstract interface class SingleSignOn {
  /// Whether single sign-on can finish on this platform.
  bool get isAvailable;

  /// Opens the provider's page.
  ///
  /// Returns false when nothing could open it, or when no server is chosen.
  Future<bool> start();

  /// The provider's answers.
  ///
  /// Implementations never emit stream errors (failures arrive as
  /// [SingleSignOnRefused]). Empty on the web, where the answer is the next page load.
  Stream<SingleSignOnResult> get results;

  /// Cancels any pending attempt without disposing the service (for example when
  /// the person chooses a different server).
  Future<void> cancel();

  /// Stops listening for answers.
  Future<void> dispose();
}

/// Web: the whole page goes to the provider and comes back to `/sign-in`, with the
/// session cookie set or with `?error=<code>`.
final class const WebSingleSignOn({
  /// Says where the chosen server is, asked at every attempt.
  required final Uri? Function() _server,
  required final WebPage _page,
  required final String _returnPath,
}) implements SingleSignOn {
  @override
  bool get isAvailable => true;

  @override
  Future<bool> start() async {
    final server = _server();
    final origin = _page.origin;
    if (server == null || origin == null) return false;
    _page.navigateTo(
      startUrl(server, {
        'sessionMode': SessionMode.cookie.wire,
        'returnTo': origin.replace(path: _returnPath).toString(),
      }),
    );
    return true;
  }

  @override
  Stream<SingleSignOnResult> get results => const Stream.empty();

  @override
  Future<void> cancel() async {}

  @override
  Future<void> dispose() async {}
}

/// The path of the address the server sends the browser to when single sign-on ends
/// outside the web: `<scheme>:/auth/callback` (default `dev.sideral.garrison:/auth/callback`)
/// for a browser session, `http://127.0.0.1:<port>/auth/callback` for a loopback listener.
const callbackPath = '/auth/callback';

/// Reads `code` or `error` from the [query] of the address the server redirected to.
SingleSignOnResult readCallback(Map<String, String> query, String verifier) {
  final code = query['code'];
  if (code != null && code.isNotEmpty) return SingleSignOnCode(code, verifier);
  return SingleSignOnRefused(
    ErrorCode.tryParse(query['error']) ?? ErrorCode.oidcFailed,
  );
}

/// The URL that begins single sign-on on [server].
Uri startUrl(Uri server, Map<String, String> query) => server.replace(
  path: '${server.path}${ApiOperation.startOidc.path}',
  queryParameters: query,
);
