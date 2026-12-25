import 'package:flutter_test/flutter_test.dart';
import 'package:garrison/data/services/api/api_models.g.dart';
import 'package:garrison/data/services/single_sign_on.dart';

import '../../../testing/fakes.dart';

void main() {
  Uri? server;

  setUp(() => server = Uri.parse('https://api.test/base'));

  group('web', () {
    test(
      'the page goes to the server with the address to come back to',
      () async {
        final page = FakeWebPage(pageOrigin: Uri.parse('https://app.test'));
        final signOn = WebSingleSignOn(
          server: () => server,
          page: page,
          returnPath: '/sign-in',
        );

        expect(await signOn.start(), isTrue);
        expect(signOn.isAvailable, isTrue);
        expect(await signOn.results.isEmpty, isTrue);
        await signOn.dispose();

        final url = page.navigations.single;
        expect(url.origin, 'https://api.test');
        expect(url.path, '/base/v1/auth/oidc/start');
        expect(url.queryParameters, {
          'sessionMode': 'cookie',
          'returnTo': 'https://app.test/sign-in',
        });
      },
    );

    test('without a page there is nowhere to go', () async {
      final page = FakeWebPage();
      final signOn = WebSingleSignOn(
        server: () => server,
        page: page,
        returnPath: '/sign-in',
      );

      expect(await signOn.start(), isFalse);
      expect(page.navigations, isEmpty);
    });

    test('the server is asked at every attempt; without one the page '
        'stays', () async {
      final page = FakeWebPage(pageOrigin: Uri.parse('https://app.test'));
      final signOn = WebSingleSignOn(
        server: () => server,
        page: page,
        returnPath: '/sign-in',
      );

      server = null;
      expect(await signOn.start(), isFalse);
      expect(page.navigations, isEmpty);

      server = Uri.parse('https://other.test');
      expect(await signOn.start(), isTrue);
      expect(page.navigations.single.origin, 'https://other.test');
    });
  });

  group('the answer of the server outside the web', () {
    test('a code comes with the verifier of its attempt', () {
      expect(
        readCallback({'code': 'one-time-code', 'state': 's'}, 'the-verifier'),
        isA<SingleSignOnCode>()
            .having((answer) => answer.code, 'code', 'one-time-code')
            .having((answer) => answer.verifier, 'verifier', 'the-verifier'),
      );
    });

    test('an error is a refusal with its code', () {
      expect(
        readCallback({'error': 'forbidden'}, 'v'),
        isA<SingleSignOnRefused>().having(
          (r) => r.code,
          'code',
          ErrorCode.forbidden,
        ),
      );
    });

    test('an unknown error text becomes oidc_failed', () {
      expect(
        readCallback({'error': 'arbitrary_untrusted_text'}, 'v'),
        isA<SingleSignOnRefused>().having(
          (r) => r.code,
          'code',
          ErrorCode.oidcFailed,
        ),
      );
    });

    test('neither, or an empty code, is a failed attempt', () {
      for (final query in [
        <String, String>{},
        {'code': ''},
        {'state': 's'},
      ]) {
        expect(
          readCallback(query, 'v'),
          isA<SingleSignOnRefused>().having(
            (r) => r.code,
            'code',
            ErrorCode.oidcFailed,
          ),
        );
      }
    });

    test('a code wins over an error sent with it', () {
      expect(
        readCallback({'code': 'c', 'error': 'forbidden'}, 'v'),
        isA<SingleSignOnCode>(),
      );
    });

    test('the server ends at /auth/callback, on every platform', () {
      expect(callbackPath, '/auth/callback');
    });
  });
}
