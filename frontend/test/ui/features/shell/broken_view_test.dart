import 'package:flutter_test/flutter_test.dart';
import 'package:garrison/l10n/app_localizations.dart';
import 'package:garrison/ui/features/shell/views/broken_view.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets('it builds with nothing above it: no theme, no texts', (
    tester,
  ) async {
    await tester.pumpWidget(const BrokenView());

    expect(tester.takeException(), isNull);
    expect(find.byIcon(Icons.error_outline), findsOneWidget);
    expect(tester.widget<Icon>(find.byType(Icon)).semanticLabel, isNull);
  });

  testWidgets('inside the app it names itself for screen readers', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: BrokenView(),
      ),
    );

    expect(
      tester.getSemantics(find.byType(Icon)),
      matchesSemantics(label: 'Something went wrong.'),
    );
  });
}
