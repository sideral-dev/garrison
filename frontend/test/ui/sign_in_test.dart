import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:garrison/data/services/api/api_models.g.dart';
import 'package:garrison/data/services/pkce.dart';
import 'package:garrison/ui/core/keys.dart';
import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';

import '../../testing/app_harness.dart';
import '../../testing/fake_api.dart';
import '../../testing/fakes.dart';

void main() {
  Future<void> signIn(
    WidgetTester tester, {
    String name = 'admin',
    String secret = 'garrison-dev-password',
  }) => tester.signIn(
    username: Keys.signInUsername,
    password: Keys.signInPassword,
    submit: Keys.signInSubmit,
    name: name,
    secret: secret,
  );

  testWidgets('signed-out visitors land on the sign-in screen', (tester) async {
    await pumpApp(tester, location: '/');

    expect(find.byKey(Keys.signInCard), findsOneWidget);
    expect(find.byKey(Keys.homeGreeting), findsNothing);
  });

  testWidgets('password sign-in and sign-out', (tester) async {
    final app = await pumpApp(tester);
    app.api
      ..json(ApiOperation.login, sessionJson(token: 'session-token'))
      ..on(ApiOperation.logout, (_) => http.Response('', 204));

    await signIn(tester, name: '  admin ');

    expect(tester.textOf(Keys.homeGreeting), 'Hello, admin');
    expect(tester.textOf(Keys.homeRole), 'Administrator');
    expect(find.byKey(Keys.signInCard), findsNothing);
    expect(app.tokens.token, 'session-token');
    // The username is trimmed; the password is sent as typed.
    expect(jsonDecode(app.api.requestsTo(ApiOperation.login).single.body), {
      'username': 'admin',
      'password': 'garrison-dev-password',
      'sessionMode': 'token',
    });

    await tester.tap(find.byKey(Keys.signOut));
    await tester.pumpAndSettle();

    expect(find.byKey(Keys.signInCard), findsOneWidget);
    expect(app.tokens.token, isNull);
  });

  testWidgets('a stored session opens the app signed in', (tester) async {
    await pumpApp(tester, api: FakeApi()..signedIn(aliceJson));

    expect(tester.textOf(Keys.homeGreeting), 'Hello, Alice Example');
    expect(tester.textOf(Keys.homeRole), 'Member');
  });

  testWidgets('a signed-in person is sent away from the sign-in screen', (
    tester,
  ) async {
    await pumpApp(tester, api: FakeApi()..signedIn(), location: '/sign-in');

    expect(find.byKey(Keys.homeGreeting), findsOneWidget);
    expect(find.byKey(Keys.signInCard), findsNothing);
  });

  testWidgets('a wrong password shows a translated error and no session', (
    tester,
  ) async {
    final app = await pumpApp(tester);
    app.api.problem(ApiOperation.login, 401, ErrorCode.invalidCredentials);

    await signIn(tester, secret: 'not-the-password');

    expect(
      tester.textOf(Keys.signInError),
      'The username or password is wrong.',
    );
    expect(find.byKey(Keys.homeGreeting), findsNothing);
    expect(app.tokens.token, isNull);
  });

  testWidgets('empty fields are caught before calling the API', (tester) async {
    final app = await pumpApp(tester);

    await tester.tap(find.byKey(Keys.signInSubmit));
    await tester.pump();
    expect(tester.textOf(Keys.signInError), 'Enter your username.');

    await tester.enterText(find.byKey(Keys.signInUsername), 'admin');
    await tester.tap(find.byKey(Keys.signInSubmit));
    await tester.pump();
    expect(tester.textOf(Keys.signInError), 'Enter your password.');

    expect(app.api.requestsTo(ApiOperation.login), isEmpty);
  });

  testWidgets('a validation message replaces an earlier server error', (
    tester,
  ) async {
    final app = await pumpApp(tester);
    app.api.problem(ApiOperation.login, 401, ErrorCode.invalidCredentials);
    await signIn(tester);

    await tester.enterText(find.byKey(Keys.signInPassword), '');
    await tester.tap(find.byKey(Keys.signInSubmit));
    await tester.pump();

    expect(tester.textOf(Keys.signInError), 'Enter your password.');
  });

  testWidgets(
    'the button says so while signing in, and cannot be pressed twice',
    (tester) async {
      final app = await pumpApp(tester);
      final answer = Completer<http.Response>();
      app.api.on(ApiOperation.login, (_) => answer.future);

      await tester.enterText(find.byKey(Keys.signInUsername), 'admin');
      await tester.enterText(find.byKey(Keys.signInPassword), 'secret');
      await tester.tap(find.byKey(Keys.signInSubmit));
      await tester.pump();

      final button = tester.widget<FilledButton>(find.byKey(Keys.signInSubmit));
      expect(button.onPressed, isNull);
      expect(find.text('Signing in…'), findsOneWidget);

      answer.complete(jsonResponse(sessionJson(token: 't')));
      await tester.pumpAndSettle();
      expect(find.byKey(Keys.homeGreeting), findsOneWidget);
      expect(app.api.requestsTo(ApiOperation.login), hasLength(1));
    },
  );

  testWidgets('the keyboard moves from username to password and submits', (
    tester,
  ) async {
    final app = await pumpApp(tester);
    app.api.json(ApiOperation.login, sessionJson(token: 't'));

    await tester.enterText(find.byKey(Keys.signInUsername), 'admin');
    await tester.testTextInput.receiveAction(TextInputAction.next);
    await tester.pump();
    tester.testTextInput.enterText('secret');
    await tester.testTextInput.receiveAction(TextInputAction.go);
    await tester.pumpAndSettle();

    expect(jsonDecode(app.api.requestsTo(ApiOperation.login).single.body), {
      'username': 'admin',
      'password': 'secret',
      'sessionMode': 'token',
    });
    expect(find.byKey(Keys.homeGreeting), findsOneWidget);
  });

  testWidgets('the password is hidden and neither field is corrected', (
    tester,
  ) async {
    await pumpApp(tester);

    final username = tester.widget<TextField>(find.byKey(Keys.signInUsername));
    final password = tester.widget<TextField>(find.byKey(Keys.signInPassword));
    expect(password.obscureText, isTrue);
    expect(username.autocorrect, isFalse);
    expect(password.autocorrect, isFalse);
    expect(password.enableSuggestions, isFalse);
    expect(username.autofillHints, [AutofillHints.username]);
    expect(password.autofillHints, [AutofillHints.password]);
  });

  group('single sign-on', () {
    const failed = 'Single sign-on did not complete. Try again.';

    Future<void> tapSingleSignOn(WidgetTester tester) async {
      await tester.tap(find.byKey(Keys.signInSingleSignOn));
      await tester.pumpAndSettle();
    }

    Map<String, Object?> exchangeOf(TestApp app) =>
        jsonDecode(app.api.requestsTo(ApiOperation.exchangeSession).single.body)
            as Map<String, Object?>;

    for (final platform in TargetPlatform.values) {
      testWidgets('${platform.name}: offered when the server offers it', (
        tester,
      ) async {
        debugDefaultTargetPlatformOverride = platform;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);

        await pumpApp(tester);

        expect(find.byKey(Keys.signInSubmit), findsOneWidget);
        expect(find.byKey(Keys.signInSingleSignOn), findsOneWidget);
        debugDefaultTargetPlatformOverride = null;
      });
    }

    group('Android, iOS, macOS: a browser session', () {
      for (final platform in [
        TargetPlatform.android,
        TargetPlatform.iOS,
        TargetPlatform.macOS,
      ]) {
        testWidgets(
          '${platform.name}: the session opens the server, its answer '
          'is traded for a session',
          (tester) async {
            debugDefaultTargetPlatformOverride = platform;
            addTearDown(() => debugDefaultTargetPlatformOverride = null);
            final app = await pumpApp(tester);
            app.api.json(
              ApiOperation.exchangeSession,
              sessionJson(user: aliceJson, token: 'sso-token'),
            );

            await tapSingleSignOn(tester);

            final call = app.webAuth.calls.single;
            expect(
              '${call.url}',
              startsWith('https://api.test/v1/auth/oidc/start?'),
            );
            expect(call.url.queryParameters['sessionMode'], 'token');
            // Not the loopback way of the desktop, and not the plain browser.
            expect(call.url.queryParameters, isNot(contains('loopbackPort')));
            expect(call.callbackUrlScheme, 'dev.sideral.garrison');
            expect(app.browser.opened, isEmpty);

            app.webAuth.answer(
              'dev.sideral.garrison:/auth/callback?code=one-time-code-0001',
            );
            await tester.pumpAndSettle();

            expect(tester.textOf(Keys.homeGreeting), 'Hello, Alice Example');
            expect(app.tokens.token, 'sso-token');
            expect(exchangeOf(app)['code'], 'one-time-code-0001');
            // The verifier of the challenge this session was opened with.
            expect(
              Pkce.challengeOf('${exchangeOf(app)['codeVerifier']}'),
              call.url.queryParameters['codeChallenge'],
            );
            debugDefaultTargetPlatformOverride = null;
          },
        );
      }

      testWidgets('a configured callback scheme flows from AppConfig to the '
          'browser session', (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        final app = await pumpApp(
          tester,
          authCallbackScheme: 'com.acme.garrison',
        );
        app.api.json(
          ApiOperation.exchangeSession,
          sessionJson(user: aliceJson, token: 'custom-sso-token'),
        );

        await tapSingleSignOn(tester);

        final call = app.webAuth.calls.single;
        expect(call.callbackUrlScheme, 'com.acme.garrison');

        app.webAuth.answer(
          'com.acme.garrison:/auth/callback?code=custom-scheme-code-1',
        );
        await tester.pumpAndSettle();

        expect(tester.textOf(Keys.homeGreeting), 'Hello, Alice Example');
        expect(app.tokens.token, 'custom-sso-token');
        debugDefaultTargetPlatformOverride = null;
      });

      testWidgets('a person who closed the browser sees no error and can simply '
          'try again', (tester) async {
        final app = await pumpApp(tester);
        app.api.json(
          ApiOperation.exchangeSession,
          sessionJson(user: aliceJson, token: 'sso-token'),
        );

        await tapSingleSignOn(tester);
        app.webAuth.close();
        await tester.pumpAndSettle();

        // Nothing is said, and nothing waits: the button works, and so does the
        // password form.
        expect(find.byKey(Keys.signInSingleSignOnError), findsNothing);
        expect(
          tester
              .widget<OutlinedButton>(find.byKey(Keys.signInSingleSignOn))
              .onPressed,
          isNotNull,
        );
        expect(
          tester.widget<FilledButton>(find.byKey(Keys.signInSubmit)).onPressed,
          isNotNull,
        );

        await tapSingleSignOn(tester);
        expect(app.webAuth.calls, hasLength(2));
        app.webAuth.answer(
          'dev.sideral.garrison:/auth/callback?code=second-attempt-01',
        );
        await tester.pumpAndSettle();

        expect(tester.textOf(Keys.homeGreeting), 'Hello, Alice Example');
        // The verifier of the session that answered: the second one.
        expect(
          Pkce.challengeOf('${exchangeOf(app)['codeVerifier']}'),
          app.webAuth.calls.last.url.queryParameters['codeChallenge'],
        );
      });

      testWidgets('a device with no browser for it is said under the button', (
        tester,
      ) async {
        final app = await pumpApp(tester);

        await tapSingleSignOn(tester);
        app.webAuth.fail('NO_BROWSER');
        await tester.pumpAndSettle();

        expect(tester.textOf(Keys.signInSingleSignOnError), failed);
        expect(app.api.requestsTo(ApiOperation.exchangeSession), isEmpty);
      });

      testWidgets('a code the server refuses is said under the button', (
        tester,
      ) async {
        final app = await pumpApp(tester);
        app.api.problem(
          ApiOperation.exchangeSession,
          400,
          ErrorCode.invalidCode,
        );

        await tapSingleSignOn(tester);
        app.webAuth.answer(
          'dev.sideral.garrison:/auth/callback?code=expired-code-00001',
        );
        await tester.pumpAndSettle();

        expect(find.byKey(Keys.signInSingleSignOnError), findsOneWidget);
        expect(find.byKey(Keys.homeGreeting), findsNothing);
      });

      testWidgets('a refusal is shown under the button', (tester) async {
        final app = await pumpApp(tester);

        await tapSingleSignOn(tester);
        app.webAuth.answer(
          'dev.sideral.garrison:/auth/callback?error=forbidden',
        );
        await tester.pumpAndSettle();

        expect(
          tester.textOf(Keys.signInSingleSignOnError),
          'You do not have access to this.',
        );
        expect(app.api.requestsTo(ApiOperation.exchangeSession), isEmpty);
      });

      testWidgets('an answer by the scheme the app used to have is no '
          'answer', (tester) async {
        final app = await pumpApp(tester);

        await tapSingleSignOn(tester);
        app.webAuth.answer('garrison://auth/callback?code=one-time-code-0001');
        await tester.pumpAndSettle();

        expect(tester.textOf(Keys.signInSingleSignOnError), failed);
        expect(app.api.requestsTo(ApiOperation.exchangeSession), isEmpty);
      });
    });

    group('Linux, Windows: the system browser and a listener of the app', () {
      for (final platform in [TargetPlatform.linux, TargetPlatform.windows]) {
        testWidgets('${platform.name}: the browser opens the server with the '
            'port the app listens on, the answer there is traded for a '
            'session', (tester) async {
          debugDefaultTargetPlatformOverride = platform;
          addTearDown(() => debugDefaultTargetPlatformOverride = null);
          final app = await pumpApp(tester);
          app.api.json(
            ApiOperation.exchangeSession,
            sessionJson(user: aliceJson, token: 'sso-token'),
          );

          await tapSingleSignOn(tester);

          final start = app.browser.opened.single;
          expect('$start', startsWith('https://api.test/v1/auth/oidc/start?'));
          expect(start.queryParameters['sessionMode'], 'token');
          expect(start.queryParameters['loopbackPort'], '49152');
          // No browser session of the package: that is for the other platforms.
          expect(app.webAuth.calls, isEmpty);
          // The page the browser ends on, in the app's language.
          expect(
            app.loopbacks.first.page,
            contains('You can close this window and return to garrison.'),
          );

          app.loopbacks.first.deliver({'code': 'one-time-code-0001'});
          await tester.pumpAndSettle();

          expect(tester.textOf(Keys.homeGreeting), 'Hello, Alice Example');
          expect(app.tokens.token, 'sso-token');
          expect(exchangeOf(app)['code'], 'one-time-code-0001');
          expect(
            Pkce.challengeOf('${exchangeOf(app)['codeVerifier']}'),
            start.queryParameters['codeChallenge'],
          );
          debugDefaultTargetPlatformOverride = null;
        });
      }

      testWidgets('a person who closed the browser can simply try again: the '
          'new attempt has a listener of its own', (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.linux;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        final app = await pumpApp(tester);
        app.api.json(
          ApiOperation.exchangeSession,
          sessionJson(user: aliceJson, token: 'sso-token'),
        );

        await tapSingleSignOn(tester);
        expect(find.byKey(Keys.signInSingleSignOnError), findsNothing);
        await tapSingleSignOn(tester);

        expect(
          app.browser.opened.map((url) => url.queryParameters['loopbackPort']),
          ['49152', '49153'],
        );
        expect(app.loopbacks.first.isClosed, isTrue);

        app.loopbacks[1].deliver({'code': 'second-attempt-01'});
        await tester.pumpAndSettle();

        expect(tester.textOf(Keys.homeGreeting), 'Hello, Alice Example');
        expect(
          Pkce.challengeOf('${exchangeOf(app)['codeVerifier']}'),
          app.browser.opened.last.queryParameters['codeChallenge'],
        );
        debugDefaultTargetPlatformOverride = null;
      });

      testWidgets('no browser to open is said under the button, and nothing '
          'is left listening', (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.linux;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        final app = await pumpApp(tester, browserOpens: false);

        await tapSingleSignOn(tester);

        expect(app.browser.opened, hasLength(1));
        expect(tester.textOf(Keys.signInSingleSignOnError), failed);
        expect(app.loopbacks.first.isClosed, isTrue);
        debugDefaultTargetPlatformOverride = null;
      });

      testWidgets('a refusal is shown under the button', (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.windows;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        final app = await pumpApp(tester);

        await tapSingleSignOn(tester);
        app.loopbacks.first.deliver({'error': 'forbidden'});
        await tester.pumpAndSettle();

        expect(
          tester.textOf(Keys.signInSingleSignOnError),
          'You do not have access to this.',
        );
        expect(app.api.requestsTo(ApiOperation.exchangeSession), isEmpty);
        debugDefaultTargetPlatformOverride = null;
      });

      testWidgets('the page the browser ends on is in the language the person '
          'chose', (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.linux;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        final app = await pumpApp(
          tester,
          preferences: FakePreferencesStore({'garrison.language': 'pt-PT'}),
        );

        await tapSingleSignOn(tester);

        expect(app.loopbacks.first.page, contains('<html lang="pt-PT">'));
        expect(
          app.loopbacks.first.page,
          contains('Pode fechar esta janela e voltar ao garrison.'),
        );
        debugDefaultTargetPlatformOverride = null;
      });
    });

    testWidgets('on the web the page goes to the server', (tester) async {
      final app = await pumpApp(tester, web: true);

      await tester.tap(find.byKey(Keys.signInSingleSignOn));
      await tester.pumpAndSettle();

      final start = app.page.navigations.single;
      expect(
        start.toString(),
        startsWith('https://api.test/v1/auth/oidc/start?'),
      );
      expect(start.queryParameters, {
        'sessionMode': 'cookie',
        'returnTo': 'https://app.test/sign-in',
      });
      expect(app.browser.opened, isEmpty);
      expect(find.byKey(Keys.signInSingleSignOnError), findsNothing);
    });

    testWidgets('on the web a failure comes back in the address', (
      tester,
    ) async {
      await pumpApp(tester, web: true, location: '/sign-in?error=oidc_failed');

      expect(
        tester.textOf(Keys.signInSingleSignOnError),
        'Single sign-on did not complete. Try again.',
      );
    });

    testWidgets(
      'an unknown error in the address is shown as a failed sign-on',
      (tester) async {
        await pumpApp(
          tester,
          web: true,
          location: '/sign-in?error=%3Cscript%3E',
        );

        expect(
          tester.textOf(Keys.signInSingleSignOnError),
          'Single sign-on did not complete. Try again.',
        );
        expect(find.textContaining('script'), findsNothing);
      },
    );

    testWidgets('a new attempt clears the error that came back', (
      tester,
    ) async {
      await pumpApp(tester, web: true, location: '/sign-in?error=forbidden');
      expect(find.byKey(Keys.signInSingleSignOnError), findsOneWidget);

      await tester.tap(find.byKey(Keys.signInSingleSignOn));
      await tester.pumpAndSettle();

      expect(find.byKey(Keys.signInSingleSignOnError), findsNothing);
    });
  });

  group('the sign-in screen follows the methods the server enables', () {
    for (final (:name, :password, :singleSignOn) in [
      (name: 'password only', password: true, singleSignOn: false),
      (name: 'single sign-on only', password: false, singleSignOn: true),
      (name: 'neither', password: false, singleSignOn: false),
    ]) {
      testWidgets(name, (tester) async {
        await pumpApp(
          tester,
          api: FakeApi()
            ..signedOut(password: password, singleSignOn: singleSignOn),
        );

        expect(find.byKey(Keys.signInCard), findsOneWidget);
        expect(
          find.byKey(Keys.signInUsername),
          password ? findsOneWidget : findsNothing,
        );
        expect(
          find.byKey(Keys.signInSingleSignOn),
          singleSignOn ? findsOneWidget : findsNothing,
        );
        expect(
          find.byKey(Keys.signInUnavailable),
          password || singleSignOn ? findsNothing : findsOneWidget,
        );
      });
    }
  });

  testWidgets('on the web the session is a cookie: no token is kept or sent', (
    tester,
  ) async {
    final app = await pumpApp(tester, web: true);
    app.api.json(ApiOperation.login, sessionJson());

    await signIn(tester);

    expect(find.byKey(Keys.homeGreeting), findsOneWidget);
    expect(app.tokens.token, isNull);
    expect(
      (jsonDecode(app.api.requestsTo(ApiOperation.login).single.body)
          as Map)['sessionMode'],
      'cookie',
    );
  });
}
