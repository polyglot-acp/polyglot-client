import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../design/polyglot_icons.dart';
import '../../design/polyglot_theme.dart';
import '../../design/primitives.dart';
import '../preview/code_highlight_bridge.dart';

/// Aerospace syntax-highlighted code fence card powered by our shared
/// `re_highlight` palette (`PolyglotCodeHighlight`).
final class MarkdownCodeCard extends StatefulWidget {
  const MarkdownCodeCard({
    super.key,
    required this.language,
    required this.code,
    this.isStreaming = false,
    this.trailingActions = const [],
    this.onQuote,
  });

  final String language;
  final String code;

  /// When `true` (an actively growing unclosed fence during live streaming),
  /// skips per-frame `re_highlight` tokenization and avoids polluting the
  /// shared [CodeHighlightSpanCache] with throwaway partial prefixes.
  final bool isStreaming;
  final List<Widget> trailingActions;
  final VoidCallback? onQuote;

  @override
  State<MarkdownCodeCard> createState() => _MarkdownCodeCardState();
}

final class _MarkdownCodeCardState extends State<MarkdownCodeCard> {
  bool _copied = false;
  String? _cachedCode;
  String? _cachedLanguage;
  bool? _cachedIsDark;
  int? _cachedAccentArgb;
  int? _cachedTextPrimaryArgb;
  TextSpan? _cachedSpan;

  Future<void> _copyCode() async {
    await Clipboard.setData(ClipboardData(text: widget.code));
    if (!mounted) return;
    setState(() => _copied = true);
    await Future<void>.delayed(const Duration(milliseconds: 1400));
    if (mounted) setState(() => _copied = false);
  }

  TextSpan _highlightedSpan(PolyglotColors colors, bool isDark) {
    final baseStyle = PolyglotTypography.mono(
      colors.textPrimary,
      size: 12.8,
      height: 1.62,
    );
    if (widget.isStreaming) {
      return TextSpan(text: widget.code, style: baseStyle);
    }
    final accentArgb = colors.accentPrimary.toARGB32();
    final textPrimaryArgb = colors.textPrimary.toARGB32();
    final existing = _cachedSpan;
    if (existing != null &&
        _cachedCode == widget.code &&
        _cachedLanguage == widget.language &&
        _cachedIsDark == isDark &&
        _cachedAccentArgb == accentArgb &&
        _cachedTextPrimaryArgb == textPrimaryArgb) {
      return existing;
    }
    final highlighted = PolyglotCodeHighlight.highlightToTextSpan(
      code: widget.code,
      baseStyle: baseStyle,
      colors: colors,
      isDark: isDark,
      languageHint: widget.language,
    );
    _cachedCode = widget.code;
    _cachedLanguage = widget.language;
    _cachedIsDark = isDark;
    _cachedAccentArgb = accentArgb;
    _cachedTextPrimaryArgb = textPrimaryArgb;
    return _cachedSpan = highlighted;
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final isDark = context.isDark;
    final highlighted = _highlightedSpan(colors, isDark);

    return Container(
      margin: const EdgeInsets.symmetric(vertical: 6),
      decoration: BoxDecoration(
        color: PolyglotTypography.codeBlockCanvas(isDark: isDark),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: colors.borderSubtle),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            color: PolyglotTypography.codeBlockHeader(isDark: isDark),
            padding: const EdgeInsets.fromLTRB(14, 7, 10, 7),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    widget.language.isNotEmpty ? widget.language : 'code',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: PolyglotTypography.monoBadge(
                      colors.textMuted,
                      size: 11,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                for (final action in widget.trailingActions) ...[
                  action,
                  const SizedBox(width: 6),
                ],
                if (widget.onQuote != null) ...[
                  SelectionContainer.disabled(
                    child: PolyglotChip(
                      onTap: widget.onQuote,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 3,
                      ),
                      borderRadius: 6,
                      backgroundColor: colors.bgHover,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.format_quote_rounded,
                            size: 12.5,
                            color: colors.accentSecondary,
                          ),
                          const SizedBox(width: 4),
                          Text(
                            'Quote',
                            style: PolyglotTypography.uiLabel(
                              colors.textSecondary,
                              size: 11,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                ],
                SelectionContainer.disabled(
                  child: PolyglotChip(
                    onTap: _copyCode,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 3,
                    ),
                    borderRadius: 6,
                    backgroundColor: colors.bgHover,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          _copied ? PolyglotIcons.check : PolyglotIcons.copy,
                          size: 12,
                          color: _copied
                              ? colors.statusOk
                              : colors.textSecondary,
                        ),
                        const SizedBox(width: 5),
                        Text(
                          _copied ? 'Copied' : 'Copy',
                          style: PolyglotTypography.uiLabel(
                            _copied ? colors.statusOk : colors.textSecondary,
                            size: 11,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
          Divider(height: 1, thickness: 1, color: colors.borderSubtle),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.fromLTRB(16, 13, 16, 14),
            child: Text.rich(highlighted, softWrap: false),
          ),
        ],
      ),
    );
  }
}
