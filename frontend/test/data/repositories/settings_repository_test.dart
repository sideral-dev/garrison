import 'package:flutter_test/flutter_test.dart';
import 'package:garrison/data/repositories/settings_repository.dart';
import 'package:garrison/data/services/preferences_store.dart';
import 'package:garrison/domain/models/app_language.dart';
import 'package:garrison/domain/models/theme_preference.dart';

import '../../../testing/fakes.dart';

void main() {
  SettingsRepository repository(
    FakePreferencesStore preferences, {
    bool allowPseudoLanguage = false,
  }) => SettingsRepository(
    preferences: preferences,
    allowPseudoLanguage: allowPseudoLanguage,
  );

  test('nothing stored: follow the device', () async {
    final settings = repository(FakePreferencesStore());
    expect(settings.isLoaded, isFalse);

    await settings.load();

    expect(settings.isLoaded, isTrue);
    expect(settings.language, isNull);
    expect(settings.theme, ThemePreference.system);
  });

  test('stored choices are restored', () async {
    final settings = repository(
      FakePreferencesStore({
        'garrison.language': 'pt-PT',
        'garrison.theme': 'dark',
      }),
    );
    var notified = 0;
    settings.addListener(() => notified++);

    await settings.load();

    expect(settings.language, AppLanguage.portuguese);
    expect(settings.theme, ThemePreference.dark);
    expect(notified, 1);
  });

  test('a choice applies at once and is remembered', () async {
    final preferences = FakePreferencesStore();
    final settings = repository(preferences);
    await settings.load();
    var notified = 0;
    settings.addListener(() => notified++);

    await settings.setLanguage(AppLanguage.portuguese);
    await settings.setTheme(ThemePreference.light);
    // The same choice again changes nothing.
    await settings.setLanguage(AppLanguage.portuguese);
    await settings.setTheme(ThemePreference.light);

    expect(settings.language, AppLanguage.portuguese);
    expect(settings.theme, ThemePreference.light);
    expect(notified, 2);
    expect(preferences.values, {
      'garrison.language': 'pt-PT',
      'garrison.theme': 'light',
    });
  });

  test('the pseudo-language is restored in debug builds only', () async {
    final stored = {'garrison.language': 'en-XA'};
    final release = repository(FakePreferencesStore(stored));
    final debug = repository(
      FakePreferencesStore(stored),
      allowPseudoLanguage: true,
    );

    await release.load();
    await debug.load();

    expect(release.language, isNull);
    expect(debug.language, AppLanguage.pseudo);
  });

  test('a stored value the app does not know is ignored', () async {
    final settings = repository(
      FakePreferencesStore({
        'garrison.language': 'tlh',
        'garrison.theme': 'neon',
      }),
    );

    await settings.load();

    expect(settings.language, isNull);
    expect(settings.theme, ThemePreference.system);
  });

  test(
    'a store that fails still lets the app start, with the defaults',
    () async {
      final settings = SettingsRepository(
        preferences: _BrokenStore(),
        allowPseudoLanguage: false,
      );
      var notified = 0;
      settings.addListener(() => notified++);

      // Thrown on, so the uncaught-error handlers report it.
      await expectLater(settings.load(), throwsStateError);

      expect(settings.isLoaded, isTrue);
      expect(settings.language, isNull);
      expect(settings.theme, ThemePreference.system);
      expect(notified, 1);
    },
  );
}

final class _BrokenStore implements PreferencesStore {
  @override
  Future<String?> read(String key) async => throw StateError('broken');

  @override
  Future<void> write(String key, String value) async {}

  @override
  Future<void> remove(String key) async {}
}
