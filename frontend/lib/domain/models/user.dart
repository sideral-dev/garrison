import 'package:meta/meta.dart';

/// What a user may do.
enum UserRole { admin, user }

/// Whether the app may send its diagnostics: its traces and the reports of its
/// uncaught errors.
@immutable
final class const UserDiagnostics({
  /// Whether the server relays diagnostics at all.
  required final bool isAvailable,

  /// Whether the person agreed to send diagnostics.
  ///
  /// False until they say otherwise.
  required final bool isOptedIn,
}) {
  @override
  bool operator ==(Object other) =>
      other is UserDiagnostics &&
      other.isAvailable == isAvailable &&
      other.isOptedIn == isOptedIn;

  @override
  int get hashCode => Object.hash(isAvailable, isOptedIn);
}

/// The signed-in person, as the app shows them.
@immutable
final class const User({
  required final String id,
  required final String displayName,
  required final UserRole role,
  required final UserDiagnostics diagnostics,
}) {
  @override
  bool operator ==(Object other) =>
      other is User &&
      other.id == id &&
      other.displayName == displayName &&
      other.role == role &&
      other.diagnostics == diagnostics;

  @override
  int get hashCode => Object.hash(id, displayName, role, diagnostics);
}
