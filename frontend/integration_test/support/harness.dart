import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_web_auth_2_platform_interface/flutter_web_auth_2_platform_interface.dart';
import 'package:garrison/app.dart';
import 'package:garrison/config/app_config.dart';
import 'package:garrison/config/dependencies.dart';
import 'package:garrison/data/services/api/api_models.g.dart';
import 'package:garrison/data/services/platform/http_client.dart';
import 'package:garrison/data/services/telemetry/error_reporter.dart';
import 'package:garrison/data/services/telemetry/tracer.dart';
import 'package:garrison/data/services/token_store.dart';
import 'package:garrison/ui/core/keys.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The accounts of the local stack (backend/dev.env, deploy/compose/authelia).
const admin = (
  username: 'admin',
  password: 'garrison-dev-password',
  displayName: 'admin',
);

/// The account of the identity provider, which the stand-in browser signs in with
/// (integration_test/support/stand_in_browser.dart).
const alice = (displayName: 'Alice Example');

/// What a browser session prints when it opens, for the stand-in of an Android
/// device's browser (tool/e2e_device_browser.sh).
const browserSessionMarker = 'GARRISON_E2E_BROWSER_SESSION';

/// Android: prints which address each browser session opens, and opens it as the app
/// does. The test runner brings the line to the machine that runs the tests, where
/// `tool/e2e_device_browser.sh` waits for it. The address holds a PKCE challenge,
/// which is no secret.
void announceBrowserSessions() {
  final platform = FlutterWebAuth2Platform.instance;
  FlutterWebAuth2Platform.instance = _AnnouncedWebAuth(platform);
  addTearDown(() => FlutterWebAuth2Platform.instance = platform);
}

final class _AnnouncedWebAuth(final FlutterWebAuth2Platform _platform)
    extends FlutterWebAuth2Platform {
  @override
  Future<String> authenticate({
    required String url,
    required String callbackUrlScheme,
    required Map<String, dynamic> options,
  }) {
    debugPrint('$browserSessionMarker $url');
    return _platform.authenticate(
      url: url,
      callbackUrlScheme: callbackUrlScheme,
      options: options,
    );
  }

  @override
  Future<void> clearAllDanglingCalls() => _platform.clearAllDanglingCalls();
}

/// The build of this run.
///
/// `--dart-define=API_URL` names the e2e stack's API, so the app starts with that
/// server chosen, as a build made for one server does.
final AppConfig config = AppConfig.fromEnvironment();

/// The API the tests run against: the e2e stack.
final Uri apiUrl =
    config.apiUrl ??
    (throw StateError('the end-to-end tests need --dart-define=API_URL'));

/// An API response the app received during a test.
typedef Exchange = ({String method, String path, int status, String? traceId});

/// Passes every request to the real API and remembers the answers.
///
/// A test can hold requests back with [hold] to play a slow server.
final class RecordingClient(final http.Client _inner) extends http.BaseClient {
  final List<Exchange> exchanges = [];

  /// What the app handed to the relay of its error reports, as text.
  final List<String> errorReports = [];

  /// Requests whose path this returns true for wait until [release] is called.
  bool Function(String path)? hold;
  final Completer<void> _released = Completer();

  void release() {
    if (!_released.isCompleted) _released.complete();
  }

  /// How many requests reached [operation].
  int callsTo(ApiOperation operation) => statusesOf(operation).length;

  /// What the API answered to each request that reached [operation].
  List<int> statusesOf(ApiOperation operation) => [
    for (final exchange in exchanges)
      if (exchange.method == operation.method &&
          exchange.path.endsWith(operation.path))
        exchange.status,
  ];

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (hold?.call(request.url.path) ?? false) await _released.future;
    if (request is http.Request &&
        request.url.path.endsWith(ApiOperation.relayErrors.path)) {
      errorReports.add(request.body);
    }
    final response = await _inner.send(request);
    exchanges.add((
      method: request.method,
      path: request.url.path,
      status: response.statusCode,
      traceId: response.headers['trace-id'],
    ));
    return response;
  }

  @override
  void close() => _inner.close();
}

/// The app as a test started it.
final class RunningApp(final RecordingClient http);

/// The client of every app a test started: closing and opening the app makes two.
final List<RecordingClient> _clients = [];

/// Starts the real app against the real API, as after a cold start on this device.
///
/// Called twice in a test, it plays closing and opening the app: the session, the
/// preferences and the chosen server must come back from where the platform keeps
/// them. [withConfig] plays another build: `const AppConfig()` is one made for no
/// server, which asks for it outside the web. When [errors] is given, the app also
/// writes error reports for the server's relay and the test must close the Sentry SDK
/// when done.
Future<RunningApp> startApp(
  WidgetTester tester, {
  AppConfig? withConfig,
  bool Function(String path)? hold,
  ErrorReporter? errors,
}) async {
  final client = RecordingClient(createApiHttpClient())..hold = hold;
  _clients.add(client);
  await tester.pumpWidget(
    MultiProvider(
      key: UniqueKey(),
      providers: buildDependencies(
        config: withConfig ?? config,
        errors: errors,
        httpClient: client,
      ),
      child: const GarrisonApp(),
    ),
  );
  await tester.pump();
  return RunningApp(client);
}

/// Declares a test that also fails when the API answered with a 5xx, even if every
/// assertion passed: that is a bug too.
void e2eTest(
  String description,
  Future<void> Function(WidgetTester tester) body, {
  bool expectServerErrors = false,
  bool skip = false,
}) {
  testWidgets(description, skip: skip, (tester) async {
    await resetDevice();
    _clients.clear();
    await body(tester);
    final failures = [
      for (final client in _clients)
        for (final exchange in client.exchanges)
          if (exchange.status >= 500) _describe(exchange),
    ];
    if (!expectServerErrors) {
      expect(failures, isEmpty, reason: 'the API reported server errors');
    }
  });
}

String _describe(Exchange exchange) {
  final trace = switch (exchange.traceId) {
    null => '',
    final id => ' (debug with: make trace ID=$id)',
  };
  return '${exchange.status} from ${exchange.method} ${exchange.path}$trace';
}

/// Ends any session and forgets every preference, the chosen server among them, so
/// each test starts on a new device.
Future<void> resetDevice() async {
  final tokens = kIsWeb ? const NoTokenStore() : SecureTokenStore();
  final client = createApiHttpClient();
  try {
    final token = await tokens.read(apiUrl);
    // 401 when nobody is signed in, which is fine.
    await client.post(
      apiUrl.replace(path: '${apiUrl.path}${ApiOperation.logout.path}'),
      headers: {'authorization': ?(token == null ? null : 'Bearer $token')},
    );
  } on http.ClientException {
    // The test itself will show that the API cannot be reached.
  } finally {
    client.close();
  }
  await tokens.clear();
  await SharedPreferencesAsync().clear();
}

extension E2eActions on WidgetTester {
  /// Pumps frames until [finder] finds something, or fails after [timeout].
  ///
  /// The API is real, so answers arrive when they arrive.
  Future<void> waitFor(
    Finder finder, {
    Duration timeout = const Duration(seconds: 20),
  }) => _waitUntil(
    () => finder.evaluate().isNotEmpty,
    'timed out waiting for $finder',
    timeout,
  );

  /// Pumps frames until [finder] finds nothing, or fails after [timeout].
  Future<void> waitUntilGone(
    Finder finder, {
    Duration timeout = const Duration(seconds: 20),
  }) => _waitUntil(
    () => finder.evaluate().isEmpty,
    'timed out waiting for $finder to go',
    timeout,
  );

  /// Pumps frames until [done] says so, or fails with [failure] after [timeout].
  Future<void> waitUntil(
    bool Function() done,
    String failure, {
    Duration timeout = const Duration(seconds: 20),
  }) => _waitUntil(done, failure, timeout);

  Future<void> _waitUntil(
    bool Function() done,
    String failure,
    Duration timeout,
  ) async {
    final deadline = DateTime.now().add(timeout);
    while (!done()) {
      if (DateTime.now().isAfter(deadline)) {
        // What the person would see: usually the reason.
        final shown = [
          for (final text in widgetList<Text>(find.byType(Text))) ?text.data,
        ];
        fail('$failure; the screen shows: $shown');
      }
      await pump(const Duration(milliseconds: 100));
    }
    await settle();
  }

  /// Lets animations finish, for at most two seconds.
  ///
  /// `pumpAndSettle` would wait for ever on a screen with a progress indicator.
  Future<void> settle() async {
    final deadline = DateTime.now().add(const Duration(seconds: 2));
    do {
      await pump(const Duration(milliseconds: 50));
    } while (binding.hasScheduledFrame && DateTime.now().isBefore(deadline));
  }

  /// The tracer of the running app.
  Tracer get tracer =>
      Provider.of<Tracer>(element(find.byType(GarrisonApp)), listen: false);

  /// The text of the widget with [key]: a `Text`, or a widget that holds one.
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

  /// Types [text] into the field with [key], after tapping it as a person does.
  ///
  /// `enterText` alone gives a field the keyboard only the first time: on a desktop a
  /// tap elsewhere takes the focus away, and a second `enterText` into the same field
  /// then changes nothing.
  Future<void> typeInto(Key key, String text) async {
    await tap(find.byKey(key));
    await pump();
    await enterText(find.byKey(key), text);
  }

  /// Fills the password form and submits it.
  Future<void> submitPassword({
    String username = 'admin',
    String password = 'garrison-dev-password',
  }) async {
    await waitFor(find.byKey(Keys.signInCard));
    await enterText(find.byKey(Keys.signInUsername), username);
    await enterText(find.byKey(Keys.signInPassword), password);
    await tap(find.byKey(Keys.signInSubmit));
    await pump();
  }

  /// Sends the app to [location], as a link or the address bar would.
  Future<void> goTo(String location) async {
    GoRouter.of(element(find.byType(Navigator).first)).go(location);
    await settle();
  }

  /// The four accessibility guidelines every screen must meet.
  Future<void> expectAccessible() async {
    final handle = ensureSemantics();
    await settle();
    await expectLater(this, meetsGuideline(androidTapTargetGuideline));
    await expectLater(this, meetsGuideline(iOSTapTargetGuideline));
    await expectLater(this, meetsGuideline(labeledTapTargetGuideline));
    await expectLater(this, meetsGuideline(textContrastGuideline));
    handle.dispose();
  }
}
