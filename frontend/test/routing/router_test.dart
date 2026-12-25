import 'package:flutter_test/flutter_test.dart';
import 'package:garrison/ui/core/keys.dart';

import '../../testing/app_harness.dart';

void main() {
  group('sign-in route query parsing on web', () {
    testWidgets('valid error code shows single sign-on failure notice', (
      tester,
    ) async {
      await pumpApp(tester, web: true, location: '/sign-in?error=oidc_failed');

      expect(
        tester.textOf(Keys.signInSingleSignOnError),
        'Single sign-on did not complete. Try again.',
      );
    });

    for (final location in ['/sign-in?error=%FF', '/sign-in?error=%C0%AF']) {
      testWidgets('malformed percent-encoding "$location" does not crash', (
        tester,
      ) async {
        await pumpApp(tester, web: true, location: location);

        expect(find.byKey(Keys.signInSingleSignOn), findsOneWidget);
        expect(find.byKey(Keys.signInSingleSignOnError), findsNothing);
      });
    }
  });
}
