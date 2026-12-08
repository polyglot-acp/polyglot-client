import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../services/shell_assistant_service.dart';
import '../../design/polyglot_theme.dart';

/// 1:1 offset-preserving live-styled Markdown [TextEditingController].
///
/// Every character in [text] maps to the exact same UTF-16 offset in the
/// rendered [TextSpan], keeping desktop selection, undo/redo, CJK IME
/// composition, `/` slash-command triggers, and `@` mention triggers 100%
/// rock-solid while giving live Obsidian-style visual feedback for:
/// - `#` headings, `>` blockquotes, `- / * / 1.` lists
/// - `**bold**`, `*italic*`, `~~strikethrough~~`
/// - `` `inline code` `` and fenced ```code``` blocks
/// - `$math$` / `$$math$$` LaTeX expressions
/// - `[label](url)` links, leading `/commands`, and `@mentions`
final class MarkdownTextEditingController extends TextEditingController {
  MarkdownTextEditingController({super.text});

  bool _shellModeActive = false;
  String? _shellHighlightText;
  List<ShellHighlightSpan> _shellHighlightSpans = const <ShellHighlightSpan>[];

  /// Whether inline `!` / `!!` shell rendering mode is currently active.
  bool get isShellModeActive => _shellModeActive;

  /// Configures inline `!` / `!!` shell rendering mode.
  ///
  /// When [active] is `true`, Markdown styling is disabled so shell punctuation
  /// (`*`, `_`, `` ` ``, `#`, `$`) is never misformatted as Markdown. If [spans]
  /// from a real shell syntax-highlighting plugin are provided for [text], they
  /// are rendered with exact 1:1 UTF-16 offsets; otherwise the command renders
  /// as plain monospace with zero synthetic highlighting.
  void setShellHighlight({
    required bool active,
    String? text,
    List<ShellHighlightSpan> spans = const <ShellHighlightSpan>[],
  }) {
    final nextText = active ? text : null;
    final nextSpans = active ? spans : const <ShellHighlightSpan>[];
    if (_shellModeActive == active &&
        _shellHighlightText == nextText &&
        listEquals(_shellHighlightSpans, nextSpans)) {
      return;
    }
    _shellModeActive = active;
    _shellHighlightText = nextText;
    _shellHighlightSpans = List<ShellHighlightSpan>.unmodifiable(nextSpans);
    notifyListeners();
  }

  @override
  TextSpan buildTextSpan({
    required BuildContext context,
    TextStyle? style,
    required bool withComposing,
  }) {
    final baseStyle = style ?? PolyglotTypography.body(context.colors.textPrimary);
    final raw = value.text;
    if (raw.isEmpty) {
      return TextSpan(style: baseStyle, text: '');
    }

    final spans = _shellModeActive
        ? _styleShellText(context, raw, baseStyle)
        : _styleText(context, raw, baseStyle);

    // While an IME composing region is active, preserve Flutter's composing
    // underline by slicing and merging decoration onto the styled spans so
    // fenced code blocks, headings, bold spans, and mid-line `/commands` stay
    // intact with exact 1:1 UTF-16 character offsets.
    final composing = value.composing;
    if (withComposing &&
        composing.isValid &&
        !composing.isCollapsed &&
        composing.isNormalized &&
        composing.start >= 0 &&
        composing.end <= raw.length) {
      return TextSpan(
        style: baseStyle,
        children: _applyComposingUnderline(
          spans,
          baseStyle: baseStyle,
          composingStart: composing.start,
          composingEnd: composing.end,
        ),
      );
    }

    return TextSpan(style: baseStyle, children: spans);
  }

  static List<InlineSpan> _applyComposingUnderline(
    List<InlineSpan> spans, {
    required TextStyle baseStyle,
    required int composingStart,
    required int composingEnd,
  }) {
    var offset = 0;

    List<InlineSpan> walk(List<InlineSpan> input, TextStyle inheritedStyle) {
      final result = <InlineSpan>[];
      for (final span in input) {
        if (span is! TextSpan) {
          offset += 1;
          result.add(span);
          continue;
        }
        final effectiveStyle = span.style ?? inheritedStyle;
        final text = span.text;
        final children = span.children;
        final hasChildren = children != null && children.isNotEmpty;

        if (!hasChildren) {
          if (text == null || text.isEmpty) {
            result.add(span);
            continue;
          }
          final segStart = offset;
          final segEnd = offset + text.length;
          offset = segEnd;
          final overlapStart = math.max(segStart, composingStart);
          final overlapEnd = math.min(segEnd, composingEnd);
          if (overlapStart >= overlapEnd) {
            result.add(span);
            continue;
          }
          if (overlapStart > segStart) {
            result.add(
              TextSpan(
                text: text.substring(0, overlapStart - segStart),
                style: span.style,
              ),
            );
          }
          result.add(
            TextSpan(
              text: text.substring(
                overlapStart - segStart,
                overlapEnd - segStart,
              ),
              style: _withComposingUnderline(effectiveStyle),
            ),
          );
          if (overlapEnd < segEnd) {
            result.add(
              TextSpan(
                text: text.substring(overlapEnd - segStart),
                style: span.style,
              ),
            );
          }
          continue;
        }

        final nestedChildren = <InlineSpan>[];
        if (text != null && text.isNotEmpty) {
          final segStart = offset;
          final segEnd = offset + text.length;
          offset = segEnd;
          final overlapStart = math.max(segStart, composingStart);
          final overlapEnd = math.min(segEnd, composingEnd);
          if (overlapStart >= overlapEnd) {
            nestedChildren.add(TextSpan(text: text, style: effectiveStyle));
          } else {
            if (overlapStart > segStart) {
              nestedChildren.add(
                TextSpan(
                  text: text.substring(0, overlapStart - segStart),
                  style: effectiveStyle,
                ),
              );
            }
            nestedChildren.add(
              TextSpan(
                text: text.substring(
                  overlapStart - segStart,
                  overlapEnd - segStart,
                ),
                style: _withComposingUnderline(effectiveStyle),
              ),
            );
            if (overlapEnd < segEnd) {
              nestedChildren.add(
                TextSpan(
                  text: text.substring(overlapEnd - segStart),
                  style: effectiveStyle,
                ),
              );
            }
          }
        }
        nestedChildren.addAll(walk(children, effectiveStyle));
        result.add(TextSpan(style: span.style, children: nestedChildren));
      }
      return result;
    }

    return walk(spans, baseStyle);
  }

  static TextStyle _withComposingUnderline(TextStyle style) {
    final existing = style.decoration;
    final decoration = existing == null || existing == TextDecoration.none
        ? TextDecoration.underline
        : TextDecoration.combine(<TextDecoration>[
            existing,
            TextDecoration.underline,
          ]);
    return style.copyWith(decoration: decoration);
  }

  List<InlineSpan> _styleShellText(
    BuildContext context,
    String raw,
    TextStyle baseStyle,
  ) {
    final prevText = _shellHighlightText;
    if (_shellHighlightSpans.isEmpty || prevText == null || prevText.isEmpty) {
      return <InlineSpan>[TextSpan(text: raw, style: baseStyle)];
    }

    final effectiveSpans = prevText == raw
        ? _shellHighlightSpans
        : projectShellSpans(
            oldText: prevText,
            newText: raw,
            oldSpans: _shellHighlightSpans,
          );
    if (effectiveSpans.isEmpty) {
      return <InlineSpan>[TextSpan(text: raw, style: baseStyle)];
    }

    final colors = context.colors;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final out = <InlineSpan>[];
    var cursor = 0;

    for (final span in effectiveSpans) {
      final start = span.start.clamp(cursor, raw.length);
      final end = span.end.clamp(start, raw.length);
      if (start > cursor) {
        out.add(TextSpan(text: raw.substring(cursor, start), style: baseStyle));
      }
      if (end > start) {
        out.add(
          TextSpan(
            text: raw.substring(start, end),
            style: _applyShellSpanStyle(baseStyle, span, colors, isDark: isDark),
          ),
        );
        cursor = end;
      }
    }

    if (cursor < raw.length) {
      out.add(TextSpan(text: raw.substring(cursor), style: baseStyle));
    }
    return out;
  }

  /// Projects previously computed [oldSpans] for [oldText] onto [newText] using
  /// minimal prefix/suffix diffing so unchanged tokens stay stably highlighted
  /// across keystrokes while the authoritative async zsh plugin response is in
  /// flight (eliminating green -> plain -> green flicker).
  static List<ShellHighlightSpan> projectShellSpans({
    required String oldText,
    required String newText,
    required List<ShellHighlightSpan> oldSpans,
  }) {
    if (oldSpans.isEmpty || newText.isEmpty) {
      return const <ShellHighlightSpan>[];
    }
    if (oldText == newText) return oldSpans;

    final minLen = math.min(oldText.length, newText.length);
    var prefixLen = 0;
    while (prefixLen < minLen &&
        oldText.codeUnitAt(prefixLen) == newText.codeUnitAt(prefixLen)) {
      prefixLen++;
    }

    final maxSuffix = minLen - prefixLen;
    var suffixLen = 0;
    while (suffixLen < maxSuffix &&
        oldText.codeUnitAt(oldText.length - 1 - suffixLen) ==
            newText.codeUnitAt(newText.length - 1 - suffixLen)) {
      suffixLen++;
    }

    final oldEditStart = prefixLen;
    final oldEditEnd = oldText.length - suffixLen;
    final newEditEnd = newText.length - suffixLen;
    final delta = newText.length - oldText.length;
    final inserted = newEditEnd > oldEditStart
        ? newText.substring(oldEditStart, newEditEnd)
        : '';
    final insertedHasWhitespace =
        inserted.isNotEmpty && _whitespacePattern.hasMatch(inserted);

    final projected = <ShellHighlightSpan>[];
    var cursor = 0;

    for (final span in oldSpans) {
      int nextStart;
      int nextEnd;

      if (span.end < oldEditStart) {
        // Strictly inside unchanged prefix.
        nextStart = span.start;
        nextEnd = span.end;
      } else if (span.end == oldEditStart) {
        // Touches edit point on the left: extend smoothly across non-whitespace
        // typing (e.g. continuing a command/string), stay put on whitespace.
        nextStart = span.start;
        nextEnd = (!insertedHasWhitespace && newEditEnd > oldEditStart)
            ? newEditEnd
            : span.end;
      } else if (span.start >= oldEditEnd) {
        // Strictly inside unchanged suffix: shift by net edit delta.
        nextStart = span.start + delta;
        nextEnd = span.end + delta;
      } else if (span.start < oldEditStart && span.end > oldEditEnd) {
        // Edit happened strictly inside this span (e.g. editing inside quotes).
        nextStart = span.start;
        nextEnd = span.end + delta;
      } else if (span.start < oldEditStart) {
        // Left part survives before the edited region.
        nextStart = span.start;
        nextEnd = oldEditStart;
      } else {
        // Right part survives after the edited region.
        nextStart = newEditEnd;
        nextEnd = span.end + delta;
      }

      nextStart = nextStart.clamp(cursor, newText.length);
      nextEnd = nextEnd.clamp(nextStart, newText.length);
      if (nextEnd > nextStart) {
        projected.add(
          ShellHighlightSpan(
            start: nextStart,
            end: nextEnd,
            fg: span.fg,
            bg: span.bg,
            bold: span.bold,
            italic: span.italic,
            underline: span.underline,
            faint: span.faint,
          ),
        );
        cursor = nextEnd;
      }
    }

    return projected;
  }

  static final RegExp _whitespacePattern = RegExp(r'\s');

  static TextStyle _applyShellSpanStyle(
    TextStyle base,
    ShellHighlightSpan span,
    PolyglotColors colors, {
    required bool isDark,
  }) {
    var fg = span.fg != null
        ? _resolveTerminalColor(span.fg!, colors, isDark: isDark)
        : null;
    if (span.faint) {
      fg = (fg ?? base.color ?? colors.textPrimary).withValues(alpha: 0.6);
    }
    final bg = span.bg != null
        ? _resolveTerminalColor(span.bg!, colors, isDark: isDark)?.withValues(
            alpha: isDark ? 0.28 : 0.22,
          )
        : null;
    return base.copyWith(
      color: fg,
      backgroundColor: bg,
      fontWeight: span.bold ? FontWeight.w600 : base.fontWeight,
      fontStyle: span.italic ? FontStyle.italic : base.fontStyle,
      decoration: span.underline ? TextDecoration.underline : base.decoration,
      decorationColor: span.underline
          ? (fg ?? base.color ?? colors.textPrimary).withValues(alpha: 0.65)
          : base.decorationColor,
    );
  }

  static Color? _resolveTerminalColor(
    String token,
    PolyglotColors colors, {
    required bool isDark,
  }) {
    final lower = token.trim().toLowerCase();
    if (lower.isEmpty || lower == 'none' || lower == 'default') return null;

    if (lower.startsWith('#')) {
      final hex = lower.substring(1);
      if (hex.length == 6) {
        final parsed = int.tryParse(hex, radix: 16);
        if (parsed != null) return Color(0xFF000000 | parsed);
      } else if (hex.length == 3) {
        final r = int.tryParse('${hex[0]}${hex[0]}', radix: 16);
        final g = int.tryParse('${hex[1]}${hex[1]}', radix: 16);
        final b = int.tryParse('${hex[2]}${hex[2]}', radix: 16);
        if (r != null && g != null && b != null) {
          return Color.fromARGB(255, r, g, b);
        }
      }
      return null;
    }

    final numeric = int.tryParse(lower);
    if (numeric != null && numeric >= 0 && numeric <= 255) {
      return _xterm256Color(numeric, colors, isDark: isDark);
    }

    return switch (lower) {
      'green' || 'brightgreen' => colors.statusOk,
      'red' || 'brightred' => colors.statusDanger,
      'yellow' || 'brightyellow' =>
        isDark ? const Color(0xFFE5B567) : const Color(0xFFB4690E),
      'cyan' || 'brightcyan' =>
        isDark ? const Color(0xFF38BDF8) : const Color(0xFF0369A1),
      'blue' || 'brightblue' =>
        isDark ? const Color(0xFF60A5FA) : const Color(0xFF1D4ED8),
      'magenta' || 'brightmagenta' =>
        isDark ? const Color(0xFFC084FC) : const Color(0xFF7E22CE),
      'black' || 'brightblack' || 'gray' || 'grey' => colors.textMuted,
      'white' || 'brightwhite' => colors.textPrimary,
      _ => null,
    };
  }

  static Color _xterm256Color(
    int idx,
    PolyglotColors colors, {
    required bool isDark,
  }) {
    if (idx < 16) {
      const names = <String>[
        'black',
        'red',
        'green',
        'yellow',
        'blue',
        'magenta',
        'cyan',
        'white',
        'brightblack',
        'brightred',
        'brightgreen',
        'brightyellow',
        'brightblue',
        'brightmagenta',
        'brightcyan',
        'brightwhite',
      ];
      return _resolveTerminalColor(names[idx], colors, isDark: isDark) ??
          colors.textPrimary;
    }
    if (idx >= 232) {
      final level = 8 + (idx - 232) * 10;
      // Avoid invisible near-black/near-white gray comments against canvas.
      final clamped = isDark ? math.max(level, 108) : math.min(level, 150);
      return Color.fromARGB(255, clamped, clamped, clamped);
    }
    final c = idx - 16;
    const cube = <int>[0, 95, 135, 175, 215, 255];
    final r = cube[(c ~/ 36) % 6];
    final g = cube[(c ~/ 6) % 6];
    final b = cube[c % 6];
    return Color.fromARGB(255, r, g, b);
  }

  static List<InlineSpan> _styleText(
    BuildContext context,
    String text,
    TextStyle baseStyle,
  ) {
    if (text.isEmpty) return const [];
    final colors = context.colors;
    final markerStyle = baseStyle.copyWith(
      color: colors.textMuted.withValues(alpha: 0.65),
      fontWeight: FontWeight.w400,
    );
    final codeStyle = PolyglotTypography.mono(
      colors.textPrimary,
      size: (baseStyle.fontSize ?? 14) - 1.0,
      height: baseStyle.height ?? 1.45,
    ).copyWith(backgroundColor: colors.bgSubtle);
    final fenceLineStyle = PolyglotTypography.mono(
      colors.textSecondary,
      size: (baseStyle.fontSize ?? 14) - 1.2,
      height: baseStyle.height ?? 1.45,
    ).copyWith(backgroundColor: colors.bgSubtle.withValues(alpha: 0.72));
    final mathStyle = PolyglotTypography.mono(
      colors.accentSecondary,
      size: (baseStyle.fontSize ?? 14) - 1.0,
      height: baseStyle.height ?? 1.45,
    );

    final spans = <InlineSpan>[];
    final lines = text.split('\n');
    var inFence = false;

    for (var i = 0; i < lines.length; i++) {
      final line = lines[i];
      final trimmed = line.trimLeft();
      final isFenceToggle =
          trimmed.startsWith('```') || trimmed.startsWith('~~~');

      if (isFenceToggle) {
        inFence = !inFence;
        spans.add(
          TextSpan(
            text: line,
            style: PolyglotTypography.mono(
              colors.accentSecondary,
              size: (baseStyle.fontSize ?? 14) - 1.2,
              height: baseStyle.height ?? 1.45,
            ),
          ),
        );
      } else if (inFence) {
        spans.add(TextSpan(text: line, style: fenceLineStyle));
      } else {
        spans.addAll(
          _styleMarkdownLine(
            line,
            isFirstLine: i == 0,
            baseStyle: baseStyle,
            markerStyle: markerStyle,
            codeStyle: codeStyle,
            mathStyle: mathStyle,
            colors: colors,
          ),
        );
      }

      if (i < lines.length - 1) {
        spans.add(TextSpan(text: '\n', style: baseStyle));
      }
    }
    return spans;
  }

  static List<InlineSpan> _styleMarkdownLine(
    String line, {
    required bool isFirstLine,
    required TextStyle baseStyle,
    required TextStyle markerStyle,
    required TextStyle codeStyle,
    required TextStyle mathStyle,
    required PolyglotColors colors,
  }) {
    if (line.isEmpty) return const [];

    // 1. Leading `/command` on the first line
    if (isFirstLine) {
      final cmdMatch = RegExp(r'^(/[a-zA-Z0-9_:\-\$]+)').firstMatch(line);
      if (cmdMatch != null) {
        final cmd = cmdMatch.group(1)!;
        return [
          TextSpan(
            text: cmd,
            style: PolyglotTypography.mono(
              colors.accentPrimary,
              size: (baseStyle.fontSize ?? 14) - 0.5,
              weight: FontWeight.w600,
              height: baseStyle.height ?? 1.45,
            ),
          ),
          ..._styleInlines(
            line.substring(cmd.length),
            baseStyle: baseStyle,
            markerStyle: markerStyle,
            codeStyle: codeStyle,
            mathStyle: mathStyle,
            colors: colors,
          ),
        ];
      }
    }

    // 2. ATX Heading (`# `, `## `, `### `, `#### `)
    final headingMatch = RegExp(r'^(#{1,6}\s+)(.*)$').firstMatch(line);
    if (headingMatch != null) {
      final hashes = headingMatch.group(1)!;
      final rest = headingMatch.group(2)!;
      final headingStyle = baseStyle.copyWith(fontWeight: FontWeight.w600);
      return [
        TextSpan(text: hashes, style: markerStyle),
        ..._styleInlines(
          rest,
          baseStyle: headingStyle,
          markerStyle: markerStyle,
          codeStyle: codeStyle,
          mathStyle: mathStyle,
          colors: colors,
        ),
      ];
    }

    // 3. Blockquote (`> `)
    final quoteMatch = RegExp(r'^(\s*>\s?)(.*)$').firstMatch(line);
    if (quoteMatch != null) {
      final prefix = quoteMatch.group(1)!;
      final rest = quoteMatch.group(2)!;
      final quoteStyle = baseStyle.copyWith(
        color: colors.textSecondary,
        fontStyle: FontStyle.italic,
      );
      return [
        TextSpan(
          text: prefix,
          style: baseStyle.copyWith(
            color: colors.accentSecondary,
            fontWeight: FontWeight.w600,
          ),
        ),
        ..._styleInlines(
          rest,
          baseStyle: quoteStyle,
          markerStyle: markerStyle,
          codeStyle: codeStyle,
          mathStyle: mathStyle,
          colors: colors,
        ),
      ];
    }

    // 4. Unordered / ordered / task list prefix
    final listMatch = RegExp(
      r'^(\s*(?:[-*+]\s+(?:\[[ xX]\]\s+)?|\d+\.\s+))(.*)$',
    ).firstMatch(line);
    if (listMatch != null) {
      final bullet = listMatch.group(1)!;
      final rest = listMatch.group(2)!;
      return [
        TextSpan(
          text: bullet,
          style: baseStyle.copyWith(
            color: colors.accentSecondary,
            fontWeight: FontWeight.w600,
          ),
        ),
        ..._styleInlines(
          rest,
          baseStyle: baseStyle,
          markerStyle: markerStyle,
          codeStyle: codeStyle,
          mathStyle: mathStyle,
          colors: colors,
        ),
      ];
    }

    return _styleInlines(
      line,
      baseStyle: baseStyle,
      markerStyle: markerStyle,
      codeStyle: codeStyle,
      mathStyle: mathStyle,
      colors: colors,
    );
  }

  static final RegExp _inlineTokenPattern = RegExp(
    r'(`[^`\n]+`)' // 1: inline code
    r'|((?<!\\)\$\$[^\s$](?:[^$\n]*?[^\s$])?\$\$|(?<!\\)(?<!\$)\$[^\s$](?:[^$\n]*?[^\s$])?\$(?![\w$]))' // 2: LaTeX math
    r'|(\*\*(?=[^\s*])[^*\n]*?[^\s*]\*\*|(?<![\w.])__(?=[^\s_])[^_\n]*?[^\s_]__(?![\w(]))' // 3: bold
    r'|(\*(?=[^\s*])[^*\n]*?[^\s*]\*|(?<![\w])_(?=[^\s_])[^_\n]*?[^\s_]_(?![\w]))' // 4: italic
    r'|(~~(?=[^\s~])[^~\n]*?[^\s~]~~)' // 5: strikethrough
    r'|(\[[^\]\n]+\]\([^)\n]+\))' // 6: markdown link
    r'|((?:^|(?<=\s))@[^\s@]+)', // 7: @workspace mention
  );

  static final RegExp _mathOperatorPattern = RegExp(r'[\\^_=+\-*/<>|{}()\[\]]');
  static final RegExp _currencyNumberPrefixPattern = RegExp(
    r'^\d[\d,.]*(?:\s|$)',
  );
  static final RegExp _monomialPattern = RegExp(r'^\d+(?:\.\d+)?[a-zA-Z]$');

  /// Standard Python/JS/C++ dunder names that must never be styled as `__bold__`
  /// or trigger Markdown preview detection when typed bare in coding prompts.
  static const Set<String> _dunderIdentifiers = <String>{
    'init',
    'new',
    'del',
    'repr',
    'str',
    'bytes',
    'format',
    'hash',
    'bool',
    'call',
    'len',
    'length_hint',
    'iter',
    'next',
    'reversed',
    'contains',
    'enter',
    'exit',
    'aenter',
    'aexit',
    'aiter',
    'anext',
    'await',
    'getitem',
    'setitem',
    'delitem',
    'missing',
    'getattr',
    'getattribute',
    'setattr',
    'delattr',
    'dir',
    'get',
    'set',
    'delete',
    'slots',
    'dict',
    'class',
    'bases',
    'mro',
    'subclasses',
    'name',
    'main',
    'doc',
    'file',
    'package',
    'spec',
    'path',
    'all',
    'module',
    'qualname',
    'annotations',
    'defaults',
    'code',
    'globals',
    'closure',
    'version',
    'author',
    'future',
    'debug',
    'builtins',
    'import',
    'loader',
    'cached',
    'post_init',
    'init_subclass',
    'set_name',
    'class_getitem',
    'eq',
    'ne',
    'lt',
    'le',
    'gt',
    'ge',
    'add',
    'sub',
    'mul',
    'truediv',
    'floordiv',
    'mod',
    'pow',
    'and',
    'or',
    'xor',
    'copy',
    'deepcopy',
    'reduce',
    'getstate',
    'setstate',
    'proto',
    'line',
    'func',
    'date',
    'time',
    'cplusplus',
    'stdc',
  };

  static bool _isDigit(int codeUnit) => codeUnit >= 0x30 && codeUnit <= 0x39;

  static bool _isWordChar(int codeUnit) =>
      (codeUnit >= 0x30 && codeUnit <= 0x39) ||
      (codeUnit >= 0x41 && codeUnit <= 0x5A) ||
      (codeUnit >= 0x61 && codeUnit <= 0x7A) ||
      codeUnit == 0x5F;

  static bool _isDunderIdentifier(String inner) =>
      _dunderIdentifiers.contains(inner.toLowerCase());

  static bool _isLikelyLatexMath(String text, Match m) {
    final raw = m.group(0)!;
    if (raw.startsWith(r'$$') && raw.endsWith(r'$$') && raw.length > 4) {
      return true;
    }
    if (raw.length < 3 || !raw.startsWith(r'$') || !raw.endsWith(r'$')) {
      return false;
    }
    if (m.end < text.length && _isWordChar(text.codeUnitAt(m.end))) {
      return false;
    }
    final inner = raw.substring(1, raw.length - 1);
    if (inner.isEmpty ||
        inner.startsWith(' ') ||
        inner.startsWith('\t') ||
        inner.endsWith(' ') ||
        inner.endsWith('\t')) {
      return false;
    }
    final hasMathOperator = _mathOperatorPattern.hasMatch(inner);
    if (m.start > 0 &&
        _isDigit(text.codeUnitAt(m.start - 1)) &&
        !hasMathOperator) {
      return false;
    }
    if (_isDigit(inner.codeUnitAt(0))) {
      if (_currencyNumberPrefixPattern.hasMatch(inner) && !hasMathOperator) {
        return false;
      }
      if (!hasMathOperator && !_monomialPattern.hasMatch(inner)) {
        return false;
      }
    }
    return true;
  }

  static List<InlineSpan> _styleInlines(
    String text, {
    required TextStyle baseStyle,
    required TextStyle markerStyle,
    required TextStyle codeStyle,
    required TextStyle mathStyle,
    required PolyglotColors colors,
  }) {
    if (text.isEmpty) return const [];
    final spans = <InlineSpan>[];
    var cursor = 0;

    for (final m in _inlineTokenPattern.allMatches(text)) {
      if (m.start > cursor) {
        spans.add(
          TextSpan(text: text.substring(cursor, m.start), style: baseStyle),
        );
      }

      if (m.group(1) != null) {
        // `inline code`
        final raw = m.group(1)!;
        spans.add(TextSpan(text: '`', style: markerStyle));
        spans.add(
          TextSpan(text: raw.substring(1, raw.length - 1), style: codeStyle),
        );
        spans.add(TextSpan(text: '`', style: markerStyle));
      } else if (m.group(2) != null) {
        // $math$ / $$math$$
        final raw = m.group(2)!;
        if (_isLikelyLatexMath(text, m)) {
          spans.add(TextSpan(text: raw, style: mathStyle));
        } else {
          spans.add(TextSpan(text: raw, style: baseStyle));
        }
      } else if (m.group(3) != null) {
        // **bold** / __bold__
        final raw = m.group(3)!;
        final delim = raw.substring(0, 2);
        final inner = raw.substring(2, raw.length - 2);
        if (delim == '__' && _isDunderIdentifier(inner)) {
          spans.add(TextSpan(text: raw, style: baseStyle));
        } else {
          spans.add(TextSpan(text: delim, style: markerStyle));
          spans.add(
            TextSpan(
              text: inner,
              style: baseStyle.copyWith(fontWeight: FontWeight.w600),
            ),
          );
          spans.add(TextSpan(text: delim, style: markerStyle));
        }
      } else if (m.group(4) != null) {
        // *italic* / _italic_
        final raw = m.group(4)!;
        final delim = raw.substring(0, 1);
        spans.add(TextSpan(text: delim, style: markerStyle));
        spans.add(
          TextSpan(
            text: raw.substring(1, raw.length - 1),
            style: baseStyle.copyWith(fontStyle: FontStyle.italic),
          ),
        );
        spans.add(TextSpan(text: delim, style: markerStyle));
      } else if (m.group(5) != null) {
        // ~~strike~~
        final raw = m.group(5)!;
        spans.add(TextSpan(text: '~~', style: markerStyle));
        spans.add(
          TextSpan(
            text: raw.substring(2, raw.length - 2),
            style: baseStyle.copyWith(decoration: TextDecoration.lineThrough),
          ),
        );
        spans.add(TextSpan(text: '~~', style: markerStyle));
      } else if (m.group(6) != null) {
        // [label](url)
        final raw = m.group(6)!;
        final split = raw.indexOf('](');
        spans.add(TextSpan(text: '[', style: markerStyle));
        spans.add(
          TextSpan(
            text: raw.substring(1, split),
            style: baseStyle.copyWith(
              color: colors.accentPrimary,
              decoration: TextDecoration.underline,
            ),
          ),
        );
        spans.add(TextSpan(text: raw.substring(split), style: markerStyle));
      } else if (m.group(7) != null) {
        // @mention
        spans.add(
          TextSpan(
            text: m.group(7)!,
            style: PolyglotTypography.mono(
              colors.accentPrimary,
              size: (baseStyle.fontSize ?? 14) - 0.8,
              weight: FontWeight.w500,
              height: baseStyle.height ?? 1.45,
            ),
          ),
        );
      }

      cursor = m.end;
    }

    if (cursor < text.length) {
      spans.add(TextSpan(text: text.substring(cursor), style: baseStyle));
    }
    return spans;
  }
}

/// Reusable desktop Markdown editing actions for any [TextEditingController].
abstract final class MarkdownInputActions {
  static final RegExp _markdownSyntaxPattern = RegExp(
    r'(^#{1,6}\s|\*\*(?=[^\s*])[^*\n]*?[^\s*]\*\*|`[^`\n]+`|^\s*(?:```|~~~)|^\s*>\s|^\s*[-*+]\s|^\s*\d+\.\s|~~(?=[^\s~])[^~\n]*?[^\s~]~~|\[[^\]\n]+\]\([^)\n]+\)|(?<![\w])_(?=[^\s_])[^_\n]*?[^\s_]_(?![\w]))',
    multiLine: true,
  );

  static final RegExp _underscoreBoldSyntaxPattern = RegExp(
    r'(?<![\w.])__(?=[^\s_])([^_\n]*?[^\s_])__(?![\w(])',
  );

  static final RegExp _latexMathSyntaxPattern = RegExp(
    r'(?<!\\)\$\$[^\s$](?:[^$\n]*?[^\s$])?\$\$|(?<!\\)(?<!\$)\$[^\s$](?:[^$\n]*?[^\s$])?\$(?![\w$])',
  );

  /// Returns true when [text] contains non-trivial Markdown constructs so the
  /// composer can surface its subtle `Preview` toggle automatically.
  static bool containsMarkdownSyntax(String text) {
    if (text.trim().isEmpty) return false;
    if (_markdownSyntaxPattern.hasMatch(text)) return true;
    for (final m in _underscoreBoldSyntaxPattern.allMatches(text)) {
      if (!MarkdownTextEditingController._isDunderIdentifier(m.group(1)!)) {
        return true;
      }
    }
    for (final m in _latexMathSyntaxPattern.allMatches(text)) {
      if (MarkdownTextEditingController._isLikelyLatexMath(text, m)) {
        return true;
      }
    }
    return false;
  }

  /// Wraps the current selection with [prefix] and [suffix] (or toggles them
  /// off if already wrapped), placing the caret cleanly inside when empty.
  static void wrapSelection(
    TextEditingController controller,
    String prefix,
    String suffix,
  ) {
    final text = controller.text;
    final sel = controller.selection;
    final start = sel.isValid ? sel.start.clamp(0, text.length) : text.length;
    final end = sel.isValid ? sel.end.clamp(0, text.length) : text.length;
    final selected = text.substring(start, end);

    // Toggle off if already enclosed by prefix/suffix outside the selection.
    if (start >= prefix.length &&
        end + suffix.length <= text.length &&
        text.substring(start - prefix.length, start) == prefix &&
        text.substring(end, end + suffix.length) == suffix) {
      final updated =
          text.substring(0, start - prefix.length) +
          selected +
          text.substring(end + suffix.length);
      controller.value = TextEditingValue(
        text: updated,
        selection: TextSelection(
          baseOffset: start - prefix.length,
          extentOffset: end - prefix.length,
        ),
      );
      return;
    }

    // Toggle off if the selection itself includes the surrounding prefix/suffix
    // (e.g. selecting `**bold**` 0..8 unwraps to `bold`).
    if (selected.length >= prefix.length + suffix.length &&
        selected.startsWith(prefix) &&
        selected.endsWith(suffix)) {
      final unwrapped = selected.substring(
        prefix.length,
        selected.length - suffix.length,
      );
      final isBoldSelectedForItalic =
          prefix == '*' &&
          suffix == '*' &&
          selected.startsWith('**') &&
          selected.endsWith('**') &&
          !selected.startsWith('***');
      final spansMultipleDelimiters =
          prefix == suffix &&
          prefix.length >= 2 &&
          unwrapped.contains(prefix);
      if (!isBoldSelectedForItalic && !spansMultipleDelimiters) {
        final updated =
            text.substring(0, start) + unwrapped + text.substring(end);
        controller.value = TextEditingValue(
          text: updated,
          selection: TextSelection(
            baseOffset: start,
            extentOffset: start + unwrapped.length,
          ),
        );
        return;
      }
    }

    final updated =
        '${text.substring(0, start)}$prefix$selected$suffix${text.substring(end)}';
    final nextBase = start + prefix.length;
    final nextExtent = nextBase + selected.length;
    controller.value = TextEditingValue(
      text: updated,
      selection: TextSelection(baseOffset: nextBase, extentOffset: nextExtent),
    );
  }

  /// Inserts `[selected](url)` — automatically pasting an `http(s)://` URL from
  /// the clipboard when available.
  static Future<void> insertLink(TextEditingController controller) async {
    String url = 'https://';
    try {
      final clip = await Clipboard.getData(Clipboard.kTextPlain);
      final clipText = clip?.text?.trim() ?? '';
      if (clipText.startsWith('http://') ||
          clipText.startsWith('https://') ||
          clipText.startsWith('file://')) {
        url = clipText;
      }
    } catch (_) {
      // Ignore clipboard failures in headless tests.
    }

    final text = controller.text;
    final sel = controller.selection;
    final start = sel.isValid ? sel.start.clamp(0, text.length) : text.length;
    final end = sel.isValid ? sel.end.clamp(0, text.length) : text.length;
    final selected = text.substring(start, end);
    final label = selected.isNotEmpty ? selected : 'link';
    final inserted = '[$label]($url)';
    final updated =
        '${text.substring(0, start)}$inserted${text.substring(end)}';

    final selStart = selected.isNotEmpty
        ? start + label.length + 3
        : start + 1;
    final selEnd = selected.isNotEmpty
        ? selStart + url.length
        : selStart + label.length;
    controller.value = TextEditingValue(
      text: updated,
      selection: TextSelection(baseOffset: selStart, extentOffset: selEnd),
    );
  }

  /// Smart list & blockquote continuation on `Shift+Enter`.
  /// Returns `true` if handled (preventing raw newline duplication).
  static bool handleSmartNewline(TextEditingController controller) {
    final text = controller.text;
    final sel = controller.selection;
    if (!sel.isValid || !sel.isCollapsed) return false;
    final cursor = sel.baseOffset.clamp(0, text.length);
    final lineStart = cursor > 0 ? text.lastIndexOf('\n', cursor - 1) : -1;
    final startIdx = lineStart >= 0 ? lineStart + 1 : 0;
    final nextNewline = text.indexOf('\n', cursor);
    final lineEnd = nextNewline >= 0 ? nextNewline : text.length;
    final beforeCursor = text.substring(startIdx, cursor);
    final fullLine = text.substring(startIdx, lineEnd);

    // Match unordered bullet (`- `, `* `, `+ `), task (`- [ ] `), quote (`> `),
    // or numbered list (`1. `) before the cursor.
    final match = RegExp(
      r'^(\s*)(?:([-*+])\s+(\[[ xX]\]\s+)?|(\d+)\.\s+|(>\s?))',
    ).firstMatch(beforeCursor);
    if (match == null) return false;

    final indent = match.group(1) ?? '';
    final bullet = match.group(2);
    final checkbox = match.group(3);
    final numStr = match.group(4);
    final quote = match.group(5);
    final fullBody = fullLine.substring(match.end);

    // Pressing Shift+Enter on an empty list item exits the list cleanly, but
    // only when the entire current line (including text after the cursor) has
    // no content.
    if (fullBody.trim().isEmpty) {
      final updated = text.substring(0, startIdx) + text.substring(lineEnd);
      controller.value = TextEditingValue(
        text: updated,
        selection: TextSelection.collapsed(offset: startIdx),
      );
      return true;
    }

    final nextPrefix = bullet != null
        ? '$indent$bullet ${checkbox != null ? '[ ] ' : ''}'
        : (numStr != null
              ? '$indent${(int.tryParse(numStr) ?? 1) + 1}. '
              : '$indent${quote ?? '> '}');
    final insert = '\n$nextPrefix';
    final updated =
        '${text.substring(0, cursor)}$insert${text.substring(cursor)}';
    controller.value = TextEditingValue(
      text: updated,
      selection: TextSelection.collapsed(offset: cursor + insert.length),
    );
    return true;
  }
}
