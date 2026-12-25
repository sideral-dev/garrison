import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:garrison/data/repositories/server_repository.dart';
import 'package:garrison/data/services/api/api_client.dart';
import 'package:garrison/data/services/api/api_error.dart';
import 'package:garrison/data/services/api/api_models.g.dart' as api;
import 'package:garrison/data/services/single_sign_on.dart';
import 'package:garrison/data/services/token_store.dart';
import 'package:garrison/domain/models/auth_methods.dart';
import 'package:garrison/domain/models/session_state.dart';
import 'package:garrison/domain/models/user.dart';
import 'package:garrison/utils/result.dart';
import 'package:meta/meta.dart';

/// The session of this device with the chosen server: who is signed in, and how to
/// sign in and out.
///
/// It is the single source of truth for [state]; the router and the views listen to it.
/// It follows the server: nothing is asked while none is chosen, and when another one
/// is chosen the session starts over, with nothing remembered from the one before.
final class SessionRepository({
  required final ApiClient _api,
  required final ServerRepository _server,
  required final TokenStore _tokens,
  required final SingleSignOn _singleSignOn,

  /// How this platform receives its session: a cookie on web, a token elsewhere.
  required final api.SessionMode _mode,
}) extends ChangeNotifier {
  this {
    _api.onSessionRefused = _sessionRefused;
    _serverUrl = _server.url;
    _server.addListener(_serverChanged);
    _answers = _singleSignOn.results.listen(
      (answer) => unawaited(_finishSingleSignOn(answer)),
      onError: (Object error, StackTrace stack) => FlutterError.reportError(
        FlutterErrorDetails(exception: error, stack: stack, library: 'session'),
      ),
    );
  }

  static const _singleSignOnFailed = ApiError(
    code: api.ErrorCode.oidcFailed,
    status: 400,
  );

  SessionState _state = const SessionLoading();

  /// The server [state] is about.
  Uri? _serverUrl;
  int _epoch = 0;
  bool _disposed = false;
  AuthMethods? _methods;
  Exception? _singleSignOnError;
  StreamSubscription<SingleSignOnResult>? _answers;

  SessionState get state => _state;

  bool _isCurrent(int epoch, Uri? server) =>
      !_disposed && epoch == _epoch && server == _serverUrl;

  /// Asks the server who is signed in.
  ///
  /// Call it at startup and to retry after a failure. It does nothing while no server
  /// is chosen: there is nobody to ask. Once one is chosen the repository asks by
  /// itself.
  Future<void> restore() async {
    final server = _serverUrl;
    if (server == null || _disposed) return;
    final epoch = _epoch;
    // At startup the state is already loading: nothing to tell the listeners, who may
    // be in the middle of their first build.
    if (_state is! SessionLoading) _setState(const SessionLoading());
    try {
      final answer = await _api.send(api.ApiOperation.getMe, parse: _user);
      // The answer of a server that is no longer the chosen one says nothing.
      if (!_isCurrent(epoch, server)) return;
      switch (answer) {
        case Ok(:final value):
          _setState(SignedIn(value));
        case Failure(error: ApiError(code: api.ErrorCode.unauthenticated)):
          // A token the server no longer accepts must not stay in the keystore.
          await _tokens.clear();
          if (!_isCurrent(epoch, server)) return;
          _setState(const SignedOut());
        case Failure(:final error):
          _setState(SessionUnknown(error));
      }
    } on Exception catch (error) {
      // A bug: the app must still leave its loading state, and the error must still
      // be reported, which the uncaught-error handlers do.
      if (_isCurrent(epoch, server)) _setState(SessionUnknown(error));
      rethrow;
    }
  }

  /// Returns the sign-in methods the server offers.
  ///
  /// Asked once, then remembered.
  @useResult
  Future<Result<AuthMethods>> authMethods() async {
    if (_methods case final methods?) return Result.ok(methods);
    final server = _serverUrl;
    final epoch = _epoch;
    final result = await _api.send(
      api.ApiOperation.getAuthMethods,
      parse: (json) {
        final methods = api.AuthMethods.fromJson(json);
        return AuthMethods(
          hasPassword: methods.password.enabled,
          // Offered only where this platform can finish it.
          hasSingleSignOn: methods.oidc.enabled && _singleSignOn.isAvailable,
        );
      },
    );
    if (result case Ok(:final value) when _isCurrent(epoch, server)) {
      _methods = value;
    }
    return result;
  }

  @useResult
  Future<Result<User>> signInWithPassword({
    required String username,
    required String password,
  }) async {
    final server = _serverUrl;
    final epoch = _epoch;
    final result = await _api.send(
      api.ApiOperation.login,
      body: api.LoginRequest(
        username: username,
        password: password,
        sessionMode: _mode,
      ).toJson(),
      parse: api.Session.fromJson,
    );
    return _begin(result, server, epoch);
  }

  /// Why the last single sign-on attempt failed, until the next attempt or sign-in.
  Exception? get singleSignOnError => _singleSignOnError;

  /// Sends the person to the identity provider.
  ///
  /// Success only says the provider's page opened. Outside the web the answer comes
  /// later, if ever: then [state] changes, or [singleSignOnError] is set.
  @useResult
  Future<Result<void>> startSingleSignOn() async {
    _setSingleSignOnError(null);
    if (await _singleSignOn.start()) return const Result.ok(null);
    return const Result.failure(_singleSignOnFailed);
  }

  /// Trades the provider's answer for a session.
  Future<void> _finishSingleSignOn(SingleSignOnResult answer) async {
    // An answer to an attempt the person no longer waits for: they signed in another
    // way meanwhile.
    if (_disposed || _state is SignedIn) return;
    switch (answer) {
      case SingleSignOnRefused(:final code):
        _setSingleSignOnError(
          code == api.ErrorCode.forbidden
              ? const ApiError(code: api.ErrorCode.forbidden, status: 400)
              : _singleSignOnFailed,
        );
      case SingleSignOnCode(:final code, :final verifier):
        final server = _serverUrl;
        final epoch = _epoch;
        final result = await _api.send(
          api.ApiOperation.exchangeSession,
          body: api.SessionExchangeRequest(
            code: code,
            codeVerifier: verifier,
          ).toJson(),
          parse: api.Session.fromJson,
        );
        if (!_isCurrent(epoch, server)) return;
        if (await _begin(result, server, epoch) case Failure(:final error)) {
          if (_isCurrent(epoch, server)) _setSingleSignOnError(error);
        }
    }
  }

  /// Ends the session on the server and on this device.
  @useResult
  Future<Result<void>> signOut() async {
    final server = _serverUrl;
    final epoch = _epoch;
    final result = await _api.send(api.ApiOperation.logout, parse: (_) {});
    if (!_isCurrent(epoch, server)) return const Result.ok(null);
    // Already signed out on the server: the local session must go anyway.
    if (result case Failure(:final error) when !_isUnauthenticated(error)) {
      return Result.failure(error);
    }
    await _tokens.clear();
    if (!_isCurrent(epoch, server)) return const Result.ok(null);
    _setState(const SignedOut());
    return const Result.ok(null);
  }

  /// Says whether the app may send its diagnostics for the signed-in person, and
  /// publishes the person as the server then has them.
  @useResult
  Future<Result<User>> setDiagnosticsOptIn({required bool optIn}) async {
    final server = _serverUrl;
    final epoch = _epoch;
    final userId = switch (_state) {
      SignedIn(:final user) => user.id,
      _ => null,
    };
    final result = await _api.send(
      api.ApiOperation.updateMe,
      body: api.UpdateMeRequest(diagnosticsOptIn: optIn).toJson(),
      parse: _user,
    );
    // An answer about somebody who signed out meanwhile, or from the server before,
    // publishes nobody.
    if (result case Ok(:final value) when _isCurrent(epoch, server)) {
      if (_state case SignedIn(:final user)
          when userId != null && user.id == userId && value.id == userId) {
        _setState(SignedIn(value));
      }
    }
    return result;
  }

  /// Keeps a new session where this platform keeps it, then publishes its user.
  ///
  /// [server] is the one that was asked. When the person chose another one while it
  /// answered, its session is dropped: the token must not reach the new server.
  @useResult
  Future<Result<User>> _begin(
    Result<api.Session> result,
    Uri? server,
    int epoch,
  ) async {
    switch (result) {
      case Failure(:final error):
        return Result.failure(error);
      case Ok(value: final session):
        if (server == null || !_isCurrent(epoch, server)) {
          return const Result.failure(ApiError.network());
        }
        if (_mode == api.SessionMode.token) {
          final token = session.token;
          if (token == null) {
            return const Result.failure(ApiError.malformed(status: 200));
          }
          await _tokens.write(server, token);
          if (!_isCurrent(epoch, server)) {
            await _tokens.clear();
            return const Result.failure(ApiError.network());
          }
        }
        final user = _domainUser(session.user);
        _singleSignOnError = null;
        _setState(SignedIn(user));
        return Result.ok(user);
    }
  }

  /// The server refused the session in the middle of signed-in use.
  void _sessionRefused() {
    // [restore] and [signOut] deal with their own refusals.
    if (_disposed || _state is! SignedIn) return;
    _epoch++;
    _setState(const SignedOut());
    // Nothing waits for the keystore: the session is over either way.
    unawaited(_tokens.clear());
  }

  /// Another server, or none: what was known belongs to the one before.
  void _serverChanged() {
    if (_disposed) return;
    final server = _server.url;
    if (server == _serverUrl) return;
    _epoch++;
    _serverUrl = server;
    _methods = null;
    unawaited(_singleSignOn.cancel());
    final changed = _state is! SessionLoading || _singleSignOnError != null;
    _state = const SessionLoading();
    _singleSignOnError = null;
    if (changed) notifyListeners();
    if (server != null) unawaited(restore());
  }

  void _setState(SessionState state) {
    if (_disposed) return;
    _state = state;
    notifyListeners();
  }

  void _setSingleSignOnError(Exception? error) {
    if (_disposed || _singleSignOnError == error) return;
    _singleSignOnError = error;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _epoch++;
    _server.removeListener(_serverChanged);
    unawaited(_answers?.cancel());
    unawaited(_singleSignOn.dispose());
    super.dispose();
  }

  static bool _isUnauthenticated(Exception error) =>
      error is ApiError && error.code == api.ErrorCode.unauthenticated;

  static User _user(Object? json) => _domainUser(api.User.fromJson(json));

  static User _domainUser(api.User user) => User(
    id: user.id,
    displayName: user.displayName,
    role: switch (user.role) {
      api.Role.admin => UserRole.admin,
      api.Role.user => UserRole.user,
    },
    diagnostics: UserDiagnostics(
      isAvailable: user.diagnostics.available,
      isOptedIn: user.diagnostics.optIn,
    ),
  );
}
