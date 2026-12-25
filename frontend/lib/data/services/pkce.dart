import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';

/// A PKCE pair for single sign-on outside the web.
///
/// The [challenge] goes to `/v1/auth/oidc/start`. The [verifier] stays in memory and
/// proves, at `/v1/auth/session/exchange`, that this app started the flow.
final class const Pkce({
  required final String verifier,
  required final String challenge,
}) {
  /// [random] must be cryptographically secure outside tests.
  factory generate(Random random) {
    final bytes = List.generate(32, (_) => random.nextInt(256));
    final verifier = _base64Url(bytes);
    return Pkce(verifier: verifier, challenge: challengeOf(verifier));
  }

  /// The challenge the server compares [verifier] with (method S256).
  static String challengeOf(String verifier) =>
      _base64Url(sha256.convert(ascii.encode(verifier)).bytes);

  static String _base64Url(List<int> bytes) =>
      base64Url.encode(bytes).replaceAll('=', '');
}
