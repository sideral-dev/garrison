import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:garrison/data/services/api/api_models.g.dart';
import 'package:garrison/ui/core/keys.dart';
import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';

import '../../testing/app_harness.dart';
import '../../testing/fake_api.dart';
import '../../testing/fakes.dart';

void main() {
  /// Starts a build made for no server on a device where none was chosen.
  Future<TestApp> firstLaunch(
    WidgetTester tester, {
    FakeApi? api,
    String? location,
    bool release = false,
  }) => pumpApp(
    tester,
    api: api,
    location: location,
    builtForServer: false,
    release: release,
  );

  Future<void> connect(WidgetTester tester, String address) async {
    await tester.enterText(find.byKey(Keys.serverAddress), address);
    await tester.tap(find.byKey(Keys.serverSubmit));
    await tester.pump();
  }

  List<String> urlsAsked(TestApp app) => [
    for (final request in app.api.requests) '${request.url}',
  ];

  group('first launch', () {
    testWidgets('the app asks for the server and nobody else anything', (
      tester,
    ) async {
      final app = await firstLaunch(tester);

      expect(find.byKey(Keys.serverCard), findsOneWidget);
      expect(find.byKey(Keys.signInCard), findsNothing);
      expect(find.byKey(Keys.loading), findsNothing);
      expect(app.api.requests, isEmpty);
      // The language and the theme can be set before there is a server.
      expect(find.byKey(Keys.languageButton), findsOneWidget);
      expect(find.byKey(Keys.themeToggle), findsOneWidget);
    });

    for (final location in [
      '/',
      '/sign-in',
      '/sign-in?error=forbidden',
      // An address the app does not know.
      '/nope',
    ]) {
      testWidgets('"$location" leads to the server screen', (tester) async {
        await firstLaunch(tester, location: location);

        expect(find.byKey(Keys.serverCard), findsOneWidget);
        expect(find.byKey(Keys.signInCard), findsNothing);
      });
    }

    testWidgets('the address is typed as an address: nothing corrects it', (
      tester,
    ) async {
      await firstLaunch(tester);

      final field = tester.widget<TextField>(find.byKey(Keys.serverAddress));
      expect(field.keyboardType, TextInputType.url);
      expect(field.autocorrect, isFalse);
      expect(field.enableSuggestions, isFalse);
      expect(field.autofillHints, [AutofillHints.url]);
    });
  });

  group('a valid address', () {
    testWidgets('is checked, remembered, and leads to the sign-in screen', (
      tester,
    ) async {
      final app = await firstLaunch(tester);

      await connect(tester, ' Garrison.Example.com/ ');
      await tester.pumpAndSettle();

      expect(find.byKey(Keys.signInCard), findsOneWidget);
      expect(find.byKey(Keys.serverCard), findsNothing);
      expect(tester.textOf(Keys.signInServer), 'Server: garrison.example.com');
      expect(
        app.preferences.values[serverPreference],
        'https://garrison.example.com',
      );
      expect(urlsAsked(app), [
        // The check of the address.
        'https://garrison.example.com/v1/auth/methods',
        // Then the session, which had waited for a server.
        'https://garrison.example.com/v1/me',
        'https://garrison.example.com/v1/auth/methods',
      ]);
    });

    testWidgets('can be sent from the keyboard', (tester) async {
      await firstLaunch(tester);

      await tester.enterText(find.byKey(Keys.serverAddress), 'garrison.test');
      await tester.testTextInput.receiveAction(TextInputAction.go);
      await tester.pumpAndSettle();

      expect(tester.textOf(Keys.signInServer), 'Server: garrison.test');
    });

    testWidgets('signing in then talks to that server', (tester) async {
      final app = await firstLaunch(tester);
      app.api.json(ApiOperation.login, sessionJson(token: 'session-token'));
      await connect(tester, 'https://garrison.example.com:8443');
      await tester.pumpAndSettle();

      await tester.signIn(
        username: Keys.signInUsername,
        password: Keys.signInPassword,
        submit: Keys.signInSubmit,
      );

      expect(find.byKey(Keys.homeGreeting), findsOneWidget);
      expect(
        '${app.api.requestsTo(ApiOperation.login).single.url}',
        'https://garrison.example.com:8443/v1/auth/login',
      );
    });

    testWidgets('is used again at the next start, with its session', (
      tester,
    ) async {
      final first = await firstLaunch(tester);
      await connect(tester, 'garrison.example.com');
      await tester.pumpAndSettle();

      // The app starts again on the same device, where somebody had signed in.
      final restarted = await pumpApp(
        tester,
        api: FakeApi()..signedIn(),
        builtForServer: false,
        preferences: first.preferences,
        tokens: FakeTokenStore('session-token'),
      );

      expect(find.byKey(Keys.homeGreeting), findsOneWidget);
      expect(find.byKey(Keys.serverCard), findsNothing);
      final request = restarted.api.requests.single;
      expect('${request.url}', 'https://garrison.example.com/v1/me');
      expect(request.headers['authorization'], 'Bearer session-token');
    });
  });

  group('a malformed address', () {
    for (final (address, message) in [
      ('', 'Enter the address of the server.'),
      ('   ', 'Enter the address of the server.'),
      (
        'not an address',
        'Check the address. It looks like garrison.example.com.',
      ),
      (
        'https://admin:secret@garrison.example.com',
        'Check the address. It looks like garrison.example.com.',
      ),
      (
        'https://garrison.example.com/?team=a',
        'Check the address. It looks like garrison.example.com.',
      ),
      ('http://garrison.example.com', 'The address must start with https://.'),
    ]) {
      testWidgets('"$address" is said under the field, and nothing is sent', (
        tester,
      ) async {
        final app = await firstLaunch(tester);

        await connect(tester, address);
        await tester.pumpAndSettle();

        expect(tester.textOf(Keys.serverError), message);
        expect(find.byKey(Keys.serverCard), findsOneWidget);
        expect(app.api.requests, isEmpty);
        expect(app.preferences.values, isNot(contains(serverPreference)));
      });
    }

    testWidgets('a debug build takes http for this machine, a release does '
        'not', (tester) async {
      await firstLaunch(tester, release: true);
      await connect(tester, 'http://localhost:8080');
      await tester.pumpAndSettle();
      expect(
        tester.textOf(Keys.serverError),
        'The address must start with https://.',
      );

      await firstLaunch(tester);
      await connect(tester, 'http://localhost:8080');
      await tester.pumpAndSettle();
      expect(tester.textOf(Keys.signInServer), 'Server: localhost:8080');
    });

    testWidgets('the message goes when a better address is sent', (
      tester,
    ) async {
      await firstLaunch(tester);
      await connect(tester, 'not an address');
      expect(find.byKey(Keys.serverError), findsOneWidget);

      await connect(tester, 'garrison.example.com');

      expect(find.byKey(Keys.serverError), findsNothing);
      await tester.pumpAndSettle();
      expect(find.byKey(Keys.signInCard), findsOneWidget);
    });
  });

  group('an address where no garrison server answers', () {
    const noAnswer = 'No garrison server answers at this address.';

    void expectNotChosen(WidgetTester tester, TestApp app) {
      expect(tester.textOf(Keys.serverError), noAnswer);
      expect(find.byKey(Keys.serverCard), findsOneWidget);
      expect(find.byKey(Keys.signInCard), findsNothing);
      expect(app.preferences.values, isNot(contains(serverPreference)));
      // The person can try again.
      expect(
        tester.widget<FilledButton>(find.byKey(Keys.serverSubmit)).onPressed,
        isNotNull,
      );
    }

    testWidgets('nothing answers', (tester) async {
      final app = await firstLaunch(
        tester,
        api: FakeApi()..unreachable(ApiOperation.getAuthMethods),
      );

      await connect(tester, 'garrison.example.com');
      // Two retries, 300 ms and 900 ms apart.
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 900));
      await tester.pumpAndSettle();

      expectNotChosen(tester, app);
      expect(app.api.requests, hasLength(3));

      // The server comes up: the same address is taken.
      app.api.signedOut();
      await tester.tap(find.byKey(Keys.serverSubmit));
      await tester.pumpAndSettle();
      expect(tester.textOf(Keys.signInServer), 'Server: garrison.example.com');
    });

    for (final (name, answer) in <(String, http.Response)>[
      ('a web page answers', http.Response('<html>It works!</html>', 200)),
      (
        'other JSON answers',
        jsonResponse({'name': 'another service', 'version': 3}),
      ),
      ('nothing is found there', http.Response('404 page not found', 404)),
      (
        'a redirect answers',
        http.Response(
          '',
          302,
          headers: {'location': 'https://portal.example.com/login'},
        ),
      ),
    ]) {
      testWidgets(name, (tester) async {
        final app = await firstLaunch(
          tester,
          api: FakeApi()..on(ApiOperation.getAuthMethods, (_) => answer),
        );

        await connect(tester, 'garrison.example.com');
        await tester.pumpAndSettle();

        expectNotChosen(tester, app);
        expect(app.api.requests, hasLength(1));
      });
    }
  });

  testWidgets('a bug while the address is checked is shown and reported, and '
      'the screen does not wait for ever', (tester) async {
    final app = await firstLaunch(tester);
    app.api.on(
      ApiOperation.getAuthMethods,
      (_) => throw const FormatException('a bug'),
    );

    await connect(tester, 'garrison.example.com');
    await tester.pumpAndSettle();

    expect(
      tester.textOf(Keys.serverError),
      'Something went wrong on our side.',
    );
    expect(
      tester.widget<FilledButton>(find.byKey(Keys.serverSubmit)).onPressed,
      isNotNull,
    );
    expect(app.preferences.values, isNot(contains(serverPreference)));
    // The command handed it to the uncaught-error handlers.
    expect(tester.takeException(), isFormatException);
  });

  group('a slow answer', () {
    testWidgets('the button waits and says so, the notice shows, and the '
        'answer is taken when it comes', (tester) async {
      final answer = Completer<http.Response>();
      final app = await firstLaunch(tester);
      app.api.on(ApiOperation.getAuthMethods, (_) => answer.future);

      await connect(tester, 'garrison.example.com');

      final button = tester.widget<FilledButton>(find.byKey(Keys.serverSubmit));
      expect(button.onPressed, isNull);
      expect(find.text('Checking…'), findsOneWidget);
      expect(find.byKey(Keys.slowConnectionNotice), findsNothing);

      await tester.pump(const Duration(milliseconds: 3100));
      expect(find.byKey(Keys.slowConnectionNotice), findsOneWidget);
      expect(find.byKey(Keys.serverCard), findsOneWidget);
      expect(app.api.requests, hasLength(1));

      app.api.signedOut();
      answer.complete(jsonResponse(authMethodsJson()));
      await tester.pumpAndSettle();

      expect(find.byKey(Keys.signInCard), findsOneWidget);
      expect(find.byKey(Keys.slowConnectionNotice), findsNothing);
    });

    testWidgets('an answer that never comes ends as no answer', (tester) async {
      final app = await firstLaunch(tester);
      app.api.on(
        ApiOperation.getAuthMethods,
        (_) => Completer<http.Response>().future,
      );

      await connect(tester, 'garrison.example.com');
      await tester.pump(const Duration(seconds: 29));
      expect(find.text('Checking…'), findsOneWidget);

      await tester.pump(const Duration(seconds: 2));
      await tester.pumpAndSettle();

      expect(
        tester.textOf(Keys.serverError),
        'No garrison server answers at this address.',
      );
      expect(find.byKey(Keys.slowConnectionNotice), findsNothing);
      // Not tried again: the person has waited long enough.
      expect(app.api.requests, hasLength(1));
    });
  });

  group('startup', () {
    testWidgets('a spinner shows while the stored server is read, and nobody '
        'is asked anything before it is known', (tester) async {
      final read = Completer<void>();
      final preferences =
          FakePreferencesStore({
              serverPreference: 'https://garrison.example.com',
            })
            ..beforeRead = (key) async {
              if (key == serverPreference) await read.future;
            };

      final app = await pumpApp(
        tester,
        builtForServer: false,
        preferences: preferences,
        settle: false,
      );
      await tester.pump();
      await tester.pump();

      expect(find.byKey(Keys.loading), findsOneWidget);
      expect(find.byKey(Keys.serverCard), findsNothing);
      expect(app.api.requests, isEmpty);

      read.complete();
      await tester.pumpAndSettle();

      expect(find.byKey(Keys.signInCard), findsOneWidget);
      expect(app.api.requests.first.url.host, 'garrison.example.com');
    });

    testWidgets('a stored address this build does not accept is asked for '
        'again', (tester) async {
      await pumpApp(
        tester,
        builtForServer: false,
        release: true,
        preferences: FakePreferencesStore({
          serverPreference: 'http://10.0.2.2:8080',
        }),
      );

      expect(find.byKey(Keys.serverCard), findsOneWidget);
    });
  });

  group('once a server is chosen', () {
    testWidgets('the server screen leads to the sign-in screen', (
      tester,
    ) async {
      await pumpApp(tester, location: '/server');

      expect(find.byKey(Keys.signInCard), findsOneWidget);
      expect(find.byKey(Keys.serverCard), findsNothing);
    });

    testWidgets('the server screen leads a signed-in person home', (
      tester,
    ) async {
      await pumpApp(tester, api: FakeApi()..signedIn(), location: '/server');

      expect(find.byKey(Keys.homeGreeting), findsOneWidget);
      expect(find.byKey(Keys.serverCard), findsNothing);
    });
  });

  group('change server', () {
    testWidgets('the sign-in screen names the server and leads back to the '
        'server screen', (tester) async {
      final app = await firstLaunch(tester);
      await connect(tester, 'first.example.com');
      await tester.pumpAndSettle();
      expect(tester.textOf(Keys.signInServer), 'Server: first.example.com');
      expect(find.byKey(Keys.signInSingleSignOn), findsOneWidget);

      await tester.tap(find.byKey(Keys.signInChangeServer));
      await tester.pumpAndSettle();

      expect(find.byKey(Keys.serverCard), findsOneWidget);
      expect(find.byKey(Keys.signInCard), findsNothing);
      expect(app.preferences.values, isNot(contains(serverPreference)));

      // The other server offers other sign-in methods: they are asked again.
      app.api.signedOut(singleSignOn: false);
      await connect(tester, 'second.example.com');
      await tester.pumpAndSettle();

      expect(tester.textOf(Keys.signInServer), 'Server: second.example.com');
      expect(find.byKey(Keys.signInSubmit), findsOneWidget);
      expect(find.byKey(Keys.signInSingleSignOn), findsNothing);
      expect(
        app.preferences.values[serverPreference],
        'https://second.example.com',
      );
      expect(
        app.api.requests.skip(3).map((request) => request.url.host).toSet(),
        {'second.example.com'},
      );
    });

    for (final (name, size) in [('a phone', phone), ('a desktop', desktop)]) {
      testWidgets(
        'the server line starts at the card\'s edge, on whole pixels, '
        'on $name',
        (tester) async {
          // Text that sits between two pixels is drawn blurred, and the muted colour
          // of this line then falls under the contrast it needs: seen in Chrome, where
          // the line was centred and started at x = 154.1.
          await pumpApp(tester, size: size);

          final line = tester.getTopLeft(find.byKey(Keys.signInServer));
          expect(line.dx, tester.getTopLeft(find.byKey(Keys.signInCard)).dx);
          expect(line.dx, line.dx.roundToDouble());
          expect(line.dy, line.dy.roundToDouble());
          // The button ends where the card ends.
          expect(
            tester.getTopRight(find.byKey(Keys.signInChangeServer)).dx,
            tester.getTopRight(find.byKey(Keys.signInCard)).dx,
          );
        },
      );
    }

    testWidgets('a build made for one server can change it, until the next '
        'start', (tester) async {
      final app = await pumpApp(tester);
      expect(tester.textOf(Keys.signInServer), 'Server: api.test');

      await tester.tap(find.byKey(Keys.signInChangeServer));
      await tester.pumpAndSettle();
      expect(find.byKey(Keys.serverCard), findsOneWidget);

      await pumpApp(tester, preferences: app.preferences);
      expect(tester.textOf(Keys.signInServer), 'Server: api.test');
    });

    testWidgets('a sign-in that was failing does not follow to the next '
        'server', (tester) async {
      final app = await pumpApp(tester);
      app.api.problem(ApiOperation.login, 401, ErrorCode.invalidCredentials);
      await tester.signIn(
        username: Keys.signInUsername,
        password: Keys.signInPassword,
        submit: Keys.signInSubmit,
      );
      expect(find.byKey(Keys.signInError), findsOneWidget);

      await tester.tap(find.byKey(Keys.signInChangeServer));
      await tester.pumpAndSettle();
      await connect(tester, 'second.example.com');
      await tester.pumpAndSettle();

      expect(find.byKey(Keys.signInCard), findsOneWidget);
      expect(find.byKey(Keys.signInError), findsNothing);
      expect(
        tester
            .widget<TextField>(find.byKey(Keys.signInUsername))
            .controller
            ?.text,
        isEmpty,
      );
    });

    testWidgets('it cannot be pressed while signing in', (tester) async {
      final app = await pumpApp(tester);
      app.api.on(ApiOperation.login, (_) => Completer<http.Response>().future);

      await tester.enterText(find.byKey(Keys.signInUsername), 'admin');
      await tester.enterText(find.byKey(Keys.signInPassword), 'secret');
      await tester.tap(find.byKey(Keys.signInSubmit));
      await tester.pump();

      expect(
        tester
            .widget<TextButton>(find.byKey(Keys.signInChangeServer))
            .onPressed,
        isNull,
      );
      // Let the request run out of time, so nothing is left waiting.
      await tester.pump(const Duration(seconds: 31));
    });
  });

  group('a server that stopped answering', () {
    /// Starts on a device where `garrison.example.com` was chosen earlier.
    Future<TestApp> startWithStoredServer(WidgetTester tester, FakeApi api) =>
        pumpApp(
          tester,
          api: api,
          builtForServer: false,
          preferences: FakePreferencesStore({
            serverPreference: 'https://garrison.example.com',
          }),
          tokens: FakeTokenStore('session-token'),
          settle: false,
        );

    testWidgets('at start-up can be changed: the failure screen leads to the '
        'server screen', (tester) async {
      final app = await startWithStoredServer(
        tester,
        FakeApi()..unreachable(ApiOperation.getMe),
      );
      // Two retries, 300 ms and 900 ms apart.
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 900));
      await tester.pumpAndSettle();
      expect(find.byKey(Keys.failureScreen), findsOneWidget);
      expect(find.text('Change server'), findsOneWidget);

      await tester.tap(find.byKey(Keys.failureChangeServer));
      await tester.pumpAndSettle();

      expect(find.byKey(Keys.serverCard), findsOneWidget);
      expect(find.byKey(Keys.failureScreen), findsNothing);
      expect(app.preferences.values, isNot(contains(serverPreference)));
      // The session with the server that went away is over on this device.
      expect(app.tokens.token, isNull);

      // The server moved: its new address is taken.
      app.api.signedOut();
      await connect(tester, 'moved.example.com');
      await tester.pumpAndSettle();
      expect(tester.textOf(Keys.signInServer), 'Server: moved.example.com');
    });

    testWidgets('can still be tried again', (tester) async {
      final app = await startWithStoredServer(
        tester,
        FakeApi()..problem(ApiOperation.getMe, 503, ErrorCode.unavailable),
      );
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 900));
      await tester.pumpAndSettle();
      expect(find.byKey(Keys.failureChangeServer), findsOneWidget);

      app.api.signedIn();
      await tester.tap(find.byKey(Keys.failureRetry));
      await tester.pumpAndSettle();

      expect(find.byKey(Keys.homeGreeting), findsOneWidget);
      expect(app.tokens.token, 'session-token');
    });

    testWidgets('when the sign-in methods cannot be loaded, can be changed '
        'too', (tester) async {
      final app = await startWithStoredServer(
        tester,
        FakeApi()
          ..problem(ApiOperation.getMe, 401, ErrorCode.unauthenticated)
          ..on(
            ApiOperation.getAuthMethods,
            (_) => http.Response('<html>Not garrison any more</html>', 200),
          ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(Keys.failureScreen), findsOneWidget);

      await tester.tap(find.byKey(Keys.failureChangeServer));
      await tester.pumpAndSettle();

      expect(find.byKey(Keys.serverCard), findsOneWidget);
      expect(app.preferences.values, isNot(contains(serverPreference)));
    });

    testWidgets('on the web there is no other server to change to', (
      tester,
    ) async {
      await pumpApp(
        tester,
        web: true,
        builtForServer: false,
        api: FakeApi()..unreachable(ApiOperation.getMe),
        settle: false,
      );
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 900));
      await tester.pumpAndSettle();
      expect(find.byKey(Keys.failureScreen), findsOneWidget);
      expect(find.byKey(Keys.failureRetry), findsOneWidget);
      expect(find.byKey(Keys.failureChangeServer), findsNothing);

      // Nor where the sign-in methods cannot be loaded.
      await pumpApp(
        tester,
        web: true,
        builtForServer: false,
        api: FakeApi()
          ..problem(ApiOperation.getMe, 401, ErrorCode.unauthenticated)
          ..problem(ApiOperation.getAuthMethods, 500, ErrorCode.internal),
        settle: false,
      );
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 900));
      await tester.pumpAndSettle();
      expect(find.byKey(Keys.failureScreen), findsOneWidget);
      expect(find.byKey(Keys.failureChangeServer), findsNothing);
    });
  });

  group('on the web', () {
    testWidgets('the app talks to the origin it was loaded from', (
      tester,
    ) async {
      final app = await pumpApp(tester, web: true, builtForServer: false);

      expect(find.byKey(Keys.signInCard), findsOneWidget);
      expect(urlsAsked(app), [
        'https://app.test/v1/me',
        'https://app.test/v1/auth/methods',
      ]);

      await tester.tap(find.byKey(Keys.signInSingleSignOn));
      await tester.pumpAndSettle();
      final start = app.page.navigations.single;
      expect(start.origin, 'https://app.test');
      expect(start.path, '/v1/auth/oidc/start');
      expect(start.queryParameters['returnTo'], 'https://app.test/sign-in');
    });

    testWidgets('a stored server means nothing', (tester) async {
      final app = await pumpApp(
        tester,
        web: true,
        builtForServer: false,
        preferences: FakePreferencesStore({
          serverPreference: 'https://elsewhere.example.com',
        }),
      );

      expect(app.api.requests.map((request) => request.url.host).toSet(), {
        'app.test',
      });
    });

    testWidgets('the sign-in screen names the server and offers no other', (
      tester,
    ) async {
      await pumpApp(tester, web: true, builtForServer: false);

      expect(tester.textOf(Keys.signInServer), 'Server: app.test');
      expect(find.byKey(Keys.signInChangeServer), findsNothing);
      // The line is as wide as its text. Stretched over the card it would be mostly
      // background, and is then judged by that: seen on Android, where the contrast
      // check found no text in it.
      expect(
        tester.getSize(find.byKey(Keys.signInServer)).width,
        lessThan(tester.getSize(find.byKey(Keys.signInCard)).width),
      );
    });

    for (final builtForServer in [false, true]) {
      testWidgets('there is no server screen '
          '(${builtForServer ? 'a build with' : 'without'} API_URL)', (
        tester,
      ) async {
        await pumpApp(
          tester,
          web: true,
          builtForServer: builtForServer,
          location: '/server',
        );

        expect(find.byKey(Keys.serverCard), findsNothing);
        expect(find.byKey(Keys.signInCard), findsOneWidget);
      });
    }
  });
}
