import 'package:flutter/foundation.dart';
import 'package:garrison/data/services/preferences_store.dart';
import 'package:garrison/domain/models/app_language.dart';
import 'package:garrison/domain/models/theme_preference.dart';

/// The choices a person made on this device: language and theme.
final class SettingsRepository({
  required final PreferencesStore _preferences,

  /// Whether the pseudo-language may be restored: debug builds only.
  required final bool _allowPseudoLanguage,
}) extends ChangeNotifier {
  static const _languageKey = 'garrison.language';
  static const _themeKey = 'garrison.theme';

  AppLanguage? _language;
  ThemePreference _theme = ThemePreference.system;
  bool _loaded = false;
  bool _disposed = false;

  /// The chosen language, or null to follow the device.
  AppLanguage? get language => _language;

  ThemePreference get theme => _theme;

  /// Whether [load] has finished reading the stored choices.
  bool get isLoaded => _loaded;

  /// Reads the stored choices.
  ///
  /// Call it once at startup.
  Future<void> load() async {
    try {
      final values = await Future.wait([
        _preferences.read(_languageKey),
        _preferences.read(_themeKey),
      ]);
      if (_disposed) return;
      final language = AppLanguage.fromTag(values[0]);
      if (language != AppLanguage.pseudo || _allowPseudoLanguage) {
        _language = language;
      }
      _theme = ThemePreference.fromName(values[1]);
    } finally {
      // Whatever the store did, the app starts: with the choices read so far.
      if (!_disposed) {
        _loaded = true;
        notifyListeners();
      }
    }
  }

  /// Switches the language now and remembers the choice.
  Future<void> setLanguage(AppLanguage language) async {
    if (_disposed || _language == language) return;
    _language = language;
    notifyListeners();
    await _preferences.write(_languageKey, language.tag);
  }

  /// Switches the theme now and remembers the choice.
  Future<void> setTheme(ThemePreference theme) async {
    if (_disposed || _theme == theme) return;
    _theme = theme;
    notifyListeners();
    await _preferences.write(_themeKey, theme.name);
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
