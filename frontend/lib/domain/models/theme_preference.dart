/// The colours a person chose: the device's, or always light or dark.
enum ThemePreference {
  system,
  light,
  dark;

  static ThemePreference fromName(String? name) {
    for (final preference in values) {
      if (preference.name == name) return preference;
    }
    return system;
  }
}
