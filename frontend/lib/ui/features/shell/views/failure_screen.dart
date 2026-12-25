import 'package:garrison/data/services/api/api_error.dart';
import 'package:garrison/ui/core/keys.dart';
import 'package:garrison/ui/core/localization.dart';
import 'package:garrison/ui/core/themes/app_theme.dart';
import 'package:garrison/ui/core/widgets/app_screen.dart';
import 'package:material_ui/material_ui.dart';

/// A full-screen error with a retry button and, when known, the trace ID to quote.
///
/// Where the person chooses the server it also leads back to the server screen: a
/// server that moved or went away must not leave them with nothing but a retry.
final class const FailureScreen({
  super.key = Keys.failureScreen,
  required final Exception error,
  required final VoidCallback onRetry,

  /// Forgets the server, so that the person names another.
  ///
  /// Null where there is no other server to name (on the web).
  final VoidCallback? onChangeServer,

  /// Optional language and theme buttons shown at the top right.
  final Widget? settings,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final muted = theme.textTheme.bodyMedium?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    final traceId = switch (error) {
      ApiError(:final traceId) => traceId,
      _ => null,
    };
    return AppScreen(
      actions: [?settings],
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: AppTheme.contentWidth),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              spacing: 16,
              children: [
                Semantics(
                  header: true,
                  child: Text(
                    l10n.failureTitle,
                    style: theme.textTheme.titleLarge,
                    textAlign: TextAlign.center,
                  ),
                ),
                Text(
                  l10n.errorMessage(error),
                  key: Keys.failureMessage,
                  style: muted,
                  textAlign: TextAlign.center,
                ),
                if (traceId != null)
                  SelectableText(
                    l10n.failureReference(traceId),
                    key: Keys.failureTraceId,
                    style: muted,
                    textAlign: TextAlign.center,
                  ),
                FilledButton(
                  key: Keys.failureRetry,
                  onPressed: onRetry,
                  child: Text(l10n.actionRetry),
                ),
                if (onChangeServer != null)
                  TextButton(
                    key: Keys.failureChangeServer,
                    onPressed: onChangeServer,
                    child: Text(l10n.actionChangeServer),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
