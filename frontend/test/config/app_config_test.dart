import 'package:flutter_test/flutter_test.dart';
import 'package:garrison/config/app_config.dart';

void main() {
  AppConfig parse({
    String apiUrl = '',
    String version = '',
    String authCallbackScheme = '',
    bool release = false,
    bool web = false,
    bool? allowEmulatorHost,
  }) => AppConfig.parse(
    apiUrl: apiUrl,
    version: version,
    authCallbackScheme: authCallbackScheme,
    release: release,
    web: web,
    allowEmulatorHost: allowEmulatorHost,
  );

  test('without settings no server is compiled in, in any build', () {
    for (final release in [false, true]) {
      for (final web in [false, true]) {
        expect(parse(release: release, web: web).apiUrl, isNull);
      }
    }
  });

  test('the test build reads the environment without failing', () {
    final config = AppConfig.fromEnvironment();
    expect(config.apiUrl, isNull);
    expect(config.version, 'dev');
    expect(config.authCallbackScheme, AppConfig.defaultAuthCallbackScheme);
  });

  test('a build can be made for one server', () {
    for (final release in [false, true]) {
      expect(
        parse(apiUrl: 'https://api.example.com', release: release).apiUrl,
        Uri.parse('https://api.example.com'),
      );
    }
  });

  group('web', () {
    test('a release build that is given a server does not start: it talks to '
        'the origin it is loaded from', () {
      for (final url in ['https://api.example.com', 'http://localhost:8080']) {
        expect(
          () => parse(apiUrl: url, release: true, web: true),
          throwsFormatException,
        );
      }
    });

    test('a build that is not a release may be given one, for development and '
        'the end-to-end tests', () {
      expect(
        parse(apiUrl: 'http://localhost:18080', web: true).apiUrl,
        Uri.parse('http://localhost:18080'),
      );
    });

    test('the version of a release build is read as elsewhere', () {
      expect(
        parse(version: '1.2.3', release: true, web: true).version,
        '1.2.3',
      );
    });
  });

  test('http follows the same policy as parseServerUrl', () {
    for (final url in [
      'http://api.example.com',
      'http://10.0.2.2:8080',
      'http://localhost.example.com',
      'http://localhost:18080',
      'http://127.0.0.1:8080',
      'http://[::1]:8080',
    ]) {
      expect(() => parse(apiUrl: url, release: true), throwsFormatException);
    }
    expect(
      parse(apiUrl: 'https://api.example.com', release: true).apiUrl,
      Uri.parse('https://api.example.com'),
    );

    // Non-release builds allow loopback and (on Android) 10.0.2.2 only.
    for (final url in [
      'http://localhost:18080',
      'http://127.0.0.1:8080',
      'http://[::1]:8080',
    ]) {
      expect(parse(apiUrl: url).apiUrl, Uri.parse(url));
    }
    expect(
      parse(apiUrl: 'http://10.0.2.2:8080', allowEmulatorHost: true).apiUrl,
      Uri.parse('http://10.0.2.2:8080'),
    );
    expect(
      () => parse(apiUrl: 'http://10.0.2.2:8080', allowEmulatorHost: false),
      throwsFormatException,
    );
    expect(
      () => parse(apiUrl: 'http://api.example.com'),
      throwsFormatException,
    );
  });

  test('the version names the build, and a build without one is "dev"', () {
    expect(parse(version: '1.2.3+4').version, '1.2.3+4');
    expect(parse().version, 'dev');
  });

  test('trailing slashes are removed', () {
    expect(
      parse(apiUrl: 'https://api.example.com/base//').apiUrl.toString(),
      'https://api.example.com/base',
    );
  });

  for (final bad in [
    'not a url',
    'ftp://example.com',
    'example.com',
    'https://',
    'https://api.example.com?x=1',
    'https://api.example.com#top',
    'https://user:pass@api.example.com',
    'https://api.example.com:0',
    'https://api.example.com:70000',
    'https://api.example.com\\evil',
    'javascript:alert(1)',
  ]) {
    test('"$bad" is refused', () {
      expect(() => parse(apiUrl: bad), throwsFormatException);
    });
  }

  group('auth callback scheme', () {
    test('defaults to dev.sideral.garrison when unset', () {
      expect(parse().authCallbackScheme, 'dev.sideral.garrison');
    });

    test('accepts valid lowercase reverse-domain schemes', () {
      for (final scheme in [
        'dev.sideral.garrison',
        'com.acme.garrison',
        'io.github.alice.garrison-app',
      ]) {
        expect(parse(authCallbackScheme: scheme).authCallbackScheme, scheme);
      }
    });

    for (final bad in [
      'garrison',
      'http',
      'https',
      'javascript',
      'Com.Acme.Garrison',
      'dev.sideral.garrison:',
      'dev.sideral.garrison/x',
      'dev..garrison',
      'dev.sideral.',
      '1.sideral.garrison',
      'a.${'b' * 252}',
    ]) {
      test('refuses "$bad"', () {
        expect(() => parse(authCallbackScheme: bad), throwsFormatException);
      });
    }
  });
}
