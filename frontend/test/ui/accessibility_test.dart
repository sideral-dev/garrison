import 'package:flutter_test/flutter_test.dart';
import 'package:garrison/data/services/api/api_models.g.dart';
import 'package:garrison/ui/core/keys.dart';
import 'package:material_ui/material_ui.dart';

import '../../testing/app_harness.dart';
import '../../testing/fake_api.dart';
import '../../testing/fakes.dart';

/// A screen of the app and how to get the app onto it.
typedef _Screen = ({
  String name,
  Future<void> Function(WidgetTester tester, _Setup setup) open,
});

typedef _Setup = ({
  Size size,
  Brightness brightness,
  FakePreferencesStore preferences,
});

Future<TestApp> _start(
  WidgetTester tester,
  _Setup setup, {
  FakeApi? api,
  String? location,
  bool builtForServer = true,
}) => pumpApp(
  tester,
  api: api,
  location: location,
  builtForServer: builtForServer,
  size: setup.size,
  brightness: setup.brightness,
  preferences: setup.preferences,
);

/// What the person types on the server screen.
const _typedAddress = 'not an address';

final List<_Screen> _screens = [
  (
    name: 'server',
    open: (tester, setup) => _start(tester, setup, builtForServer: false),
  ),
  (
    name: 'server with an error',
    open: (tester, setup) async {
      await _start(tester, setup, builtForServer: false);
      await tester.enterText(find.byKey(Keys.serverAddress), _typedAddress);
      await tester.tap(find.byKey(Keys.serverSubmit));
      await tester.pumpAndSettle();
    },
  ),
  (name: 'sign-in', open: _start),
  (
    name: 'sign-in with errors',
    open: (tester, setup) async {
      final app = await _start(
        tester,
        setup,
        location: '/sign-in?error=oidc_failed',
      );
      app.api.problem(ApiOperation.login, 401, ErrorCode.invalidCredentials);
      await tester.signIn(
        username: Keys.signInUsername,
        password: Keys.signInPassword,
        submit: Keys.signInSubmit,
      );
    },
  ),
  (
    name: 'sign-in without methods',
    open: (tester, setup) => _start(
      tester,
      setup,
      api: FakeApi()..signedOut(password: false, singleSignOn: false),
    ),
  ),
  (
    name: 'home',
    open: (tester, setup) =>
        _start(tester, setup, api: FakeApi()..signedIn(aliceJson)),
  ),
  (
    name: 'home with the navigation open',
    open: (tester, setup) async {
      await _start(tester, setup, api: FakeApi()..signedIn());
      if (find.byKey(Keys.navigationRail).evaluate().isEmpty) {
        await tester.tap(find.byKey(Keys.navigationToggle));
        await tester.pumpAndSettle();
      }
    },
  ),
  (
    name: 'home with the navigation collapsed',
    open: (tester, setup) async {
      await _start(tester, setup, api: FakeApi()..signedIn());
      if (find.byKey(Keys.navigationRail).evaluate().isNotEmpty) {
        await tester.tap(find.byKey(Keys.navigationToggle));
        await tester.pumpAndSettle();
      }
    },
  ),
  (
    name: 'diagnostics',
    open: (tester, setup) async {
      await _start(
        tester,
        setup,
        api: FakeApi()..signedIn(withDiagnostics(adminJson, optIn: false)),
      );
      await tester.tap(find.byKey(Keys.diagnosticsButton));
      await tester.pumpAndSettle();
    },
  ),
  (
    name: 'diagnostics with an error',
    open: (tester, setup) async {
      await _start(
        tester,
        setup,
        api: FakeApi()
          ..signedIn(withDiagnostics(adminJson, optIn: false))
          ..problem(ApiOperation.updateMe, 500, ErrorCode.internal),
      );
      await tester.tap(find.byKey(Keys.diagnosticsButton));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(Keys.diagnosticsSwitch));
      await tester.pumpAndSettle();
    },
  ),
  (
    name: 'language menu',
    open: (tester, setup) async {
      await _start(tester, setup);
      await tester.tap(find.byKey(Keys.languageButton));
      await tester.pumpAndSettle();
    },
  ),
  (
    name: 'not found',
    open: (tester, setup) => _start(tester, setup, location: '/nope'),
  ),
  (
    name: 'failure',
    open: (tester, setup) => _start(
      tester,
      setup,
      api: FakeApi()
        ..problem(ApiOperation.getMe, 401, ErrorCode.unauthenticated)
        ..problem(
          ApiOperation.getAuthMethods,
          429,
          ErrorCode.rateLimited,
          traceId: '4bf92f3577b34da6a3ce929d0e0e4736',
        ),
    ),
  ),
];

void main() {
  group('every screen meets the accessibility guidelines', () {
    for (final screen in _screens) {
      for (final brightness in Brightness.values) {
        for (final (sizeName, size) in [
          ('phone', phone),
          ('desktop', desktop),
        ]) {
          testWidgets('${screen.name}, ${brightness.name}, $sizeName', (
            tester,
          ) async {
            final handle = tester.ensureSemantics();
            await screen.open(tester, (
              size: size,
              brightness: brightness,
              preferences: FakePreferencesStore(),
            ));

            // Tap targets of at least 48 by 48 (Android) and 44 by 44 (iOS), a label
            // on everything that can be tapped, and readable text contrast.
            await expectLater(
              tester,
              meetsGuideline(androidTapTargetGuideline),
            );
            await expectLater(tester, meetsGuideline(iOSTapTargetGuideline));
            await expectLater(
              tester,
              meetsGuideline(labeledTapTargetGuideline),
            );
            await expectLater(tester, meetsGuideline(textContrastGuideline));
            handle.dispose();
          });
        }
      }
    }
  });

  group('every text on screen comes from the translations', () {
    // In the pseudo-language every translated text is bracketed. A text that is not
    // was written in the code instead of the ARB files.
    for (final screen in _screens) {
      testWidgets(screen.name, (tester) async {
        final handle = tester.ensureSemantics();
        await screen.open(tester, (
          size: desktop,
          brightness: Brightness.light,
          preferences: FakePreferencesStore({'garrison.language': 'en-XA'}),
        ));

        final shown = <String>{
          for (final text in tester.widgetList<Text>(find.byType(Text)))
            ?text.data,
          for (final text in tester.widgetList<SelectableText>(
            find.byType(SelectableText),
          ))
            ?text.data,
        };
        final spoken = <String>{
          for (final node in tester.semantics.simulatedAccessibilityTraversal())
            for (final text in [
              node.label,
              node.tooltip,
              node.hint,
              node.value,
            ])
              ...text.split('\n').where((line) => line.isNotEmpty),
        };

        expect(shown, isNotEmpty);
        final allowed = {
          // What the person typed is theirs, not the app's.
          'admin',
          _typedAddress,
          '•' * 'garrison-dev-password'.length,
          // The framework's own text for the one navigation entry. Flutter has no
          // pseudo-language, so it stays English.
          const DefaultMaterialLocalizations().tabLabel(
            tabIndex: 1,
            tabCount: 1,
          ),
        };
        expect(
          {...shown, ...spoken}
              .difference(allowed)
              .where((text) => !(text.startsWith('[') && text.endsWith(']'))),
          isEmpty,
          reason: 'texts that are not translated',
        );
        handle.dispose();
      });
    }
  });
}
