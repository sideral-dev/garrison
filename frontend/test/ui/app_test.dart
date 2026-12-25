import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:garrison/data/services/api/api_models.g.dart';
import 'package:garrison/domain/models/app_language.dart';
import 'package:garrison/ui/core/keys.dart';
import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';

import '../../testing/app_harness.dart';
import '../../testing/fake_api.dart';
import '../../testing/fakes.dart';

void main() {
  Brightness brightnessOf(WidgetTester tester) =>
      Theme.of(tester.element(find.byType(Scaffold).first)).brightness;

  group('startup', () {
    testWidgets('a spinner shows until the server says who is signed in', (
      tester,
    ) async {
      final answer = Completer<http.Response>();
      final api = FakeApi()..on(ApiOperation.getMe, (_) => answer.future);

      await pumpApp(tester, api: api, settle: false);
      await tester.pump();

      expect(find.byKey(Keys.loading), findsOneWidget);
      expect(find.byKey(Keys.signInCard), findsNothing);

      answer.complete(jsonResponse(adminJson));
      await tester.pumpAndSettle();
      expect(find.byKey(Keys.homeGreeting), findsOneWidget);
    });

    testWidgets('an unreachable server shows a failure screen with a retry', (
      tester,
    ) async {
      final api = FakeApi()..unreachable(ApiOperation.getMe);
      await pumpApp(tester, api: api, settle: false);
      // Two retries, 300 ms and 900 ms apart.
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 900));
      await tester.pumpAndSettle();

      expect(find.byKey(Keys.failureScreen), findsOneWidget);
      expect(
        tester.textOf(Keys.failureMessage),
        'The server cannot be reached. Check your connection.',
      );
      expect(api.requestsTo(ApiOperation.getMe), hasLength(3));

      api.signedOut();
      await tester.tap(find.byKey(Keys.failureRetry));
      await tester.pumpAndSettle();

      expect(find.byKey(Keys.failureScreen), findsNothing);
      expect(find.byKey(Keys.signInCard), findsOneWidget);
    });

    testWidgets('a failing server shows the trace ID to quote', (tester) async {
      final api = FakeApi()
        ..problem(
          ApiOperation.getMe,
          500,
          ErrorCode.internal,
          traceId: '4bf92f3577b34da6a3ce929d0e0e4736',
        );
      await pumpApp(tester, api: api, settle: false);
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 900));
      await tester.pumpAndSettle();

      expect(
        tester.textOf(Keys.failureMessage),
        'Something went wrong on our side.',
      );
      expect(
        tester.widget<SelectableText>(find.byKey(Keys.failureTraceId)).data,
        'Reference: 4bf92f3577b34da6a3ce929d0e0e4736',
      );
    });

    testWidgets(
      'sign-in methods that cannot be loaded show a failure, then load',
      (tester) async {
        final api = FakeApi()
          ..problem(ApiOperation.getMe, 401, ErrorCode.unauthenticated)
          ..problem(ApiOperation.getAuthMethods, 429, ErrorCode.rateLimited);
        await pumpApp(tester, api: api);

        expect(
          tester.textOf(Keys.failureMessage),
          'Too many attempts. Wait a moment and try again.',
        );

        api.json(ApiOperation.getAuthMethods, authMethodsJson());
        await tester.tap(find.byKey(Keys.failureRetry));
        await tester.pumpAndSettle();
        expect(find.byKey(Keys.signInCard), findsOneWidget);
      },
    );
  });

  group('routes', () {
    testWidgets('an unknown address shows the not-found screen', (
      tester,
    ) async {
      await pumpApp(tester, location: '/nope');

      expect(tester.textOf(Keys.notFoundTitle), 'This page does not exist.');

      await tester.tap(find.byKey(Keys.notFoundHome));
      await tester.pumpAndSettle();
      // Nobody is signed in, so home leads to the sign-in screen.
      expect(find.byKey(Keys.signInCard), findsOneWidget);
    });

    testWidgets('a signed-in person gets home from the not-found screen', (
      tester,
    ) async {
      await pumpApp(tester, api: FakeApi()..signedIn(), location: '/nope');

      await tester.tap(find.byKey(Keys.notFoundHome));
      await tester.pumpAndSettle();
      expect(find.byKey(Keys.homeGreeting), findsOneWidget);
    });
  });

  group('sign-out', () {
    testWidgets('a failure is shown and the person stays signed in', (
      tester,
    ) async {
      final app = await pumpApp(
        tester,
        api: FakeApi()..signedIn(),
        tokens: FakeTokenStore('session-token'),
      );
      app.api.problem(ApiOperation.logout, 500, ErrorCode.internal);

      await tester.tap(find.byKey(Keys.signOut));
      await tester.pumpAndSettle();

      expect(find.text('Something went wrong on our side.'), findsOneWidget);
      expect(find.byKey(Keys.homeGreeting), findsOneWidget);
      expect(app.tokens.token, 'session-token');
    });
  });

  group('slow connection', () {
    testWidgets('a slow server shows a notice until it answers', (
      tester,
    ) async {
      final answer = Completer<http.Response>();
      final api = FakeApi()
        ..problem(ApiOperation.getMe, 401, ErrorCode.unauthenticated)
        ..on(ApiOperation.getAuthMethods, (_) => answer.future);
      await pumpApp(tester, api: api, settle: false);
      await tester.pump();

      await tester.pump(const Duration(milliseconds: 2900));
      expect(find.byKey(Keys.slowConnectionNotice), findsNothing);

      await tester.pump(const Duration(milliseconds: 200));
      expect(find.byKey(Keys.slowConnectionNotice), findsOneWidget);
      expect(
        find.text('The server is taking longer than usual…'),
        findsOneWidget,
      );
      // Screen readers announce it without being interrupted.
      final handle = tester.ensureSemantics();
      expect(
        tester.getSemantics(find.byKey(Keys.slowConnectionNotice)),
        isSemantics(isLiveRegion: true),
      );
      handle.dispose();

      answer.complete(jsonResponse(authMethodsJson()));
      await tester.pumpAndSettle();
      expect(find.byKey(Keys.signInCard), findsOneWidget);
      expect(find.byKey(Keys.slowConnectionNotice), findsNothing);
    });

    testWidgets('a fast server shows no notice', (tester) async {
      await pumpApp(tester);

      expect(find.byKey(Keys.signInCard), findsOneWidget);
      expect(find.byKey(Keys.slowConnectionNotice), findsNothing);
    });
  });

  group('language', () {
    testWidgets(
      'a Portuguese device gets European Portuguese, errors included',
      (tester) async {
        final app = await pumpApp(
          tester,
          deviceLocales: const [Locale('pt', 'BR')],
        );
        app.api.problem(ApiOperation.login, 401, ErrorCode.invalidCredentials);

        expect(find.text('Iniciar sessão'), findsNWidgets(2));
        expect(app.page.language, 'pt-PT');
        // The framework's own texts are European Portuguese too.
        expect(
          Localizations.localeOf(tester.element(find.byKey(Keys.signInCard))),
          const Locale('pt', 'PT'),
        );

        await tester.signIn(
          username: Keys.signInUsername,
          password: Keys.signInPassword,
          submit: Keys.signInSubmit,
          secret: 'not-the-password',
        );
        expect(
          tester.textOf(Keys.signInError),
          'O nome de utilizador ou a palavra-passe estão errados.',
        );
      },
    );

    testWidgets('the language can be changed and the choice is remembered', (
      tester,
    ) async {
      final app = await pumpApp(tester);
      expect(find.text('Welcome to garrison.'), findsOneWidget);
      expect(app.page.language, 'en');

      await tester.tap(find.byKey(Keys.languageButton));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(Keys.languageOption(AppLanguage.portuguese)));
      await tester.pumpAndSettle();

      expect(find.text('Bem-vindo ao garrison.'), findsOneWidget);
      expect(app.page.language, 'pt-PT');

      // The app starts again on the same device.
      final restarted = await pumpApp(tester, preferences: app.preferences);
      expect(find.text('Bem-vindo ao garrison.'), findsOneWidget);
      expect(restarted.page.language, 'pt-PT');
    });

    testWidgets('signing in works in Portuguese', (tester) async {
      final app = await pumpApp(
        tester,
        preferences: FakePreferencesStore({'garrison.language': 'pt-PT'}),
      );
      app.api.json(ApiOperation.login, sessionJson(token: 't'));

      await tester.signIn(
        username: Keys.signInUsername,
        password: Keys.signInPassword,
        submit: Keys.signInSubmit,
      );

      expect(tester.textOf(Keys.homeGreeting), 'Olá, admin');
      expect(tester.textOf(Keys.homeRole), 'Administrador');
    });

    testWidgets(
      'the pseudo-language is offered in debug builds and reads as English',
      (tester) async {
        final app = await pumpApp(tester);

        await tester.tap(find.byKey(Keys.languageButton));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(Keys.languageOption(AppLanguage.pseudo)));
        await tester.pumpAndSettle();

        expect(find.text('[Wélçömé tö gárrísöñ.~~~~~~]'), findsOneWidget);
        expect(app.page.language, 'en');
      },
    );

    testWidgets('an unsupported device language falls back to English', (
      tester,
    ) async {
      await pumpApp(tester, deviceLocales: const [Locale('ja', 'JP')]);
      expect(find.text('Welcome to garrison.'), findsOneWidget);
    });
  });

  group('theme', () {
    testWidgets('the app follows the device until the person chooses', (
      tester,
    ) async {
      final app = await pumpApp(tester, brightness: Brightness.dark);
      expect(brightnessOf(tester), Brightness.dark);

      await tester.tap(find.byKey(Keys.themeToggle));
      await tester.pumpAndSettle();
      expect(brightnessOf(tester), Brightness.light);
      expect(app.preferences.values['garrison.theme'], 'light');

      await tester.tap(find.byKey(Keys.themeToggle));
      await tester.pumpAndSettle();
      expect(brightnessOf(tester), Brightness.dark);

      // The choice wins over the device after a restart.
      await pumpApp(tester, preferences: app.preferences);
      expect(brightnessOf(tester), Brightness.dark);
    });

    testWidgets('the two themes paint different backgrounds', (tester) async {
      await pumpApp(tester);
      Color background() =>
          Theme.of(tester.element(find.byKey(Keys.signInCard)))
              .colorScheme
              .surface;
      final light = background();

      await tester.tap(find.byKey(Keys.themeToggle));
      await tester.pumpAndSettle();

      expect(background(), isNot(light));
    });
  });

  group('shell', () {
    testWidgets('a wide window has a navigation rail that collapses', (
      tester,
    ) async {
      await pumpApp(tester, api: FakeApi()..signedIn());

      NavigationRail rail() =>
          tester.widget<NavigationRail>(find.byKey(Keys.navigationRail));
      expect(rail().extended, isTrue);
      expect(find.byKey(Keys.navigationHome), findsOneWidget);
      expect(find.byKey(Keys.navigationDrawer), findsNothing);

      await tester.tap(find.byKey(Keys.navigationToggle));
      await tester.pumpAndSettle();
      expect(rail().extended, isFalse);

      await tester.tap(find.byKey(Keys.navigationToggle));
      await tester.pumpAndSettle();
      expect(rail().extended, isTrue);
    });

    testWidgets('a narrow window has a drawer instead', (tester) async {
      await pumpApp(tester, api: FakeApi()..signedIn(), size: phone);

      expect(find.byKey(Keys.navigationRail), findsNothing);
      expect(find.byKey(Keys.navigationDrawer), findsNothing);
      expect(find.byKey(Keys.homeGreeting), findsOneWidget);

      await tester.tap(find.byKey(Keys.navigationToggle));
      await tester.pumpAndSettle();
      expect(find.byKey(Keys.navigationDrawer), findsOneWidget);

      await tester.tap(find.byKey(Keys.navigationHome));
      await tester.pumpAndSettle();
      expect(find.byKey(Keys.navigationDrawer), findsNothing);
    });

    testWidgets('the settings buttons are on signed-in screens too', (
      tester,
    ) async {
      await pumpApp(tester, api: FakeApi()..signedIn(), size: phone);

      expect(find.byKey(Keys.languageButton), findsOneWidget);
      expect(find.byKey(Keys.themeToggle), findsOneWidget);
    });
  });
}
