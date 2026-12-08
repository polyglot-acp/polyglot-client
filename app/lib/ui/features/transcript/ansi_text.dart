import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../design/polyglot_theme.dart';

/// Parses ANSI SGR escape sequences (`\x1B[...m` — 16-color, 256-color
/// `38;5;N`/`48;5;N`, and 24-bit truecolor `38;2;R;G;B`/`48;2;R;G;B`) into
/// themed [TextSpan]s mapped cleanly to Polyglot's Dark and Light aerospace
/// palettes, while stripping non-color terminal control sequences (alternate
/// screen, cursor addressing, OSC queries) so raw VT100 noise never leaks.
final class AnsiText extends StatelessWidget {
  const AnsiText({
    super.key,
    required this.data,
    this.fontSize = 11.5,
    this.selectable = true,
  });

  final String data;
  final double fontSize;
  final bool selectable;

  static final RegExp _sgrPattern = RegExp(r'\x1B\[([0-9;]*)m');

  // OSC sequences: ESC ] ... (BEL | ESC \)
  static final RegExp _oscPattern = RegExp(
    r'\x1B\][^\x07\x1B]*(?:\x07|\x1B\\)',
  );

  // Non-SGR CSI sequences: ESC [ <params/intermediates> <final byte != 'm'>
  static final RegExp _nonSgrCsiPattern = RegExp(
    r'\x1B\[[0-9;?<>!=:\x20-\x2F]*[@A-Za-ln-z~`^]',
  );

  // Character-set & single-char ESC modes: ESC ( B, ESC =, ESC >, ESC 7, ESC 8, etc.
  static final RegExp _otherEscPattern = RegExp(
    r'\x1B(?:\([A-Za-z0-9]|\)[A-Za-z0-9]|[=>78DEHMc])',
  );

  /// Strips non-SGR terminal control sequences (cursor movement, alternate
  /// screen, OSC title/color probes) while keeping SGR color codes intact.
  static String stripNonSgrControlSequences(String input) {
    if (!input.contains('\x1B') && !input.contains('\r')) return input;
    var cleaned = input
        .replaceAll(_oscPattern, '')
        .replaceAll(_nonSgrCsiPattern, '')
        .replaceAll(_otherEscPattern, '');
    if (cleaned.contains('\r')) {
      cleaned = cleaned.replaceAll('\r\n', '\n').replaceAll('\r', '');
    }
    return cleaned;
  }

  /// Strips all ANSI SGR color sequences and non-SGR control sequences to
  /// produce clean plain text (for clipboard copy, quotes, and agent context).
  static String stripAllAnsi(String input) {
    if (!input.contains('\x1B') && !input.contains('\r')) return input;
    return stripNonSgrControlSequences(input).replaceAll(_sgrPattern, '');
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final isDark = context.isDark;
    final base = PolyglotTypography.mono(
      colors.textSecondary,
      size: fontSize,
      height: 1.4,
    );
    final sanitized = stripNonSgrControlSequences(data);
    final span = _parseAnsi(sanitized, base, colors, isDark: isDark);
    if (selectable) {
      return SelectableText.rich(span);
    }
    return Text.rich(span);
  }

  TextSpan _parseAnsi(
    String input,
    TextStyle base,
    PolyglotColors colors, {
    required bool isDark,
  }) {
    final spans = <InlineSpan>[];
    var cursor = 0;
    Color? fg;
    Color? bg;
    var bold = false;
    var dim = false;
    var italic = false;
    var underline = false;
    var strikethrough = false;

    TextStyle currentStyle() {
      var effectiveColor = fg ?? base.color!;
      if (dim) {
        effectiveColor = effectiveColor.withValues(alpha: 0.65);
      }
      final decorations = <TextDecoration>[
        if (underline) TextDecoration.underline,
        if (strikethrough) TextDecoration.lineThrough,
      ];
      return base.copyWith(
        color: effectiveColor,
        backgroundColor: bg?.withValues(alpha: isDark ? 0.28 : 0.22),
        fontWeight: bold ? FontWeight.w600 : FontWeight.w400,
        fontStyle: italic ? FontStyle.italic : FontStyle.normal,
        decoration: decorations.isEmpty
            ? TextDecoration.none
            : TextDecoration.combine(decorations),
      );
    }

    for (final match in _sgrPattern.allMatches(input)) {
      if (match.start > cursor) {
        spans.add(
          TextSpan(
            text: input.substring(cursor, match.start),
            style: currentStyle(),
          ),
        );
      }
      final rawCodes = match.group(1) ?? '';
      final codes = rawCodes.isEmpty
          ? const [0]
          : rawCodes
                .split(';')
                .map((part) => int.tryParse(part) ?? 0)
                .toList(growable: false);

      for (var i = 0; i < codes.length; i++) {
        final code = codes[i];
        switch (code) {
          case 0:
            fg = null;
            bg = null;
            bold = false;
            dim = false;
            italic = false;
            underline = false;
            strikethrough = false;
          case 1:
            bold = true;
          case 2:
            dim = true;
          case 3:
            italic = true;
          case 4:
            underline = true;
          case 9:
            strikethrough = true;
          case 22:
            bold = false;
            dim = false;
          case 23:
            italic = false;
          case 24:
            underline = false;
          case 29:
            strikethrough = false;
          case 38 || 48:
            final isBg = code == 48;
            if (i + 2 < codes.length && codes[i + 1] == 5) {
              final resolved = _xterm256Color(
                codes[i + 2],
                colors,
                isDark: isDark,
              );
              if (isBg) {
                bg = resolved;
              } else {
                fg = resolved;
              }
              i += 2;
            } else if (i + 4 < codes.length && codes[i + 1] == 2) {
              final r = codes[i + 2].clamp(0, 255);
              final g = codes[i + 3].clamp(0, 255);
              final b = codes[i + 4].clamp(0, 255);
              final resolved = Color.fromARGB(255, r, g, b);
              if (isBg) {
                bg = resolved;
              } else {
                fg = resolved;
              }
              i += 4;
            }
          case 39:
            fg = null;
          case 49:
            bg = null;
          default:
            if ((code >= 40 && code <= 47) || (code >= 100 && code <= 107)) {
              final mapped = _ansiColor(code - 10, colors, isDark: isDark);
              if (mapped != null) bg = mapped;
            } else {
              final mapped = _ansiColor(code, colors, isDark: isDark);
              if (mapped != null) fg = mapped;
            }
        }
      }
      cursor = match.end;
    }

    if (cursor < input.length) {
      spans.add(
        TextSpan(text: input.substring(cursor), style: currentStyle()),
      );
    }
    return TextSpan(style: base, children: spans);
  }

  Color? _ansiColor(
    int code,
    PolyglotColors colors, {
    required bool isDark,
  }) => switch (code) {
    30 => isDark ? const Color(0xFF565E72) : const Color(0xFF181B22),
    31 || 91 => colors.statusDanger,
    32 || 92 => colors.statusOk,
    33 || 93 => colors.accentSecondary,
    34 || 94 => isDark ? const Color(0xFF5B9BFF) : const Color(0xFF0B3D91),
    35 || 95 => isDark ? const Color(0xFFC58AF9) : const Color(0xFF7B3FA0),
    36 || 96 => isDark ? const Color(0xFF56C2C6) : const Color(0xFF1B7A80),
    37 || 97 => colors.textPrimary,
    90 => colors.textMuted,
    _ => null,
  };

  Color _xterm256Color(
    int idx,
    PolyglotColors colors, {
    required bool isDark,
  }) {
    final clampedIdx = idx.clamp(0, 255);
    if (clampedIdx < 8) {
      return _ansiColor(30 + clampedIdx, colors, isDark: isDark) ??
          colors.textPrimary;
    }
    if (clampedIdx < 16) {
      return _ansiColor(90 + (clampedIdx - 8), colors, isDark: isDark) ??
          colors.textPrimary;
    }
    if (clampedIdx >= 232) {
      final level = 8 + (clampedIdx - 232) * 10;
      final readable = isDark ? math.max(level, 108) : math.min(level, 150);
      return Color.fromARGB(255, readable, readable, readable);
    }
    final c = clampedIdx - 16;
    const cube = <int>[0, 95, 135, 175, 215, 255];
    final r = cube[(c ~/ 36) % 6];
    final g = cube[(c ~/ 6) % 6];
    final b = cube[c % 6];
    return Color.fromARGB(255, r, g, b);
  }
}
