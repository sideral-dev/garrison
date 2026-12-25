import 'package:flutter_test/flutter_test.dart';
import 'package:garrison/config/app_config.dart';
import 'package:garrison/config/dependencies.dart';

import '../../testing/fake_api.dart';
import '../../testing/fakes.dart';

void main() {
  // A browser always has a page. This is what stands between a bug and a web app that
  // asks for a server, or talks to none.
  test('a web app that knows neither its page nor a server does not start', () {
    expect(
      () => buildDependencies(
        config: const AppConfig(),
        web: true,
        httpClient: FakeApi().client,
        tokens: FakeTokenStore(),
        preferences: FakePreferencesStore(),
        browser: FakeSystemBrowser(),
        webPage: FakeWebPage(),
      ),
      throwsStateError,
    );
  });

  test(
    'outside the web the app starts without a page and without a server',
    () {
      final providers = buildDependencies(
        config: const AppConfig(),
        web: false,
        httpClient: FakeApi().client,
        tokens: FakeTokenStore(),
        preferences: FakePreferencesStore(),
        browser: FakeSystemBrowser(),
        webPage: FakeWebPage(),
      );

      expect(providers, isNotEmpty);
    },
  );
}
