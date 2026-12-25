import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:garrison/data/repositories/server_repository.dart';
import 'package:garrison/data/repositories/session_repository.dart';
import 'package:garrison/data/repositories/settings_repository.dart';
import 'package:garrison/data/services/api/api_client.dart';
import 'package:garrison/data/services/api/api_models.g.dart';
import 'package:garrison/data/services/api/slow_requests.dart';
import 'package:garrison/data/services/server_store.dart';
import 'package:garrison/data/services/telemetry/error_reporter.dart';
import 'package:garrison/data/services/telemetry/tracer.dart';
import 'package:garrison/l10n/app_localizations.dart';
import 'package:garrison/ui/core/keys.dart';
import 'package:garrison/ui/features/settings/view_models/settings_view_model.dart';
import 'package:garrison/ui/features/settings/views/settings_actions.dart';
import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';
import 'package:sentry/sentry.dart';

import '../../testing/app_harness.dart';
import '../../testing/fake_api.dart';
import '../../testing/fakes.dart';

void main() {
  /// Starts the app signed in on a server that relays diagnostics.
  Future<TestApp> signedIn(
    WidgetTester tester, {
    required bool optIn,
    ErrorReporter? errors,
  }) => pumpApp(
    tester,
    api: FakeApi()
      ..signedIn(withDiagnostics(adminJson, optIn: optIn))
      ..on(ApiOperation.relayTraces, (_) => http.Response('', 204))
      ..on(ApiOperation.relayErrors, (_) => http.Response('', 204)),
    tokens: FakeTokenStore('session-token'),
    errors: errors,
  );

  Future<void> openDialog(WidgetTester tester) async {
    await tester.tap(find.byKey(Keys.diagnosticsButton));
    await tester.pumpAndSettle();
  }

  bool switchIsOn(WidgetTester tester) =>
      tester.widget<SwitchListTile>(find.byKey(Keys.diagnosticsSwitch)).value;

  /// Lets the batch of spans that waits go out: the exporter sends every 5 seconds.
  Future<void> letSpansOut(WidgetTester tester) async {
    await tester.pump(const Duration(seconds: 6));
    await tester.pumpAndSettle();
  }

  group('the choice is offered', () {
    testWidgets('to a signed-in person whose server relays diagnostics', (
      tester,
    ) async {
      await signedIn(tester, optIn: false);

      expect(find.byKey(Keys.diagnosticsButton), findsOneWidget);
    });

    testWidgets('not when the server relays none', (tester) async {
      await pumpApp(tester, api: FakeApi()..signedIn());

      expect(find.byKey(Keys.homeGreeting), findsOneWidget);
      expect(find.byKey(Keys.diagnosticsButton), findsNothing);
    });

    testWidgets('not before signing in, on any screen', (tester) async {
      await pumpApp(tester);
      expect(find.byKey(Keys.signInCard), findsOneWidget);
      expect(find.byKey(Keys.diagnosticsButton), findsNothing);

      await pumpApp(tester, builtForServer: false);
      expect(find.byKey(Keys.serverCard), findsOneWidget);
      expect(find.byKey(Keys.diagnosticsButton), findsNothing);
    });

    testWidgets('and no longer after signing out', (tester) async {
      final app = await signedIn(tester, optIn: true);
      app.api
        ..on(ApiOperation.logout, (_) => http.Response('', 204))
        ..signedOut();

      await tester.tap(find.byKey(Keys.signOut));
      await tester.pumpAndSettle();

      expect(find.byKey(Keys.signInCard), findsOneWidget);
      expect(find.byKey(Keys.diagnosticsButton), findsNothing);
    });
  });

  group('the switch', () {
    testWidgets('is off until the person turns it on, and says what is sent', (
      tester,
    ) async {
      await signedIn(tester, optIn: false);

      await openDialog(tester);

      expect(switchIsOn(tester), isFalse);
      expect(find.text('Send diagnostics'), findsOneWidget);
      expect(
        find.text(
          'The app sends its error reports and the timing of its requests to '
          'your garrison server, to help find problems.',
        ),
        findsOneWidget,
      );

      await tester.tap(find.byKey(Keys.diagnosticsClose));
      await tester.pumpAndSettle();
      expect(find.byKey(Keys.diagnosticsSwitch), findsNothing);
    });

    testWidgets('shows what the server holds', (tester) async {
      await signedIn(tester, optIn: true);

      await openDialog(tester);

      expect(switchIsOn(tester), isTrue);
      await letSpansOut(tester);
    });

    for (final turnOn in [true, false]) {
      testWidgets('turning it ${turnOn ? 'on' : 'off'} tells the server', (
        tester,
      ) async {
        final app = await signedIn(tester, optIn: !turnOn);
        final answer = Completer<http.Response>();
        app.api.on(ApiOperation.updateMe, (_) => answer.future);
        await openDialog(tester);

        await tester.tap(find.byKey(Keys.diagnosticsSwitch));
        await tester.pump();

        // It shows the choice at once, and waits for the server.
        expect(switchIsOn(tester), turnOn);
        expect(
          tester
              .widget<SwitchListTile>(find.byKey(Keys.diagnosticsSwitch))
              .onChanged,
          isNull,
        );
        final request = app.api.requestsTo(ApiOperation.updateMe).single;
        expect(jsonDecode(request.body), {'diagnosticsOptIn': turnOn});

        answer.complete(
          jsonResponse(withDiagnostics(adminJson, optIn: turnOn)),
        );
        await tester.pumpAndSettle();

        expect(switchIsOn(tester), turnOn);
        expect(find.byKey(Keys.diagnosticsError), findsNothing);
        expect(
          tester
              .widget<SwitchListTile>(find.byKey(Keys.diagnosticsSwitch))
              .onChanged,
          isNotNull,
        );
        await letSpansOut(tester);
      });
    }

    testWidgets('goes back and says why when the server does not take the '
        'choice', (tester) async {
      final app = await signedIn(tester, optIn: false);
      app.api.problem(ApiOperation.updateMe, 500, ErrorCode.internal);
      await openDialog(tester);

      await tester.tap(find.byKey(Keys.diagnosticsSwitch));
      await tester.pumpAndSettle();

      expect(switchIsOn(tester), isFalse);
      expect(
        tester.textOf(Keys.diagnosticsError),
        'Something went wrong on our side.',
      );

      // The server recovers: the same tap works, and the message goes.
      app.api.json(
        ApiOperation.updateMe,
        withDiagnostics(adminJson, optIn: true),
      );
      await tester.tap(find.byKey(Keys.diagnosticsSwitch));
      await tester.pumpAndSettle();

      expect(switchIsOn(tester), isTrue);
      expect(find.byKey(Keys.diagnosticsError), findsNothing);
      await letSpansOut(tester);
    });

    testWidgets('a server that cannot be reached leaves it as it was', (
      tester,
    ) async {
      final app = await signedIn(tester, optIn: true);
      app.api.unreachable(ApiOperation.updateMe);
      await openDialog(tester);

      await tester.tap(find.byKey(Keys.diagnosticsSwitch));
      await tester.pumpAndSettle();

      expect(switchIsOn(tester), isTrue);
      expect(
        tester.textOf(Keys.diagnosticsError),
        'The server cannot be reached. Check your connection.',
      );
      await letSpansOut(tester);
    });

    testWidgets('a session the server ended leads to the sign-in screen, '
        'without the dialog', (tester) async {
      final app = await signedIn(tester, optIn: false);
      app.api
        ..problem(ApiOperation.updateMe, 401, ErrorCode.unauthenticated)
        ..signedOut();
      await openDialog(tester);

      await tester.tap(find.byKey(Keys.diagnosticsSwitch));
      await tester.pumpAndSettle();

      expect(find.byKey(Keys.signInCard), findsOneWidget);
      expect(find.byKey(Keys.diagnosticsSwitch), findsNothing);
      expect(app.tokens.token, isNull);
    });

    testWidgets(
      'ending the session while the dialog is already closing does not pop '
      'the underlying route',
      (tester) async {
        final api = FakeApi()
          ..signedIn(withDiagnostics(adminJson, optIn: false))
          ..on(ApiOperation.logout, (_) => http.Response('', 204));
        final tokens = FakeTokenStore('session-token');
        final preferences = FakePreferencesStore();
        final client = ApiClient(
          httpClient: api.client,
          tokens: tokens,
          tracer: Tracer(),
          slowRequests: SlowRequestTracker(),
        );
        final server = ServerRepository(
          api: client,
          store: ServerStore(preferences: preferences),
          tokens: tokens,
          fixed: Uri.parse('https://api.test'),
          release: false,
        );
        final session = SessionRepository(
          api: client,
          server: server,
          tokens: tokens,
          singleSignOn: ScriptedSingleSignOn(),
          mode: SessionMode.token,
        );
        await session.restore();
        final settingsRepo = SettingsRepository(
          preferences: preferences,
          allowPseudoLanguage: false,
        );
        final viewModel = SettingsViewModel(
          settings: settingsRepo,
          session: session,
          debug: false,
        );
        addTearDown(() {
          viewModel.dispose();
          settingsRepo.dispose();
          session.dispose();
          server.dispose();
        });

        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Builder(
              builder: (context) => Scaffold(
                body: TextButton(
                  onPressed: () => unawaited(
                    Navigator.of(context).push<void>(
                      MaterialPageRoute<void>(
                        builder: (_) => Scaffold(
                          appBar: AppBar(
                            actions: [SettingsActions(viewModel: viewModel)],
                          ),
                          body: const Text('Underlying page'),
                        ),
                      ),
                    ),
                  ),
                  child: const Text('Open page'),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('Open page'));
        await tester.pumpAndSettle();
        expect(find.text('Underlying page'), findsOneWidget);

        await openDialog(tester);
        expect(find.byKey(Keys.diagnosticsSwitch), findsOneWidget);

        // Start closing the dialog, then end the session mid-animation.
        await tester.tap(find.byKey(Keys.diagnosticsClose));
        await tester.pump();
        api.signedOut();
        await session.signOut().whenSent;
        await tester.pumpAndSettle();

        expect(find.byKey(Keys.diagnosticsSwitch), findsNothing);
        expect(find.text('Underlying page'), findsOneWidget);
      },
    );
  });

  group('what leaves the app', () {
    List<Object?> spanNames(http.Request request) => [
      for (final span
          in (((jsonDecode(request.body) as Map)['resourceSpans'] as List)
                      .single
                  as Map)['scopeSpans']
              as List)
        for (final entry in (span as Map)['spans'] as List)
          (entry as Map)['name'],
    ];

    testWidgets('nothing before the person agrees', (tester) async {
      final app = await signedIn(tester, optIn: false);

      await openDialog(tester);
      await tester.tap(find.byKey(Keys.diagnosticsClose));
      await letSpansOut(tester);

      expect(app.api.requestsTo(ApiOperation.relayTraces), isEmpty);
      expect(app.api.requestsTo(ApiOperation.relayErrors), isEmpty);
      // Every request still names its trace, for a support request to quote.
      expect(
        app.api.requests.map((request) => request.headers['traceparent']),
        everyElement(isNotNull),
      );
    });

    testWidgets('after agreeing, the spans of what happens next, through the '
        'server and under the name of the platform', (tester) async {
      final app = await signedIn(tester, optIn: false);
      app.api
        ..json(ApiOperation.updateMe, withDiagnostics(adminJson, optIn: true))
        ..on(ApiOperation.logout, (_) => http.Response('', 204))
        ..signedOut();
      await openDialog(tester);
      await tester.tap(find.byKey(Keys.diagnosticsSwitch));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(Keys.diagnosticsClose));
      await tester.pumpAndSettle();
      expect(app.api.requestsTo(ApiOperation.relayTraces), isEmpty);

      // A request the person causes while the gate is open.
      app.api.problem(ApiOperation.logout, 500, ErrorCode.internal);
      await tester.tap(find.byKey(Keys.signOut));
      await letSpansOut(tester);

      final relayed = app.api.requestsTo(ApiOperation.relayTraces).single;
      expect('${relayed.url}', 'https://api.test/v1/diagnostics/traces');
      expect(relayed.headers['authorization'], 'Bearer session-token');
      expect(relayed.body, contains('"stringValue":"garrison-android"'));
      expect(spanNames(relayed), ['POST /v1/auth/logout']);

      // Sending them made no span: nothing follows.
      await letSpansOut(tester);
      expect(app.api.requestsTo(ApiOperation.relayTraces), hasLength(1));
    });

    testWidgets('nothing more after withdrawing, not even what was '
        'waiting', (tester) async {
      final app = await signedIn(tester, optIn: true);
      app.api.json(
        ApiOperation.updateMe,
        withDiagnostics(adminJson, optIn: false),
      );
      // The start itself left spans waiting.
      await openDialog(tester);

      await tester.tap(find.byKey(Keys.diagnosticsSwitch));
      await tester.pumpAndSettle();
      await letSpansOut(tester);

      expect(app.api.requestsTo(ApiOperation.relayTraces), isEmpty);
    });

    testWidgets('nothing more after signing out', (tester) async {
      final app = await signedIn(tester, optIn: true);
      app.api
        ..on(ApiOperation.logout, (_) => http.Response('', 204))
        ..signedOut();

      await tester.tap(find.byKey(Keys.signOut));
      await tester.pumpAndSettle();
      await letSpansOut(tester);

      expect(app.api.requestsTo(ApiOperation.relayTraces), isEmpty);
    });

    testWidgets('an uncaught error, only once the person agreed', (
      tester,
    ) async {
      final errors = ErrorReporter();
      final app = await signedIn(tester, optIn: false, errors: errors);
      addTearDown(Sentry.close);
      app.api.json(
        ApiOperation.updateMe,
        withDiagnostics(adminJson, optIn: true),
      );
      // The report is written with real waits (the SDK asks the system about itself).
      Future<void> report(String text) => tester.runAsync(() async {
        errors.report(StateError(text), StackTrace.current, source: 'zone');
        await Future<void>.delayed(const Duration(milliseconds: 500));
      });

      await report('before agreeing');
      expect(app.api.requestsTo(ApiOperation.relayErrors), isEmpty);

      await openDialog(tester);
      await tester.tap(find.byKey(Keys.diagnosticsSwitch));
      await tester.pumpAndSettle();
      await report('after agreeing');

      final relayed = app.api.requestsTo(ApiOperation.relayErrors).single;
      expect('${relayed.url}', 'https://api.test/v1/diagnostics/errors');
      expect(relayed.headers['content-type'], 'application/x-sentry-envelope');
      expect(relayed.body, contains('after agreeing'));
      expect(relayed.body, isNot(contains('before agreeing')));
      await letSpansOut(tester);
    });
  });
}
