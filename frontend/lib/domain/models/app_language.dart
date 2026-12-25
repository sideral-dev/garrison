import 'dart:ui';

/// A language the app is translated into.
///
/// The first one is the fallback.
enum const AppLanguage(
  /// The BCP 47 tag, as stored on the device and shown in test keys.
  final String tag,
  final Locale locale,
) {
  english('en', Locale('en')),

  /// European Portuguese.
  ///
  /// Every Portuguese device gets it.
  portuguese('pt-PT', Locale('pt', 'PT')),

  /// Debug builds only: English, accented and padded, so text that is not translated
  /// and layouts that cannot fit a longer language stand out.
  pseudo('en-XA', Locale('en', 'XA'));

  /// Returns the languages a person can choose.
  ///
  /// [pseudo] is offered in [debug] builds only.
  static List<AppLanguage> choices({required bool debug}) => [
    english,
    portuguese,
    if (debug) pseudo,
  ];

  static AppLanguage? fromTag(String? tag) {
    for (final language in values) {
      if (language.tag == tag) return language;
    }
    return null;
  }

  /// The language for a device that prefers [locales], in order.
  static AppLanguage forDevice(List<Locale> locales) {
    for (final locale in locales) {
      for (final language in const [english, portuguese]) {
        if (language.locale.languageCode == locale.languageCode) {
          return language;
        }
      }
    }
    return english;
  }
}
