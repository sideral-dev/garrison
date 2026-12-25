import 'package:garrison/l10n/app_localizations.dart';
import 'package:material_ui/material_ui.dart';

/// A fallback widget shown when a widget fails to build in release builds.
///
/// It depends on as little as possible, because whatever it would depend on may be what
/// failed: it needs no theme, and names itself for screen readers only when the app's
/// texts are there.
final class const BrokenView({super.key}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = Localizations.of<AppLocalizations>(context, AppLocalizations);
    return Center(
      child: Icon(
        Icons.error_outline,
        semanticLabel: l10n?.failureTitle,
        // A fixed direction: there may be no `Directionality` above.
        textDirection: TextDirection.ltr,
      ),
    );
  }
}
