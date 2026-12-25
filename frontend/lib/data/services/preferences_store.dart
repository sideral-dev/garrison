import 'package:shared_preferences/shared_preferences.dart';

/// Small choices remembered on this device: the language, the theme and the server.
///
/// Never a token or anything personal: preferences are stored in clear.
abstract interface class PreferencesStore {
  Future<String?> read(String key);

  Future<void> write(String key, String value);

  Future<void> remove(String key);
}

/// Preferences in the platform's own store (`shared_preferences`).
///
/// When the store is unavailable, a choice still applies for this run and nothing is
/// remembered. How a store fails differs by platform: a platform exception, a browser's
/// own error when storage is blocked (not a Dart exception at all), a format error from
/// a damaged file. Preferences are never worth failing for, so this is the one place
/// that catches everything.
final class SharedPreferencesStore({SharedPreferencesAsync? preferences})
    implements PreferencesStore {
  final SharedPreferencesAsync _preferences =
      preferences ?? SharedPreferencesAsync();

  @override
  Future<String?> read(String key) async {
    try {
      return await _preferences.getString(key);
    } on Object {
      return null;
    }
  }

  @override
  Future<void> write(String key, String value) async {
    try {
      await _preferences.setString(key, value);
    } on Object {
      // Not remembered; the choice still applies now.
    }
  }

  @override
  Future<void> remove(String key) async {
    try {
      await _preferences.remove(key);
    } on Object {
      // Still stored; the choice is dropped for this run all the same.
    }
  }
}
