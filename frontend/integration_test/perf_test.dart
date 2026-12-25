// Frame times of the app's main flows, measured in profile mode on a device.
// `make perf-device` and `make perf-desktop` run it with `flutter drive --profile`
// and compare what it reports with the budgets in the Makefile.
//
// The server is scripted inside the test and nothing is stored on the device, so the
// run needs nothing but the device and measures the app alone: no network, no API, no
// keystore.
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:garrison/app.dart';
import 'package:garrison/config/app_config.dart';
import 'package:garrison/config/dependencies.dart';
import 'package:garrison/data/services/api/api_models.g.dart';
import 'package:garrison/domain/models/app_language.dart';
import 'package:garrison/ui/core/keys.dart';
import 'package:http/http.dart' as http;
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../testing/fake_api.dart';
import '../testing/fakes.dart';

/// How often the journey runs. One pass has too few frames for a 99th percentile
/// that is more than its slowest frame.
const _passes = 3;

/// The key under which the frame times are reported to the driver, which writes them
/// to `integration_response_data.json`.
const reportKey = 'frames';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  // Frames are produced as in the running app: by the engine, at the display's pace.
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;

  testWidgets('the main flows, pass after pass', (tester) async {
    // Typed text is handed to the fields without the device's keyboard. An integration
    // test otherwise sends it under a client ID that only a debug build accepts
    // (`TextInput._handleTextInputInvocation`): in profile mode nothing would arrive.
    binding.testTextInput.register();
    addTearDown(binding.testTextInput.unregister);
    final api = _scriptedServer();
    await tester.pumpWidget(
      MultiProvider(
        providers: buildDependencies(
          // A build made for no server: the journey starts on the server screen, or
          // in a browser, where the server is the page's own, on the sign-in screen.
          config: const AppConfig(),
          httpClient: api.client,
          tokens: FakeTokenStore(),
          preferences: FakePreferencesStore(),
          browser: FakeSystemBrowser(),
        ),
        child: const GarrisonApp(),
      ),
    );
    await tester.waitFor(kIsWeb ? Keys.signInCard : Keys.serverCard);

    await binding.watchPerformance(() async {
      for (var pass = 0; pass < _passes; pass++) {
        await _journey(tester, choosesServer: !kIsWeb);
      }
    }, reportKey: reportKey);

    // The journey did what it says: every flow reached the server it is about.
    expect(api.requestsTo(ApiOperation.login), hasLength(_passes));
    expect(api.requestsTo(ApiOperation.logout), hasLength(_passes));
    expect(api.requestsTo(ApiOperation.updateMe), hasLength(_passes * 2));
  });
}

/// Server screen, sign-in, home, navigation, the diagnostics dialog, the language
/// menu, the theme, sign-out, and back to the server screen. Without
/// [choosesServer], as on the web, it starts and ends on the sign-in screen.
///
/// No screen of the app has a long list yet, so none is scrolled here. When one
/// arrives, scroll it in this journey.
Future<void> _journey(
  WidgetTester tester, {
  required bool choosesServer,
}) async {
  if (choosesServer) {
    // The server screen: an address is typed and checked.
    await tester.enterText(
      find.byKey(Keys.serverAddress),
      'garrison.example.com',
    );
    await tester.tapAndSettle(Keys.serverSubmit);
    await tester.waitFor(Keys.signInCard);
  }

  // Sign-in, which leads to the home screen inside the shell.
  await tester.enterText(find.byKey(Keys.signInUsername), 'admin');
  await tester.enterText(
    find.byKey(Keys.signInPassword),
    'garrison-dev-password',
  );
  await tester.tapAndSettle(Keys.signInSubmit);
  await tester.waitFor(Keys.homeGreeting);

  // The navigation: a rail that collapses in a wide window, a drawer in a narrow one.
  await tester.tapAndSettle(Keys.navigationToggle);
  if (find.byKey(Keys.navigationDrawer).evaluate().isNotEmpty) {
    await tester.tapAndSettle(Keys.navigationHome);
  } else {
    await tester.tapAndSettle(Keys.navigationToggle);
  }

  // The diagnostics dialog: on, closed, and off again for the next pass.
  for (var change = 0; change < 2; change++) {
    await tester.tapAndSettle(Keys.diagnosticsButton);
    await tester.tapAndSettle(Keys.diagnosticsSwitch);
    await tester.tapAndSettle(Keys.diagnosticsClose);
  }

  // The language menu: every text on screen changes, and changes back.
  for (final language in [AppLanguage.portuguese, AppLanguage.english]) {
    await tester.tapAndSettle(Keys.languageButton);
    await tester.tapAndSettle(Keys.languageOption(language));
  }

  // The theme: every colour changes, and changes back.
  await tester.tapAndSettle(Keys.themeToggle);
  await tester.tapAndSettle(Keys.themeToggle);

  // Sign-out leads to the sign-in screen, and from there back to the server screen.
  await tester.tapAndSettle(Keys.signOut);
  await tester.waitFor(Keys.signInCard);
  if (choosesServer) {
    await tester.tapAndSettle(Keys.signInChangeServer);
    await tester.waitFor(Keys.serverCard);
  }
}

/// A server that answers at once, as the journey needs it: nobody is signed in until
/// the password form is sent, and it relays diagnostics.
FakeApi _scriptedServer() {
  var optIn = false;
  Map<String, Object?> user() => withDiagnostics(adminJson, optIn: optIn);
  return FakeApi()
    ..signedOut()
    ..on(ApiOperation.login, (_) {
      optIn = false;
      return jsonResponse(sessionJson(user: user(), token: 'session-token'));
    })
    ..on(ApiOperation.updateMe, (request) {
      if (jsonDecode(request.body) case {
        'diagnosticsOptIn': final bool choice,
      }) {
        optIn = choice;
      }
      return jsonResponse(user());
    })
    ..on(ApiOperation.logout, (_) => http.Response('', 204))
    ..on(ApiOperation.relayTraces, (_) => http.Response('', 204))
    ..on(ApiOperation.relayErrors, (_) => http.Response('', 204));
}

extension on WidgetTester {
  /// Taps the widget with [key] and lets what it starts run to its end.
  Future<void> tapAndSettle(Key key) async {
    await tap(find.byKey(key));
    await pumpAndSettle();
  }

  /// Pumps frames until the widget with [key] is on screen.
  Future<void> waitFor(Key key) async {
    final deadline = DateTime.now().add(const Duration(seconds: 30));
    while (find.byKey(key).evaluate().isEmpty) {
      if (DateTime.now().isAfter(deadline)) {
        final shown = [
          for (final text in widgetList<Text>(find.byType(Text))) ?text.data,
        ];
        fail('timed out waiting for $key; the screen shows: $shown');
      }
      await pump(const Duration(milliseconds: 16));
    }
    await pumpAndSettle();
  }
}
