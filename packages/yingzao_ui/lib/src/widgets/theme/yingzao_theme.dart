import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../model/chat_view_models.dart';

/// Font families bundled under `packages/yingzao_ui/assets/fonts/` (SIL OFL 1.1).
///
/// Uses explicit `packages/yingzao_ui/<family>` names instead of passing
/// `TextStyle(package: ...)` because Flutter's `TextStyle` prepends `package`
/// to EVERY entry in `fontFamilyFallback`, which would break system CJK
/// fallbacks like `Microsoft YaHei UI`.
const String kEditorialFont = 'packages/yingzao_ui/Newsreader';
const String kProseFont = 'packages/yingzao_ui/IBMPlexSans';
const String kMonoFont = 'packages/yingzao_ui/JetBrainsMono';

bool _fontLicensesRegistered = false;

/// Registers the bundled SIL OFL 1.1 font licenses with Flutter's
/// [LicenseRegistry] so they appear in packaged license notices.
void registerYingzaoFontLicenses() {
  if (_fontLicensesRegistered) return;
  _fontLicensesRegistered = true;
  LicenseRegistry.addLicense(() async* {
    const entries = <(String, String)>[
      ('IBM Plex Sans', 'packages/yingzao_ui/assets/fonts/OFL-IBMPlexSans.txt'),
      ('JetBrains Mono', 'packages/yingzao_ui/assets/fonts/OFL-JetBrainsMono.txt'),
      ('Newsreader', 'packages/yingzao_ui/assets/fonts/OFL-Newsreader.txt'),
    ];
    for (final (name, assetPath) in entries) {
      try {
        final text = await rootBundle.loadString(assetPath);
        yield LicenseEntryWithLineBreaks(<String>[name], text);
      } catch (_) {}
    }
  });
}

/// CJK-friendly fallback stack preventing synthetic slant or metric jumps.
const List<String> kProseFallbacks = <String>[
  'Microsoft YaHei UI',
  'PingFang SC',
  'Noto Sans CJK SC',
  'Segoe UI',
];

const List<String> kMonoFallbacks = <String>[
  'Cascadia Mono',
  'Consolas',
  'Microsoft YaHei UI',
];

@immutable
final class YingzaoPalette extends ThemeExtension<YingzaoPalette> {
  const YingzaoPalette({
    required this.isDark,
    required this.canvas,
    required this.hull,
    required this.deck,
    required this.elevated,
    required this.textPrimary,
    required this.textSecondary,
    required this.textMuted,
    required this.accent,
    required this.accentSubtle,
    required this.ok,
    required this.danger,
    required this.warning,
    required this.hairline,
    required this.codeBg,
    required this.inlineCodeBg,
    required this.inlineCodeText,
    required this.linkText,
    required this.linkBg,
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
  final Color textPrimary;
  final Color textSecondary;
  final Color textMuted;
  final Color accent;
  final Color accentSubtle;
  final Color ok;
  final Color danger;
  final Color warning;
  final Color hairline;
  final Color codeBg;
  final Color inlineCodeBg;
  final Color inlineCodeText;
  final Color linkText;
  final Color linkBg;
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
    elevated: Color(0xFF1D2334),
    textPrimary: Color(0xFFF3EFE6),
    textSecondary: Color(0xFFB5B9C6),
    textMuted: Color(0xFF757C90),
    accent: Color(0xFFF06428),
    accentSubtle: Color(0x24F06428),
    ok: Color(0xFF3B9E8C),
    danger: Color(0xFFED3B52),
    warning: Color(0xFFD9A45B),
    hairline: Color(0x1FF3EFE6),
    codeBg: Color(0xFF0E121C),
    inlineCodeBg: Color(0x1AC8D1E6),
    inlineCodeText: Color(0xFFE2B496),
    linkText: Color(0xFF7CB7FF),
    linkBg: Color(0x187CB7FF),
    userCardBg: Color(0xFF141926),
    tableHeaderBg: Color(0x14F3EFE6),
    hudGlassBg: Color(0xE0111520),
    blueprintLine: Color(0x997CB7FF),
  );

  /// Flight Manual (Light) — Apollo checklist warm paper palette.
  static const YingzaoPalette flightManual = YingzaoPalette(
    isDark: false,
    canvas: Color(0xFFF8F5EE),
    hull: Color(0xFFEFECE3),
    deck: Color(0xFFFFFDF9),
    elevated: Color(0xFFFFFFFF),
    textPrimary: Color(0xFF181B22),
    textSecondary: Color(0xFF4A505E),
    textMuted: Color(0xFF7F8594),
    accent: Color(0xFFD94E18),
    accentSubtle: Color(0x1AD94E18),
    ok: Color(0xFF2A6F68),
    danger: Color(0xFFD91E3C),
    warning: Color(0xFFB57E28),
    hairline: Color(0x1F181B22),
    codeBg: Color(0xFFF1EDE4),
    inlineCodeBg: Color(0x14181B22),
    inlineCodeText: Color(0xFF8C3B1C),
    linkText: Color(0xFF1B56C4),
    linkBg: Color(0x141B56C4),
    userCardBg: Color(0xFFF1EDE4),
    tableHeaderBg: Color(0x0D181B22),
    hudGlassBg: Color(0xE6F8F5EE),
    blueprintLine: Color(0x991B56C4),
  );

  static YingzaoPalette of(BuildContext context) {
    return Theme.of(context).extension<YingzaoPalette>() ?? deepField;
  }

  TextStyle proseStyle({
    double fontSize = 14.5,
    FontWeight fontWeight = FontWeight.w400,
    Color? color,
    double height = 1.62,
  }) {
    return TextStyle(
      fontFamily: kProseFont,
      fontFamilyFallback: kProseFallbacks,
      fontSize: fontSize,
      fontWeight: fontWeight,
      color: color ?? textPrimary,
      height: height,
    );
  }

  TextStyle editorialStyle({
    double fontSize = 20,
    FontWeight fontWeight = FontWeight.w500,
    Color? color,
    double height = 1.32,
  }) {
    return TextStyle(
      fontFamily: kEditorialFont,
      fontFamilyFallback: kProseFallbacks,
      fontSize: fontSize,
      fontWeight: fontWeight,
      color: color ?? textPrimary,
      height: height,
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
    );
  }

  @override
  YingzaoPalette copyWith({
    bool? isDark,
    Color? canvas,
    Color? hull,
    Color? deck,
    Color? elevated,
    Color? textPrimary,
    Color? textSecondary,
    Color? textMuted,
    Color? accent,
    Color? accentSubtle,
    Color? ok,
    Color? danger,
    Color? warning,
    Color? hairline,
    Color? codeBg,
    Color? inlineCodeBg,
    Color? inlineCodeText,
    Color? linkText,
    Color? linkBg,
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
      textPrimary: textPrimary ?? this.textPrimary,
      textSecondary: textSecondary ?? this.textSecondary,
      textMuted: textMuted ?? this.textMuted,
      accent: accent ?? this.accent,
      accentSubtle: accentSubtle ?? this.accentSubtle,
      ok: ok ?? this.ok,
      danger: danger ?? this.danger,
      warning: warning ?? this.warning,
      hairline: hairline ?? this.hairline,
      codeBg: codeBg ?? this.codeBg,
      inlineCodeBg: inlineCodeBg ?? this.inlineCodeBg,
      inlineCodeText: inlineCodeText ?? this.inlineCodeText,
      linkText: linkText ?? this.linkText,
      linkBg: linkBg ?? this.linkBg,
      userCardBg: userCardBg ?? this.userCardBg,
      tableHeaderBg: tableHeaderBg ?? this.tableHeaderBg,
      hudGlassBg: hudGlassBg ?? this.hudGlassBg,
      blueprintLine: blueprintLine ?? this.blueprintLine,
    );
  }

  @override
  YingzaoPalette lerp(ThemeExtension<YingzaoPalette>? other, double t) {
    if (other is! YingzaoPalette) return this;
    return t < 0.5 ? this : other;
  }
}

/// Builds the Material ThemeData for Polyglot Yingzao's aerospace themes.
ThemeData buildYingzaoTheme(YingzaoThemeMode mode) {
  final palette = mode == YingzaoThemeMode.dark
      ? YingzaoPalette.deepField
      : YingzaoPalette.flightManual;
  final brightness = palette.isDark ? Brightness.dark : Brightness.light;
  final scheme = ColorScheme(
    brightness: brightness,
    primary: palette.accent,
    onPrimary: const Color(0xFFFFFFFF),
    secondary: palette.ok,
    onSecondary: const Color(0xFFFFFFFF),
    error: palette.danger,
    onError: const Color(0xFFFFFFFF),
    surface: palette.canvas,
    onSurface: palette.textPrimary,
    surfaceContainerLowest: palette.canvas,
    surfaceContainerLow: palette.hull,
    surfaceContainer: palette.deck,
    surfaceContainerHigh: palette.elevated,
    outline: palette.hairline,
    outlineVariant: palette.hairline,
    errorContainer: palette.danger.withValues(alpha: 0.14),
    onErrorContainer: palette.danger,
  );

  return ThemeData(
    useMaterial3: true,
    brightness: brightness,
    colorScheme: scheme,
    scaffoldBackgroundColor: palette.canvas,
    fontFamily: kProseFont,
    fontFamilyFallback: kProseFallbacks,
    dividerColor: palette.hairline,
    tooltipTheme: TooltipThemeData(
      decoration: BoxDecoration(
        color: palette.elevated,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: palette.hairline),
      ),
      textStyle: palette.monoStyle(fontSize: 11.5, color: palette.textPrimary),
    ),
    textSelectionTheme: TextSelectionThemeData(
      cursorColor: palette.accent,
      selectionColor: palette.linkText.withValues(alpha: 0.24),
      selectionHandleColor: palette.accent,
    ),
    extensions: <ThemeExtension<dynamic>>[palette],
  );
}

/// Fixed-brand vector provider mark whose color never shifts with theme accents.
class YingzaoProviderMark extends StatelessWidget {
  const YingzaoProviderMark({
    super.key,
    required this.providerId,
    this.size = 15,
  });

  final String providerId;
  final double size;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: size,
      height: size,
      child: CustomPaint(
        painter: _ProviderMarkPainter(providerId: providerId.toLowerCase()),
      ),
    );
  }
}

class _ProviderMarkPainter extends CustomPainter {
  const _ProviderMarkPainter({required this.providerId});

  final String providerId;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    if (providerId == 'agy' || providerId == 'antigravity') {
      // Antigravity fixed Supernova orange delta chevron.
      final paint = Paint()
        ..color = const Color(0xFFF06428)
        ..style = PaintingStyle.fill
        ..isAntiAlias = true;
      final path = Path()
        ..moveTo(w * 0.50, h * 0.08)
        ..lineTo(w * 0.90, h * 0.90)
        ..quadraticBezierTo(w * 0.72, h * 0.76, w * 0.50, h * 0.64)
        ..quadraticBezierTo(w * 0.28, h * 0.76, w * 0.10, h * 0.90)
        ..close();
      canvas.drawPath(path, paint);
      return;
    }

    if (providerId == 'codex') {
      // Codex fixed emerald hexagonal aperture knot.
      final paint = Paint()
        ..color = const Color(0xFF10A37F)
        ..style = PaintingStyle.stroke
        ..strokeWidth = math.max(1.3, w * 0.11)
        ..strokeJoin = StrokeJoin.round
        ..isAntiAlias = true;
      final cx = w * 0.5;
      final cy = h * 0.5;
      final r = w * 0.36;
      final outer = Path();
      for (var i = 0; i < 6; i++) {
        final a = (i * math.pi / 3) - math.pi / 2;
        final p = Offset(cx + r * math.cos(a), cy + r * math.sin(a));
        if (i == 0) {
          outer.moveTo(p.dx, p.dy);
        } else {
          outer.lineTo(p.dx, p.dy);
        }
      }
      outer.close();
      canvas.drawPath(outer, paint);
      canvas.drawCircle(
        Offset(cx, cy),
        w * 0.13,
        Paint()
          ..color = const Color(0xFF10A37F)
          ..style = PaintingStyle.fill
          ..isAntiAlias = true,
      );
      return;
    }

    // Generic neutral node glyph for any future provider.
    canvas.drawCircle(
      Offset(w * 0.5, h * 0.5),
      w * 0.32,
      Paint()
        ..color = const Color(0xFF8A94A8)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5
        ..isAntiAlias = true,
    );
  }

  @override
  bool shouldRepaint(covariant _ProviderMarkPainter oldDelegate) =>
      oldDelegate.providerId != providerId;
}
