import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:gpt_markdown/gpt_markdown.dart';
import 'package:material_ui/material_ui.dart';

import '../../../infra/desktop_window.dart';
import '../../../infra/file_preview_loader.dart';
import '../../../infra/platform_browser.dart';
import '../../../infra/safe_uri.dart';
import '../../../services/app_settings.dart';
import '../../../session/goal_format.dart';
import '../../design/file_icon_theme.dart';
import '../../design/polyglot_icons.dart';
import '../../design/polyglot_theme.dart';
import '../../design/web_chip_brand_icons.dart';
import '../../design/web_chip_presets.dart';
import '../../design/web_chip_site_theme.dart';
import '../markdown/markdown_code_card.dart';
import '../markdown/markdown_html_block.dart';
import '../markdown/markdown_mermaid_card.dart';
import '../markdown/markdown_perf_cache.dart';
import '../markdown/markdown_theme.dart';
import 'transcript_selection.dart';
import 'web_chip_interactive_card.dart';

/// Unified Aerospace Markdown renderer shared across Agent Output, User
/// Prompts, Markdown Preview Plugin, and Composer Preview.
///
/// Orchestrates modular pure-Dart renderers:
/// - `gpt_markdown` for streaming-safe GFM, tables, alerts, task lists & LaTeX
/// - [MarkdownMermaidCard] (`mermaid_flutter`) for 28 Mermaid & process graphs
/// - [MarkdownHtmlBlock] (`flutter_widget_from_html_core`) for HTML blocks
/// - [MarkdownCodeCard] (`re_highlight`) for 180+ syntax-highlighted languages
/// - Clickable `file://#L` chips and `https://` links
final class PolyglotMarkdownView extends StatelessWidget {
  const PolyglotMarkdownView({
    super.key,
    required this.data,
    this.isStreaming = false,
    this.preferIncrementalView = false,
    this.suppressSelectionPill = false,
    this.workspacePath,
    this.onOpenFileLink,
    this.onOpenImage,
    this.remoteFileLoader,
    this.onQuoteSelection,
    this.onSelectionTextChanged,
    this.selectable = true,
    this.baseTextStyle,
  });

  final String data;
  final bool isStreaming;

  /// When `true`, keeps rendering through `GptMarkdown`'s segment-cached
  /// `_IncrementalMdView` even after [isStreaming] flips to `false` so
  /// live-streamed long messages never tear down and relayout settled blocks
  /// on turn completion.
  final bool preferIncrementalView;

  /// Suppresses the floating Quote pill while text is still actively streaming
  /// without unmounting the surrounding [SelectionArea].
  final bool suppressSelectionPill;
  final String? workspacePath;

  /// Invoked when the user clicks a `file://` or workspace path link.
  final ValueChanged<FileLinkTarget>? onOpenFileLink;

  /// Invoked when the user clicks an inline image (`path` or `url`).
  final ValueChanged<String>? onOpenImage;

  /// Optional remote asset loader used when rendering relative/absolute
  /// workspace images inside a remote transcript or remote Markdown preview.
  final RemoteAssetPreviewLoader? remoteFileLoader;

  /// Optional callback invoked when the user selects text and chooses
  /// `Quote & Comment`, or clicks `Quote` on a fenced code block.
  final ValueChanged<String>? onQuoteSelection;

  /// Optional callback invoked whenever the user's free-text selection inside
  /// this markdown view changes (empty string when cleared).
  final ValueChanged<String>? onSelectionTextChanged;
  final bool selectable;
  final TextStyle? baseTextStyle;

  void _handleLinkTap(String url, String title) {
    final trimmed = url.trim();
    if (trimmed.isEmpty) return;
    final lower = trimmed.toLowerCase();
    if (lower.startsWith('http://') || lower.startsWith('https://')) {
      unawaited(PlatformBrowser.openUrl(trimmed));
      return;
    }
    final target = FileLinkTarget.parse(trimmed, workspacePath: workspacePath);
    if (target != null) {
      if (onOpenFileLink != null) {
        onOpenFileLink!(target);
      } else {
        unawaited(
          DesktopWindow.openInDefaultApp(
            target.path,
            workspacePath: workspacePath,
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final isDark = context.isDark;
    final bodyStyle =
        baseTextStyle ?? PolyglotTypography.body(colors.textPrimary);
    final mdTheme = PolyglotMarkdownTheme.themeData(
      context,
      colors: colors,
      isDark: isDark,
    );

    return WebChipInlineHost(
      builder: (hostContext) {
        final List<Widget> segmentChildren;
        if (!isStreaming && !preferIncrementalView) {
          final cached = MarkdownDocumentCache.shared.getOrParse(data);
          if (cached.isEmpty) return const SizedBox.shrink();
          segmentChildren = <Widget>[
            for (var i = 0; i < cached.segments.length; i++) ...[
              if (i > 0) const SizedBox(height: 8),
              switch (cached.segments[i]) {
                final CachedHtmlSegment htmlSeg => _buildHtmlSegment(
                  colors,
                  htmlSeg.html,
                  segmentIsStreaming: false,
                  precomputedDetails: htmlSeg.details,
                  precomputedIsSvg: htmlSeg.isSvg,
                  precomputedSvgIntrinsicSize: htmlSeg.svgIntrinsicSize,
                ),
                final CachedGptMarkdownSegment mdSeg => _buildCachedAstMarkdown(
                  hostContext,
                  mdSeg.astSegments,
                  bodyStyle,
                ),
              },
            ],
          ];
        } else {
          final sanitized = GoalPromptFormat.stripHtmlComments(
            data,
            hideTrailingPartialGoalMarker: isStreaming,
          );
          if (sanitized.trim().isEmpty) return const SizedBox.shrink();
          final segments = MarkdownPreprocessing.splitRawHtmlSegments(sanitized);
          segmentChildren = <Widget>[
            for (var i = 0; i < segments.length; i++) ...[
              if (i > 0) const SizedBox(height: 8),
              if (segments[i].isHtmlBlock)
                _buildHtmlSegment(
                  colors,
                  segments[i].content,
                  segmentIsStreaming: isStreaming && i == segments.length - 1,
                )
              else
                _buildGptMarkdown(
                  hostContext,
                  segments[i].content,
                  bodyStyle,
                  segmentIsStreaming: isStreaming && i == segments.length - 1,
                ),
            ],
          ];
        }

        final content = GptMarkdownTheme(
          gptThemeData: mdTheme,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: segmentChildren,
          ),
        );

        if (!selectable ||
            TranscriptSelectionScope.isInsideUnifiedArea(hostContext)) {
          return content;
        }
        return QuotableSelectionArea(
          onQuoteSelection: onQuoteSelection,
          onSelectionTextChanged: onSelectionTextChanged,
          suppressFloatingPill: suppressSelectionPill,
          child: content,
        );
      },
    );
  }

  Widget _buildHtmlSegment(
    PolyglotColors colors,
    String html, {
    required bool segmentIsStreaming,
    DetailsBlockInfo? precomputedDetails,
    bool? precomputedIsSvg,
    Size? precomputedSvgIntrinsicSize,
  }) {
    final details =
        precomputedDetails ??
        (precomputedIsSvg == null
            ? MarkdownPreprocessing.parseDetailsBlock(html)
            : null);
    if (details != null) {
      return _MarkdownDetailsBlock(
        summary: details.summary,
        body: details.body,
        initiallyOpen: details.initiallyOpen,
        isStreaming: segmentIsStreaming,
        workspacePath: workspacePath,
        onOpenFileLink: onOpenFileLink,
        onOpenImage: onOpenImage,
        remoteFileLoader: remoteFileLoader,
        baseTextStyle: baseTextStyle,
      );
    }

    final trimmed = html.trim();
    final isSvg =
        precomputedIsSvg ??
        MarkdownPreprocessing.svgSegmentPattern.hasMatch(trimmed);
    if (isSvg) {
      if (segmentIsStreaming && !trimmed.toLowerCase().contains('</svg>')) {
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Align(
            alignment: Alignment.centerLeft,
            child: _brokenImageTile(colors, 'Rendering SVG…'),
          ),
        );
      }
      final svgSize = MarkdownPreprocessing.computeInlineSvgSize(
        trimmed,
        precomputedIntrinsic: precomputedSvgIntrinsicSize,
      );
      final svgWidget = SvgPicture.string(
        trimmed,
        width: svgSize.width,
        height: svgSize.height,
        fit: BoxFit.contain,
        placeholderBuilder: (_) =>
            SizedBox(width: svgSize.width, height: svgSize.height),
        errorBuilder: (_, _, _) => _brokenImageTile(colors, 'SVG'),
      );
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Align(
          alignment: Alignment.centerLeft,
          child: SelectionContainer.disabled(
            child: MouseRegion(
              cursor: onOpenImage != null
                  ? SystemMouseCursors.click
                  : SystemMouseCursors.basic,
              opaque: true,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: onOpenImage != null
                    ? () => onOpenImage!(
                        'data:image/svg+xml;base64,${base64Encode(utf8.encode(trimmed))}',
                      )
                    : null,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(
                    maxHeight: 280,
                    maxWidth: 520,
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: svgWidget,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }

    return MarkdownHtmlBlock(
      html: html,
      onTapUrl: (url) async {
        _handleLinkTap(url, url);
        return true;
      },
    );
  }

  static final RegExp _cjkRunSplitRe = RegExp(
    r'([\u3000-\u303F\u3400-\u4DBF\u4E00-\u9FFF\uF900-\uFAFF\uFF00-\uFFEF]+)',
  );

  /// Styles `<cjk-em>` spans so CJK characters render upright in Kaiti /
  /// LXGW WenKai with warm editorial ink (zero faux oblique shearing) while
  /// embedded Latin words retain true `IBMPlexSans-Italic`.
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
            // Split mixed CJK + Latin runs cleanly so Latin gets true italic
            // and CJK gets upright Kaiti/WenKai.
            final parts = <InlineSpan>[];
            var cursor = 0;
            for (final m in _cjkRunSplitRe.allMatches(text)) {
              if (m.start > cursor) {
                parts.add(
                  TextSpan(
                    text: text.substring(cursor, m.start),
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
                  text: m.group(0),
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
              cursor = m.end;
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

  /// Renders pre-parsed `plusparse` [MdDocument] AST slices without re-running
  /// Markdown parsing when finalized rows recycle through `ListView.builder`.
  Widget _buildCachedAstMarkdown(
    BuildContext context,
    List<MdDocument> astSegments,
    TextStyle bodyStyle,
  ) {
    if (astSegments.isEmpty) return const SizedBox.shrink();
    final colors = context.colors;
    final isDark = context.isDark;
    final config = GptMarkdownConfig(
      textDirection: TextDirection.ltr,
      style: bodyStyle,
      onLinkTap: _handleLinkTap,
      autolink: true,
      html: true,
      htmlTags: _buildCjkEmphasisHtmlTags(colors, isDark: isDark),
      blocksRenderDirectly: true,
      orderedListBuilder: (ctx, no, child, cfg) =>
          _buildOrderedListItem(ctx, colors, no, child, cfg),
      unOrderedListBuilder: (ctx, child, cfg) =>
          _buildUnorderedListItem(ctx, colors, child, cfg),
      codeBuilder: (ctx, name, code, closed) =>
          _buildCodeBlock(name, code, closed: closed, segmentIsStreaming: false),
      inlineCodeBuilder: (ctx, code, textStyle, codeStyle) =>
          _buildInlineCodeSpan(ctx, code, textStyle, codeStyle),
      inlineLinkBuilder: (details) =>
          _buildInteractiveLinkSpan(context, colors, details),
      imageBuilder: (ctx, imageUrl, width, height) => _buildInlineImage(
        ctx,
        colors,
        imageUrl,
        width: width,
        height: height,
      ),
    );
    return _CachedAstMarkdownView(astSegments: astSegments, config: config);
  }

  Widget _buildCodeBlock(
    String name,
    String code, {
    required bool closed,
    required bool segmentIsStreaming,
  }) {
    final lang = name.trim().toLowerCase();
    if (MarkdownMermaidCard.handlesFenceLanguage(lang)) {
      return MarkdownMermaidCard(
        source: code,
        isStreaming: segmentIsStreaming || !closed,
      );
    }
    if (lang == 'html' && closed) {
      return MarkdownHtmlBlock(
        html: code,
        initiallyRendered: false,
        showCardChrome: true,
        onTapUrl: (url) async {
          _handleLinkTap(url, url);
          return true;
        },
      );
    }
    return MarkdownCodeCard(
      language: name.trim(),
      code: code,
      isStreaming: segmentIsStreaming && !closed,
      onQuote: onQuoteSelection != null
          ? () {
              final fenceLang = name.trim();
              final snippet = fenceLang.isNotEmpty
                  ? '```$fenceLang\n$code\n```'
                  : '```\n$code\n```';
              onQuoteSelection!(snippet);
            }
          : null,
    );
  }

  Widget _buildGptMarkdown(
    BuildContext context,
    String markdown,
    TextStyle bodyStyle, {
    required bool segmentIsStreaming,
  }) {
    final colors = context.colors;
    final isDark = context.isDark;
    final wrapped = MarkdownPreprocessing.wrapBareLatexEnvironments(markdown);
    final preparedMarkdown = MarkdownPreprocessing.stylizeCjkEmphasis(wrapped);
    return GptMarkdown(
      preparedMarkdown,
      style: bodyStyle,
      isStreaming: segmentIsStreaming,
      useDollarSignsForLatex: true,
      html: true,
      htmlTags: _buildCjkEmphasisHtmlTags(colors, isDark: isDark),
      autolink: true,
      onLinkTap: _handleLinkTap,
      orderedListBuilder: (ctx, no, child, cfg) =>
          _buildOrderedListItem(ctx, colors, no, child, cfg),
      unOrderedListBuilder: (ctx, child, cfg) =>
          _buildUnorderedListItem(ctx, colors, child, cfg),
      codeBuilder: (ctx, name, code, closed) => _buildCodeBlock(
        name,
        code,
        closed: closed,
        segmentIsStreaming: segmentIsStreaming,
      ),
      inlineCodeBuilder: (ctx, code, textStyle, codeStyle) =>
          _buildInlineCodeSpan(ctx, code, textStyle, codeStyle),
      inlineLinkBuilder: (details) =>
          _buildInteractiveLinkSpan(context, colors, details),
      imageBuilder: (ctx, imageUrl, width, height) => _buildInlineImage(
        ctx,
        colors,
        imageUrl,
        width: width,
        height: height,
      ),
    );
  }

  static final RegExp _inlineCodePlaceholderRe = RegExp(r'[\s{}<>*]');

  /// Renders inline code spans cleanly, promoting standalone `http(s)://...`
  /// URLs that match an active Web Chip preset or YAML plugin (e.g. when an
  /// agent wraps a console URL in backticks) into interactive Web Chips while
  /// keeping code snippets, localhost examples, and template URLs as code.
  InlineSpan _buildInlineCodeSpan(
    BuildContext context,
    String code,
    TextStyle textStyle,
    InlineCodeStyle codeStyle,
  ) {
    final trimmed = code.trim();
    final lower = trimmed.toLowerCase();
    if ((lower.startsWith('http://') || lower.startsWith('https://')) &&
        !_inlineCodePlaceholderRe.hasMatch(trimmed)) {
      final uri = Uri.tryParse(trimmed);
      final host = (uri?.host ?? '').replaceFirst(_wwwPrefixRe, '');
      if (uri != null && host.isNotEmpty) {
        final registry = WebChipRegistryScope.of(context);
        final descriptor = registry.resolve(uri);
        if (descriptor != null) {
          final slotKey = 'code:$trimmed:${code.hashCode}';
          return TextSpan(
            children: [
              WidgetSpan(
                alignment: PlaceholderAlignment.middle,
                child: _WebUrlChip(
                  url: trimmed,
                  slotKey: slotKey,
                  label: descriptor.label,
                  descriptor: descriptor,
                  iconPreference: registry.iconPreference,
                  onTap: () => _handleLinkTap(trimmed, trimmed),
                ),
              ),
              WidgetSpan(
                child: WebChipInlineCardSlot(
                  url: trimmed,
                  slotKey: slotKey,
                  descriptor: descriptor,
                  iconPreference: registry.iconPreference,
                ),
              ),
            ],
          );
        }
      }
    }
    // Return CodeTextSpan directly without surrounding WidgetSpan spacers so
    // inline code stays part of one contiguous RenderParagraph selectable run
    // (eliminating visual selection gaps, orphan punctuation wrapping, and
    // Flutter's multi-line _SelectableFragment copy-order inversion).
    return CodeTextSpan(text: code, codeStyle: codeStyle, style: textStyle);
  }

  Widget _buildOrderedListItem(
    BuildContext context,
    PolyglotColors colors,
    String no,
    Widget child,
    GptMarkdownConfig config,
  ) {
    final markerStyle = PolyglotTypography.mono(
      colors.textMuted,
      size: 12.5,
      weight: FontWeight.w500,
      height: 1.72,
    );
    final markerWidth = math.max(22.0, (no.length + 1) * 8.0 + 4.0);
    return Directionality(
      textDirection: config.textDirection,
      child: Padding(
        padding: const EdgeInsets.only(left: 6, bottom: 4),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: markerWidth,
              child: Text(
                '$no. ',
                style: markerStyle,
                textScaler: config.blocksRenderDirectly
                    ? null
                    : TextScaler.noScaling,
              ),
            ),
            Expanded(child: child),
          ],
        ),
      ),
    );
  }

  Widget _buildUnorderedListItem(
    BuildContext context,
    PolyglotColors colors,
    Widget child,
    GptMarkdownConfig config,
  ) {
    final bulletColor = colors.accentSecondary.withValues(alpha: 0.85);
    return Directionality(
      textDirection: config.textDirection,
      child: Padding(
        padding: const EdgeInsets.only(left: 6, bottom: 4),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 10, right: 8),
              child: SelectableInlineChip(
                selectedText: '- ',
                borderRadius: 3,
                highlightPadding: const EdgeInsets.symmetric(
                  horizontal: 2,
                  vertical: 4,
                ),
                child: Container(
                  width: 5,
                  height: 5,
                  decoration: BoxDecoration(
                    color: bulletColor,
                    shape: BoxShape.circle,
                  ),
                ),
              ),
            ),
            Expanded(child: child),
          ],
        ),
      ),
    );
  }

  InlineSpan _buildInteractiveLinkSpan(
    BuildContext context,
    PolyglotColors colors,
    LinkBuildDetails details,
  ) {
    final fileTarget = FileLinkTarget.parse(
      details.url,
      workspacePath: workspacePath,
    );
    if (fileTarget != null && !details.isAutolink) {
      final rangeLabel = fileTarget.lineRangeLabel;
      final labelText = details.label.isNotEmpty
          ? details.label
          : fileTarget.path;
      final resolvedLocal = DesktopWindow.resolveLocalPath(
        fileTarget.path,
        workspacePath: workspacePath,
      );
      final isDirectory = FileSystemEntity.isDirectorySync(resolvedLocal);
      final copyText =
          (rangeLabel != null && !labelText.contains(rangeLabel))
          ? '$labelText:$rangeLabel'
          : labelText;
      return WidgetSpan(
        alignment: PlaceholderAlignment.middle,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 1.5),
          child: SelectableInlineChip(
            selectedText: copyText,
            borderRadius: 5,
            child: MouseRegion(
              cursor: SystemMouseCursors.click,
              opaque: true,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => _handleLinkTap(details.url, details.label),
                child: Container(
                  constraints: const BoxConstraints(maxWidth: 260),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: colors.bgSubtle,
                    borderRadius: BorderRadius.circular(5),
                    border: Border.all(
                      color: colors.borderSubtle.withValues(alpha: 0.9),
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      if (isDirectory)
                        const PolyglotFolderIcon(size: 12.5)
                      else
                        PolyglotFileIcon(filePath: fileTarget.path, size: 12),
                      const SizedBox(width: 5),
                      Flexible(
                        child: Text(
                          labelText,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: PolyglotTypography.mono(
                            colors.accentPrimary,
                            size: 11.5,
                            weight: FontWeight.w500,
                            height: 1.2,
                          ),
                        ),
                      ),
                      if (rangeLabel != null) ...[
                        const SizedBox(width: 5),
                        Text(
                          rangeLabel,
                          maxLines: 1,
                          softWrap: false,
                          style: PolyglotTypography.mono(
                            colors.textMuted,
                            size: 10.5,
                            height: 1.2,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }

    // Custom Aerospace styling for external http(s) URLs:
    // - Raw autolinks render as compact interactive URL chips (`host/path ↗`)
    // - Titled links keep wrappable, selectable editorial prose with a refined
    //   soft underline plus an inline clickable domain badge (`reuters.com ↗`).
    final trimmedUrl = details.url.trim();
    final lowerUrl = trimmedUrl.toLowerCase();
    final isWebUrl =
        lowerUrl.startsWith('http://') || lowerUrl.startsWith('https://');
    if (isWebUrl) {
      final uri = Uri.tryParse(trimmedUrl);
      final host = (uri?.host ?? '').replaceFirst(_wwwPrefixRe, '');
      final rawLabel = details.label.trim();
      final isBareUrlLabel =
          details.isAutolink ||
          rawLabel.isEmpty ||
          rawLabel == trimmedUrl ||
          rawLabel == trimmedUrl.replaceFirst(_httpSchemeRe, '');
      if (isBareUrlLabel && host.isNotEmpty) {
        final registry = WebChipRegistryScope.of(context);
        final descriptor = uri != null ? registry.resolve(uri) : null;
        final slotKey = 'bare:$trimmedUrl:${details.label.hashCode}';
        return TextSpan(
          children: [
            WidgetSpan(
              alignment: PlaceholderAlignment.middle,
              child: _WebUrlChip(
                url: trimmedUrl,
                slotKey: slotKey,
                label: descriptor?.label ?? _shortWebUrlLabel(uri!, host),
                descriptor: descriptor,
                iconPreference: registry.iconPreference,
                onTap: () => _handleLinkTap(trimmedUrl, rawLabel),
              ),
            ),
            WidgetSpan(
              child: WebChipInlineCardSlot(
                url: trimmedUrl,
                slotKey: slotKey,
                descriptor: descriptor,
                iconPreference: registry.iconPreference,
              ),
            ),
          ],
        );
      }

      final editorialStyle = details.style.copyWith(
        color: colors.accentPrimary,
        fontWeight: FontWeight.w500,
        decoration: TextDecoration.underline,
        decorationColor: colors.accentPrimary.withValues(alpha: 0.36),
        decorationThickness: 1.0,
      );
      final editorialHoverStyle = details.hoverStyle.copyWith(
        color: colors.accentSecondary,
        decoration: TextDecoration.underline,
        decorationColor: colors.accentSecondary,
        decorationThickness: 1.15,
      );
      final clickableChildren = <InlineSpan>[
        for (final span in details.labelSpans)
          _withClickCursor(
            span,
            overrideStyle: (s) => (s ?? const TextStyle()).copyWith(
              color: colors.accentPrimary,
              decoration: TextDecoration.underline,
              decorationColor: colors.accentPrimary.withValues(alpha: 0.36),
              decorationThickness: 1.0,
            ),
          ),
      ];
      final registry = WebChipRegistryScope.of(context);
      final descriptor = uri != null ? registry.resolve(uri) : null;
      final slotKey = 'titled:$trimmedUrl:${rawLabel.hashCode}';
      void handleTitledTap() {
        if (WebChipLiveScope.maybeOf(context) != null) {
          handleWebsiteChipTap(
            context,
            url: trimmedUrl,
            slotKey: slotKey,
            descriptor: descriptor,
            iconPreference: registry.iconPreference,
          );
        } else {
          details.onTap?.call();
        }
      }
      final linkSpan = LinkTextSpan.wrapping(
        children: clickableChildren,
        url: details.url,
        linkStyle: details.linkStyle,
        onTap: handleTitledTap,
        hoverStyle: editorialHoverStyle,
        style: editorialStyle,
        mouseCursor: SystemMouseCursors.click,
      );
      if (host.isEmpty) return linkSpan;
      return TextSpan(
        children: [
          linkSpan,
          WidgetSpan(
            alignment: PlaceholderAlignment.middle,
            child: _InlineDomainBadge(
              url: trimmedUrl,
              slotKey: slotKey,
              host: descriptor?.effectiveCompactBadge ?? host,
              descriptor: descriptor,
              iconPreference: registry.iconPreference,
              onTap: () => _handleLinkTap(trimmedUrl, rawLabel),
            ),
          ),
          WidgetSpan(
            child: WebChipInlineCardSlot(
              url: trimmedUrl,
              slotKey: slotKey,
              descriptor: descriptor,
              iconPreference: registry.iconPreference,
            ),
          ),
        ],
      );
    }

    final clickableChildren = <InlineSpan>[
      for (final span in details.labelSpans) _withClickCursor(span),
    ];
    final built = details.defaultSpan(children: clickableChildren);
    if (built is LinkTextSpan && built.mouseCursor != SystemMouseCursors.click) {
      return built.text != null
          ? LinkTextSpan(
              text: built.text!,
              url: built.url,
              linkStyle: built.linkStyle,
              onTap: built.onTap,
              hoverStyle: built.hoverStyle,
              style: built.style,
              recognizer: built.recognizer,
              mouseCursor: SystemMouseCursors.click,
              semanticsLabel: built.semanticsLabel,
            )
          : LinkTextSpan.wrapping(
              children: built.children ?? clickableChildren,
              url: built.url,
              linkStyle: built.linkStyle,
              onTap: built.onTap,
              hoverStyle: built.hoverStyle,
              style: built.style,
              mouseCursor: SystemMouseCursors.click,
            );
    }
    return built;
  }

  static final RegExp _wwwPrefixRe = RegExp(r'^www\.');
  static final RegExp _httpSchemeRe = RegExp(r'^https?://');
  static final RegExp _whitespaceRe = RegExp(r'\s+');

  static String _shortWebUrlLabel(Uri uri, String host) {
    final segments = safeUriPathSegments(uri).where((s) => s.isNotEmpty).toList();
    if (segments.isEmpty) return host;
    if (segments.length == 1) return '$host/${segments.first}';
    return '$host/…/${segments.last}';
  }

  static InlineSpan _withClickCursor(
    InlineSpan span, {
    TextStyle Function(TextStyle? style)? overrideStyle,
  }) {
    TextStyle? styled(TextStyle? s) =>
        overrideStyle != null ? overrideStyle(s) : s;
    if (span is CodeTextSpan) {
      final children = span.children;
      return span.text != null
          ? CodeTextSpan(
              text: span.text!,
              codeStyle: span.codeStyle,
              style: styled(span.style),
              recognizer: span.recognizer,
              mouseCursor: SystemMouseCursors.click,
              semanticsLabel: span.semanticsLabel,
            )
          : CodeTextSpan.revealing(
              children: children == null
                  ? const <InlineSpan>[]
                  : [
                      for (final child in children)
                        _withClickCursor(child, overrideStyle: overrideStyle),
                    ],
              codeStyle: span.codeStyle,
              style: styled(span.style),
              recognizer: span.recognizer,
              mouseCursor: SystemMouseCursors.click,
              semanticsLabel: span.semanticsLabel,
            );
    }
    if (span is LinkTextSpan) {
      final children = span.children;
      return span.text != null
          ? LinkTextSpan(
              text: span.text!,
              url: span.url,
              linkStyle: span.linkStyle,
              onTap: span.onTap,
              hoverStyle: span.hoverStyle,
              style: styled(span.style),
              recognizer: span.recognizer,
              mouseCursor: SystemMouseCursors.click,
              semanticsLabel: span.semanticsLabel,
            )
          : LinkTextSpan.wrapping(
              children: children == null
                  ? const <InlineSpan>[]
                  : [
                      for (final child in children)
                        _withClickCursor(child, overrideStyle: overrideStyle),
                    ],
              url: span.url,
              linkStyle: span.linkStyle,
              onTap: span.onTap,
              hoverStyle: span.hoverStyle,
              style: styled(span.style),
              mouseCursor: SystemMouseCursors.click,
            );
    }
    if (span is TappableTextSpan) {
      final children = span.children;
      return span.text != null
          ? TappableTextSpan(
              text: span.text!,
              onTap: span.onTap,
              hoverStyle: span.hoverStyle,
              style: styled(span.style),
              recognizer: span.recognizer,
              mouseCursor: SystemMouseCursors.click,
              semanticsLabel: span.semanticsLabel,
            )
          : TappableTextSpan.wrapping(
              children: children == null
                  ? const <InlineSpan>[]
                  : [
                      for (final child in children)
                        _withClickCursor(child, overrideStyle: overrideStyle),
                    ],
              onTap: span.onTap,
              hoverStyle: span.hoverStyle,
              style: styled(span.style),
              mouseCursor: SystemMouseCursors.click,
            );
    }
    if (span is TextSpan) {
      final children = span.children;
      return TextSpan(
        text: span.text,
        children: children == null
            ? null
            : [
                for (final child in children)
                  _withClickCursor(child, overrideStyle: overrideStyle),
              ],
        style: styled(span.style),
        recognizer: span.recognizer,
        mouseCursor: SystemMouseCursors.click,
        onEnter: span.onEnter,
        onExit: span.onExit,
        semanticsLabel: span.semanticsLabel,
        semanticsIdentifier: span.semanticsIdentifier,
        locale: span.locale,
        spellOut: span.spellOut,
      );
    }
    if (span is WidgetSpan) {
      return WidgetSpan(
        alignment: span.alignment,
        baseline: span.baseline,
        style: span.style,
        child: SelectionContainer.disabled(
          child: MouseRegion(
            cursor: SystemMouseCursors.click,
            opaque: true,
            child: span.child,
          ),
        ),
      );
    }
    return span;
  }

  Widget _buildInlineImage(
    BuildContext context,
    PolyglotColors colors,
    String imageUrl, {
    double? width,
    double? height,
  }) {
    final trimmed = imageUrl.trim();
    final lower = trimmed.toLowerCase();
    final isDataUri = lower.startsWith('data:');
    final isRemote =
        lower.startsWith('http://') || lower.startsWith('https://');
    Widget imgWidget;

    if (isDataUri) {
      final decoded = DataUriImageCache.shared.getOrDecode(
        trimmed,
        _decodeDataUriImage,
      );
      if (decoded?.svgText != null) {
        final svgSize = MarkdownPreprocessing.computeInlineSvgSize(
          decoded!.svgText!,
          precomputedIntrinsic: decoded.svgIntrinsicSize,
          requestedWidth: width,
          requestedHeight: height,
        );
        imgWidget = SvgPicture.string(
          decoded.svgText!,
          width: svgSize.width,
          height: svgSize.height,
          fit: BoxFit.contain,
          placeholderBuilder: (_) =>
              SizedBox(width: svgSize.width, height: svgSize.height),
          errorBuilder: (_, _, _) =>
              _brokenImageTile(colors, _shortImageLabel(trimmed)),
        );
      } else if (decoded?.rasterBytes != null) {
        imgWidget = Image.memory(
          decoded!.rasterBytes!,
          width: width,
          height: height,
          fit: BoxFit.contain,
          errorBuilder: (_, _, _) =>
              _brokenImageTile(colors, _shortImageLabel(trimmed)),
        );
      } else {
        imgWidget = _brokenImageTile(colors, _shortImageLabel(trimmed));
      }
    } else if (isRemote) {
      final isRemoteSvg =
          Uri.tryParse(trimmed)?.path.toLowerCase().endsWith('.svg') == true;
      if (isRemoteSvg) {
        imgWidget = SvgPicture.network(
          trimmed,
          width: width,
          height: height,
          fit: BoxFit.contain,
          placeholderBuilder: (_) =>
              SizedBox(width: width ?? 24, height: height ?? 24),
          errorBuilder: (_, _, _) => _brokenImageTile(colors, trimmed),
        );
      } else {
        imgWidget = Image.network(
          trimmed,
          width: width,
          height: height,
          fit: BoxFit.contain,
          errorBuilder: (_, _, _) => _brokenImageTile(colors, trimmed),
        );
      }
    } else if (remoteFileLoader != null) {
      imgWidget = _RemoteMarkdownImage(
        path: trimmed,
        workspacePath: workspacePath,
        width: width,
        height: height,
        loader: remoteFileLoader!,
        brokenBuilder: () => _brokenImageTile(colors, trimmed),
      );
    } else {
      final resolved = DesktopWindow.resolveLocalPath(
        trimmed,
        workspacePath: workspacePath,
      );
      final probe = LocalImageProbeCache.shared.probe(resolved);
      if (!probe.exists) {
        imgWidget = _brokenImageTile(colors, trimmed);
      } else if (resolved.toLowerCase().endsWith('.svg')) {
        if (probe.svgText != null) {
          final svgSize = MarkdownPreprocessing.computeInlineSvgSize(
            probe.svgText!,
            precomputedIntrinsic: probe.svgIntrinsicSize,
            requestedWidth: width,
            requestedHeight: height,
          );
          imgWidget = SvgPicture.string(
            probe.svgText!,
            width: svgSize.width,
            height: svgSize.height,
            fit: BoxFit.contain,
            placeholderBuilder: (_) =>
                SizedBox(width: svgSize.width, height: svgSize.height),
            errorBuilder: (_, _, _) => _brokenImageTile(colors, trimmed),
          );
        } else {
          final fallbackW = width ?? 240;
          final fallbackH = height ?? 140;
          imgWidget = SvgPicture.file(
            File(resolved),
            width: fallbackW,
            height: fallbackH,
            fit: BoxFit.contain,
            placeholderBuilder: (_) =>
                SizedBox(width: fallbackW, height: fallbackH),
            errorBuilder: (_, _, _) => _brokenImageTile(colors, trimmed),
          );
        }
      } else {
        imgWidget = Image.file(
          File(resolved),
          width: width,
          height: height,
          fit: BoxFit.contain,
          errorBuilder: (_, _, _) => _brokenImageTile(colors, trimmed),
        );
      }
    }

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: SelectionContainer.disabled(
        child: MouseRegion(
          cursor: onOpenImage != null
              ? SystemMouseCursors.click
              : SystemMouseCursors.basic,
          opaque: true,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onOpenImage != null ? () => onOpenImage!(trimmed) : null,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 280, maxWidth: 520),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: imgWidget,
              ),
            ),
          ),
        ),
      ),
    );
  }

  static String _shortImageLabel(String raw) {
    final trimmed = raw.trim();
    if (!trimmed.toLowerCase().startsWith('data:')) return trimmed;
    final commaIdx = trimmed.indexOf(',');
    final header = commaIdx >= 0 ? trimmed.substring(0, commaIdx) : trimmed;
    return header.length > 48 ? '${header.substring(0, 48)}…' : '$header…';
  }

  static final RegExp _strayPercentRe = RegExp(r'%(?![0-9A-Fa-f]{2})');
  static final List<(RegExp, String)> _svgFallbackPercentReplacers = [
    (RegExp(r'%3c', caseSensitive: false), '<'),
    (RegExp(r'%3e', caseSensitive: false), '>'),
    (RegExp(r'%20', caseSensitive: false), ' '),
    (RegExp(r'%22', caseSensitive: false), '"'),
    (RegExp(r'%27', caseSensitive: false), "'"),
    (RegExp(r'%23', caseSensitive: false), '#'),
    (RegExp(r'%2f', caseSensitive: false), '/'),
    (RegExp(r'%3a', caseSensitive: false), ':'),
    (RegExp(r'%3d', caseSensitive: false), '='),
    (RegExp(r'%2c', caseSensitive: false), ','),
    (RegExp(r'%3b', caseSensitive: false), ';'),
    (RegExp(r'%2b', caseSensitive: false), '+'),
    (RegExp(r'%26', caseSensitive: false), '&'),
    (RegExp(r'%0a', caseSensitive: false), '\n'),
    (RegExp(r'%0d', caseSensitive: false), '\r'),
    (RegExp(r'%09', caseSensitive: false), '\t'),
    (RegExp(r'%25', caseSensitive: false), '%'),
  ];

  /// Decodes `data:image/svg+xml` (both `;base64` and `;utf8`/URL-encoded/raw)
  /// as well as raster `data:image/*;base64,...` URIs without invoking
  /// `UriData.parse`, which throws on unencoded spaces, `#`, or `"`.
  static DecodedDataUriImage? _decodeDataUriImage(String uri) {
    final trimmed = uri.trim();
    if (trimmed.length < 5 ||
        trimmed.substring(0, 5).toLowerCase() != 'data:') {
      return null;
    }
    final commaIdx = trimmed.indexOf(',');
    if (commaIdx < 0) return null;

    final header = trimmed.substring(5, commaIdx).trim().toLowerCase();
    final payload = trimmed.substring(commaIdx + 1);
    final parts = header.split(';').map((s) => s.trim()).toList();
    final mimeType = parts.isNotEmpty ? parts.first : '';
    final isBase64 = parts.skip(1).contains('base64');

    if (mimeType == 'image/svg+xml' || mimeType == 'image/svg') {
      String? svgText;
      if (isBase64) {
        final bytes = _decodeBase64Bytes(payload);
        if (bytes != null && bytes.isNotEmpty) {
          svgText = utf8.decode(bytes, allowMalformed: true);
        }
      } else {
        svgText = _decodeSvgPayload(payload);
      }
      if (svgText == null || svgText.trim().isEmpty) return null;
      return DecodedDataUriImage(
        mimeType: 'image/svg+xml',
        svgText: svgText,
        svgIntrinsicSize: MarkdownPreprocessing.parseSvgIntrinsicSize(svgText),
      );
    }

    if (mimeType.startsWith('image/')) {
      final bytes = _decodeBase64Bytes(payload);
      if (bytes == null || bytes.isEmpty) return null;
      return DecodedDataUriImage(mimeType: mimeType, rasterBytes: bytes);
    }

    return null;
  }

  static Uint8List? _decodeBase64Bytes(String payload) {
    final compact = payload
        .replaceAll(_whitespaceRe, '')
        .replaceAll('-', '+')
        .replaceAll('_', '/');
    if (compact.isEmpty) return null;
    try {
      return base64Decode(base64.normalize(compact));
    } catch (_) {
      try {
        final unescaped = Uri.decodeComponent(compact)
            .replaceAll(_whitespaceRe, '')
            .replaceAll('-', '+')
            .replaceAll('_', '/');
        return base64Decode(base64.normalize(unescaped));
      } catch (_) {
        return null;
      }
    }
  }

  static String _decodeSvgPayload(String payload) {
    try {
      return Uri.decodeComponent(payload);
    } catch (_) {
      try {
        final safe = payload.replaceAll(_strayPercentRe, '%25');
        return Uri.decodeComponent(safe);
      } catch (_) {
        var out = payload;
        for (final (re, replacement) in _svgFallbackPercentReplacers) {
          out = out.replaceAll(re, replacement);
        }
        return out;
      }
    }
  }

  Widget _brokenImageTile(PolyglotColors colors, String label) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
    decoration: BoxDecoration(
      color: colors.bgSubtle,
      borderRadius: BorderRadius.circular(7),
      border: Border.all(color: colors.borderSubtle),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(PolyglotIcons.file, size: 13, color: colors.textMuted),
        const SizedBox(width: 6),
        Flexible(
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: PolyglotTypography.mono(colors.textMuted, size: 11),
          ),
        ),
      ],
    ),
  );
}

/// Renders a pre-parsed `plusparse` [MdDocument] list using
/// [PlusparseRenderer.renderDocument] with identical block unwrapping and
/// vertical rhythm to `GptMarkdown`, skipping Markdown lexing/parsing on every
/// scroll-back or theme change.
final class _CachedAstMarkdownView extends StatelessWidget {
  const _CachedAstMarkdownView({
    required this.astSegments,
    required this.config,
  });

  final List<MdDocument> astSegments;
  final GptMarkdownConfig config;

  static Widget? _unwrapBlock(List<InlineSpan> spans) {
    if (spans.length != 1) return null;
    InlineSpan span = spans.first;
    if (span is RevealableSpan) {
      final children = span.children;
      if (children == null || children.length != 1) return null;
      span = children.first;
    }
    if (span is TextSpan && span.text == null) {
      final children = span.children;
      if (children == null || children.length != 1) return null;
      span = children.first;
    }
    if (span is! BlockWidgetSpan) return null;
    return span.bare ?? span.child;
  }

  static List<Widget>? _unwrapBlocks(List<InlineSpan> spans) {
    if (spans.length < 2) return null;
    final widgets = <Widget>[];
    for (final span in spans) {
      final block = _unwrapBlock(<InlineSpan>[span]);
      if (block != null) {
        widgets.add(block);
        continue;
      }
      if (span is TextSpan &&
          span.toPlainText(includeSemanticsLabels: false).trim().isEmpty) {
        continue;
      }
      return null;
    }
    return widgets.length < 2 ? null : widgets;
  }

  Widget _buildSegmentWidget(List<InlineSpan> spans) {
    final single = _unwrapBlock(spans);
    if (single != null) return single;
    final blocks = _unwrapBlocks(spans);
    if (blocks != null) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: blocks,
      );
    }
    return config.getRich(
      TextSpan(children: spans, style: config.style?.copyWith()),
      isRoot: true,
    );
  }

  @override
  Widget build(BuildContext context) {
    final gap = blockGap(context, config);
    final children = <Widget>[];
    for (final doc in astSegments) {
      final spans = PlusparseRenderer.renderDocument(context, doc, config);
      if (spans.isEmpty) continue;
      children.add(_buildSegmentWidget(spans));
    }
    if (children.isEmpty) return const SizedBox.shrink();
    return Directionality(
      textDirection: config.textDirection,
      child: ClipRRect(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          spacing: gap,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: children,
        ),
      ),
    );
  }
}

final class _MarkdownDetailsBlock extends StatefulWidget {
  const _MarkdownDetailsBlock({
    required this.summary,
    required this.body,
    required this.initiallyOpen,
    required this.isStreaming,
    required this.workspacePath,
    required this.onOpenFileLink,
    required this.onOpenImage,
    this.remoteFileLoader,
    required this.baseTextStyle,
  });

  final String summary;
  final String body;
  final bool initiallyOpen;
  final bool isStreaming;
  final String? workspacePath;
  final ValueChanged<FileLinkTarget>? onOpenFileLink;
  final ValueChanged<String>? onOpenImage;
  final RemoteAssetPreviewLoader? remoteFileLoader;
  final TextStyle? baseTextStyle;

  @override
  State<_MarkdownDetailsBlock> createState() => _MarkdownDetailsBlockState();
}

final class _MarkdownDetailsBlockState extends State<_MarkdownDetailsBlock> {
  late bool _expanded;
  bool _hovered = false;

  @override
  void initState() {
    super.initState();
    _expanded = widget.initiallyOpen;
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 4),
      decoration: BoxDecoration(
        color: colors.bgSubtle,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: colors.borderSubtle),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          SelectionContainer.disabled(
            child: MouseRegion(
              cursor: SystemMouseCursors.click,
              opaque: true,
              onEnter: (_) => setState(() => _hovered = true),
              onExit: (_) => setState(() => _hovered = false),
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => setState(() => _expanded = !_expanded),
                child: ColoredBox(
                  color: _hovered
                      ? colors.bgHover.withValues(alpha: 0.6)
                      : Colors.transparent,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 8,
                    ),
                    child: Row(
                      children: [
                        Icon(
                          _expanded
                              ? PolyglotIcons.chevronDown
                              : PolyglotIcons.chevronRight,
                          size: 16,
                          color: colors.textMuted,
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            widget.summary,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: PolyglotTypography.uiLabel(
                              colors.textPrimary,
                              size: 13,
                              weight: FontWeight.w500,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
          if (_expanded && widget.body.isNotEmpty) ...[
            Divider(height: 1, thickness: 1, color: colors.borderSubtle),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
              child: PolyglotMarkdownView(
                data: widget.body,
                isStreaming: widget.isStreaming,
                workspacePath: widget.workspacePath,
                onOpenFileLink: widget.onOpenFileLink,
                onOpenImage: widget.onOpenImage,
                remoteFileLoader: widget.remoteFileLoader,
                selectable: false,
                baseTextStyle: widget.baseTextStyle,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// Remote inline image widget rendered inside [PolyglotMarkdownView] when
/// viewing a remote transcript or remote Markdown document. Fetches binary/SVG
/// bytes on demand via `node.file.read` without requiring the image on local
/// disk.
final class _RemoteMarkdownImage extends StatefulWidget {
  const _RemoteMarkdownImage({
    required this.path,
    required this.workspacePath,
    required this.loader,
    required this.brokenBuilder,
    this.width,
    this.height,
  });

  final String path;
  final String? workspacePath;
  final RemoteAssetPreviewLoader loader;
  final Widget Function() brokenBuilder;
  final double? width;
  final double? height;

  @override
  State<_RemoteMarkdownImage> createState() => _RemoteMarkdownImageState();
}

final class _RemoteMarkdownImageState extends State<_RemoteMarkdownImage> {
  Future<FilePreviewPayload>? _future;

  @override
  void initState() {
    super.initState();
    _future = widget.loader(widget.path, workspacePath: widget.workspacePath);
  }

  @override
  void didUpdateWidget(covariant _RemoteMarkdownImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.path != widget.path ||
        oldWidget.workspacePath != widget.workspacePath) {
      _future = widget.loader(widget.path, workspacePath: widget.workspacePath);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return FutureBuilder<FilePreviewPayload>(
      future: _future,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return Container(
            width: widget.width ?? 180,
            height: widget.height ?? 96,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: colors.bgSubtle,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: colors.borderSubtle),
            ),
            child: SizedBox(
              width: 16,
              height: 16,
              child: CircularProgressIndicator(
                strokeWidth: 1.8,
                color: colors.textMuted,
              ),
            ),
          );
        }
        final res = snapshot.data;
        if (snapshot.hasError ||
            res == null ||
            res.isDeleted ||
            res.error != null) {
          return widget.brokenBuilder();
        }
        final isSvg =
            res.descriptor.isSvg || widget.path.toLowerCase().endsWith('.svg');
        if (isSvg) {
          final svgText =
              res.text ??
              (res.bytes != null
                  ? utf8.decode(res.bytes!, allowMalformed: true)
                  : null);
          if (svgText == null || svgText.trim().isEmpty) {
            return widget.brokenBuilder();
          }
          final svgSize = MarkdownPreprocessing.computeInlineSvgSize(
            svgText,
            requestedWidth: widget.width,
            requestedHeight: widget.height,
          );
          return SvgPicture.string(
            svgText,
            width: svgSize.width,
            height: svgSize.height,
            fit: BoxFit.contain,
            errorBuilder: (_, _, _) => widget.brokenBuilder(),
          );
        }
        final bytes = res.bytes;
        if (bytes == null || bytes.isEmpty) {
          return widget.brokenBuilder();
        }
        return Image.memory(
          bytes,
          width: widget.width,
          height: widget.height,
          fit: BoxFit.contain,
          errorBuilder: (_, _, _) => widget.brokenBuilder(),
        );
      },
    );
  }
}

/// Interactive Aerospace chip for raw/autolinked web URLs (`host/path ↗`),
/// matching Polyglot's `file://` chips with hover state, pointer cursor, and
/// full-URL tooltip.
final class _WebUrlChip extends StatefulWidget {
  const _WebUrlChip({
    required this.url,
    required this.label,
    required this.onTap,
    this.slotKey,
    this.descriptor,
    this.iconPreference = WebChipIconPreference.bundledSvgFirst,
  });

  final String url;
  final String? slotKey;
  final String label;
  final WebChipDescriptor? descriptor;
  final WebChipIconPreference iconPreference;
  final VoidCallback onTap;

  @override
  State<_WebUrlChip> createState() => _WebUrlChipState();
}

final class _WebUrlChipState extends State<_WebUrlChip> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final isDark = context.isDark;
    final d = widget.descriptor;
    final liveScope = WebChipLiveScope.maybeOf(context);
    final canExpand =
        liveScope != null &&
        liveScope.settingsService.settings.interactiveWebChipsEnabled;
    final isExpanded =
        WebChipInlineHostScope.maybeOf(
          context,
        )?.isExpanded(widget.url, slotKey: widget.slotKey) ??
        false;
    final visuals = ResolvedWebChipInlineVisuals.resolve(
      d?.inlineStyle,
      colors: colors,
      isDark: isDark,
      hovered: _hovered,
      expanded: isExpanded,
    );
    final radius = BorderRadius.circular(visuals.borderRadius);
    final hintLine = canExpand
        ? 'Click to ${isExpanded ? 'collapse' : 'expand'} card · Ctrl+Click to open'
        : null;
    final tooltipText = [
      if (d?.tooltipSubtitle != null) d!.tooltipSubtitle!,
      ?hintLine,
      widget.url,
    ].join('\n');
    final labelStyle = visuals.mono
        ? PolyglotTypography.mono(
            visuals.textColor,
            size: visuals.fontSize,
            weight: visuals.fontWeight,
            height: 1.2,
          )
        : PolyglotTypography.uiLabel(
            visuals.textColor,
            size: visuals.fontSize,
            weight: visuals.fontWeight,
          );
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 1.5),
      child: SelectableInlineChip(
        selectedText: widget.url,
        borderRadius: visuals.borderRadius,
        child: Tooltip(
          message: tooltipText,
          waitDuration: const Duration(milliseconds: 350),
          child: MouseRegion(
            cursor: SystemMouseCursors.click,
            opaque: true,
            onEnter: (_) => setState(() => _hovered = true),
            onExit: (_) => setState(() => _hovered = false),
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () {
                if (liveScope != null) {
                  handleWebsiteChipTap(
                    context,
                    url: widget.url,
                    slotKey: widget.slotKey,
                    descriptor: widget.descriptor,
                    iconPreference: widget.iconPreference,
                  );
                } else {
                  widget.onTap();
                }
              },
              child: ConstrainedBox(
                constraints: BoxConstraints(maxWidth: visuals.maxWidth),
                child: Stack(
                  fit: StackFit.passthrough,
                  children: [
                    Positioned.fill(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: visuals.backgroundColor,
                          gradient: visuals.backgroundGradient,
                          borderRadius: radius,
                          border: visuals.borderWidth > 0
                              ? Border.all(
                                  color: visuals.borderColor,
                                  width: visuals.borderWidth,
                                )
                              : null,
                        ),
                      ),
                    ),
                    if (!visuals.hasCustomStyle)
                      Positioned.fill(
                        child: AnimatedOpacity(
                          opacity: (_hovered && !isExpanded) ? 1.0 : 0.0,
                          duration: PolyglotMotion.fast(context),
                          curve: PolyglotMotion.easeOut,
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              color: colors.bgAccentSubtle.withValues(
                                alpha: 0.45,
                              ),
                              borderRadius: radius,
                            ),
                          ),
                        ),
                      ),
                    Padding(
                      padding: EdgeInsets.symmetric(
                        horizontal: visuals.paddingX,
                        vertical: visuals.paddingY,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: [
                          if (visuals.showIcon) ...[
                            WebChipIcon(
                              urlOrHost:
                                  d?.faviconHostForBrightness(
                                    isDark: context.isDark,
                                  ) ??
                                  widget.url,
                              brandIconId: d?.brandIconId,
                              customIconSvg: d?.customIconSvgForBrightness(
                                isDark: context.isDark,
                              ),
                              preserveCustomIconColors:
                                  d?.preserveCustomIconColorsForBrightness(
                                    isDark: context.isDark,
                                  ) ??
                                  false,
                              size: 13,
                              iconPreference: widget.iconPreference,
                              fallbackColor: visuals.iconColor,
                              overrideColor: visuals.iconOverrideColor,
                            ),
                            const SizedBox(width: 5),
                          ],
                          if (visuals.showBadge && d?.kindBadge != null) ...[
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 4,
                                vertical: 0.5,
                              ),
                              decoration: BoxDecoration(
                                color: visuals.badgeBackground,
                                borderRadius: BorderRadius.circular(
                                  visuals.badgeRadius,
                                ),
                              ),
                              child: Text(
                                d!.kindBadge!,
                                maxLines: 1,
                                softWrap: false,
                                style: PolyglotTypography.monoBadge(
                                  visuals.badgeTextColor,
                                  size: 9,
                                  weight: FontWeight.w600,
                                ),
                              ),
                            ),
                            const SizedBox(width: 4.5),
                          ],
                          Flexible(
                            child: Text(
                              widget.label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: labelStyle,
                            ),
                          ),
                          if (visuals.showArrow) ...[
                            const SizedBox(width: 4),
                            if (canExpand)
                              AnimatedRotation(
                                turns: isExpanded ? 0.5 : 0.0,
                                duration: PolyglotMotion.fast(context),
                                curve: PolyglotMotion.easeOut,
                                child: Icon(
                                  Icons.keyboard_arrow_down_rounded,
                                  size: 13,
                                  color: visuals.arrowColor,
                                ),
                              )
                            else
                              Icon(
                                Icons.north_east_rounded,
                                size: 11,
                                color: visuals.arrowColor,
                              ),
                          ],
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Compact inline domain badge (`reuters.com ↗` or semantic preset like
/// `GitHub PR #3 ↗`) trailing titled web links so users can see destination
/// context at a glance while keeping link prose wrappable and copy-selectable.
final class _InlineDomainBadge extends StatefulWidget {
  const _InlineDomainBadge({
    required this.url,
    required this.host,
    required this.onTap,
    this.slotKey,
    this.descriptor,
    this.iconPreference = WebChipIconPreference.bundledSvgFirst,
  });

  final String url;
  final String? slotKey;
  final String host;
  final WebChipDescriptor? descriptor;
  final WebChipIconPreference iconPreference;
  final VoidCallback onTap;

  @override
  State<_InlineDomainBadge> createState() => _InlineDomainBadgeState();
}

final class _InlineDomainBadgeState extends State<_InlineDomainBadge> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final isDark = context.isDark;
    final d = widget.descriptor;
    final liveScope = WebChipLiveScope.maybeOf(context);
    final canExpand =
        liveScope != null &&
        liveScope.settingsService.settings.interactiveWebChipsEnabled;
    final isExpanded =
        WebChipInlineHostScope.maybeOf(
          context,
        )?.isExpanded(widget.url, slotKey: widget.slotKey) ??
        false;
    final visuals = ResolvedWebChipInlineVisuals.resolve(
      d?.inlineStyle,
      colors: colors,
      isDark: isDark,
      hovered: _hovered,
      expanded: isExpanded,
      compact: true,
    );
    final radius = BorderRadius.circular(visuals.borderRadius);
    final hintLine = canExpand
        ? 'Click to ${isExpanded ? 'collapse' : 'expand'} card · Ctrl+Click to open'
        : null;
    final tooltipText = [
      if (d?.tooltipSubtitle != null) d!.tooltipSubtitle!,
      ?hintLine,
      widget.url,
    ].join('\n');
    return SelectionContainer.disabled(
      child: Padding(
        padding: const EdgeInsets.only(left: 5, right: 1),
        child: Tooltip(
          message: tooltipText,
          waitDuration: const Duration(milliseconds: 350),
          child: MouseRegion(
            cursor: SystemMouseCursors.click,
            opaque: true,
            onEnter: (_) => setState(() => _hovered = true),
            onExit: (_) => setState(() => _hovered = false),
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () {
                if (liveScope != null) {
                  handleWebsiteChipTap(
                    context,
                    url: widget.url,
                    slotKey: widget.slotKey,
                    descriptor: widget.descriptor,
                    iconPreference: widget.iconPreference,
                  );
                } else {
                  widget.onTap();
                }
              },
              child: ConstrainedBox(
                constraints: BoxConstraints(maxWidth: visuals.maxWidth),
                child: Stack(
                  fit: StackFit.passthrough,
                  children: [
                    Positioned.fill(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: visuals.backgroundColor,
                          gradient: visuals.backgroundGradient,
                          borderRadius: radius,
                          border: visuals.borderWidth > 0
                              ? Border.all(
                                  color: visuals.borderColor,
                                  width: visuals.borderWidth,
                                )
                              : null,
                        ),
                      ),
                    ),
                    if (!visuals.hasCustomStyle)
                      Positioned.fill(
                        child: AnimatedOpacity(
                          opacity: (_hovered && !isExpanded) ? 1.0 : 0.0,
                          duration: PolyglotMotion.fast(context),
                          curve: PolyglotMotion.easeOut,
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              color: colors.bgAccentSubtle.withValues(
                                alpha: 0.45,
                              ),
                              borderRadius: radius,
                            ),
                          ),
                        ),
                      ),
                    Padding(
                      padding: EdgeInsets.symmetric(
                        horizontal: visuals.paddingX,
                        vertical: visuals.paddingY,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (visuals.showIcon) ...[
                            WebChipIcon(
                              urlOrHost:
                                  d?.faviconHostForBrightness(
                                    isDark: context.isDark,
                                  ) ??
                                  widget.url,
                              brandIconId: d?.brandIconId,
                              customIconSvg: d?.customIconSvgForBrightness(
                                isDark: context.isDark,
                              ),
                              preserveCustomIconColors:
                                  d?.preserveCustomIconColorsForBrightness(
                                    isDark: context.isDark,
                                  ) ??
                                  false,
                              size: 10.5,
                              borderRadius: 2.5,
                              iconPreference: widget.iconPreference,
                              fallbackColor: visuals.iconColor,
                              overrideColor: visuals.iconOverrideColor,
                            ),
                            const SizedBox(width: 3.5),
                          ],
                          Flexible(
                            child: Text(
                              widget.host,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: PolyglotTypography.mono(
                                visuals.textColor,
                                size: visuals.fontSize,
                                weight: visuals.fontWeight,
                                height: 1.2,
                              ),
                            ),
                          ),
                          if (visuals.showArrow) ...[
                            const SizedBox(width: 2.5),
                            if (canExpand)
                              AnimatedRotation(
                                turns: isExpanded ? 0.5 : 0.0,
                                duration: PolyglotMotion.fast(context),
                                curve: PolyglotMotion.easeOut,
                                child: Icon(
                                  Icons.keyboard_arrow_down_rounded,
                                  size: 11.5,
                                  color: visuals.arrowColor,
                                ),
                              )
                            else
                              Icon(
                                Icons.north_east_rounded,
                                size: 9.5,
                                color: visuals.arrowColor,
                              ),
                          ],
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Wraps selectable transcript or markdown content with:
/// 1. An instant floating Aerospace tonal pill (`Quote` + `Copy`) whenever
///    the user drag-selects or double-clicks any span of text.
/// 2. A native right-click context menu action (`Quote & Comment`).
/// 3. Optional custom [selectionContainerDelegate] so [TranscriptView] can
///    supply [TranscriptSelectionDelegate] while standalone Markdown views
///    default to [TranscriptEntrySelectionDelegate] for accurate reading-order
///    inline chip selection.
final class QuotableSelectionArea extends StatefulWidget {
  const QuotableSelectionArea({
    super.key,
    required this.child,
    this.onQuoteSelection,
    this.onSelectionTextChanged,
    this.onPointerDraggingChanged,
    this.selectionContainerDelegate,
    this.suppressFloatingPill = false,
  });

  final ValueChanged<String>? onQuoteSelection;
  final ValueChanged<String>? onSelectionTextChanged;
  final ValueChanged<bool>? onPointerDraggingChanged;
  final SelectionContainerDelegate? selectionContainerDelegate;
  final bool suppressFloatingPill;
  final Widget child;

  @override
  State<QuotableSelectionArea> createState() => _QuotableSelectionAreaState();
}

final class _QuotableSelectionAreaState extends State<QuotableSelectionArea> {
  final FocusNode _selectionFocusNode = FocusNode(
    debugLabel: 'markdown-selection',
  );
  TranscriptEntrySelectionDelegate? _ownedDelegate;
  String _selectedText = '';
  bool _pointerDown = false;
  bool _interactingWithPill = false;
  Offset? _pointerDownGlobalPos;
  Offset? _lastPointerGlobalPos;
  OverlayEntry? _floatingPillEntry;

  SelectionContainerDelegate get _effectiveDelegate =>
      widget.selectionContainerDelegate ??
      (_ownedDelegate ??= TranscriptEntrySelectionDelegate());

  @override
  void didUpdateWidget(covariant QuotableSelectionArea oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.suppressFloatingPill && !oldWidget.suppressFloatingPill) {
      _removeFloatingPill();
    } else if (!widget.suppressFloatingPill &&
        oldWidget.suppressFloatingPill &&
        !_pointerDown &&
        _selectedText.trim().isNotEmpty) {
      _scheduleFloatingPillIfSelected();
    }
  }

  @override
  void dispose() {
    _removeFloatingPill();
    _ownedDelegate?.dispose();
    _selectionFocusNode.dispose();
    super.dispose();
  }

  void _removeFloatingPill() {
    _floatingPillEntry?.remove();
    _floatingPillEntry = null;
  }

  void _scheduleFloatingPillIfSelected() {
    if (widget.suppressFloatingPill || widget.onQuoteSelection == null) {
      _removeFloatingPill();
      return;
    }
    scheduleMicrotask(() {
      if (!mounted ||
          _pointerDown ||
          widget.suppressFloatingPill ||
          widget.onQuoteSelection == null) {
        return;
      }
      final quoted = _selectedText.trim();
      if (quoted.isEmpty) {
        if (!_interactingWithPill) _removeFloatingPill();
        return;
      }
      _showFloatingPill(quoted);
    });
  }

  ({double x, double topY, double bottomY}) _resolveAnchorBounds() {
    final up = _lastPointerGlobalPos;
    final down = _pointerDownGlobalPos ?? up;
    if (up != null && down != null) {
      return (
        x: (down.dx + up.dx) / 2,
        topY: math.min(down.dy, up.dy),
        bottomY: math.max(down.dy, up.dy),
      );
    }
    final box = context.findRenderObject() as RenderBox?;
    if (box != null && box.hasSize) {
      final topCenter = box.localToGlobal(Offset(box.size.width / 2, 0));
      return (x: topCenter.dx, topY: topCenter.dy, bottomY: topCenter.dy + 24);
    }
    return (x: 160, topY: 120, bottomY: 144);
  }

  void _showFloatingPill(String quoted) {
    _removeFloatingPill();
    final onQuote = widget.onQuoteSelection;
    if (onQuote == null) return;
    final overlay = Overlay.maybeOf(context);
    if (overlay == null) return;

    final screen = MediaQuery.sizeOf(context);
    final bounds = _resolveAnchorBounds();
    const pillApproxWidth = 152.0;
    const pillApproxHeight = 34.0;
    final left = (bounds.x - pillApproxWidth / 2).clamp(
      12.0,
      (screen.width - pillApproxWidth - 12.0).clamp(12.0, double.infinity),
    );
    // Keep clear of the selected line(s): prefer comfortably above the upper
    // edge of the drag, falling back below the lower edge when near the top.
    final aboveTop = bounds.topY - pillApproxHeight - 20.0;
    final top = aboveTop >= 12.0
        ? aboveTop
        : (bounds.bottomY + 20.0).clamp(
            12.0,
            (screen.height - pillApproxHeight - 12.0).clamp(
              12.0,
              double.infinity,
            ),
          );

    final entry = OverlayEntry(
      builder: (overlayContext) {
        final colors = overlayContext.colors;
        final isDark = overlayContext.isDark;
        return Positioned(
          left: left,
          top: top,
          child: Listener(
            onPointerDown: (_) => _interactingWithPill = true,
            child: Material(
              type: MaterialType.transparency,
              child: Container(
                key: const ValueKey<String>('floating-selection-quote-pill'),
                height: 32,
                padding: const EdgeInsets.symmetric(horizontal: 4),
                decoration: BoxDecoration(
                  color: colors.bgElevated,
                  borderRadius: BorderRadius.circular(9),
                  border: Border.all(
                    color: colors.accentPrimary.withValues(
                      alpha: isDark ? 0.42 : 0.36,
                    ),
                  ),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: isDark ? 0.44 : 0.14),
                      offset: const Offset(0, 6),
                      blurRadius: 18,
                      spreadRadius: -3,
                    ),
                  ],
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _FloatingPillButton(
                      key: const ValueKey<String>(
                        'floating-selection-quote-button',
                      ),
                      icon: Icons.format_quote_rounded,
                      label: 'Quote',
                      color: colors.accentPrimary,
                      onTap: () {
                        _interactingWithPill = false;
                        _removeFloatingPill();
                        _selectedText = '';
                        widget.onSelectionTextChanged?.call('');
                        _selectionFocusNode.unfocus();
                        onQuote(quoted);
                      },
                    ),
                    Container(
                      width: 1,
                      height: 14,
                      margin: const EdgeInsets.symmetric(horizontal: 2),
                      color: colors.borderSubtle.withValues(alpha: 0.7),
                    ),
                    _FloatingPillButton(
                      key: const ValueKey<String>(
                        'floating-selection-copy-button',
                      ),
                      icon: PolyglotIcons.copy,
                      label: 'Copy',
                      color: colors.textSecondary,
                      onTap: () {
                        _interactingWithPill = false;
                        _removeFloatingPill();
                        _selectedText = '';
                        widget.onSelectionTextChanged?.call('');
                        _selectionFocusNode.unfocus();
                        unawaited(
                          Clipboard.setData(ClipboardData(text: quoted)),
                        );
                      },
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
    _floatingPillEntry = entry;
    overlay.insert(entry);
  }

  @override
  Widget build(BuildContext context) => Listener(
    behavior: HitTestBehavior.translucent,
    onPointerDown: (event) {
      _pointerDown = true;
      _interactingWithPill = false;
      _pointerDownGlobalPos = event.position;
      _lastPointerGlobalPos = event.position;
      _removeFloatingPill();
      widget.onPointerDraggingChanged?.call(true);
    },
    onPointerMove: (event) {
      _lastPointerGlobalPos = event.position;
    },
    onPointerUp: (event) {
      _pointerDown = false;
      _lastPointerGlobalPos = event.position;
      widget.onPointerDraggingChanged?.call(false);
      _scheduleFloatingPillIfSelected();
    },
    onPointerCancel: (_) {
      _pointerDown = false;
      widget.onPointerDraggingChanged?.call(false);
    },
    onPointerSignal: (event) {
      if (event is PointerScrollEvent) {
        _removeFloatingPill();
      }
    },
    child: SelectionArea(
      focusNode: _selectionFocusNode,
      onSelectionChanged: (selected) {
        final next = selected?.plainText ?? '';
        _selectedText = next;
        final trimmed = next.trim();
        widget.onSelectionTextChanged?.call(trimmed);
        if (trimmed.isEmpty) {
          if (!_interactingWithPill) {
            _removeFloatingPill();
          }
        } else if (!_pointerDown) {
          _scheduleFloatingPillIfSelected();
        }
      },
      contextMenuBuilder: (context, selectableRegionState) {
        _removeFloatingPill();
        final items = List<ContextMenuButtonItem>.of(
          selectableRegionState.contextMenuButtonItems,
        );
        final quoted = _selectedText.trim();
        final onQuote = widget.onQuoteSelection;
        if (quoted.isNotEmpty && onQuote != null) {
          items.insert(
            0,
            ContextMenuButtonItem(
              label: 'Quote & Comment',
              onPressed: () {
                selectableRegionState.hideToolbar();
                selectableRegionState.clearSelection();
                _selectedText = '';
                widget.onSelectionTextChanged?.call('');
                onQuote(quoted);
              },
            ),
          );
        }
        return AdaptiveTextSelectionToolbar.buttonItems(
          anchors: selectableRegionState.contextMenuAnchors,
          buttonItems: items,
        );
      },
      child: SelectionContainer(
        delegate: _effectiveDelegate,
        child: widget.child,
      ),
    ),
  );
}

final class _FloatingPillButton extends StatefulWidget {
  const _FloatingPillButton({
    super.key,
    required this.icon,
    required this.label,
    required this.color,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final Color color;
  final VoidCallback onTap;

  @override
  State<_FloatingPillButton> createState() => _FloatingPillButtonState();
}

final class _FloatingPillButtonState extends State<_FloatingPillButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          decoration: BoxDecoration(
            color: _hovered ? colors.bgHover : Colors.transparent,
            borderRadius: BorderRadius.circular(6),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(widget.icon, size: 13.5, color: widget.color),
              const SizedBox(width: 4),
              Text(
                widget.label,
                style: PolyglotTypography.uiLabel(
                  widget.color,
                  size: 11.5,
                  weight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
