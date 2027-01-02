import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../model/chat_view_models.dart';

/// Font families bundled under `packages/yingzao_ui/assets/fonts/` (SIL OFL 1.1).
///
/// Uses explicit `packages/yingzao_ui/<family>` names instead of passing
/// `TextStyle(package: ...)` because Flutter's `TextStyle` prepends `package`
/// to EVERY entry in `fontFamilyFallback`, which breaks system CJK fallbacks.
const String kEditorialFont = 'packages/yingzao_ui/Newsreader';
const String kProseFont = 'packages/yingzao_ui/IBMPlexSans';
const String kMonoFont = 'packages/yingzao_ui/JetBrainsMono';

bool _fontLicensesRegistered = false;

/// Registers the bundled SIL OFL 1.1 font licenses and MIT provider icon
/// license with Flutter's [LicenseRegistry].
void registerYingzaoFontLicenses() {
  if (_fontLicensesRegistered) return;
  _fontLicensesRegistered = true;
  LicenseRegistry.addLicense(() async* {
    const entries = <(String, String)>[
      ('IBM Plex Sans', 'packages/yingzao_ui/assets/fonts/OFL-IBMPlexSans.txt'),
      (
        'JetBrains Mono',
        'packages/yingzao_ui/assets/fonts/OFL-JetBrainsMono.txt',
      ),
      ('Newsreader', 'packages/yingzao_ui/assets/fonts/OFL-Newsreader.txt'),
      ('@lobehub/icons', 'packages/yingzao_ui/assets/icons/LICENSE'),
    ];
    for (final (name, assetPath) in entries) {
      try {
        final text = await rootBundle.loadString(assetPath);
        yield LicenseEntryWithLineBreaks(<String>[name], text);
      } catch (_) {}
    }
  });
}

/// Platform-aware CJK sans fallback stack (uses `defaultTargetPlatform` so
/// `packages/yingzao_ui` stays strictly `dart:io`-free).
List<String> get kProseFallbacks {
  return switch (defaultTargetPlatform) {
    TargetPlatform.macOS || TargetPlatform.iOS => const <String>[
      'PingFang SC',
      'Noto Sans SC',
      'Hiragino Sans GB',
      'Heiti SC',
    ],
    TargetPlatform.windows => const <String>[
      'Noto Sans SC',
      'Noto Sans CJK SC',
      'HarmonyOS Sans SC',
      'MiSans',
      'Microsoft YaHei UI',
      'Microsoft YaHei',
      'Segoe UI',
    ],
    _ => const <String>[
      'Noto Sans CJK SC',
      'Noto Sans SC',
      'WenQuanYi Micro Hei',
      'sans-serif',
    ],
  };
}

/// Editorial CJK serif fallback for Hero & Markdown headings.
List<String> get kEditorialFallbacks {
  return switch (defaultTargetPlatform) {
    TargetPlatform.macOS || TargetPlatform.iOS => const <String>[
      'Songti SC',
      'Noto Serif SC',
      'STSong',
      'PingFang SC',
    ],
    TargetPlatform.windows => const <String>[
      'Noto Serif SC',
      'Noto Serif CJK SC',
      'STSong',
      'SimSun',
      'Noto Sans SC',
      'Microsoft YaHei UI',
    ],
    _ => const <String>[
      'Noto Serif CJK SC',
      'Noto Serif SC',
      'Noto Sans CJK SC',
      'serif',
    ],
  };
}

/// Upright Kaiti / LXGW WenKai fallback for CJK `*emphasis*` runs so Skia
/// renders refined editorial calligraphy instead of jagged synthetic slants.
List<String> get kCjkEmphasisFallbacks {
  return switch (defaultTargetPlatform) {
    TargetPlatform.macOS || TargetPlatform.iOS => const <String>[
      'LXGW WenKai Screen',
      'LXGW WenKai Lite',
      'Kaiti SC',
      'STKaiti',
      'Songti SC',
      'Noto Serif SC',
    ],
    TargetPlatform.windows => const <String>[
      'LXGW WenKai Screen',
      'LXGW WenKai Lite',
      'STKaiti',
      'KaiTi',
      'Noto Serif SC',
      'STSong',
      'Noto Sans SC',
      'Microsoft YaHei UI',
    ],
    _ => const <String>[
      'LXGW WenKai Screen',
      'LXGW WenKai Lite',
      'AR PL UKai CN',
      'Noto Serif CJK SC',
      'Noto Sans CJK SC',
    ],
  };
}

List<String> get kMonoFallbacks => <String>[
  'Cascadia Mono',
  'Consolas',
  ...kProseFallbacks,
];

@immutable
final class YingzaoPalette extends ThemeExtension<YingzaoPalette> {
  const YingzaoPalette({
    required this.isDark,
    required this.canvas,
    required this.hull,
    required this.deck,
    required this.elevated,
    required this.hover,
    required this.textPrimary,
    required this.textSecondary,
    required this.textMuted,
    required this.accent,
    required this.accentSecondary,
    required this.accentSubtle,
    required this.ok,
    required this.danger,
    required this.warning,
    required this.hairline,
    required this.borderStrong,
    required this.codeBg,
    required this.codeHeaderBg,
    required this.inlineCodeBg,
    required this.inlineCodeText,
    required this.linkText,
    required this.userCardBg,
    required this.tableHeaderBg,
    required this.hudGlassBg,
    required this.blueprintLine,
  });

  final bool isDark;
  final Color canvas;
  final Color hull;
  final Color deck;
  final Color elevated;
  final Color hover;
  final Color textPrimary;
  final Color textSecondary;
  final Color textMuted;
  final Color accent;
  final Color accentSecondary;
  final Color accentSubtle;
  final Color ok;
  final Color danger;
  final Color warning;
  final Color hairline;
  final Color borderStrong;
  final Color codeBg;
  final Color codeHeaderBg;
  final Color inlineCodeBg;
  final Color inlineCodeText;
  final Color linkText;
  final Color userCardBg;
  final Color tableHeaderBg;
  final Color hudGlassBg;
  final Color blueprintLine;

  /// Deep Field (Dark) — Aerospace night telemetry palette.
  static const YingzaoPalette deepField = YingzaoPalette(
    isDark: true,
    canvas: Color(0xFF0B0D14),
    hull: Color(0xFF111520),
    deck: Color(0xFF171C2A),
    elevated: Color(0xFF171C2A),
    hover: Color(0xFF1F2536),
    textPrimary: Color(0xFFF3EFE6),
    textSecondary: Color(0xFFA3ABB9),
    textMuted: Color(0xFF687085),
    accent: Color(0xFFF06428),
    accentSecondary: Color(0xFFD9A45B),
    accentSubtle: Color(0xFF2C1914),
    ok: Color(0xFF22C55E),
    danger: Color(0xFFEF4444),
    warning: Color(0xFFD9A45B),
    hairline: Color(0xFF21273A),
    borderStrong: Color(0xFF333C54),
    codeBg: Color(0xFF080B12),
    codeHeaderBg: Color(0xFF121724),
    inlineCodeBg: Color(0x8F1E2942),
    inlineCodeText: Color(0xFFF4B792),
    linkText: Color(0xFF6AA9FF),
    userCardBg: Color(0xFF141926),
    tableHeaderBg: Color(0xFF111520),
    hudGlassBg: Color(0xFA141926),
    blueprintLine: Color(0x886AA9FF),
  );

  /// Flight Manual (Light) — Apollo checklist warm paper palette.
  static const YingzaoPalette flightManual = YingzaoPalette(
    isDark: false,
    canvas: Color(0xFFF8F5EE),
    hull: Color(0xFFEFECE3),
    deck: Color(0xFFFFFDF9),
    elevated: Color(0xFFFFFDF9),
    hover: Color(0xFFE6E1D5),
    textPrimary: Color(0xFF181B22),
    textSecondary: Color(0xFF555963),
    textMuted: Color(0xFF86837A),
    accent: Color(0xFFD94E18),
    accentSecondary: Color(0xFFB58030),
    accentSubtle: Color(0xFFFCEAE3),
    ok: Color(0xFF16803C),
    danger: Color(0xFFDC2626),
    warning: Color(0xFFB57E28),
    hairline: Color(0xFFE0DACD),
    borderStrong: Color(0xFFC8C0B0),
    codeBg: Color(0xFFF3EFE6),
    codeHeaderBg: Color(0xFFEAE4D7),
    inlineCodeBg: Color(0x6BDCD4C2),
    inlineCodeText: Color(0xFF9C3A14),
    linkText: Color(0xFF1B56C4),
    userCardBg: Color(0xFFFFFDF9),
    tableHeaderBg: Color(0xFFEFECE3),
    hudGlassBg: Color(0xFAFFFDF9),
    blueprintLine: Color(0x801B56C4),
  );

  static YingzaoPalette of(BuildContext context) {
    return Theme.of(context).extension<YingzaoPalette>() ?? deepField;
  }

  TextStyle proseStyle({
    double fontSize = 14.5,
    FontWeight fontWeight = FontWeight.w400,
    Color? color,
    double height = 1.68,
    double? letterSpacing = 0.12,
  }) {
    return TextStyle(
      fontFamily: kProseFont,
      fontFamilyFallback: kProseFallbacks,
      fontSize: fontSize,
      fontWeight: fontWeight,
      color: color ?? textPrimary,
      height: height,
      letterSpacing: letterSpacing,
    );
  }

  /// Tight even-leading UI label style for pills, tabs, chips, and menus.
  TextStyle uiLabelStyle({
    double fontSize = 12.5,
    FontWeight fontWeight = FontWeight.w500,
    Color? color,
    double height = 1.25,
  }) {
    return TextStyle(
      fontFamily: kProseFont,
      fontFamilyFallback: kProseFallbacks,
      fontSize: fontSize,
      fontWeight: fontWeight,
      color: color ?? textPrimary,
      height: height,
      leadingDistribution: TextLeadingDistribution.even,
    );
  }

  /// Upright editorial Kaiti / WenKai emphasis style (`*动作描写*`).
  TextStyle emphasisStyle({
    double fontSize = 14.5,
    double height = 1.68,
  }) {
    final warmInk = Color.lerp(
      textPrimary,
      accentSecondary,
      isDark ? 0.22 : 0.20,
    )!.withValues(alpha: isDark ? 0.88 : 0.84);
    return TextStyle(
      fontFamily: kCjkEmphasisFallbacks.first,
      fontFamilyFallback: kCjkEmphasisFallbacks,
      fontSize: fontSize,
      fontWeight: FontWeight.w400,
      fontStyle: FontStyle.normal,
      color: warmInk,
      height: height,
    );
  }

  TextStyle editorialStyle({
    double fontSize = 20,
    FontWeight fontWeight = FontWeight.w600,
    Color? color,
    double height = 1.32,
  }) {
    return TextStyle(
      fontFamily: kEditorialFont,
      fontFamilyFallback: kEditorialFallbacks,
      fontSize: fontSize,
      fontWeight: fontWeight,
      color: color ?? textPrimary,
      height: height,
      letterSpacing: -0.15,
    );
  }

  TextStyle monoStyle({
    double fontSize = 12.5,
    FontWeight fontWeight = FontWeight.w400,
    Color? color,
    double height = 1.48,
  }) {
    return TextStyle(
      fontFamily: kMonoFont,
      fontFamilyFallback: kMonoFallbacks,
      fontSize: fontSize,
      fontWeight: fontWeight,
      color: color ?? textPrimary,
      height: height,
      leadingDistribution: TextLeadingDistribution.even,
    );
  }

  @override
  YingzaoPalette copyWith({
    bool? isDark,
    Color? canvas,
    Color? hull,
    Color? deck,
    Color? elevated,
    Color? hover,
    Color? textPrimary,
    Color? textSecondary,
    Color? textMuted,
    Color? accent,
    Color? accentSecondary,
    Color? accentSubtle,
    Color? ok,
    Color? danger,
    Color? warning,
    Color? hairline,
    Color? borderStrong,
    Color? codeBg,
    Color? codeHeaderBg,
    Color? inlineCodeBg,
    Color? inlineCodeText,
    Color? linkText,
    Color? userCardBg,
    Color? tableHeaderBg,
    Color? hudGlassBg,
    Color? blueprintLine,
  }) {
    return YingzaoPalette(
      isDark: isDark ?? this.isDark,
      canvas: canvas ?? this.canvas,
      hull: hull ?? this.hull,
      deck: deck ?? this.deck,
      elevated: elevated ?? this.elevated,
      hover: hover ?? this.hover,
      textPrimary: textPrimary ?? this.textPrimary,
      textSecondary: textSecondary ?? this.textSecondary,
      textMuted: textMuted ?? this.textMuted,
      accent: accent ?? this.accent,
      accentSecondary: accentSecondary ?? this.accentSecondary,
      accentSubtle: accentSubtle ?? this.accentSubtle,
      ok: ok ?? this.ok,
      danger: danger ?? this.danger,
      warning: warning ?? this.warning,
      hairline: hairline ?? this.hairline,
      borderStrong: borderStrong ?? this.borderStrong,
      codeBg: codeBg ?? this.codeBg,
      codeHeaderBg: codeHeaderBg ?? this.codeHeaderBg,
      inlineCodeBg: inlineCodeBg ?? this.inlineCodeBg,
      inlineCodeText: inlineCodeText ?? this.inlineCodeText,
      linkText: linkText ?? this.linkText,
      userCardBg: userCardBg ?? this.userCardBg,
      tableHeaderBg: tableHeaderBg ?? this.tableHeaderBg,
      hudGlassBg: hudGlassBg ?? this.hudGlassBg,
      blueprintLine: blueprintLine ?? this.blueprintLine,
    );
  }

  @override
  YingzaoPalette lerp(ThemeExtension<YingzaoPalette>? other, double t) {
    if (other is! YingzaoPalette) return this;
    return YingzaoPalette(
      isDark: t < 0.5 ? isDark : other.isDark,
      canvas: Color.lerp(canvas, other.canvas, t)!,
      hull: Color.lerp(hull, other.hull, t)!,
      deck: Color.lerp(deck, other.deck, t)!,
      elevated: Color.lerp(elevated, other.elevated, t)!,
      hover: Color.lerp(hover, other.hover, t)!,
      textPrimary: Color.lerp(textPrimary, other.textPrimary, t)!,
      textSecondary: Color.lerp(textSecondary, other.textSecondary, t)!,
      textMuted: Color.lerp(textMuted, other.textMuted, t)!,
      accent: Color.lerp(accent, other.accent, t)!,
      accentSecondary: Color.lerp(accentSecondary, other.accentSecondary, t)!,
      accentSubtle: Color.lerp(accentSubtle, other.accentSubtle, t)!,
      ok: Color.lerp(ok, other.ok, t)!,
      danger: Color.lerp(danger, other.danger, t)!,
      warning: Color.lerp(warning, other.warning, t)!,
      hairline: Color.lerp(hairline, other.hairline, t)!,
      borderStrong: Color.lerp(borderStrong, other.borderStrong, t)!,
      codeBg: Color.lerp(codeBg, other.codeBg, t)!,
      codeHeaderBg: Color.lerp(codeHeaderBg, other.codeHeaderBg, t)!,
      inlineCodeBg: Color.lerp(inlineCodeBg, other.inlineCodeBg, t)!,
      inlineCodeText: Color.lerp(inlineCodeText, other.inlineCodeText, t)!,
      linkText: Color.lerp(linkText, other.linkText, t)!,
      userCardBg: Color.lerp(userCardBg, other.userCardBg, t)!,
      tableHeaderBg: Color.lerp(tableHeaderBg, other.tableHeaderBg, t)!,
      hudGlassBg: Color.lerp(hudGlassBg, other.hudGlassBg, t)!,
      blueprintLine: Color.lerp(blueprintLine, other.blueprintLine, t)!,
    );
  }
}

ThemeData buildYingzaoTheme(YingzaoThemeMode mode) {
  final palette = mode == YingzaoThemeMode.light
      ? YingzaoPalette.flightManual
      : YingzaoPalette.deepField;
  final brightness = palette.isDark ? Brightness.dark : Brightness.light;
  final colorScheme = ColorScheme(
    brightness: brightness,
    primary: palette.accent,
    onPrimary: const Color(0xFFFFFDF9),
    secondary: palette.accentSecondary,
    onSecondary: palette.canvas,
    error: palette.danger,
    onError: const Color(0xFFFFFDF9),
    surface: palette.canvas,
    onSurface: palette.textPrimary,
    surfaceContainer: palette.hull,
    surfaceContainerHigh: palette.elevated,
    surfaceContainerHighest: palette.hover,
    outline: palette.borderStrong,
    outlineVariant: palette.hairline,
  );

  return ThemeData(
    useMaterial3: true,
    brightness: brightness,
    colorScheme: colorScheme,
    scaffoldBackgroundColor: palette.canvas,
    fontFamily: kProseFont,
    fontFamilyFallback: kProseFallbacks,
    dividerColor: palette.hairline,
    dividerTheme: DividerThemeData(
      color: palette.hairline,
      thickness: 1,
      space: 1,
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: palette.elevated,
      surfaceTintColor: Colors.transparent,
    ),
    splashFactory: NoSplash.splashFactory,
    highlightColor: Colors.transparent,
    hoverColor: palette.hover,
    textSelectionTheme: TextSelectionThemeData(
      cursorColor: palette.accent,
      selectionColor: palette.accent.withValues(
        alpha: palette.isDark ? 0.30 : 0.24,
      ),
      selectionHandleColor: palette.accent,
    ),
    scrollbarTheme: ScrollbarThemeData(
      thickness: const WidgetStatePropertyAll<double>(6),
      radius: const Radius.circular(6),
      thumbColor: WidgetStatePropertyAll<Color>(
        palette.borderStrong.withValues(alpha: 0.65),
      ),
    ),
    tooltipTheme: TooltipThemeData(
      waitDuration: const Duration(milliseconds: 450),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
      decoration: BoxDecoration(
        color: palette.elevated,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: palette.borderStrong),
      ),
      textStyle: palette.uiLabelStyle(fontSize: 11.5),
    ),
    extensions: <ThemeExtension<dynamic>>[palette],
  );
}

/// Crisp telemetry status dot with gentle breathing pulse and calibrated
/// pinpoint radial halo (`0` animation frames when idle or reduce-motion).
class YingzaoStatusDot extends StatefulWidget {
  const YingzaoStatusDot({
    super.key,
    required this.color,
    this.size = 6.5,
    this.pulsing = false,
    this.glow = true,
  });

  final Color color;
  final double size;
  final bool pulsing;
  final bool glow;

  @override
  State<YingzaoStatusDot> createState() => _YingzaoStatusDotState();
}

class _YingzaoStatusDotState extends State<YingzaoStatusDot>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final Animation<double> _pulseOpacity;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1100),
      value: 1.0,
    );
    _pulseOpacity = Tween<double>(begin: 0.38, end: 1.0).animate(
      CurvedAnimation(parent: _controller, curve: Curves.easeInOut),
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncAnimation();
  }

  @override
  void didUpdateWidget(covariant YingzaoStatusDot oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.pulsing != widget.pulsing) {
      _syncAnimation();
    }
  }

  void _syncAnimation() {
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    if (widget.pulsing && !reduceMotion) {
      if (!_controller.isAnimating) {
        _controller.repeat(reverse: true);
      }
    } else {
      if (_controller.isAnimating) {
        _controller.stop();
      }
      if (_controller.value != 1.0) {
        _controller.value = 1.0;
      }
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final palette = YingzaoPalette.of(context);
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final dot = _PinpointGlowDot(
      color: widget.color,
      size: widget.size,
      isDark: palette.isDark,
      glow: widget.glow,
    );
    if (!widget.pulsing || reduceMotion) return dot;
    return RepaintBoundary(
      child: FadeTransition(opacity: _pulseOpacity, child: dot),
    );
  }
}

class _PinpointGlowDot extends StatelessWidget {
  const _PinpointGlowDot({
    required this.color,
    required this.size,
    required this.isDark,
    required this.glow,
  });

  final Color color;
  final double size;
  final bool isDark;
  final bool glow;

  @override
  Widget build(BuildContext context) {
    final core = Container(
      width: size,
      height: size,
      decoration: BoxDecoration(color: color, shape: BoxShape.circle),
    );
    if (!glow) return core;

    double glowOpacity = 0.0;
    var effectiveColor = color;
    var effectiveRadius = size * 1.15;
    if (isDark) {
      glowOpacity = 0.32;
    } else {
      final hsl = HSLColor.fromColor(color);
      if (hsl.saturation >= 0.18) {
        effectiveColor = hsl
            .withLightness(hsl.lightness < 0.56 ? 0.56 : hsl.lightness)
            .withSaturation((hsl.saturation * 1.08).clamp(0.0, 1.0))
            .toColor();
        effectiveRadius = size * 0.90;
        glowOpacity = 0.16;
      }
    }

    if (glowOpacity <= 0) return core;
    return Stack(
      alignment: Alignment.center,
      clipBehavior: Clip.none,
      children: <Widget>[
        Positioned.fill(
          child: IgnorePointer(
            child: CustomPaint(
              painter: _PinpointHaloPainter(
                color: effectiveColor.withValues(alpha: glowOpacity),
                radius: effectiveRadius,
              ),
            ),
          ),
        ),
        core,
      ],
    );
  }
}

class _PinpointHaloPainter extends CustomPainter {
  const _PinpointHaloPainter({required this.color, required this.radius});

  final Color color;
  final double radius;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final outer = radius * 1.95;
    final shader = ui.Gradient.radial(
      center,
      outer,
      <Color>[
        color,
        color.withValues(alpha: color.a * 0.45),
        color.withValues(alpha: color.a * 0.14),
        color.withValues(alpha: 0.0),
      ],
      const <double>[0.0, 0.36, 0.70, 1.0],
    );
    canvas.drawCircle(center, outer, Paint()..shader = shader);
  }

  @override
  bool shouldRepaint(covariant _PinpointHaloPainter oldDelegate) =>
      color != oldDelegate.color || radius != oldDelegate.radius;
}

/// Official MIT `@lobehub/icons` 24x24 even-odd vector marks for Antigravity
/// and OpenAI/Codex, keeping fixed brand tints independent of UI accent.
class YingzaoProviderMark extends StatelessWidget {
  const YingzaoProviderMark({
    super.key,
    required this.providerId,
    this.size = 14,
  });

  final String providerId;
  final double size;

  @override
  Widget build(BuildContext context) {
    final palette = YingzaoPalette.of(context);
    return SizedBox(
      width: size,
      height: size,
      child: CustomPaint(
        painter: _ProviderMarkPainter(
          providerId: providerId.toLowerCase(),
          isDark: palette.isDark,
          neutralColor: palette.textSecondary,
        ),
      ),
    );
  }
}

final Path _kAntigravityPath = _buildAntigravityPath();
final Path _kOpenAiPath = _buildOpenAiPath();

Path _buildAntigravityPath() {
  final p = Path()..fillType = PathFillType.evenOdd;
  p.moveTo(21.751, 22.607);
  p.cubicTo(23.091, 23.612, 25.101, 22.942, 23.259, 21.099);
  p.cubicTo(17.73, 15.74, 18.904, 1, 12.037, 1);
  p.cubicTo(5.17, 1, 6.342, 15.74, 0.815, 21.1);
  p.cubicTo(-1.195, 23.109, 0.982, 23.611, 2.322, 22.606);
  p.cubicTo(7.514, 19.089, 7.179, 12.892, 12.037, 12.892);
  p.cubicTo(16.894, 12.892, 16.559, 19.089, 21.751, 22.607);
  p.close();
  return p;
}

Path _buildOpenAiPath() {
  final p = Path()..fillType = PathFillType.evenOdd;
  p.moveTo(9.205, 8.658);
  p.lineTo(9.205, 6.398);
  p.cubicTo(9.205, 6.208, 9.277, 6.065, 9.443, 5.97);
  p.lineTo(13.986, 3.354);
  p.cubicTo(14.605, 2.997, 15.342, 2.831, 16.103, 2.831);
  p.cubicTo(18.957, 2.831, 20.765, 5.043, 20.765, 7.397);
  p.cubicTo(20.765, 7.564, 20.765, 7.754, 20.741, 7.944);
  p.lineTo(16.031, 5.185);
  p.arcToPoint(
    const Offset(15.175, 5.185),
    radius: const Radius.elliptical(0.797, 0.797),
    rotation: 0,
    largeArc: false,
    clockwise: false,
  );
  p.lineTo(9.205, 8.658);
  p.close();
  p.moveTo(19.814, 17.458);
  p.lineTo(19.814, 12.06);
  p.cubicTo(19.814, 11.727, 19.671, 11.49, 19.385, 11.323);
  p.lineTo(13.415, 7.85);
  p.lineTo(15.365, 6.732);
  p.arcToPoint(
    const Offset(15.841, 6.732),
    radius: const Radius.elliptical(0.433, 0.433),
    rotation: 0,
    largeArc: false,
    clockwise: true,
  );
  p.lineTo(20.384, 9.349);
  p.cubicTo(21.693, 10.109, 22.573, 11.727, 22.573, 13.297);
  p.cubicTo(22.573, 15.105, 21.503, 16.77, 19.813, 17.46);
  p.close();
  p.moveTo(7.802, 12.703);
  p.lineTo(5.852, 11.561);
  p.cubicTo(5.685, 11.466, 5.613, 11.323, 5.613, 11.133);
  p.lineTo(5.613, 5.899);
  p.cubicTo(5.613, 3.354, 7.563, 1.427, 10.204, 1.427);
  p.cubicTo(11.204, 1.427, 12.131, 1.76, 12.916, 2.355);
  p.lineTo(8.23, 5.067);
  p.cubicTo(7.945, 5.233, 7.802, 5.471, 7.802, 5.804);
  p.lineTo(7.802, 12.702);
  p.close();
  p.moveTo(12, 15.128);
  p.lineTo(9.205, 13.558);
  p.lineTo(9.205, 10.228);
  p.lineTo(12, 8.658);
  p.lineTo(14.795, 10.228);
  p.lineTo(14.795, 13.558);
  p.lineTo(12, 15.128);
  p.close();
  p.moveTo(13.796, 22.358);
  p.cubicTo(12.796, 22.358, 11.869, 22.026, 11.084, 21.431);
  p.lineTo(15.77, 18.719);
  p.cubicTo(16.055, 18.553, 16.198, 18.315, 16.198, 17.982);
  p.lineTo(16.198, 11.084);
  p.lineTo(18.172, 12.226);
  p.cubicTo(18.339, 12.321, 18.41, 12.464, 18.41, 12.654);
  p.lineTo(18.41, 17.887);
  p.cubicTo(18.41, 20.432, 16.436, 22.359, 13.796, 22.359);
  p.close();
  p.moveTo(8.159, 17.055);
  p.lineTo(3.615, 14.438);
  p.cubicTo(2.307, 13.677, 1.427, 12.06, 1.427, 10.49);
  p.arcToPoint(
    const Offset(4.21, 6.327),
    radius: const Radius.elliptical(4.482, 4.482),
    rotation: 0,
    largeArc: false,
    clockwise: true,
  );
  p.lineTo(4.21, 11.75);
  p.cubicTo(4.21, 12.083, 4.353, 12.321, 4.638, 12.488);
  p.lineTo(10.585, 15.937);
  p.lineTo(8.635, 17.055);
  p.arcToPoint(
    const Offset(8.159, 17.055),
    radius: const Radius.elliptical(0.432, 0.432),
    rotation: 0,
    largeArc: false,
    clockwise: true,
  );
  p.close();
  p.moveTo(7.897, 20.955);
  p.cubicTo(5.209, 20.955, 3.235, 18.934, 3.235, 16.436);
  p.cubicTo(3.235, 16.246, 3.259, 16.056, 3.282, 15.866);
  p.lineTo(7.968, 18.576);
  p.cubicTo(8.254, 18.743, 8.539, 18.743, 8.824, 18.576);
  p.lineTo(14.794, 15.128);
  p.lineTo(14.794, 17.388);
  p.cubicTo(14.794, 17.578, 14.724, 17.721, 14.557, 17.816);
  p.lineTo(10.014, 20.432);
  p.cubicTo(9.395, 20.789, 8.658, 20.955, 7.897, 20.955);
  p.close();
  p.moveTo(13.796, 23.785);
  p.arcToPoint(
    const Offset(19.623, 19.029),
    radius: const Radius.elliptical(5.947, 5.947),
    rotation: 0,
    largeArc: false,
    clockwise: false,
  );
  p.cubicTo(22.287, 18.339, 24, 15.84, 24, 13.296);
  p.cubicTo(24, 11.631, 23.287, 10.014, 22.002, 8.848);
  p.cubicTo(22.121, 8.348, 22.192, 7.849, 22.192, 7.35);
  p.cubicTo(22.192, 3.949, 19.433, 1.403, 16.246, 1.403);
  p.cubicTo(15.604, 1.403, 14.986, 1.498, 14.366, 1.713);
  p.arcToPoint(
    const Offset(10.205, 0),
    radius: const Radius.elliptical(5.962, 5.962),
    rotation: 0,
    largeArc: false,
    clockwise: false,
  );
  p.arcToPoint(
    const Offset(4.378, 4.757),
    radius: const Radius.elliptical(5.947, 5.947),
    rotation: 0,
    largeArc: false,
    clockwise: false,
  );
  p.cubicTo(1.713, 5.447, 0, 7.945, 0, 10.49);
  p.cubicTo(0, 12.156, 0.713, 13.773, 1.998, 14.938);
  p.cubicTo(1.879, 15.438, 1.808, 15.938, 1.808, 16.437);
  p.cubicTo(1.808, 19.838, 4.567, 22.383, 7.754, 22.383);
  p.cubicTo(8.396, 22.383, 9.014, 22.288, 9.634, 22.074);
  p.arcToPoint(
    const Offset(13.796, 23.787),
    radius: const Radius.elliptical(5.96, 5.96),
    rotation: 0,
    largeArc: false,
    clockwise: false,
  );
  p.close();
  return p;
}

class _ProviderMarkPainter extends CustomPainter {
  const _ProviderMarkPainter({
    required this.providerId,
    required this.isDark,
    required this.neutralColor,
  });

  final String providerId;
  final bool isDark;
  final Color neutralColor;

  @override
  void paint(Canvas canvas, Size size) {
    final scaleX = size.width / 24.0;
    final scaleY = size.height / 24.0;
    if (providerId == 'agy' || providerId == 'antigravity') {
      final paint = Paint()
        ..color = isDark ? const Color(0xFFF05A28) : const Color(0xFFDF4619)
        ..style = PaintingStyle.fill
        ..isAntiAlias = true;
      canvas.save();
      canvas.scale(scaleX, scaleY);
      canvas.drawPath(_kAntigravityPath, paint);
      canvas.restore();
      return;
    }

    if (providerId == 'codex' || providerId == 'openai') {
      final paint = Paint()
        ..color = isDark ? const Color(0xFF10A37F) : const Color(0xFF0E8A6C)
        ..style = PaintingStyle.fill
        ..isAntiAlias = true;
      canvas.save();
      canvas.scale(scaleX, scaleY);
      canvas.drawPath(_kOpenAiPath, paint);
      canvas.restore();
      return;
    }

    canvas.drawCircle(
      Offset(size.width * 0.5, size.height * 0.5),
      size.width * 0.32,
      Paint()
        ..color = neutralColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5
        ..isAntiAlias = true,
    );
  }

  @override
  bool shouldRepaint(covariant _ProviderMarkPainter oldDelegate) =>
      providerId != oldDelegate.providerId ||
      isDark != oldDelegate.isDark ||
      neutralColor != oldDelegate.neutralColor;
}
