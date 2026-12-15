import 'package:flutter/material.dart';
import 'package:dynamic_color/dynamic_color.dart';
import 'package:finamp/services/finamp_settings_helper.dart';

const jellyfinBlueColor = Color(0xFF00A4DC);
const jellyfinPurpleColor = Color(0xFFAA5CC3);

const lightColorScheme = ColorScheme(
  brightness: Brightness.light,
  // Primary
  primary: Color(0xFFB85412),
  onPrimary: Color(0xFFFFFFFF),
  primaryContainer: Color(0xFFC4E8FF),
  onPrimaryContainer: Color(0xFF001E2C),
  // Secondary
  secondary: Color(0xFF406374),
  onSecondary: Color(0xFFFFFFFF),
  secondaryContainer: Color(0xFFCCE8F8),
  onSecondaryContainer: Color(0xFF1B333F),
  // Tertiary
  tertiary: Color(0xFF893DA2),
  onTertiary: Color(0xFFFFFFFF),
  tertiaryContainer: Color(0xFFFAD7FF),
  onTertiaryContainer: Color(0xFF330044),
  // Error
  error: Color(0xFFBA1A1A),
  errorContainer: Color(0xFFFFDAD6),
  onError: Color(0xFFFFFFFF),
  onErrorContainer: Color(0xFF410002),
  // Background & Surface
  background: Color(0xFFFCFDFE),
  onBackground: Color(0xFF191C1E),
  surface: Color(0xFFFCFDFE),
  surfaceContainerHighest: Color(0xFFFCFCFE),
  onSurface: Color(0xFF191C1E),
  surfaceVariant: Color(0xFFDDE4E8),
  onSurfaceVariant: Color(0xFF41484D),
  // Other colors
  outline: Color(0xFF727A7F),
  onInverseSurface: Color(0xFFF0F1F3),
  inverseSurface: Color(0xFF2E3133),
  inversePrimary: Color(0xFF7BD0FF),
  shadow: Color(0xFF000000),
  surfaceTint: Color(0xFF00668A),
  outlineVariant: Color(0xFFC0C7CD),
  scrim: Color(0xFF000000),
);

/// Homeplay dark scheme: Spotify-style neutral near-black surfaces with one orange accent
/// (matches the cassette icon). Used whenever no custom accent colour is picked in settings.
const homeplayOrange = Color(0xFFFF8A3D);
const darkColorScheme = ColorScheme(
  brightness: Brightness.dark,
  // Primary
  primary: homeplayOrange,
  onPrimary: Color(0xFF2A1200),
  primaryContainer: Color(0xFF5A2A08),
  onPrimaryContainer: Color(0xFFFFDBC7),
  // Secondary
  secondary: Color(0xFFE7BDA6),
  onSecondary: Color(0xFF231A14),
  secondaryContainer: Color(0xFF2E2A27),
  onSecondaryContainer: Color(0xFFF5E6DC),
  // Tertiary
  tertiary: Color(0xFFFFC56B),
  onTertiary: Color(0xFF2A1A00),
  tertiaryContainer: Color(0xFF4A3410),
  onTertiaryContainer: Color(0xFFFFE6BF),
  // Error
  error: Color(0xFFFFB4AB),
  errorContainer: Color(0xFF93000A),
  onError: Color(0xFF690005),
  onErrorContainer: Color(0xFFFFDAD6),
  // Background & Surface: neutral greys, no colour tint
  background: Color(0xFF121212),
  onBackground: Color(0xFFFFFFFF),
  surface: Color(0xFF121212),
  surfaceDim: Color(0xFF0C0C0C),
  surfaceBright: Color(0xFF2A2A2A),
  surfaceContainerLowest: Color(0xFF0C0C0C),
  surfaceContainerLow: Color(0xFF181818),
  surfaceContainer: Color(0xFF1E1E1E),
  surfaceContainerHigh: Color(0xFF242424),
  surfaceContainerHighest: Color(0xFF2A2A2A),
  onSurface: Color(0xFFFFFFFF),
  surfaceVariant: Color(0xFF2A2A2A),
  onSurfaceVariant: Color(0xFFB3B3B3),
  // Other colors
  outline: Color(0xFF727272),
  onInverseSurface: Color(0xFF121212),
  inverseSurface: Color(0xFFEDEDED),
  inversePrimary: Color(0xFFA34A10),
  shadow: Color(0xFF000000),
  surfaceTint: Color(0x00000000),
  outlineVariant: Color(0xFF3A3A3A),
  scrim: Color(0xFF000000),
);

/// If [color] is provided -> returns a generated color scheme
/// otherwise falls back to default color schemes
/// [lightColorScheme] or [darkColorScheme]
ColorScheme getColorScheme(Color? color, Brightness brightness, bool amoledTheme) {
  ColorScheme scheme = brightness == Brightness.dark ? darkColorScheme : lightColorScheme;

  if (color != null) {
    scheme = ColorScheme.fromSeed(
      seedColor: color,
      brightness: brightness,
      dynamicSchemeVariant: DynamicSchemeVariant.fidelity,
    );
  }

  if (amoledTheme && brightness == Brightness.dark) {
    scheme = scheme.copyWith(background: Color(0xFF000000), surface: Color(0xFF000000));
  }

  return scheme;
}

extension WarningColorScheme on ColorScheme {
  bool get _isLightMode => brightness == Brightness.light;

  Color get warning => _isLightMode ? const Color(0xFFE4572E) : Color(0xFFFFC759);
}
