import 'package:garrison/ui/core/themes/app_colors.dart';
import 'package:material_ui/material_ui.dart';

/// The Material 3 themes built from the design tokens in [AppColors].
abstract final class AppTheme {
  /// Corner radius of cards, fields and buttons.
  static const double radius = 10;

  /// The widest a form or a card of text gets.
  static const double contentWidth = 384;

  static final ThemeData light = _build(Brightness.light, AppColors.light);
  static final ThemeData dark = _build(Brightness.dark, AppColors.dark);

  static ThemeData _build(Brightness brightness, AppColors colors) {
    final scheme = ColorScheme(
      brightness: brightness,
      primary: colors.primary,
      onPrimary: colors.onPrimary,
      secondary: colors.secondary,
      onSecondary: colors.onSecondary,
      secondaryContainer: colors.secondary,
      onSecondaryContainer: colors.onSecondary,
      error: colors.error,
      onError: colors.onError,
      surface: colors.background,
      onSurface: colors.foreground,
      onSurfaceVariant: colors.mutedForeground,
      surfaceContainerLowest: colors.background,
      surfaceContainerLow: colors.card,
      surfaceContainer: colors.card,
      surfaceContainerHigh: colors.muted,
      surfaceContainerHighest: colors.muted,
      outline: colors.inputBorder,
      outlineVariant: colors.border,
      // No tint: surfaces keep the token colours at every elevation.
      surfaceTint: const Color(0x00000000),
    );
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(radius),
    );
    OutlineInputBorder inputBorder(Color color, {double width = 1}) =>
        OutlineInputBorder(
          borderRadius: BorderRadius.circular(radius),
          borderSide: BorderSide(color: color, width: width),
        );

    return ThemeData(
      colorScheme: scheme,
      fontFamily: 'Roboto',
      // Every tap target is at least 48 by 48, on every platform.
      materialTapTargetSize: MaterialTapTargetSize.padded,
      visualDensity: VisualDensity.standard,
      scaffoldBackgroundColor: colors.background,
      dividerTheme: DividerThemeData(color: colors.border, space: 1),
      cardTheme: CardThemeData(
        color: colors.card,
        elevation: 0,
        margin: EdgeInsets.zero,
        shape: shape.copyWith(side: BorderSide(color: colors.border)),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          shape: shape,
          minimumSize: const Size(64, 48),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          shape: shape,
          minimumSize: const Size(64, 48),
          foregroundColor: colors.foreground,
          side: BorderSide(color: colors.inputBorder),
        ),
      ),
      inputDecorationTheme: InputDecorationThemeData(
        border: inputBorder(colors.inputBorder),
        enabledBorder: inputBorder(colors.inputBorder),
        focusedBorder: inputBorder(colors.ring, width: 2),
        errorBorder: inputBorder(colors.error),
        focusedErrorBorder: inputBorder(colors.error, width: 2),
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 12,
          vertical: 14,
        ),
      ),
      appBarTheme: AppBarThemeData(
        backgroundColor: colors.background,
        foregroundColor: colors.foreground,
        elevation: 0,
        scrolledUnderElevation: 0,
        shape: Border(bottom: BorderSide(color: colors.border)),
      ),
      navigationRailTheme: NavigationRailThemeData(
        backgroundColor: colors.card,
        indicatorColor: colors.secondary,
      ),
      drawerTheme: DrawerThemeData(backgroundColor: colors.card),
      snackBarTheme: const SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
      ),
    );
  }
}
