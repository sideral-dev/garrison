import 'package:garrison/ui/core/keys.dart';
import 'package:garrison/ui/core/localization.dart';
import 'package:material_ui/material_ui.dart';

/// A centred progress indicator that screen readers announce as "Loading".
final class const LoadingSpinner({super.key = Keys.loading})
    extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    return Center(
      child: CircularProgressIndicator(semanticsLabel: context.l10n.loading),
    );
  }
}
