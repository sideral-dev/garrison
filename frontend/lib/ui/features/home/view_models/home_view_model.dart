import 'package:flutter/foundation.dart';
import 'package:garrison/data/repositories/session_repository.dart';
import 'package:garrison/domain/models/session_state.dart';
import 'package:garrison/domain/models/user.dart';
import 'package:garrison/utils/command.dart';

/// State and actions of the home screen.
final class HomeViewModel({required final SessionRepository _session})
    extends ChangeNotifier {
  this {
    _session.addListener(notifyListeners);
    signOut.addListener(notifyListeners);
  }

  /// Ends the session.
  ///
  /// The router then shows the sign-in screen.
  late final Command0<void> signOut = Command0(_session.signOut);

  /// The signed-in person, or null in the moment after signing out.
  User? get user => switch (_session.state) {
    SignedIn(:final user) => user,
    _ => null,
  };

  @override
  void dispose() {
    _session.removeListener(notifyListeners);
    signOut.dispose();
    super.dispose();
  }
}
