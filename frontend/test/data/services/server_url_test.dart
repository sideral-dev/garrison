import 'package:flutter_test/flutter_test.dart';
import 'package:garrison/data/services/server_url.dart';
import 'package:garrison/domain/models/server_address.dart';
import 'package:garrison/utils/result.dart';

void main() {
  String? accepted(String text, {bool release = true}) =>
      switch (parseServerUrl(text, release: release)) {
        Ok(:final value) => value.toString(),
        Failure() => null,
      };

  ServerAddressProblem? problem(String text, {bool release = true}) =>
      switch (parseServerUrl(text, release: release)) {
        Ok() => null,
        Failure(error: InvalidServerAddress(:final problem)) => problem,
        Failure(:final error) => fail('unexpected failure $error'),
      };

  group('an address is kept as the person named it', () {
    for (final (text, url) in [
      ('https://garrison.example.com', 'https://garrison.example.com'),
      // Text without a scheme gets https.
      ('garrison.example.com', 'https://garrison.example.com'),
      ('garrison.example.com:8443', 'https://garrison.example.com:8443'),
      ('localhost:8080', 'https://localhost:8080'),
      ('192.0.2.7', 'https://192.0.2.7'),
      ('[2001:db8::1]:8443', 'https://[2001:db8::1]:8443'),
      // The scheme and the host are written in lower case; the default port goes.
      ('HTTPS://Garrison.Example.COM:443', 'https://garrison.example.com'),
      (
        'https://garrison.example.com:8443',
        'https://garrison.example.com:8443',
      ),
      ('https://[2001:db8::1]', 'https://[2001:db8::1]'),
      (
        'https://[2001:db8::1]:8443/garrison',
        'https://[2001:db8::1]:8443/garrison',
      ),
      ('https://xn--mnchen-3ya.example', 'https://xn--mnchen-3ya.example'),
      // A server behind a path prefix keeps its path, in the case it was typed.
      ('https://example.com/garrison', 'https://example.com/garrison'),
      (
        'https://example.com/Tools/garrison',
        'https://example.com/Tools/garrison',
      ),
      ('example.com/garrison', 'https://example.com/garrison'),
      // Trailing slashes are dropped.
      ('https://garrison.example.com/', 'https://garrison.example.com'),
      ('https://example.com/garrison///', 'https://example.com/garrison'),
      ('garrison.example.com/', 'https://garrison.example.com'),
      // Space around the address is not part of it.
      ('  https://garrison.example.com \n', 'https://garrison.example.com'),
    ]) {
      test('"$text"', () {
        expect(accepted(text), url);
        expect(accepted(text, release: false), url);
      });
    }
  });

  test('nothing typed is said to be empty', () {
    expect(problem(''), ServerAddressProblem.empty);
    expect(problem('  \t'), ServerAddressProblem.empty);
  });

  group('what is not the address of a server is refused', () {
    for (final text in [
      'not a url',
      'https://',
      'https:///garrison',
      '//garrison.example.com',
      'https://garrison example.com',
      r'https://garrison.example.com\garrison',
      // No other scheme.
      'ftp://garrison.example.com',
      'ftp://garrison.example.com:21',
      'wss://garrison.example.com:443/garrison',
      'garrison://auth/callback',
      'javascript:alert(1)',
      'mailto:admin@example.com',
      'http:garrison.example.com',
      // No user.
      'https://admin@garrison.example.com',
      'https://admin:secret@garrison.example.com',
      'https://@garrison.example.com',
      'admin@garrison.example.com',
      // No query and no fragment, not even empty ones.
      'https://garrison.example.com?team=a',
      'https://garrison.example.com/garrison?',
      'https://garrison.example.com#boards',
      'https://garrison.example.com/#',
      'garrison.example.com?team=a',
      // No port that cannot exist.
      'https://garrison.example.com:0',
      'https://garrison.example.com:65536',
      'https://garrison.example.com:port',
      // An IPv6 address needs its brackets, both of them.
      'https://[2001:db8::1',
      '2001:db8::1',
      // A name outside ASCII: nothing here turns it into the name the network uses.
      'https://münchen.example',
    ]) {
      test('"$text"', () {
        expect(problem(text), ServerAddressProblem.malformed);
        expect(problem(text, release: false), ServerAddressProblem.malformed);
      });
    }
  });

  group('http', () {
    const thisMachine = [
      'http://localhost:8080',
      'http://LOCALHOST',
      'http://127.0.0.1:18080',
      'http://[::1]:8080',
      // The host, as the Android emulator sees it.
      'http://10.0.2.2:18080',
      'http://localhost:8080/garrison/',
    ];

    test('10.0.2.2 over http is refused outside Android', () {
      expect(
        parseServerUrl(
          'http://10.0.2.2:8080',
          release: false,
          allowEmulatorHost: false,
        ),
        isA<Failure<Uri>>(),
      );
    });

    test('a build that is not a release accepts it for this machine', () {
      expect(
        [for (final text in thisMachine) accepted(text, release: false)],
        [
          'http://localhost:8080',
          'http://localhost',
          'http://127.0.0.1:18080',
          'http://[::1]:8080',
          'http://10.0.2.2:18080',
          'http://localhost:8080/garrison',
        ],
      );
    });

    test('a release build accepts it for nothing', () {
      for (final text in thisMachine) {
        expect(problem(text), ServerAddressProblem.notSecure, reason: text);
      }
    });

    for (final text in [
      'http://garrison.example.com',
      'http://192.168.1.20:8080',
      'http://10.0.2.3',
      'http://localhost.example.com',
      'http://127.0.0.1.example.com',
      'http://[2001:db8::1]',
    ]) {
      test('"$text" is another machine: refused in every build', () {
        expect(problem(text), ServerAddressProblem.notSecure);
        expect(problem(text, release: false), ServerAddressProblem.notSecure);
      });
    }

    test('https to this machine is accepted in every build', () {
      expect(accepted('https://localhost:8443'), 'https://localhost:8443');
      expect(accepted('https://10.0.2.2'), 'https://10.0.2.2');
    });
  });

  test('the failure does not carry what was typed', () {
    final result = parseServerUrl(
      'https://admin:secret@example.com',
      release: true,
    );

    expect(
      result,
      isA<Failure<Uri>>().having(
        (failure) => '${failure.error}',
        'text',
        'InvalidServerAddress(malformed)',
      ),
    );
  });
}
