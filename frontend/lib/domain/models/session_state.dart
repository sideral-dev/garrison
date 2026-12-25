import 'package:garrison/domain/models/user.dart';
import 'package:meta/meta.dart';

/// Whether somebody is signed in on this device.
@immutable
sealed class SessionState {
  const new();
}

/// The app has not asked the server yet.
final class const SessionLoading() extends SessionState;

/// Nobody is signed in.
final class const SignedOut() extends SessionState;

final class const SignedIn(final User user) extends SessionState {
  @override
  bool operator ==(Object other) => other is SignedIn && other.user == user;

  @override
  int get hashCode => Object.hash(SignedIn, user);
}

/// The server could not say: it was unreachable or failed.
final class const SessionUnknown(final Exception error) extends SessionState {
  @override
  bool operator ==(Object other) =>
      other is SessionUnknown && other.error == error;

  @override
  int get hashCode => Object.hash(SessionUnknown, error);
}
