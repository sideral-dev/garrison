// End-to-end tests: the real app against the real API, Postgres, Valkey and Authelia
// of the e2e stack. Run them with `make e2e` at the repository root.
//
// One file, so one build: `flutter drive` compiles each target separately.
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:garrison/config/app_config.dart';
import 'package:garrison/data/services/api/api_models.g.dart';
import 'package:garrison/data/services/server_url.dart';
import 'package:garrison/data/services/telemetry/error_reporter.dart';
import 'package:garrison/data/services/token_store.dart';
import 'package:garrison/domain/models/app_language.dart';
import 'package:garrison/routing/routes.dart';
import 'package:garrison/ui/core/keys.dart';
import 'package:garrison/ui/features/shell/views/app_shell.dart';
import 'package:garrison/utils/result.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sentry/sentry.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/harness.dart';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  // Gives the app a surface of size, whatever the browser window is.
  //
  // The surface is scaled into the real window, so sizes on screen are no longer
  // true: a test that calls this does not check the accessibility guidelines. The
  // widget tests check them at every size.
  Future<void> resize(WidgetTester tester, Size size) async {
    await binding.setSurfaceSize(size);
    addTearDown(() => binding.setSurfaceSize(null));
  }

  // `make e2e` runs these tests twice in Chrome, compiled to JavaScript and to
  // WebAssembly. This fails when a run is not the one it claims to be.
  test('the app runs on the compiler this run is for', skip: !kIsWeb, () {
    expect(
      kIsWasm,
      // ignore: do_not_use_environment, set by the Makefile for this test alone.
      const bool.fromEnvironment('E2E_WASM'),
    );
  });

  group('diagnostics', () {
    bool sends(WidgetTester tester) =>
        tester.widget<SwitchListTile>(find.byKey(Keys.diagnosticsSwitch)).value;

    // Opens the diagnostics choice, flips the switch and waits for the server.
    Future<void> setDiagnostics(
      WidgetTester tester, {
      required bool send,
    }) async {
      await tester.tap(find.byKey(Keys.diagnosticsButton));
      await tester.waitFor(find.byKey(Keys.diagnosticsSwitch));
      if (sends(tester) != send) {
        await tester.tap(find.byKey(Keys.diagnosticsSwitch));
        await tester.waitUntil(
          () =>
              sends(tester) == send &&
              tester
                      .widget<SwitchListTile>(
                        find.byKey(Keys.diagnosticsSwitch),
                      )
                      .onChanged !=
                  null,
          'the server did not take the choice',
        );
      }
      expect(find.byKey(Keys.diagnosticsError), findsNothing);
      await tester.tap(find.byKey(Keys.diagnosticsClose));
      await tester.waitUntilGone(find.byKey(Keys.diagnosticsSwitch));
    }

    // The real SDK, the real relay of the e2e API, and behind it the collector and the
    // GlitchTip of `make up`. The text of the error that is sent carries the run and
    // the platform, so `scripts/e2e-crash-check.sh` can ask GlitchTip for it afterwards.
    e2eTest('errors and traces leave the app only after the person agreed, and '
        'then through the server', (tester) async {
      final errors = ErrorReporter();
      final app = await startApp(tester, errors: errors);
      addTearDown(Sentry.close);
      final platform = kIsWeb
          ? (kIsWasm ? 'wasm' : 'js')
          : defaultTargetPlatform.name;
      // ignore: do_not_use_environment, set by the Makefile for this test alone.
      const run = String.fromEnvironment('E2E_RUN_ID');
      void report(String what) => errors.report(
        StateError('garrison e2e $what $run $platform'),
        StackTrace.current,
        source: 'e2e',
      );

      // Nobody is signed in.
      await tester.waitFor(find.byKey(Keys.signInCard));
      expect(find.byKey(Keys.diagnosticsButton), findsNothing);
      report('error before signing in');

      // Signed in: the server relays diagnostics, and the person has not agreed.
      await tester.submitPassword();
      await tester.waitFor(find.byKey(Keys.homeGreeting));
      await tester.tap(find.byKey(Keys.diagnosticsButton));
      await tester.waitFor(find.byKey(Keys.diagnosticsSwitch));
      expect(sends(tester), isFalse, reason: 'diagnostics are off by default');
      await tester.expectAccessible();
      await tester.tap(find.byKey(Keys.diagnosticsClose));
      await tester.waitUntilGone(find.byKey(Keys.diagnosticsSwitch));
      report('error before agreeing');
      // Longer than a batch of spans waits, and than a report takes to be written.
      await tester.pump(const Duration(seconds: 7));
      await tester.settle();

      expect(app.http.callsTo(ApiOperation.relayErrors), 0);
      expect(app.http.callsTo(ApiOperation.relayTraces), 0);

      await setDiagnostics(tester, send: true);
      report('crash report');

      await tester.waitUntil(
        () => app.http.callsTo(ApiOperation.relayErrors) > 0,
        'the report was not handed to the relay',
      );
      expect(app.http.statusesOf(ApiOperation.relayErrors), [
        204,
      ], reason: 'the relay did not take the report');
      // What left says what went wrong and where, and of the device the name and
      // version of its system only. The SDK collects more on every platform, and
      // other things on each: memory and locale on a device, the page's address and
      // the screen in a browser.
      final [header, _, event] = [
        for (final line in const LineSplitter().convert(
          app.http.errorReports.single,
        ))
          jsonDecode(line) as Map<String, Object?>,
      ];
      expect(
        header.keys,
        everyElement(isIn(const ['event_id', 'sdk', 'trace', 'dsn'])),
      );
      expect(
        event.keys,
        everyElement(
          isIn(const [
            'event_id',
            'timestamp',
            'platform',
            'release',
            'environment',
            'tags',
            'contexts',
            'sdk',
            'exception',
            // Where the app's code was loaded, to read the stack of a build whose
            // names were stripped.
            'debug_meta',
          ]),
        ),
      );
      expect(event['tags'], {'source': 'e2e'});
      final contexts = event['contexts'] as Map<String, Object?>? ?? const {};
      expect(contexts.keys, everyElement('os'));
      expect(
        (contexts['os'] as Map<String, Object?>? ?? const {}).keys,
        everyElement(isIn(const ['name', 'version'])),
      );

      // Spans go the same way. Nothing the person can do right now makes one that
      // outlives the moment: the app has one signed-in screen, and the span of a
      // request that changes the session ends before or with the gate. So the app
      // records the one a route change makes.
      tester.tracer.recordNavigation(Routes.home);
      await tester.waitUntil(
        () => app.http.callsTo(ApiOperation.relayTraces) > 0,
        'no spans were handed to the relay',
      );
      expect(
        app.http.statusesOf(ApiOperation.relayTraces),
        everyElement(204),
        reason: 'the relay did not take the spans',
      );

      // The choice is the person's, kept by the server: the account is left as it
      // was found, and what leaves the app stops with it.
      await setDiagnostics(tester, send: false);
      final relayed = app.http.callsTo(ApiOperation.relayErrors);
      report('error after withdrawing');
      await tester.pump(const Duration(seconds: 2));
      await tester.settle();
      expect(app.http.callsTo(ApiOperation.relayErrors), relayed);
    });
  });

  group('server', () {
    // Every other test runs a build made for the e2e stack's API. This one runs a
    // build made for no server, as a release is.
    e2eTest(
      'a build made for no server asks for one, checks it and remembers it',
      // The web app talks to the origin it was loaded from: it has no server screen.
      skip: kIsWeb,
      (tester) async {
        // The screen takes `http` for this machine only. A run whose API is at
        // another host over `http` cannot type its address there.
        if (parseServerUrl('$apiUrl', release: kReleaseMode) case Failure()) {
          return markTestSkipped(
            'the server screen does not accept the address of this run\'s API',
          );
        }
        await startApp(tester, withConfig: const AppConfig());

        await tester.waitFor(find.byKey(Keys.serverCard));
        expect(find.byKey(Keys.signInCard), findsNothing);
        await tester.expectAccessible();

        // Nothing listens on this port.
        await tester.typeInto(Keys.serverAddress, 'http://localhost:9');
        await tester.tap(find.byKey(Keys.serverSubmit));
        await tester.waitFor(find.byKey(Keys.serverError));
        expect(
          tester.textOf(Keys.serverError),
          'No garrison server answers at this address.',
        );

        await tester.typeInto(Keys.serverAddress, '$apiUrl');
        await tester.tap(find.byKey(Keys.serverSubmit));
        await tester.waitFor(find.byKey(Keys.signInCard));
        expect(find.byKey(Keys.serverCard), findsNothing);
        final expectedServer =
            '${apiUrl.authority}${apiUrl.path == '/' ? '' : apiUrl.path}';
        expect(tester.textOf(Keys.signInServer), 'Server: $expectedServer');

        // The app talks to the server that was named.
        await tester.submitPassword();
        await tester.waitFor(find.byKey(Keys.homeGreeting));

        // The choice survives closing the app, and so does the session with it.
        await startApp(tester, withConfig: const AppConfig());
        await tester.waitFor(find.byKey(Keys.homeGreeting));

        await tester.tap(find.byKey(Keys.signOut));
        await tester.waitFor(find.byKey(Keys.signInChangeServer));
        await tester.tap(find.byKey(Keys.signInChangeServer));
        await tester.waitFor(find.byKey(Keys.serverCard));

        // Forgotten for good: the next start asks again.
        await startApp(tester, withConfig: const AppConfig());
        await tester.waitFor(find.byKey(Keys.serverCard));
        expect(find.byKey(Keys.signInCard), findsNothing);
      },
    );
  });

  group('sign-in', () {
    e2eTest('signed-out visitors land on the sign-in screen', (tester) async {
      await startApp(tester);

      await tester.waitFor(find.byKey(Keys.signInCard));
      expect(find.byKey(Keys.homeGreeting), findsNothing);
      // The stack enables both methods, and every platform can finish both.
      expect(find.byKey(Keys.signInUsername), findsOneWidget);
      expect(find.byKey(Keys.signInSingleSignOn), findsOneWidget);
      await tester.expectAccessible();
    });

    e2eTest('password sign-in and sign-out', (tester) async {
      await startApp(tester);
      await tester.submitPassword();

      await tester.waitFor(find.byKey(Keys.homeGreeting));
      expect(tester.textOf(Keys.homeGreeting), 'Hello, ${admin.displayName}');
      expect(tester.textOf(Keys.homeRole), 'Administrator');
      await tester.expectAccessible();

      // The session survives closing the app: it is a cookie on the web and a token
      // in the OS keystore elsewhere, not app state.
      await startApp(tester);
      await tester.waitFor(find.byKey(Keys.homeGreeting));

      await tester.tap(find.byKey(Keys.signOut));
      await tester.waitFor(find.byKey(Keys.signInCard));

      await startApp(tester);
      await tester.waitFor(find.byKey(Keys.signInCard));
      expect(find.byKey(Keys.homeGreeting), findsNothing);
    });

    e2eTest('a wrong password shows a translated error and no session', (
      tester,
    ) async {
      await startApp(tester);
      await tester.submitPassword(password: 'not-the-password');

      await tester.waitFor(find.byKey(Keys.signInError));
      expect(
        tester.textOf(Keys.signInError),
        'The username or password is wrong.',
      );
      expect(find.byKey(Keys.homeGreeting), findsNothing);

      await startApp(tester);
      await tester.waitFor(find.byKey(Keys.signInCard));
    });

    e2eTest('empty fields are caught before calling the API', (tester) async {
      final app = await startApp(tester);
      await tester.waitFor(find.byKey(Keys.signInCard));

      await tester.tap(find.byKey(Keys.signInSubmit));
      await tester.settle();

      expect(tester.textOf(Keys.signInError), 'Enter your username.');
      expect(app.http.callsTo(ApiOperation.login), 0);
    });

    // The web's way back from the provider. Elsewhere the answer is a link to the app,
    // which only the OS can deliver.
    e2eTest(
      'a failed single sign-on is reported on the sign-in screen',
      skip: !kIsWeb,
      (tester) async {
        await startApp(tester);
        await tester.waitFor(find.byKey(Keys.signInCard));

        // The address a failed sign-on comes back to.
        await tester.goTo('/sign-in?error=oidc_failed');

        await tester.waitFor(find.byKey(Keys.signInSingleSignOnError));
        expect(
          tester.textOf(Keys.signInSingleSignOnError),
          'Single sign-on did not complete. Try again.',
        );
        await tester.goTo('/sign-in');
      },
    );
  });

  group('single sign-on', () {
    // Outside the web the provider's page opens in a browser, and no person is there
    // to sign in. `make e2e-desktop` and `make e2e-device` put a stand-in in the
    // browser's place, which signs in at the identity provider of the local stack.
    // Everything else is real: the app, its listener or its callback activity, the
    // API, the provider. On the web the smoke test does the same in a real browser.
    e2eTest(
      'the provider signs the person in, and the answer reaches the app',
      skip: kIsWeb,
      (tester) async {
        // ignore: do_not_use_environment, set by the Makefile for this test alone.
        if (!const bool.fromEnvironment('E2E_STAND_IN_BROWSER')) {
          return markTestSkipped(
            'without a stand-in, the browser of this machine would open and wait '
            'for a person',
          );
        }
        if (defaultTargetPlatform == TargetPlatform.android) {
          announceBrowserSessions();
        }
        final app = await startApp(tester);
        await tester.waitFor(find.byKey(Keys.signInCard));

        await tester.tap(find.byKey(Keys.signInSingleSignOn));
        // The browser, the provider and the way back take a moment.
        await tester.waitFor(
          find.byKey(Keys.homeGreeting),
          timeout: const Duration(seconds: 60),
        );

        expect(tester.textOf(Keys.homeGreeting), 'Hello, ${alice.displayName}');
        expect(tester.textOf(Keys.homeRole), 'Member');
        expect(app.http.statusesOf(ApiOperation.exchangeSession), [200]);
        expect(await SecureTokenStore().read(apiUrl), isNotNull);

        // The session is one like any other: it survives closing the app, and ends.
        await startApp(tester);
        await tester.waitFor(find.byKey(Keys.homeGreeting));
        await tester.tap(find.byKey(Keys.signOut));
        await tester.waitFor(find.byKey(Keys.signInCard));
        expect(find.byKey(Keys.signInSingleSignOnError), findsNothing);
      },
    );
  });

  group('language', () {
    e2eTest('the language can be changed and the choice is remembered', (
      tester,
    ) async {
      await startApp(tester);
      await tester.waitFor(find.byKey(Keys.signInCard));
      expect(find.text('Welcome to garrison.'), findsOneWidget);

      await tester.tap(find.byKey(Keys.languageButton));
      await tester.settle();
      await tester.tap(find.byKey(Keys.languageOption(AppLanguage.portuguese)));
      await tester.waitFor(find.text('Bem-vindo ao garrison.'));

      await startApp(tester);
      await tester.waitFor(find.byKey(Keys.signInCard));
      expect(find.text('Bem-vindo ao garrison.'), findsOneWidget);
    });

    e2eTest('signing in works in Portuguese, errors included', (tester) async {
      await startApp(tester);
      await tester.waitFor(find.byKey(Keys.signInCard));
      await tester.tap(find.byKey(Keys.languageButton));
      await tester.settle();
      await tester.tap(find.byKey(Keys.languageOption(AppLanguage.portuguese)));
      await tester.waitFor(find.text('Bem-vindo ao garrison.'));

      await tester.submitPassword(password: 'not-the-password');
      await tester.waitFor(find.byKey(Keys.signInError));
      expect(
        tester.textOf(Keys.signInError),
        'O nome de utilizador ou a palavra-passe estão errados.',
      );

      await tester.submitPassword();
      await tester.waitFor(find.byKey(Keys.homeGreeting));
      expect(tester.textOf(Keys.homeGreeting), 'Olá, ${admin.displayName}');
      expect(tester.textOf(Keys.homeRole), 'Administrador');
    });
  });

  group('shell', () {
    e2eTest('a wide window has a navigation rail that collapses', (
      tester,
    ) async {
      // The browser window is wide (tool/e2e_web.sh); a phone gets a wide surface.
      final wide =
          tester.view.physicalSize.width / tester.view.devicePixelRatio >=
          AppShell.railBreakpoint;
      if (!wide) await resize(tester, const Size(1280, 800));
      await startApp(tester);
      await tester.submitPassword();
      await tester.waitFor(find.byKey(Keys.homeGreeting));

      NavigationRail rail() =>
          tester.widget<NavigationRail>(find.byKey(Keys.navigationRail));
      expect(rail().extended, isTrue);

      await tester.tap(find.byKey(Keys.navigationToggle));
      await tester.settle();
      expect(rail().extended, isFalse);
      if (wide) await tester.expectAccessible();
    });

    e2eTest('a narrow window has a drawer instead', (tester) async {
      await resize(tester, const Size(390, 844));
      await startApp(tester);
      await tester.submitPassword();
      await tester.waitFor(find.byKey(Keys.homeGreeting));

      expect(find.byKey(Keys.navigationRail), findsNothing);
      await tester.tap(find.byKey(Keys.navigationToggle));
      await tester.waitFor(find.byKey(Keys.navigationDrawer));
      expect(find.byKey(Keys.navigationHome), findsOneWidget);
    });

    e2eTest('an unknown address shows the not-found screen', (tester) async {
      await startApp(tester);
      await tester.waitFor(find.byKey(Keys.signInCard));

      await tester.goTo('/nope');

      expect(tester.textOf(Keys.notFoundTitle), 'This page does not exist.');
      await tester.expectAccessible();
      await tester.tap(find.byKey(Keys.notFoundHome));
      await tester.waitFor(find.byKey(Keys.signInCard));
    });

    e2eTest('the theme toggle changes the colours', (tester) async {
      await startApp(tester);
      await tester.waitFor(find.byKey(Keys.signInCard));
      Brightness brightness() =>
          Theme.of(tester.element(find.byKey(Keys.signInCard))).brightness;
      final before = brightness();

      await tester.tap(find.byKey(Keys.themeToggle));
      await tester.settle();

      expect(brightness(), isNot(before));
      await tester.expectAccessible();
    });
  });

  group('connection', () {
    e2eTest('a slow server shows a notice until it answers', (tester) async {
      // Hold the sign-in screen's first request until the test lets it through.
      final app = await startApp(
        tester,
        hold: (path) => path.endsWith(ApiOperation.getAuthMethods.path),
      );

      await tester.waitFor(find.byKey(Keys.slowConnectionNotice));
      expect(
        find.text('The server is taking longer than usual…'),
        findsOneWidget,
      );
      expect(find.byKey(Keys.signInCard), findsNothing);

      app.http.release();
      await tester.waitFor(find.byKey(Keys.signInCard));
      await tester.waitUntilGone(find.byKey(Keys.slowConnectionNotice));
    });

    e2eTest('a fast server shows no notice', (tester) async {
      await startApp(tester);
      await tester.waitFor(find.byKey(Keys.signInCard));
      expect(find.byKey(Keys.slowConnectionNotice), findsNothing);
    });

    e2eTest('an unreachable server shows a failure screen with a retry', (
      tester,
    ) async {
      // Nothing listens on this port.
      await startApp(
        tester,
        withConfig: AppConfig(apiUrl: Uri.parse('http://localhost:9')),
      );

      await tester.waitFor(find.byKey(Keys.failureScreen));
      expect(
        tester.textOf(Keys.failureMessage),
        'The server cannot be reached. Check your connection.',
      );
      expect(find.byKey(Keys.failureRetry), findsOneWidget);
      await tester.expectAccessible();
    });
  });

  group('session storage', () {
    e2eTest(
      'outside the web the token is in the keystore, never in preferences',
      (tester) async {
        await startApp(tester);
        await tester.submitPassword();
        await tester.waitFor(find.byKey(Keys.homeGreeting));

        expect(await SecureTokenStore().read(apiUrl), isNotNull);
        final preferences = await SharedPreferencesAsync().getAll();
        expect(
          preferences.values.join(' '),
          isNot(contains(await SecureTokenStore().read(apiUrl) ?? 'unset')),
        );
      },
      skip: kIsWeb,
    );
  });
}
