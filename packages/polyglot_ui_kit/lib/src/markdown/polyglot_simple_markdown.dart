import 'package:gpt_markdown/gpt_markdown.dart';
import 'package:material_ui/material_ui.dart';

import '../design/polyglot_theme.dart';
import 'markdown_code_card.dart';
import 'markdown_html_block.dart';
import 'markdown_mermaid_card.dart';
import 'markdown_perf_cache.dart';
import 'markdown_theme.dart';

/// Lightweight, platform-agnostic Aerospace Markdown renderer for mobile and
/// embedded surfaces (zero desktop window, filesystem, or WebView coupling).
///
/// Renders headings, prose, upright CJK emphasis (`<cjk-em>`), LaTeX, tables,
/// syntax-highlighted [MarkdownCodeCard] fences, pure-Dart [MarkdownMermaidCard]
/// diagrams, and safe [MarkdownHtmlBlock] previews.
final class PolyglotSimpleMarkdown extends StatelessWidget {
  const PolyglotSimpleMarkdown({
    super.key,
    required this.data,
    this.isStreaming = false,
    this.selectable = true,
    this.baseTextStyle,
    this.onTapLink,
  });

  final String data;
  final bool isStreaming;
  final bool selectable;
  final TextStyle? baseTextStyle;
  final void Function(String url, String title)? onTapLink;

  static final RegExp _cjkRunSplitRe = RegExp(
    r'([\u3000-\u303F\u3400-\u4DBF\u4E00-\u9FFF\uF900-\uFAFF\uFF00-\uFFEF]+)',
  );

  static Map<String, HtmlTag?> _buildCjkEmphasisHtmlTags(
    PolyglotColors colors, {
    required bool isDark,
  }) {
    final emphasisColor = PolyglotTypography.cjkEmphasisColor(
      colors,
      isDark: isDark,
    );
    return <String, HtmlTag?>{
      'cjk-em': HtmlTag.inline((context, element) {
        final baseStyle = element.style;
        final cjkStyle = baseStyle.copyWith(
          fontFamily: PolyglotTypography.cjkEmphasisFamily,
          fontFamilyFallback: PolyglotTypography.cjkEmphasisFallback,
          fontStyle: FontStyle.normal,
          color: emphasisColor,
          letterSpacing: 0.35,
          height: 1.78,
        );
        final latinStyle = baseStyle.copyWith(
          fontFamily: PolyglotTypography.packagedUiFamily,
          fontFamilyFallback: PolyglotTypography.cjkEmphasisFallback,
          fontStyle: FontStyle.italic,
          color: emphasisColor,
        );

        InlineSpan restyle(InlineSpan span) {
          if (span is CodeTextSpan || span is PlaceholderSpan) return span;
          if (span is TextSpan) {
            final text = span.text;
            final children = span.children;
            final restyledChildren = children?.map(restyle).toList();
            if (text == null || text.isEmpty) {
              return TextSpan(
                style: span.style?.copyWith(color: emphasisColor) ?? cjkStyle,
                recognizer: span.recognizer,
                mouseCursor: span.mouseCursor,
                children: restyledChildren,
              );
            }
            if (!MarkdownPreprocessing.cjkCharPattern.hasMatch(text)) {
              final mergedLatin = (span.style ?? latinStyle).copyWith(
                fontFamily: PolyglotTypography.packagedUiFamily,
                fontStyle: FontStyle.italic,
                color: emphasisColor,
              );
              return TextSpan(
                text: text,
                style: mergedLatin,
                recognizer: span.recognizer,
                mouseCursor: span.mouseCursor,
                children: restyledChildren,
              );
            }
            final parts = <InlineSpan>[];
            var cursor = 0;
            for (final match in _cjkRunSplitRe.allMatches(text)) {
              if (match.start > cursor) {
                parts.add(
                  TextSpan(
                    text: text.substring(cursor, match.start),
                    style: (span.style ?? latinStyle).copyWith(
                      fontFamily: PolyglotTypography.packagedUiFamily,
                      fontStyle: FontStyle.italic,
                      color: emphasisColor,
                    ),
                    recognizer: span.recognizer,
                    mouseCursor: span.mouseCursor,
                  ),
                );
              }
              parts.add(
                TextSpan(
                  text: match.group(0),
                  style: (span.style ?? cjkStyle).copyWith(
                    fontFamily: PolyglotTypography.cjkEmphasisFamily,
                    fontFamilyFallback: PolyglotTypography.cjkEmphasisFallback,
                    fontStyle: FontStyle.normal,
                    color: emphasisColor,
                    letterSpacing: 0.35,
                  ),
                  recognizer: span.recognizer,
                  mouseCursor: span.mouseCursor,
                ),
              );
              cursor = match.end;
            }
            if (cursor < text.length) {
              parts.add(
                TextSpan(
                  text: text.substring(cursor),
                  style: (span.style ?? latinStyle).copyWith(
                    fontFamily: PolyglotTypography.packagedUiFamily,
                    fontStyle: FontStyle.italic,
                    color: emphasisColor,
                  ),
                  recognizer: span.recognizer,
                  mouseCursor: span.mouseCursor,
                ),
              );
            }
            if (restyledChildren != null) {
              parts.addAll(restyledChildren);
            }
            return TextSpan(children: parts);
          }
          return span;
        }

        return TextSpan(
          children: element.children.map(restyle).toList(),
        );
      }),
    };
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final isDark = context.isDark;
    final wrapped = MarkdownPreprocessing.wrapBareLatexEnvironments(data);
    final processed = MarkdownPreprocessing.stylizeCjkEmphasis(wrapped);
    final mdTheme = PolyglotMarkdownTheme.themeData(
      context,
      colors: colors,
      isDark: isDark,
    );
    final bodyStyle =
        baseTextStyle ?? PolyglotTypography.body(colors.textPrimary);

    final widget = GptMarkdownTheme(
      gptThemeData: mdTheme,
      child: GptMarkdown(
        processed,
        style: bodyStyle,
        isStreaming: isStreaming,
        useDollarSignsForLatex: true,
        html: true,
        htmlTags: _buildCjkEmphasisHtmlTags(colors, isDark: isDark),
        autolink: true,
        onLinkTap: onTapLink,
        codeBuilder: (context, name, code, closed) {
          final normalized = name.trim().toLowerCase();
          if (MarkdownMermaidCard.handlesFenceLanguage(normalized)) {
            return MarkdownMermaidCard(
              source: code,
              isStreaming: isStreaming && !closed,
            );
          }
          if ((normalized == 'html' || normalized == 'htm') && closed) {
            return MarkdownHtmlBlock(
              html: code,
              showCardChrome: true,
              initiallyRendered: false,
              onTapUrl: onTapLink == null
                  ? null
                  : (url) async {
                      onTapLink!(url, url);
                      return true;
                    },
            );
          }
          return MarkdownCodeCard(
            language: name,
            code: code,
            isStreaming: isStreaming && !closed,
          );
        },
      ),
    );

    return selectable ? SelectionArea(child: widget) : widget;
  }
}
