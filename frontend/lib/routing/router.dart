import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:garrison/data/repositories/server_repository.dart';
import 'package:garrison/data/repositories/session_repository.dart';
import 'package:garrison/data/services/telemetry/tracer.dart';
import 'package:garrison/domain/models/server_state.dart';
import 'package:garrison/domain/models/session_state.dart';
import 'package:garrison/routing/routes.dart';
import 'package:garrison/routing/view_model_host.dart';
import 'package:garrison/ui/features/auth/view_models/sign_in_view_model.dart';
import 'package:garrison/ui/features/auth/views/sign_in_screen.dart';
import 'package:garrison/ui/features/home/view_models/home_view_model.dart';
import 'package:garrison/ui/features/home/views/home_screen.dart';
import 'package:garrison/ui/features/server/view_models/server_view_model.dart';
import 'package:garrison/ui/features/server/views/server_screen.dart';
import 'package:garrison/ui/features/settings/view_models/settings_view_model.dart';
import 'package:garrison/ui/features/settings/views/settings_actions.dart';
import 'package:garrison/ui/features/shell/views/app_shell.dart';
import 'package:garrison/ui/features/shell/views/failure_screen.dart';
import 'package:garrison/ui/features/shell/views/not_found_screen.dart';
import 'package:garrison/utils/safe_uri.dart';
import 'package:go_router/go_router.dart';

/// The app's routes.
///
/// Which ones a person may see follows the server and the session: while no server
/// is chosen everybody is sent to the server screen, and away from it once one is;
/// then signed-out people are sent to the sign-in screen, signed-in people away
/// from it.
GoRouter createRouter({
  required ServerRepository server,
  required SessionRepository session,
  required SettingsViewModel settings,
  required Tracer tracer,
}) {
  bool? signedIn() => switch (session.state) {
    SignedIn() => true,
    SignedOut() => false,
    // Not known yet: nobody is redirected, and the startup gate covers the screen.
    SessionLoading() || SessionUnknown() => null,
  };
  final settingsActions = SettingsActions(viewModel: settings);

  final router = GoRouter(
    initialLocation: _sanitizedInitialLocation(),
    overridePlatformDefaultLocation: true,
    refreshListenable: Listenable.merge([server, session]),
    // Before any route's own rule. On the web a server is always chosen.
    redirect: (_, state) {
      final onServerScreen = state.matchedLocation == Routes.server;
      return switch (server.state) {
        // Not known yet: nobody is redirected, and the startup gate covers the screen.
        ServerLoading() => null,
        NoServer() => onServerScreen ? null : Routes.server,
        ServerChosen() => onServerScreen ? Routes.home : null,
      };
    },
    routes: [
      GoRoute(
        path: Routes.server,
        builder: (_, _) => ViewModelHost(
          create: (_) => ServerViewModel(server: server),
          builder: (_, viewModel) =>
              ServerScreen(viewModel: viewModel, settings: settingsActions),
        ),
      ),
      GoRoute(
        path: Routes.signIn,
        redirect: (_, _) => (signedIn() ?? false) ? Routes.home : null,
        builder: (_, state) {
          // Web: a failed single sign-on comes back as /sign-in?error=<code>.
          final returnedError = safeQueryParameters(state.uri)?['error'];
          return ViewModelHost(
            key: ValueKey(returnedError),
            create: (_) {
              final viewModel = SignInViewModel(
                session: session,
                server: server,
                returnedError: returnedError,
              );
              unawaited(viewModel.loadMethods.execute());
              return viewModel;
            },
            builder: (_, viewModel) => SignInScreen(
              viewModel: viewModel,
              settings: settingsActions,
              failureBuilder: (error, retry, changeServer) => FailureScreen(
                error: error,
                onRetry: retry,
                onChangeServer: changeServer,
                settings: settingsActions,
              ),
            ),
          );
        },
      ),
      ShellRoute(
        builder: (_, _, child) =>
            AppShell(settings: settingsActions, child: child),
        routes: [
          GoRoute(
            path: Routes.home,
            redirect: (_, _) => switch (signedIn()) {
              false => Routes.signIn,
              true || null => null,
            },
            builder: (_, _) => ViewModelHost(
              create: (_) => HomeViewModel(session: session),
              builder: (_, viewModel) => HomeScreen(viewModel: viewModel),
            ),
          ),
        ],
      ),
    ],
    errorBuilder: (context, _) =>
        NotFoundScreen(onGoHome: () => context.go(Routes.home)),
  );

  // One span per route change, named by the route pattern.
  String? lastRoute;
  router.routerDelegate.addListener(() {
    final route = router.routerDelegate.currentConfiguration.fullPath;
    if (route.isEmpty || route == lastRoute) return;
    lastRoute = route;
    tracer.recordNavigation(route);
  });
  return router;
}

String _sanitizedInitialLocation() {
  final raw = WidgetsBinding.instance.platformDispatcher.defaultRouteName;
  final uri = Uri.tryParse(raw);
  if (uri == null) return Routes.home;
  final path = uri.path.isEmpty ? Routes.home : uri.path;
  if (!uri.hasQuery) return uri.replace(path: path).toString();
  if (safeQueryParameters(uri) == null) return Uri(path: path).toString();
  return uri.replace(path: path).toString();
}
