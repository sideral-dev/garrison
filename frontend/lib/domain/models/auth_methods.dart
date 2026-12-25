import 'package:meta/meta.dart';

/// The sign-in methods the server offers.
@immutable
final class const AuthMethods({
  /// Whether username-and-password sign-in is enabled.
  required final bool hasPassword,

  /// Whether single sign-on is enabled and available on this platform.
  required final bool hasSingleSignOn,
}) {
  @override
  bool operator ==(Object other) =>
      other is AuthMethods &&
      other.hasPassword == hasPassword &&
      other.hasSingleSignOn == hasSingleSignOn;

  @override
  int get hashCode => Object.hash(AuthMethods, hasPassword, hasSingleSignOn);
}
