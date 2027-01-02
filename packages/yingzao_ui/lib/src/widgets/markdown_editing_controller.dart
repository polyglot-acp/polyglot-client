import 'package:material_ui/material_ui.dart';

import 'theme/yingzao_theme.dart';

/// Native editable lightweight Markdown syntax-coloring controller (`C07`).
///
/// Strictly enforces all four editing invariants:
/// 1. Exact 1:1 UTF-16 code-unit fidelity with [text] (never hides markers or
///    inserts placeholder characters).
/// 2. During active IME composition (`composing` valid and non-collapsed),
///    delegates directly to `super.buildTextSpan(...)` so CJK composing
///    underlines and offsets remain 100% native.
/// 3. Line-by-line lexical coloring with per-line caching — never runs a full
///    Markdown AST parser on keystrokes; large pastes (> 12 KiB) bypass syntax
///    highlighting to keep typing instantaneous.
/// 4. Zero custom layout/selection tricks — native cursor, undo, and selection.
class MarkdownEditingController extends TextEditingController {
  MarkdownEditingController({super.text});

  static const int _kMaxHighlightChars = 12 * 1024;

  static final RegExp _kHeadingRe = RegExp(r'^(#{1,6}\s+)(.*)$');
  static final RegExp _kQuoteRe = RegExp(r'^(>\s?)(.*)$');
  static final RegExp _kListRe = RegExp(r'^(\s*(?:[-*+]|\d+\.)\s+)(.*)$');
  static final RegExp _kInlineTokenRe = RegExp(
    r'(`[^`\n]+`|\*\*[^*\n]+\*\*)',
  );

  bool? _cachedIsDark;
  Color? _cachedTextPrimary;
  final Map<String, List<TextSpan>> _lineCache = <String, List<TextSpan>>{};

  @override
  TextSpan buildTextSpan({
    required BuildContext context,
    TextStyle? style,
    required bool withComposing,
  }) {
    final composing = value.composing;
    final hasComposing =
        withComposing && composing.isValid && !composing.isCollapsed;
    if (hasComposing || text.isEmpty || text.length > _kMaxHighlightChars) {
      return super.buildTextSpan(
        context: context,
        style: style,
        withComposing: withComposing,
      );
    }

    final palette = YingzaoPalette.of(context);
    if (_cachedIsDark != palette.isDark ||
        _cachedTextPrimary != palette.textPrimary) {
      _cachedIsDark = palette.isDark;
      _cachedTextPrimary = palette.textPrimary;
      _lineCache.clear();
    }
    if (_lineCache.length > 512) {
      _lineCache.clear();
    }

    final baseStyle = style ?? palette.proseStyle(fontSize: 14);
    final spans = <TextSpan>[];
    final lines = text.split('\n');
    var inFence = false;

    for (var i = 0; i < lines.length; i++) {
      final line = lines[i];
      final trimmedLeft = line.trimLeft();
      if (trimmedLeft.startsWith('```')) {
        inFence = !inFence;
        spans.add(
          TextSpan(
            text: line,
            style: palette.monoStyle(
              fontSize: (baseStyle.fontSize ?? 14) - 1,
              color: palette.textMuted,
              height: baseStyle.height ?? 1.5,
            ),
          ),
        );
      } else if (inFence) {
        spans.add(
          TextSpan(
            text: line,
            style: palette.monoStyle(
              fontSize: (baseStyle.fontSize ?? 14) - 1,
              color: palette.inlineCodeText,
              height: baseStyle.height ?? 1.5,
            ),
          ),
        );
      } else {
        spans.addAll(_colorizeLine(line, baseStyle, palette));
      }

      if (i + 1 < lines.length) {
        spans.add(const TextSpan(text: '\n'));
      }
    }

    return TextSpan(style: baseStyle, children: spans);
  }

  List<TextSpan> _colorizeLine(
    String line,
    TextStyle baseStyle,
    YingzaoPalette palette,
  ) {
    final cached = _lineCache[line];
    if (cached != null) return cached;

    final result = <TextSpan>[];
    final markerStyle = baseStyle.copyWith(color: palette.textMuted);

    final headingMatch = _kHeadingRe.firstMatch(line);
    if (headingMatch != null) {
      result.add(TextSpan(text: headingMatch.group(1), style: markerStyle));
      result.add(
        TextSpan(
          text: headingMatch.group(2),
          style: baseStyle.copyWith(fontWeight: FontWeight.w600),
        ),
      );
      _lineCache[line] = result;
      return result;
    }

    final quoteMatch = _kQuoteRe.firstMatch(line);
    if (quoteMatch != null) {
      result.add(TextSpan(text: quoteMatch.group(1), style: markerStyle));
      result.addAll(
        _colorizeInline(
          quoteMatch.group(2)!,
          baseStyle.copyWith(color: palette.textSecondary),
          palette,
        ),
      );
      _lineCache[line] = result;
      return result;
    }

    final listMatch = _kListRe.firstMatch(line);
    if (listMatch != null) {
      result.add(
        TextSpan(
          text: listMatch.group(1),
          style: baseStyle.copyWith(color: palette.accent),
        ),
      );
      result.addAll(_colorizeInline(listMatch.group(2)!, baseStyle, palette));
      _lineCache[line] = result;
      return result;
    }

    result.addAll(_colorizeInline(line, baseStyle, palette));
    _lineCache[line] = result;
    return result;
  }

  List<TextSpan> _colorizeInline(
    String segment,
    TextStyle baseStyle,
    YingzaoPalette palette,
  ) {
    if (segment.isEmpty) return const <TextSpan>[];
    final spans = <TextSpan>[];
    var cursor = 0;
    for (final match in _kInlineTokenRe.allMatches(segment)) {
      if (match.start > cursor) {
        spans.add(TextSpan(text: segment.substring(cursor, match.start)));
      }
      final token = match.group(0)!;
      if (token.startsWith('`')) {
        spans.add(
          TextSpan(
            text: token,
            style: palette
                .monoStyle(
                  fontSize: (baseStyle.fontSize ?? 14) - 1,
                  color: palette.inlineCodeText,
                  height: baseStyle.height ?? 1.5,
                )
                .copyWith(backgroundColor: palette.inlineCodeBg),
          ),
        );
      } else if (token.startsWith('**')) {
        spans.add(
          TextSpan(
            text: token,
            style: baseStyle.copyWith(fontWeight: FontWeight.w600),
          ),
        );
      }
      cursor = match.end;
    }
    if (cursor < segment.length) {
      spans.add(TextSpan(text: segment.substring(cursor)));
    }
    return spans;
  }
}
