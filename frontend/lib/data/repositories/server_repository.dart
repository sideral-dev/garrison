import 'package:flutter/foundation.dart';
import 'package:garrison/data/services/api/api_client.dart';
import 'package:garrison/data/services/api/api_models.g.dart' as api;
import 'package:garrison/data/services/server_store.dart';
import 'package:garrison/data/services/server_url.dart';
import 'package:garrison/data/services/token_store.dart';
import 'package:garrison/domain/models/server_address.dart';
import 'package:garrison/domain/models/server_state.dart';
import 'package:garrison/utils/result.dart';
import 'package:meta/meta.dart';

/// Which garrison server this app talks to.
///
/// It is the single source of truth for [state]: the API client and single sign-on
/// ask it for the address at every call, and the router and the session listen to it.
/// It is the only reader and writer of the stored choice.
///
/// On the web the server is the one the page came from, from the start and for good.
/// Everywhere else the person chooses it, and may choose another.
final class ServerRepository({
  required final ApiClient _api,
  required final ServerStore _store,
  required final TokenStore _tokens,

  /// Web: the server the app talks to.
  ///
  /// Null on every other platform.
  final Uri? _fixed,

  /// The server of a build made for one (`API_URL`): chosen at the start unless the
  /// person chose another.
  final Uri? _preset,

  /// Whether this is a release build, which accepts no `http` address.
  required final bool _release,
}) extends ChangeNotifier {
  this {
    _api.chosenServer = () => url;
  }

  ServerState _state = switch (_fixed) {
    final url? => ServerChosen(url),
    null => const ServerLoading(),
  };
  int _generation = 0;
  bool _disposed = false;

  ServerState get state => _state;

  /// The address of the chosen server, or null while there is none.
  Uri? get url => switch (_state) {
    ServerChosen(:final url) => url,
    ServerLoading() || NoServer() => null,
  };

  /// Whether the person chooses the server on this platform: everywhere but the web.
  bool get canChoose => _fixed == null;

  /// Reads the stored choice.
  ///
  /// Call it once at startup.
  Future<void> load() async {
    if (_state is! ServerLoading || _disposed) return;
    final generation = ++_generation;
    var server = _preset;
    try {
      // An address this build would not accept, such as an `http` one stored by a
      // debug build, is not used.
      if (await _store.read() case final stored?) {
        if (parseServerUrl(stored, release: _release) case Ok(:final value)) {
          server = value;
        }
      }
    } finally {
      // Whatever the store did, the app leaves its loading state unless superseded.
      if (!_disposed && generation == _generation) {
        _setState(server == null ? const NoServer() : ServerChosen(server));
      }
    }
  }

  /// Chooses the server at [address], as the person typed it, when its form is right
  /// and a garrison server answers there.
  ///
  /// The failure is an [InvalidServerAddress] or [NoServerAnswers]. A session with
  /// the server chosen before ends on this device: its token is deleted.
  @useResult
  Future<Result<Uri>> choose(String address) async {
    // Web: the app talks to where it came from, whatever anybody asks.
    if (!canChoose || _disposed) return const Result.failure(NoServerAnswers());
    final Uri server;
    switch (parseServerUrl(address, release: _release)) {
      case Failure(:final error):
        return Result.failure(error);
      case Ok(:final value):
        server = value;
    }
    final generation = ++_generation;
    final answer = await _api.send(
      api.ApiOperation.getAuthMethods,
      parse: api.AuthMethods.fromJson,
      server: server,
    );
    if (_disposed || generation != _generation) {
      return const Result.failure(NoServerAnswers());
    }
    // Whatever went wrong, the person can only do one thing about it: check the
    // address. Nothing answered, something else answered, or a garrison that is not
    // well: none of them is a server to sign in to.
    if (answer is Failure) return const Result.failure(NoServerAnswers());
    await _tokens.clear();
    if (_disposed || generation != _generation) {
      return const Result.failure(NoServerAnswers());
    }
    await _store.write(server);
    if (_disposed || generation != _generation) {
      return const Result.failure(NoServerAnswers());
    }
    _setState(ServerChosen(server));
    return Result.ok(server);
  }

  /// Forgets the chosen server, so that the person names one again.
  ///
  /// A session with it ends on this device: its token is deleted.
  Future<void> forget() async {
    if (!canChoose || _disposed) return;
    final generation = ++_generation;
    // Before anybody hears of the change: the token must never reach another server.
    await _tokens.clear();
    if (_disposed || generation != _generation) return;
    await _store.clear();
    if (_disposed || generation != _generation) return;
    _setState(const NoServer());
  }

  void _setState(ServerState state) {
    if (_disposed) return;
    _state = state;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _generation++;
    super.dispose();
  }
}
