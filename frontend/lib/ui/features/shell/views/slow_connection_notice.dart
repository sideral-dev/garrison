import 'package:garrison/ui/core/keys.dart';
import 'package:garrison/ui/core/localization.dart';
import 'package:material_ui/material_ui.dart';

/// A small notice at the top of the screen while an API request is unusually slow.
///
/// It blocks nothing (taps pass through) and is a polite live region, so screen readers
/// announce it once without interrupting.
final class const SlowConnectionNotice({
  super.key,

  /// Notifies when the connection becomes slow or recovers.
  required final Listenable listenable,
  required final bool Function() isSlow,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: listenable,
      builder: (context, _) {
        if (!isSlow()) return const SizedBox.shrink();
        final theme = Theme.of(context);
        return IgnorePointer(
          child: SafeArea(
            child: Align(
              alignment: Alignment.topCenter,
              child: Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Semantics(
                  liveRegion: true,
                  container: true,
                  child: Material(
                    key: Keys.slowConnectionNotice,
                    color: theme.colorScheme.secondaryContainer,
                    elevation: 2,
                    shape: const StadiumBorder(),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 6,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        spacing: 8,
                        children: [
                          // Decorative: the text says what is happening.
                          const ExcludeSemantics(
                            child: SizedBox.square(
                              dimension: 14,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            ),
                          ),
                          Text(
                            context.l10n.connectionSlow,
                            style: theme.textTheme.labelLarge?.copyWith(
                              color: theme.colorScheme.onSecondaryContainer,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
