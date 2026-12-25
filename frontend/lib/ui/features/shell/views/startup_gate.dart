import 'package:garrison/domain/models/server_state.dart';
import 'package:garrison/domain/models/session_state.dart';
import 'package:garrison/ui/core/widgets/app_screen.dart';
import 'package:garrison/ui/core/widgets/loading_spinner.dart';
import 'package:garrison/ui/features/shell/views/failure_screen.dart';
import 'package:material_ui/material_ui.dart';

/// A gate that holds the app back until it knows which server it talks to and
/// whether somebody is signed in there.
///
/// While the stored server is read and while the server is asked, it shows a spinner.
/// When the server cannot say, it shows the failure screen with a retry. Otherwise it
/// shows [child], the router's screen: the server screen while no server is chosen.
final class const StartupGate({
  super.key,
  required final ServerState server,
  required final SessionState session,

  /// Whether the stored language and theme have been read.
  required final bool settingsLoaded,
  required final VoidCallback onRetry,

  /// Forgets the server that cannot say.
  ///
  /// Null where the person does not choose the server.
  final VoidCallback? onChangeServer,

  /// Optional language and theme buttons shown on the failure screen.
  final Widget? settings,
  required final Widget child,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    if (!settingsLoaded) return const AppScreen(child: SizedBox.shrink());
    return switch (server) {
      ServerLoading() => const AppScreen(child: LoadingSpinner()),
      // Nobody can be signed in yet: the session waits for a server.
      NoServer() => child,
      ServerChosen() => switch (session) {
        SessionLoading() => const AppScreen(child: LoadingSpinner()),
        // The failure screen has selectable text, which needs an overlay; the
        // router's own overlay is inside [child].
        SessionUnknown(:final error) => Overlay.wrap(
          child: FailureScreen(
            error: error,
            onRetry: onRetry,
            onChangeServer: onChangeServer,
            settings: settings,
          ),
        ),
        SignedIn() || SignedOut() => child,
      },
    };
  }
}
