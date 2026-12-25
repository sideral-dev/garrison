import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:garrison/app.dart';
import 'package:garrison/config/app_config.dart';
import 'package:garrison/config/dependencies.dart';
import 'package:garrison/data/services/telemetry/error_reporter.dart';
import 'package:provider/provider.dart';

import 'fake_api.dart';
import 'fakes.dart';

/// The whole app on fakes: a scripted API, stores in memory, a recorded browser.
final class TestApp({
  required final FakeApi api,
  required final FakeTokenStore tokens,
  required final FakePreferencesStore preferences,
  required final FakeSystemBrowser browser,
  required final FakeWebPage page,

  /// The browser session of Android, iOS and macOS.
  required final FakeWebAuth webAuth,

  /// The listener single sign-on is answered at on Linux and Windows: one per
  /// attempt, in order.
  required final List<FakeLoopback> loopbacks,
});

/// The server a test build is made for.
const testServer = 'https://api.test';

/// The origin of the page the web app runs in.
const testOrigin = 'https://app.test';

/// Where the preferences keep the server the person chose.
const serverPreference = 'garrison.server';

/// A phone in portrait.
const phone = Size(390, 844);

/// A desktop window.
const desktop = Size(1280, 800);

/// Starts the whole app and waits until it is idle.
///
/// [api] says what the server answers; by default nobody is signed in. [location] is
/// the address the app opens at. [web] selects the cookie session and the page
/// redirect; otherwise the app keeps a token and uses the system browser. When
/// [errors] is given, the app also writes error reports for the server's relay and
/// the test must close the Sentry SDK when done. [browserOpens] controls whether the
/// fake system browser succeeds when opening URLs.
///
/// By default the build was made for [testServer] (`API_URL`), so it starts with that
/// server chosen. Without [builtForServer] no server is compiled in: on the web the app
/// then talks to its page's origin, [testOrigin]; elsewhere it starts on the server
/// screen, unless [preferences] hold a choice under [serverPreference].
Future<TestApp> pumpApp(
  WidgetTester tester, {
  FakeApi? api,
  bool web = false,
  bool builtForServer = true,
  bool release = false,
  String authCallbackScheme = AppConfig.defaultAuthCallbackScheme,
  ErrorReporter? errors,
  String? location,
  Size size = desktop,
  List<Locale> deviceLocales = const [Locale('en', 'US')],
  Brightness brightness = Brightness.light,
  FakeTokenStore? tokens,
  FakePreferencesStore? preferences,
  bool settle = true,
  bool browserOpens = true,
}) async {
  final app = TestApp(
    api: api ?? (FakeApi()..signedOut()),
    tokens: tokens ?? FakeTokenStore(),
    preferences: preferences ?? FakePreferencesStore(),
    browser: FakeSystemBrowser(opens: browserOpens),
    page: FakeWebPage(pageOrigin: web ? Uri.parse(testOrigin) : null),
    webAuth: FakeWebAuth()..install(),
    loopbacks: [for (var i = 0; i < 4; i++) FakeLoopback(port: 49152 + i)],
  );

  tester.view
    ..physicalSize = size
    ..devicePixelRatio = 1;
  tester.platformDispatcher
    ..localesTestValue = deviceLocales
    ..platformBrightnessTestValue = brightness;
  if (location != null) {
    tester.platformDispatcher.defaultRouteNameTestValue = location;
  }
  addTearDown(tester.view.reset);
  addTearDown(tester.platformDispatcher.clearAllTestValues);

  await tester.pumpWidget(
    MultiProvider(
      // A new key makes a second call in one test start a fresh app.
      key: UniqueKey(),
      providers: buildDependencies(
        config: AppConfig(
          apiUrl: builtForServer ? Uri.parse(testServer) : null,
          authCallbackScheme: authCallbackScheme,
        ),
        errors: errors,
        web: web,
        release: release,
        httpClient: app.api.client,
        tokens: app.tokens,
        preferences: app.preferences,
        browser: app.browser,
        loopback: FakeLoopback.handingOut(app.loopbacks),
        webPage: app.page,
      ),
      child: const GarrisonApp(),
    ),
  );
  if (settle) await tester.pumpAndSettle();
  return app;
}

extension AppActions on WidgetTester {
  /// The text shown by the widget with [key]: a `Text`, or a widget that holds one.
  String textOf(Key key) {
    final keyed = find.byKey(key);
    final text = switch (widget(keyed)) {
      final Text text => text,
      _ => widget<Text>(
        find.descendant(of: keyed, matching: find.byType(Text)),
      ),
    };
    return text.data ?? '';
  }

  /// Fills the password form and submits it.
  Future<void> signIn({
    required Key username,
    required Key password,
    required Key submit,
    String name = 'admin',
    String secret = 'garrison-dev-password',
  }) async {
    await enterText(find.byKey(username), name);
    await enterText(find.byKey(password), secret);
    await tap(find.byKey(submit));
    await pumpAndSettle();
  }
}
