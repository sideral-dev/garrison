import 'package:garrison/ui/core/keys.dart';
import 'package:garrison/ui/core/localization.dart';
import 'package:garrison/ui/core/widgets/app_screen.dart';
import 'package:material_ui/material_ui.dart';

/// A screen shown for an address the app does not know.
final class const NotFoundScreen({
  super.key,
  required final VoidCallback onGoHome,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return AppScreen(
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            spacing: 16,
            children: [
              Semantics(
                header: true,
                child: Text(
                  l10n.notFoundTitle,
                  key: Keys.notFoundTitle,
                  style: Theme.of(context).textTheme.titleLarge,
                  textAlign: TextAlign.center,
                ),
              ),
              OutlinedButton(
                key: Keys.notFoundHome,
                onPressed: onGoHome,
                child: Text(l10n.notFoundGoHome),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
