import 'package:garrison/data/services/preferences_store.dart';

/// Where the address of the chosen server is kept on this device.
///
/// It is a preference, not a secret. When the preferences cannot be used, the choice
/// lasts for this run and the person is asked again at the next start.
final class const ServerStore({required final PreferencesStore _preferences}) {
  static const _key = 'garrison.server';

  /// Returns the stored address as it was written, or null.
  ///
  /// Whoever reads it checks it again: it may come from another build of the app.
  Future<String?> read() => _preferences.read(_key);

  Future<void> write(Uri server) => _preferences.write(_key, '$server');

  Future<void> clear() => _preferences.remove(_key);
}
