import 'package:flutter/foundation.dart';
import 'package:garrison/data/repositories/server_repository.dart';
import 'package:garrison/data/repositories/session_repository.dart';
import 'package:garrison/data/services/api/api_error.dart';
import 'package:garrison/domain/models/auth_methods.dart';
import 'package:garrison/domain/models/user.dart';
import 'package:garrison/utils/command.dart';
import 'package:garrison/utils/result.dart';

/// A field of the password form that was left empty.
enum MissingField { username, password }

/// State and actions of the sign-in screen.
///
/// On the web, `returnedError` is the error code a failed single sign-on came back
/// with (`?error=<code>`).
final class SignInViewModel({
  required final SessionRepository _session,
  required final ServerRepository _server,
  String? returnedError,
}) extends ChangeNotifier {
  this {
    for (final command in _commands) {
      command.addListener(notifyListeners);
    }
    // Outside the web the provider's answer arrives through the session, later.
    _session.addListener(notifyListeners);
  }

  /// Asks the server which sign-in methods it offers.
  late final Command0<AuthMethods> loadMethods = Command0(_session.authMethods);

  late final Command1<User, ({String username, String password})>
  _passwordSignIn = Command1(
    (credentials) => _session.signInWithPassword(
      username: credentials.username,
      password: credentials.password,
    ),
  );

  /// Sends the person to the identity provider.
  ///
  /// It is done once the provider's page is open: nothing waits for the person to
  /// come back.
  late final Command0<void> singleSignOn = Command0(() {
    _returnedError = null;
    return _session.startSingleSignOn();
  });

  /// Forgets the server, which ends what is left of a session with it.
  ///
  /// The router then shows the server screen.
  late final Command0<void> changeServer = Command0(() async {
    await _server.forget();
    return const Result.ok(null);
  });

  late final List<Command<Object?>> _commands = [
    loadMethods,
    _passwordSignIn,
    singleSignOn,
    changeServer,
  ];

  Exception? _returnedError = returnedError == null
      ? null
      : ApiError(
          code: ErrorCode.tryParse(returnedError) ?? ErrorCode.oidcFailed,
          status: 400,
        );
  MissingField? _missing;

  /// The methods the server offers, once [loadMethods] succeeded.
  AuthMethods? get methods => switch (loadMethods.result) {
    Ok(:final value) => value,
    _ => null,
  };

  /// The server the person signs in to (host, plus non-default port and path prefix).
  String? get serverHost {
    final url = _server.url;
    if (url == null) return null;
    final defaultPort = url.scheme == 'https' ? 443 : 80;
    final host = url.host.contains(':') ? '[${url.host}]' : url.host;
    final port = url.hasPort && url.port != defaultPort ? ':${url.port}' : '';
    final path = url.path == '/' ? '' : url.path;
    return '$host$port$path';
  }

  /// Whether the person may choose another server: everywhere but the web.
  bool get canChangeServer => _server.canChoose;

  /// The required field the last [submitPassword] found empty.
  MissingField? get missing => _missing;

  /// Whether a password sign-in request is currently in flight.
  bool get isSigningIn => _passwordSignIn.isRunning;

  /// Why the last password sign-in failed.
  Exception? get passwordError => _passwordSignIn.error;

  /// Why single sign-on failed, in this run or before the page came back.
  Exception? get singleSignOnError =>
      singleSignOn.error ?? _session.singleSignOnError ?? _returnedError;

  /// Checks the form, then signs in.
  ///
  /// An empty field never reaches the server.
  Future<void> submitPassword({
    required String username,
    required String password,
  }) async {
    if (isSigningIn) return;
    final trimmed = username.trim();
    _missing = trimmed.isEmpty
        ? MissingField.username
        : password.isEmpty
        ? MissingField.password
        : null;
    if (_missing != null) {
      _passwordSignIn.clearResult();
      return;
    }
    await _passwordSignIn.execute((username: trimmed, password: password));
  }

  @override
  void dispose() {
    _session.removeListener(notifyListeners);
    for (final command in _commands) {
      command.dispose();
    }
    super.dispose();
  }
}
