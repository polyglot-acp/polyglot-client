import 'package:material_ui/material_ui.dart';

import '../../design/polyglot_theme.dart';

/// Brightness-calibrated Aerospace orbital lane palette ensuring WCAG-AA
/// legibility in both Dark ("Deep Field") and Light ("Flight Manual") themes.
///
/// Lane 0 (`main`) always tracks the user's selected [PolyglotColors.accentPrimary],
/// while Lanes `1..k` cycle through high-contrast Aerospace orbital pigments.
abstract final class TurnGraphPalette {
  static const List<Color> _darkSideLanes = <Color>[
    Color(0xFF38BDF8), // Ion Cyan
    Color(0xFF2DD4BF), // Soyuz Teal
    Color(0xFFE8B45A), // Kapton Ochre
    Color(0xFFA78BFA), // Nebula Violet
    Color(0xFFF472B6), // Solar Rose
    Color(0xFF60A5FA), // NASA Orbit Cobalt
  ];

  static const List<Color> _lightSideLanes = <Color>[
    Color(0xFF0369A1), // Deep Ion
    Color(0xFF0F766E), // Deep Soyuz Teal
    Color(0xFFA16207), // Deep Kapton Ochre
    Color(0xFF6D28D9), // Deep Nebula Violet
    Color(0xFFBE185D), // Deep Solar Rose
    Color(0xFF1D4ED8), // Deep Orbital Cobalt
  ];

  /// Returns the calibrated lane color for [lane] under [colors] and [isDark].
  static Color laneColor(
    int lane,
    PolyglotColors colors, {
    required bool isDark,
    bool detached = false,
  }) {
    if (detached) {
      return colors.textMuted.withValues(alpha: isDark ? 0.52 : 0.48);
    }
    if (lane <= 0) {
      return colors.accentPrimary;
    }
    final palette = isDark ? _darkSideLanes : _lightSideLanes;
    return palette[(lane - 1) % palette.length];
  }

  /// Quiet connecting track color for the canonical Lane 0 mainline spine.
  static Color mainlineTrack(PolyglotColors colors, {required bool isDark}) =>
      colors.borderStrong.withValues(alpha: isDark ? 0.72 : 0.65);

  /// Subtle warning/attention tint matching Polyglot's SettingsTone.warning.
  static Color attentionTint({required bool isDark}) =>
      isDark ? const Color(0xFFF59E0B) : const Color(0xFFD97706);
}
