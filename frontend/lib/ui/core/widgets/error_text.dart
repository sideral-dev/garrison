import 'package:material_ui/material_ui.dart';

/// An error message next to the control it is about.
///
/// Screen readers announce it when it appears.
final class const ErrorText(final String message, {super.key})
    extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Semantics(
      liveRegion: true,
      child: Text(
        message,
        style: theme.textTheme.bodyMedium?.copyWith(
          color: theme.colorScheme.error,
        ),
      ),
    );
  }
}
