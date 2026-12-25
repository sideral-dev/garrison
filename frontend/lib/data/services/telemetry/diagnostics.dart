import 'package:flutter/foundation.dart';
import 'package:garrison/domain/models/session_state.dart';

/// The gate of the app's diagnostics: its traces and the reports of its uncaught
/// errors.
///
/// It is open only while somebody is signed in, the server relays diagnostics, and that
/// person agreed to send them. It follows the session, so signing out, a session the
/// server ends, another server and a withdrawn agreement all close it.
///
/// Whatever holds diagnostics asks [isOpen] before it keeps or sends one, and listens:
/// when the gate closes, what was waiting is thrown away.
final class Diagnostics({
  /// Tells when the session changed.
  required final Listenable _session,

  /// Reads the session as it is now.
  required final SessionState Function() _state,
}) extends ChangeNotifier {
  this {
    _session.addListener(_follow);
    _follow();
  }

  bool _open = false;

  /// Whether diagnostics may be recorded and relayed right now.
  bool get isOpen => _open;

  void _follow() {
    final open = switch (_state()) {
      SignedIn(:final user) =>
        user.diagnostics.isAvailable && user.diagnostics.isOptedIn,
      SessionLoading() || SignedOut() || SessionUnknown() => false,
    };
    if (open == _open) return;
    _open = open;
    notifyListeners();
  }

  @override
  void dispose() {
    _session.removeListener(_follow);
    super.dispose();
  }
}
