import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:garrison/data/services/pkce.dart';

void main() {
  test('the challenge is the base64url SHA-256 of the verifier', () {
    final pkce = Pkce.generate(Random(1));

    // The shapes the API contract asks for.
    expect(pkce.verifier, matches(RegExp(r'^[A-Za-z0-9_-]{43}$')));
    expect(pkce.challenge, matches(RegExp(r'^[A-Za-z0-9_-]{43}$')));
    expect(
      pkce.challenge,
      base64Url
          .encode(sha256.convert(ascii.encode(pkce.verifier)).bytes)
          .replaceAll('=', ''),
    );
  });

  test('RFC 7636 appendix B', () {
    // The verifier of the RFC's example is the base64url of these 32 bytes.
    const bytes = [
      116,
      24,
      223,
      180,
      151,
      153,
      224,
      37,
      79,
      250,
      96,
      125,
      216,
      173,
      187,
      186, //
      22, 212, 37, 77, 105, 214, 191, 240, 91, 88, 5, 88, 83, 132, 141, 121,
    ];
    final pkce = Pkce.generate(_Scripted(bytes));

    expect(pkce.verifier, 'dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk');
    expect(pkce.challenge, 'E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM');
  });

  test('every pair is different', () {
    final random = Random.secure();
    expect(
      Pkce.generate(random).verifier,
      isNot(Pkce.generate(random).verifier),
    );
  });
}

/// A [Random] that returns the given bytes in order.
final class _Scripted(final List<int> _bytes) implements Random {
  int _next = 0;

  @override
  int nextInt(int max) => _bytes[_next++];

  @override
  bool nextBool() => throw UnimplementedError();

  @override
  double nextDouble() => throw UnimplementedError();
}
