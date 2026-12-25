import 'dart:ui';

/// The design tokens: every colour of the app, for the light and the dark theme.
///
/// This is the only file with colour values. Widgets take colours from the theme
/// (`Theme.of(context).colorScheme`), which `app_theme.dart` builds from these.
final class const AppColors({
  required final Color background,
  required final Color foreground,
  required final Color card,
  required final Color primary,
  required final Color onPrimary,
  required final Color secondary,
  required final Color onSecondary,
  required final Color muted,
  required final Color mutedForeground,
  required final Color error,
  required final Color onError,
  required final Color border,
  required final Color inputBorder,
  required final Color ring,
}) {
  static const light = AppColors(
    background: Color(0xFFFFFFFF),
    foreground: Color(0xFF0A0A0A),
    card: Color(0xFFFFFFFF),
    primary: Color(0xFF171717),
    onPrimary: Color(0xFFFAFAFA),
    secondary: Color(0xFFF5F5F5),
    onSecondary: Color(0xFF171717),
    muted: Color(0xFFF5F5F5),
    mutedForeground: Color(0xFF636363),
    error: Color(0xFFC81E1E),
    onError: Color(0xFFFFFFFF),
    border: Color(0xFFE5E5E5),
    inputBorder: Color(0xFF8A8A8A),
    ring: Color(0xFF171717),
  );

  static const dark = AppColors(
    background: Color(0xFF0A0A0A),
    foreground: Color(0xFFFAFAFA),
    card: Color(0xFF171717),
    primary: Color(0xFFFAFAFA),
    onPrimary: Color(0xFF171717),
    secondary: Color(0xFF262626),
    onSecondary: Color(0xFFFAFAFA),
    muted: Color(0xFF262626),
    mutedForeground: Color(0xFFA3A3A3),
    error: Color(0xFFF87171),
    onError: Color(0xFF0A0A0A),
    border: Color(0xFF262626),
    inputBorder: Color(0xFF8A8A8A),
    ring: Color(0xFFFAFAFA),
  );
}
