import 'dart:io';

import 'package:material_ui/material_ui.dart';

/// Aerospace-grounded selectable accent color preset.
final class AccentPreset {
  const AccentPreset({
    required this.id,
    required this.name,
    required this.reference,
    required this.darkColor,
    required this.lightColor,
    required this.darkSubtle,
    required this.lightSubtle,
  });

  final String id;
  final String name;
  final String reference;
  final Color darkColor;
  final Color lightColor;
  final Color darkSubtle;
  final Color lightSubtle;

  /// All built-in aerospace accent presets — intentionally avoiding pure red
  /// and pure green so UI accents never collide with semantic danger/ok status.
  static const List<AccentPreset> all = [
    AccentPreset(
      id: 'supernova',
      name: 'Supernova',
      reference: 'NASA PMS 185 · International Orange',
      darkColor: Color(0xFFF06428),
      lightColor: Color(0xFFD94E18),
      darkSubtle: Color(0xFF2C1914),
      lightSubtle: Color(0xFFFCEAE3),
    ),
    AccentPreset(
      id: 'kapton',
      name: 'Kapton Gold',
      reference: 'Spacecraft MLI thermal foil · Artemis ochre',
      darkColor: Color(0xFFD9A45B),
      lightColor: Color(0xFFB57E28),
      darkSubtle: Color(0xFF2B2214),
      lightSubtle: Color(0xFFFAF0DE),
    ),
    AccentPreset(
      id: 'orbit',
      name: 'NASA Orbit',
      reference: 'NASA Pantone 286 · Orbital Cobalt',
      darkColor: Color(0xFF4B8BF5),
      lightColor: Color(0xFF1B56C4),
      darkSubtle: Color(0xFF14213B),
      lightSubtle: Color(0xFFE5EEFC),
    ),
    AccentPreset(
      id: 'ion',
      name: 'Ion Cyan',
      reference: 'Hall-effect thruster plasma cyan',
      darkColor: Color(0xFF38BDF8),
      lightColor: Color(0xFF0277BD),
      darkSubtle: Color(0xFF112533),
      lightSubtle: Color(0xFFE2F3FC),
    ),
    AccentPreset(
      id: 'nebula',
      name: 'Nebula Violet',
      reference: 'Deep-space ultraviolet telemetry',
      darkColor: Color(0xFF9B7BFF),
      lightColor: Color(0xFF6B46E5),
      darkSubtle: Color(0xFF1E1836),
      lightSubtle: Color(0xFFEEE9FC),
    ),
  ];

  static AccentPreset byId(String id) {
    final mapped = switch (id) {
      // Migrate removed red/green presets that collided with semantic statuses.
      'soyuz' => 'ion',
      'roscosmos' => 'nebula',
      _ => id,
    };
    for (final preset in all) {
      if (preset.id == mapped) return preset;
    }
    return all.first;
  }
}

/// Semantic color tokens for Polyglot's Dark ("Deep Field") and Light ("Flight Manual") themes.
final class PolyglotColors extends ThemeExtension<PolyglotColors> {
  const PolyglotColors({
    required this.bgCanvas,
    required this.bgSubtle,
    required this.bgElevated,
    required this.bgHover,
    required this.bgUserCard,
    required this.bgAccentSubtle,
    required this.borderSubtle,
    required this.borderStrong,
    required this.textPrimary,
    required this.textSecondary,
    required this.textMuted,
    required this.accentPrimary,
    required this.accentSecondary,
    required this.accentOnPrimary,
    required this.statusOk,
    required this.statusOkSubtle,
    required this.statusDanger,
  });

  factory PolyglotColors.dark(AccentPreset accent) => PolyglotColors(
    bgCanvas: const Color(0xFF0B0D14),
    bgSubtle: const Color(0xFF111520),
    bgElevated: const Color(0xFF171C2A),
    bgHover: const Color(0xFF1F2536),
    bgUserCard: const Color(0xFF141926),
    bgAccentSubtle: accent.darkSubtle,
    borderSubtle: const Color(0xFF21273A),
    borderStrong: const Color(0xFF333C54),
    textPrimary: const Color(0xFFF3EFE6),
    textSecondary: const Color(0xFFA3ABB9),
    textMuted: const Color(0xFF687085),
    accentPrimary: accent.darkColor,
    accentSecondary: const Color(0xFFD9A45B),
    accentOnPrimary: const Color(0xFFFFFDF8),
    statusOk: const Color(0xFF22C55E),
    statusOkSubtle: const Color(0xFF11281B),
    statusDanger: const Color(0xFFEF4444),
  );

  factory PolyglotColors.light(AccentPreset accent) => PolyglotColors(
    bgCanvas: const Color(0xFFF8F5EE),
    bgSubtle: const Color(0xFFEFECE3),
    bgElevated: const Color(0xFFFFFDF9),
    bgHover: const Color(0xFFE6E1D5),
    bgUserCard: const Color(0xFFF2EFE6),
    bgAccentSubtle: accent.lightSubtle,
    borderSubtle: const Color(0xFFE0DACD),
    borderStrong: const Color(0xFFC8C0B0),
    textPrimary: const Color(0xFF181B22),
    textSecondary: const Color(0xFF555963),
    textMuted: const Color(0xFF86837A),
    accentPrimary: accent.lightColor,
    accentSecondary: const Color(0xFFB58030),
    accentOnPrimary: const Color(0xFFFFFDF9),
    statusOk: const Color(0xFF16803C),
    statusOkSubtle: const Color(0xFFE2F5E9),
    statusDanger: const Color(0xFFDC2626),
  );

  final Color bgCanvas;
  final Color bgSubtle;
  final Color bgElevated;
  final Color bgHover;
  final Color bgUserCard;
  final Color bgAccentSubtle;
  final Color borderSubtle;
  final Color borderStrong;
  final Color textPrimary;
  final Color textSecondary;
  final Color textMuted;
  final Color accentPrimary;
  final Color accentSecondary;
  final Color accentOnPrimary;
  final Color statusOk;
  final Color statusOkSubtle;
  final Color statusDanger;

  @override
  PolyglotColors copyWith({
    Color? bgCanvas,
    Color? bgSubtle,
    Color? bgElevated,
    Color? bgHover,
    Color? bgUserCard,
    Color? bgAccentSubtle,
    Color? borderSubtle,
    Color? borderStrong,
    Color? textPrimary,
    Color? textSecondary,
    Color? textMuted,
    Color? accentPrimary,
    Color? accentSecondary,
    Color? accentOnPrimary,
    Color? statusOk,
    Color? statusOkSubtle,
    Color? statusDanger,
  }) => PolyglotColors(
    bgCanvas: bgCanvas ?? this.bgCanvas,
    bgSubtle: bgSubtle ?? this.bgSubtle,
    bgElevated: bgElevated ?? this.bgElevated,
    bgHover: bgHover ?? this.bgHover,
    bgUserCard: bgUserCard ?? this.bgUserCard,
    bgAccentSubtle: bgAccentSubtle ?? this.bgAccentSubtle,
    borderSubtle: borderSubtle ?? this.borderSubtle,
    borderStrong: borderStrong ?? this.borderStrong,
    textPrimary: textPrimary ?? this.textPrimary,
    textSecondary: textSecondary ?? this.textSecondary,
    textMuted: textMuted ?? this.textMuted,
    accentPrimary: accentPrimary ?? this.accentPrimary,
    accentSecondary: accentSecondary ?? this.accentSecondary,
    accentOnPrimary: accentOnPrimary ?? this.accentOnPrimary,
    statusOk: statusOk ?? this.statusOk,
    statusOkSubtle: statusOkSubtle ?? this.statusOkSubtle,
    statusDanger: statusDanger ?? this.statusDanger,
  );

  @override
  PolyglotColors lerp(covariant PolyglotColors? other, double t) {
    if (other == null) return this;
    return PolyglotColors(
      bgCanvas: Color.lerp(bgCanvas, other.bgCanvas, t)!,
      bgSubtle: Color.lerp(bgSubtle, other.bgSubtle, t)!,
      bgElevated: Color.lerp(bgElevated, other.bgElevated, t)!,
      bgHover: Color.lerp(bgHover, other.bgHover, t)!,
      bgUserCard: Color.lerp(bgUserCard, other.bgUserCard, t)!,
      bgAccentSubtle: Color.lerp(bgAccentSubtle, other.bgAccentSubtle, t)!,
      borderSubtle: Color.lerp(borderSubtle, other.borderSubtle, t)!,
      borderStrong: Color.lerp(borderStrong, other.borderStrong, t)!,
      textPrimary: Color.lerp(textPrimary, other.textPrimary, t)!,
      textSecondary: Color.lerp(textSecondary, other.textSecondary, t)!,
      textMuted: Color.lerp(textMuted, other.textMuted, t)!,
      accentPrimary: Color.lerp(accentPrimary, other.accentPrimary, t)!,
      accentSecondary: Color.lerp(accentSecondary, other.accentSecondary, t)!,
      accentOnPrimary: Color.lerp(accentOnPrimary, other.accentOnPrimary, t)!,
      statusOk: Color.lerp(statusOk, other.statusOk, t)!,
      statusOkSubtle: Color.lerp(statusOkSubtle, other.statusOkSubtle, t)!,
      statusDanger: Color.lerp(statusDanger, other.statusDanger, t)!,
    );
  }
}

/// Editorial serif + Aerospace UI sans (`IBM Plex Sans`) + code monospace
/// (`JetBrains Mono`) typography with modern CJK fallbacks (`Noto Sans SC`,
/// `Noto Serif SC`, and upright Kaiti/LXGW WenKai for CJK emphasis).
abstract final class PolyglotTypography {
  /// Package hosting the bundled `Newsreader`, `IBMPlexSans`, and
  /// `JetBrainsMono` font families.
  static const String fontPackage = 'polyglot_ui_kit';

  static const String displayFamily = 'Newsreader';
  static const String uiFamily = 'IBMPlexSans';
  static const String monoFamily = 'JetBrainsMono';
  static const String cjkEmphasisFamily = 'LXGW WenKai';

  static const String packagedDisplayFamily =
      'packages/$fontPackage/$displayFamily';
  static const String packagedUiFamily = 'packages/$fontPackage/$uiFamily';
  static const String packagedMonoFamily = 'packages/$fontPackage/$monoFamily';

  static List<String> get cjkFallback {
    if (Platform.isMacOS) {
      return const ['PingFang SC', 'Noto Sans SC', 'Hiragino Sans GB', 'Heiti SC'];
    }
    if (Platform.isWindows) {
      return const [
        'Noto Sans SC',
        'Noto Sans CJK SC',
        'HarmonyOS Sans SC',
        'MiSans',
        'Microsoft YaHei UI',
        'Microsoft YaHei',
        'Segoe UI',
      ];
    }
    return const ['Noto Sans CJK SC', 'Noto Sans SC', 'WenQuanYi Micro Hei', 'sans-serif'];
  }

  /// Editorial CJK serif fallback for Hero & Markdown headings.
  static List<String> get cjkSerifFallback {
    if (Platform.isMacOS) {
      return const ['Songti SC', 'Noto Serif SC', 'STSong', 'PingFang SC'];
    }
    if (Platform.isWindows) {
      return const [
        'Noto Serif SC',
        'Noto Serif CJK SC',
        'STSong',
        'SimSun',
        'Noto Sans SC',
        'Microsoft YaHei UI',
      ];
    }
    return const ['Noto Serif CJK SC', 'Noto Serif SC', 'Noto Sans CJK SC', 'serif'];
  }

  /// Upright Kaiti / WenKai fallback used for CJK `*emphasis*` runs so Skia
  /// renders refined editorial calligraphy instead of jagged synthetic slants.
  static List<String> get cjkEmphasisFallback {
    if (Platform.isMacOS) {
      return const [
        'LXGW WenKai Screen',
        'LXGW WenKai Lite',
        'Kaiti SC',
        'STKaiti',
        'Songti SC',
        'Noto Serif SC',
      ];
    }
    if (Platform.isWindows) {
      return const [
        'LXGW WenKai Screen',
        'LXGW WenKai Lite',
        'STKaiti',
        'KaiTi',
        'Noto Serif SC',
        'STSong',
        'Noto Sans SC',
      ];
    }
    return const [
      'LXGW WenKai Screen',
      'LXGW WenKai Lite',
      'AR PL UKai CN',
      'Noto Serif CJK SC',
      'Noto Sans CJK SC',
    ];
  }

  static Color cjkEmphasisColor(PolyglotColors colors, {required bool isDark}) =>
      Color.lerp(
        colors.textPrimary,
        colors.accentSecondary,
        isDark ? 0.22 : 0.20,
      )!.withValues(alpha: isDark ? 0.88 : 0.84);

  static Color inlineCodeForeground({required bool isDark}) =>
      isDark ? const Color(0xFFF4B792) : const Color(0xFF9C3A14);

  static Color inlineCodeBackground({required bool isDark}) => isDark
      ? const Color(0xFF1E2942).withValues(alpha: 0.56)
      : const Color(0xFFDCD4C2).withValues(alpha: 0.42);

  static Color inlineCodeBorder({required bool isDark}) => isDark
      ? const Color(0xFF334366).withValues(alpha: 0.52)
      : const Color(0xFFC5B9A4).withValues(alpha: 0.55);

  static Color codeBlockCanvas({required bool isDark}) =>
      isDark ? const Color(0xFF080B12) : const Color(0xFFF3EFE6);

  static Color codeBlockHeader({required bool isDark}) =>
      isDark ? const Color(0xFF121724) : const Color(0xFFEAE4D7);

  static TextStyle displayHero(
    Color color, {
    FontStyle style = FontStyle.normal,
  }) => TextStyle(
    fontFamily: packagedDisplayFamily,
    fontFamilyFallback: cjkSerifFallback,
    fontSize: 34,
    height: 1.24,
    fontWeight: FontWeight.w500,
    fontStyle: style,
    color: color,
    letterSpacing: -0.25,
  );

  static TextStyle displayTitle(Color color) => TextStyle(
    fontFamily: packagedDisplayFamily,
    fontFamilyFallback: cjkSerifFallback,
    fontSize: 20,
    height: 1.35,
    fontWeight: FontWeight.w600,
    color: color,
    letterSpacing: -0.15,
  );

  static TextStyle heading(Color color, {double size = 18}) => TextStyle(
    fontFamily: packagedDisplayFamily,
    fontFamilyFallback: cjkSerifFallback,
    fontSize: size,
    height: 1.35,
    fontWeight: FontWeight.w600,
    letterSpacing: -0.15,
    color: color,
  );

  static TextStyle body(
    Color color, {
    double size = 14.5,
    FontWeight weight = FontWeight.w400,
  }) => TextStyle(
    fontFamily: packagedUiFamily,
    fontFamilyFallback: cjkFallback,
    fontSize: size,
    height: 1.72,
    letterSpacing: 0.15,
    fontWeight: weight,
    color: color,
  );

  static TextStyle uiLabel(
    Color color, {
    double size = 12.5,
    FontWeight weight = FontWeight.w500,
  }) => TextStyle(
    fontFamily: packagedUiFamily,
    fontFamilyFallback: cjkFallback,
    fontSize: size,
    height: 1.35,
    leadingDistribution: TextLeadingDistribution.even,
    fontWeight: weight,
    color: color,
  );

  static TextStyle mono(
    Color color, {
    double size = 12.5,
    FontWeight weight = FontWeight.w400,
    double height = 1.62,
  }) => TextStyle(
    fontFamily: packagedMonoFamily,
    fontFamilyFallback: cjkFallback,
    fontSize: size,
    height: height,
    leadingDistribution: TextLeadingDistribution.even,
    fontWeight: weight,
    color: color,
  );

  /// Tight-leading monospace style for single-line UI pills, keycaps, and badges.
  static TextStyle monoBadge(
    Color color, {
    double size = 10.5,
    FontWeight weight = FontWeight.w500,
  }) => mono(color, size: size, weight: weight, height: 1.2);
}

/// Subtle motion baseline (120–200 ms ease-out, honors OS reduce-motion).
abstract final class PolyglotMotion {
  static const Curve easeOut = Curves.easeOutCubic;

  static Duration fast(BuildContext context) =>
      MediaQuery.disableAnimationsOf(context)
      ? Duration.zero
      : const Duration(milliseconds: 120);

  static Duration normal(BuildContext context) =>
      MediaQuery.disableAnimationsOf(context)
      ? Duration.zero
      : const Duration(milliseconds: 180);
}

/// Builds a complete Material [ThemeData] backed by [PolyglotColors].
///
/// [splashFactory] defaults to [NoSplash.splashFactory] and [highlightColor]
/// defaults to [Colors.transparent] to preserve crisp desktop surfaces while
/// allowing mobile clients (ADR 0012) to opt into tactile ink feedback.
ThemeData buildPolyglotTheme({
  required Brightness brightness,
  required String accentId,
  InteractiveInkFeatureFactory? splashFactory,
  Color? highlightColor,
}) {
  final accent = AccentPreset.byId(accentId);
  final colors = brightness == Brightness.dark
      ? PolyglotColors.dark(accent)
      : PolyglotColors.light(accent);

  final scheme = ColorScheme(
    brightness: brightness,
    primary: colors.accentPrimary,
    onPrimary: colors.accentOnPrimary,
    secondary: colors.accentSecondary,
    onSecondary: colors.bgCanvas,
    error: colors.statusDanger,
    onError: colors.accentOnPrimary,
    surface: colors.bgCanvas,
    onSurface: colors.textPrimary,
    surfaceContainer: colors.bgSubtle,
    surfaceContainerHigh: colors.bgElevated,
    surfaceContainerHighest: colors.bgHover,
    outline: colors.borderStrong,
    outlineVariant: colors.borderSubtle,
  );

  return ThemeData(
    useMaterial3: true,
    brightness: brightness,
    colorScheme: scheme,
    scaffoldBackgroundColor: colors.bgCanvas,
    fontFamily: PolyglotTypography.packagedUiFamily,
    fontFamilyFallback: PolyglotTypography.cjkFallback,
    dividerColor: colors.borderSubtle,
    dividerTheme: DividerThemeData(
      color: colors.borderSubtle,
      thickness: 1,
      space: 1,
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: colors.bgElevated,
      surfaceTintColor: Colors.transparent,
    ),
    splashFactory: splashFactory ?? NoSplash.splashFactory,
    highlightColor: highlightColor ?? Colors.transparent,
    hoverColor: colors.bgHover,
    textSelectionTheme: TextSelectionThemeData(
      cursorColor: colors.accentPrimary,
      selectionColor: colors.accentPrimary.withValues(
        alpha: brightness == Brightness.dark ? 0.30 : 0.26,
      ),
      selectionHandleColor: colors.accentPrimary,
    ),
    scrollbarTheme: ScrollbarThemeData(
      thickness: const WidgetStatePropertyAll<double>(6),
      radius: const Radius.circular(6),
      thumbColor: WidgetStatePropertyAll<Color>(
        colors.borderStrong.withValues(alpha: 0.65),
      ),
    ),
    tooltipTheme: TooltipThemeData(
      waitDuration: const Duration(milliseconds: 450),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
      decoration: BoxDecoration(
        color: colors.bgElevated,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: colors.borderStrong),
      ),
      textStyle: PolyglotTypography.uiLabel(colors.textPrimary, size: 11.5),
    ),
    extensions: [colors],
  );
}

extension PolyglotThemeContext on BuildContext {
  PolyglotColors get colors => Theme.of(this).extension<PolyglotColors>()!;
  bool get isDark => Theme.of(this).brightness == Brightness.dark;
}
