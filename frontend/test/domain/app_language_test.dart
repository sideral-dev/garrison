import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:garrison/domain/models/app_language.dart';
import 'package:garrison/domain/models/theme_preference.dart';

void main() {
  test('the device language picks the app language', () {
    AppLanguage of(List<String> tags) => AppLanguage.forDevice([
      for (final tag in tags)
        switch (tag.split('-')) {
          [final language] => Locale(language),
          [final language, final country, ...] => Locale(language, country),
          _ => const Locale('und'),
        },
    ]);

    expect(of(['en-US']), AppLanguage.english);
    expect(of(['pt-PT']), AppLanguage.portuguese);
    // Brazilian and plain Portuguese get European Portuguese.
    expect(of(['pt-BR']), AppLanguage.portuguese);
    expect(of(['pt']), AppLanguage.portuguese);
    // The first supported language in the list wins.
    expect(of(['fr-FR', 'pt-BR', 'en']), AppLanguage.portuguese);
    expect(of(['de-DE']), AppLanguage.english);
    expect(of([]), AppLanguage.english);
  });

  test('the pseudo-language is offered in debug builds only', () {
    expect(AppLanguage.choices(debug: false), [
      AppLanguage.english,
      AppLanguage.portuguese,
    ]);
    expect(AppLanguage.choices(debug: true), contains(AppLanguage.pseudo));
  });

  test('a stored tag is read back', () {
    expect(AppLanguage.fromTag('pt-PT'), AppLanguage.portuguese);
    expect(AppLanguage.fromTag('en-XA'), AppLanguage.pseudo);
    expect(AppLanguage.fromTag('xx'), isNull);
    expect(AppLanguage.fromTag(null), isNull);
  });

  test('an unknown stored theme follows the device', () {
    expect(ThemePreference.fromName('dark'), ThemePreference.dark);
    expect(ThemePreference.fromName('neon'), ThemePreference.system);
    expect(ThemePreference.fromName(null), ThemePreference.system);
  });
}
