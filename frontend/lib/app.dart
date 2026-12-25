import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:garrison/data/repositories/server_repository.dart';
import 'package:garrison/data/repositories/session_repository.dart';
import 'package:garrison/data/repositories/settings_repository.dart';
import 'package:garrison/data/services/api/slow_requests.dart';
import 'package:garrison/data/services/platform/web_page.dart';
import 'package:garrison/data/services/telemetry/tracer.dart';
import 'package:garrison/domain/models/app_language.dart';
import 'package:garrison/domain/models/server_state.dart';
import 'package:garrison/domain/models/session_state.dart';
import 'package:garrison/domain/models/theme_preference.dart';
import 'package:garrison/l10n/app_localizations.dart';
import 'package:garrison/routing/router.dart';
import 'package:garrison/ui/core/localization.dart';
import 'package:garrison/ui/core/themes/app_theme.dart';
import 'package:garrison/ui/features/settings/views/settings_actions.dart';
import 'package:garrison/ui/features/shell/views/slow_connection_notice.dart';
import 'package:garrison/ui/features/shell/views/startup_gate.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

/// The app: theme, language, router, and what sits above every screen.
///
/// It needs the providers of `buildDependencies` above it.
final class const GarrisonApp({super.key}) extends StatefulWidget {
  @override
  State<GarrisonApp> createState() => _GarrisonAppState();
}

final class _GarrisonAppState extends State<GarrisonApp> {
  late final GoRouter _router = createRouter(
    server: context.read(),
    session: context.read(),
    settings: context.read(),
    tracer: context.read(),
  );
  AppLifecycleListener? _lifecycle;

  @override
  void initState() {
    super.initState();
    final tracer = context.read<Tracer>();
    // Spans still waiting are sent when the app is hidden or closed.
    _lifecycle = AppLifecycleListener(onHide: () => unawaited(tracer.flush()));
    unawaited(context.read<SettingsRepository>().load());
    // The session is restored once a server is known. On the web that is now; elsewhere
    // the stored choice is read first, and the session follows it by itself.
    unawaited(context.read<SessionRepository>().restore());
    unawaited(context.read<ServerRepository>().load());
  }

  @override
  void dispose() {
    _lifecycle?.dispose();
    _router.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<SettingsRepository>();
    final slowRequests = context.read<SlowRequestTracker>();

    return MaterialApp.router(
      routerConfig: _router,
      onGenerateTitle: (context) => context.l10n.appName,
      debugShowCheckedModeBanner: false,
      theme: AppTheme.light,
      darkTheme: AppTheme.dark,
      themeMode: switch (settings.theme) {
        ThemePreference.system => ThemeMode.system,
        ThemePreference.light => ThemeMode.light,
        ThemePreference.dark => ThemeMode.dark,
      },
      locale: settings.language?.locale,
      supportedLocales: [
        for (final language in AppLanguage.choices(debug: kDebugMode))
          language.locale,
      ],
      // The person's choice wins; otherwise the device decides. Flutter also asks
      // here when `locale` is set, with that locale as the only candidate.
      localeListResolutionCallback: (locales, _) =>
          (settings.language ?? AppLanguage.forDevice(locales ?? const []))
              .locale,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      builder: (context, child) => _PageLanguage(
        page: context.read(),
        child: Stack(
          children: [
            Builder(
              builder: (context) {
                final server = context.select<ServerRepository, ServerState>(
                  (repository) => repository.state,
                );
                // Only the state: the gate does not rebuild for the repository's other news.
                final session = context.select<SessionRepository, SessionState>(
                  (repository) => repository.state,
                );
                return StartupGate(
                  server: server,
                  session: session,
                  settingsLoaded: settings.isLoaded,
                  settings: SettingsActions(viewModel: context.read()),
                  onRetry: () =>
                      unawaited(context.read<SessionRepository>().restore()),
                  // Not on the web, where the server is the page's own.
                  onChangeServer: context.read<ServerRepository>().canChoose
                      ? () =>
                            unawaited(context.read<ServerRepository>().forget())
                      : null,
                  child: child ?? const SizedBox.shrink(),
                );
              },
            ),
            SlowConnectionNotice(
              listenable: slowRequests,
              isSlow: () => slowRequests.isSlow,
            ),
          ],
        ),
      ),
    );
  }
}

/// Web: keeps the page's language in step with the app's.
final class const _PageLanguage({
  required final WebPage page,
  required final Widget child,
}) extends StatefulWidget {
  @override
  State<_PageLanguage> createState() => _PageLanguageState();
}

final class _PageLanguageState extends State<_PageLanguage> {
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final locale = Localizations.localeOf(context);
    // The pseudo-language reads as English.
    widget.page.setLanguage(
      locale == AppLanguage.pseudo.locale ? 'en' : locale.toLanguageTag(),
    );
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
