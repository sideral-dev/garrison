import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:garrison/config/app_config.dart';
import 'package:garrison/data/repositories/server_repository.dart';
import 'package:garrison/data/repositories/session_repository.dart';
import 'package:garrison/data/repositories/settings_repository.dart';
import 'package:garrison/data/services/api/api_client.dart';
import 'package:garrison/data/services/api/api_models.g.dart' show SessionMode;
import 'package:garrison/data/services/api/slow_requests.dart';
import 'package:garrison/data/services/browser_session_sign_on.dart';
import 'package:garrison/data/services/loopback_sign_on.dart';
import 'package:garrison/data/services/platform/http_client.dart';
import 'package:garrison/data/services/platform/loopback_listener.dart';
import 'package:garrison/data/services/platform/system_browser.dart';
import 'package:garrison/data/services/platform/web_page.dart';
import 'package:garrison/data/services/preferences_store.dart';
import 'package:garrison/data/services/server_store.dart';
import 'package:garrison/data/services/single_sign_on.dart';
import 'package:garrison/data/services/telemetry/diagnostics.dart';
import 'package:garrison/data/services/telemetry/error_reporter.dart';
import 'package:garrison/data/services/telemetry/sentry_crash_reports.dart';
import 'package:garrison/data/services/telemetry/span_exporter.dart';
import 'package:garrison/data/services/telemetry/tracer.dart';
import 'package:garrison/data/services/token_store.dart';
import 'package:garrison/domain/models/app_language.dart';
import 'package:garrison/l10n/app_localizations.dart';
import 'package:garrison/routing/routes.dart';
import 'package:garrison/ui/features/settings/view_models/settings_view_model.dart';
import 'package:http/http.dart' as http;
import 'package:provider/provider.dart';
import 'package:provider/single_child_widget.dart';

/// Builds every service, repository and app-wide view model once and hands them to
/// the widget tree.
///
/// This is the only place that decides which implementation a platform gets. When
/// [errors] is given, uncaught errors are also reported to the server's relay once
/// the signed-in person agrees; without it (as in most tests), errors are reported
/// nowhere. [web] selects cookie sessions instead of tokens, and [loopback] opens
/// the callback listener for single sign-on on Linux and Windows. Tests pass their
/// own [httpClient], [tokens], [preferences], [browser] and [loopback].
List<SingleChildWidget> buildDependencies({
  required AppConfig config,
  ErrorReporter? errors,
  bool web = kIsWeb,
  bool debug = kDebugMode,
  bool release = kReleaseMode,
  http.Client? httpClient,
  TokenStore? tokens,
  PreferencesStore? preferences,
  SystemBrowser? browser,
  ListenForCallback loopback = listenForCallback,
  WebPage webPage = const WebPage.current(),
}) {
  final http.Client? ownedHttpClient;
  final http.Client client;
  if (httpClient != null) {
    ownedHttpClient = null;
    client = httpClient;
  } else {
    ownedHttpClient = createApiHttpClient();
    client = ownedHttpClient;
  }
  final tokenStore =
      tokens ?? (web ? const NoTokenStore() : SecureTokenStore());
  final tracer = Tracer();
  final slowRequests = SlowRequestTracker();
  final preferencesStore = preferences ?? SharedPreferencesStore();
  final api = ApiClient(
    httpClient: client,
    tokens: tokenStore,
    tracer: tracer,
    slowRequests: slowRequests,
  );
  final settings = SettingsRepository(
    preferences: preferencesStore,
    allowPseudoLanguage: debug,
  );
  // The web app talks to the origin it was loaded from; a build that is not a release
  // may name another (`AppConfig` refuses that in a release). Everywhere else the
  // person names the server, and `API_URL` only says which one a build starts with.
  final server = ServerRepository(
    api: api,
    store: ServerStore(preferences: preferencesStore),
    tokens: tokenStore,
    fixed: web
        ? config.apiUrl ??
              webPage.origin ??
              (throw StateError('the web app runs in no page'))
        : null,
    preset: config.apiUrl,
    release: release,
  );
  final session = SessionRepository(
    api: api,
    server: server,
    tokens: tokenStore,
    singleSignOn: web
        ? WebSingleSignOn(
            server: () => server.url,
            page: webPage,
            returnPath: Routes.signIn,
          )
        : switch (defaultTargetPlatform) {
            // The platforms with a browser session that answers the app that
            // opened it.
            TargetPlatform.android ||
            TargetPlatform.iOS ||
            TargetPlatform.macOS => BrowserSessionSingleSignOn(
              server: () => server.url,
              scheme: config.authCallbackScheme,
            ),
            // The others: the system browser, answered on the loopback interface.
            TargetPlatform.linux ||
            TargetPlatform.windows ||
            TargetPlatform.fuchsia => LoopbackSingleSignOn(
              server: () => server.url,
              browser: browser ?? const PlatformSystemBrowser(),
              page: () => _returnPage(settings),
              listen: loopback,
            ),
          },
    mode: web ? SessionMode.cookie : SessionMode.token,
  );
  // The app's own diagnostics: its spans and the reports of its uncaught errors. Both
  // exist from the start, go through the API like any request, and pass the gate,
  // which is closed until the signed-in person agrees.
  final diagnostics = Diagnostics(session: session, state: () => session.state);
  final exporter = RelaySpanExporter(
    api: api,
    gate: diagnostics,
    // The relay takes these names only.
    serviceName:
        'garrison-${web ? 'web' : defaultTargetPlatform.name.toLowerCase()}',
  );
  tracer.exporter = exporter;
  if (errors != null) {
    // Nothing waits for it: an error before it is ready is in the device's log, and
    // nobody is signed in yet who could have agreed to more.
    unawaited(
      errors.connect(
        () => SentryCrashReports.start(
          api: api,
          gate: diagnostics,
          release: 'garrison@${config.version}',
          environment: release ? 'release' : 'debug',
        ),
      ),
    );
  }

  return [
    // Disposed last (MultiProvider disposes in reverse order), after everything
    // that sends requests through it.
    Provider<http.Client>(
      create: (_) => client,
      dispose: (_, _) => ownedHttpClient?.close(),
      lazy: false,
    ),
    Provider<Tracer>(create: (_) => tracer, lazy: false),
    Provider<WebPage>.value(value: webPage),
    ChangeNotifierProvider<SlowRequestTracker>(
      create: (_) => slowRequests,
      lazy: false,
    ),
    ChangeNotifierProvider<ServerRepository>(
      create: (_) => server,
      lazy: false,
    ),
    ChangeNotifierProvider<SessionRepository>(
      create: (_) => session,
      lazy: false,
    ),
    ChangeNotifierProvider<Diagnostics>(
      create: (_) => diagnostics,
      lazy: false,
    ),
    Provider<RelaySpanExporter>(
      create: (_) => exporter,
      dispose: (_, value) => value.dispose(),
      lazy: false,
    ),
    ChangeNotifierProvider<SettingsRepository>(
      create: (_) => settings,
      lazy: false,
    ),
    ChangeNotifierProvider<SettingsViewModel>(
      create: (_) =>
          SettingsViewModel(settings: settings, session: session, debug: debug),
    ),
  ];
}

/// The texts of the page a browser ends on after single sign-on on Linux and Windows,
/// in the language the app shows now: the person's choice, or else the device's.
ReturnPage _returnPage(SettingsRepository settings) {
  final language =
      settings.language ??
      AppLanguage.forDevice(WidgetsBinding.instance.platformDispatcher.locales);
  final l10n = lookupAppLocalizations(language.locale);
  return (
    languageTag: language.locale.toLanguageTag(),
    title: l10n.signInReturnTitle,
    message: l10n.signInReturnMessage,
  );
}
