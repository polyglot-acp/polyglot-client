import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_svg/flutter_svg.dart';
import 'package:gpt_markdown/gpt_markdown.dart';
import 'package:material_ui/material_ui.dart';

import '../../../infra/desktop_window.dart';
import '../../../infra/platform_browser.dart';
import '../../../services/app_settings.dart';
import '../../../session/goal_format.dart';
import '../../design/file_icon_theme.dart';
import '../../design/polyglot_icons.dart';
import '../../design/polyglot_theme.dart';
import '../../design/web_chip_brand_icons.dart';
import '../../design/web_chip_presets.dart';
import '../markdown/markdown_code_card.dart';
import '../markdown/markdown_html_block.dart';
import '../markdown/markdown_mermaid_card.dart';
import '../markdown/markdown_theme.dart';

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
    this.workspacePath,
    this.onOpenFileLink,
    this.onOpenImage,
    this.selectable = true,
    this.baseTextStyle,
  });

  final String data;
  final bool isStreaming;
  final String? workspacePath;

  /// Invoked when the user clicks a `file://` or workspace path link.
  final ValueChanged<FileLinkTarget>? onOpenFileLink;

  /// Invoked when the user clicks an inline image (`path` or `url`).
  final ValueChanged<String>? onOpenImage;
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
    final sanitized = GoalPromptFormat.stripHtmlComments(
      data,
      hideTrailingPartialGoalMarker: isStreaming,
    );
    if (sanitized.trim().isEmpty) return const SizedBox.shrink();

    final colors = context.colors;
    final isDark = context.isDark;
    final bodyStyle =
        baseTextStyle ?? PolyglotTypography.body(colors.textPrimary);
    final mdTheme = PolyglotMarkdownTheme.themeData(
      context,
      colors: colors,
      isDark: isDark,
    );

    final segments = _splitRawHtmlSegments(sanitized);
    final content = GptMarkdownTheme(
      gptThemeData: mdTheme,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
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
                context,
                segments[i].content,
                bodyStyle,
                segmentIsStreaming: isStreaming && i == segments.length - 1,
              ),
          ],
        ],
      ),
    );

    if (!selectable) return content;
    return SelectionArea(child: content);
  }

  Widget _buildHtmlSegment(
    PolyglotColors colors,
    String html, {
    required bool segmentIsStreaming,
  }) {
    final details = _parseDetailsBlock(html);
    if (details != null) {
      return _MarkdownDetailsBlock(
        summary: details.summary,
        body: details.body,
        initiallyOpen: details.initiallyOpen,
        isStreaming: segmentIsStreaming,
        workspacePath: workspacePath,
        onOpenFileLink: onOpenFileLink,
        onOpenImage: onOpenImage,
        baseTextStyle: baseTextStyle,
      );
    }

    final trimmed = html.trim();
    if (_svgSegmentPattern.hasMatch(trimmed)) {
      if (segmentIsStreaming && !trimmed.toLowerCase().contains('</svg>')) {
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Align(
            alignment: Alignment.centerLeft,
            child: _brokenImageTile(colors, 'Rendering SVG…'),
          ),
        );
      }
      final svgSize = _computeInlineSvgSize(trimmed);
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

  Widget _buildGptMarkdown(
    BuildContext context,
    String markdown,
    TextStyle bodyStyle, {
    required bool segmentIsStreaming,
  }) {
    final colors = context.colors;
    final preparedMarkdown = _wrapBareLatexEnvironments(markdown);
    return GptMarkdown(
      preparedMarkdown,
      style: bodyStyle,
      isStreaming: segmentIsStreaming,
      useDollarSignsForLatex: true,
      html: true,
      autolink: true,
      onLinkTap: _handleLinkTap,
      codeBuilder: (ctx, name, code, closed) {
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
        return MarkdownCodeCard(language: name.trim(), code: code);
      },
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
      return WidgetSpan(
        alignment: PlaceholderAlignment.middle,
        child: SelectionContainer.disabled(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 1.5),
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
      final host = (uri?.host ?? '').replaceFirst(RegExp(r'^www\.'), '');
      final rawLabel = details.label.trim();
      final isBareUrlLabel =
          details.isAutolink ||
          rawLabel.isEmpty ||
          rawLabel == trimmedUrl ||
          rawLabel == trimmedUrl.replaceFirst(RegExp(r'^https?://'), '');
      if (isBareUrlLabel && host.isNotEmpty) {
        final registry = WebChipRegistryScope.of(context);
        final descriptor = uri != null ? registry.resolve(uri) : null;
        return WidgetSpan(
          alignment: PlaceholderAlignment.middle,
          child: _WebUrlChip(
            url: trimmedUrl,
            label: descriptor?.label ?? _shortWebUrlLabel(uri!, host),
            descriptor: descriptor,
            iconPreference: registry.iconPreference,
            onTap: () => _handleLinkTap(trimmedUrl, rawLabel),
          ),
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
      final linkSpan = LinkTextSpan.wrapping(
        children: clickableChildren,
        url: details.url,
        linkStyle: details.linkStyle,
        onTap: details.onTap,
        hoverStyle: editorialHoverStyle,
        style: editorialStyle,
        mouseCursor: SystemMouseCursors.click,
      );
      if (host.isEmpty) return linkSpan;
      final registry = WebChipRegistryScope.of(context);
      final descriptor = uri != null ? registry.resolve(uri) : null;
      return TextSpan(
        children: [
          linkSpan,
          WidgetSpan(
            alignment: PlaceholderAlignment.middle,
            child: _InlineDomainBadge(
              url: trimmedUrl,
              host: descriptor?.effectiveCompactBadge ?? host,
              descriptor: descriptor,
              iconPreference: registry.iconPreference,
              onTap: () => _handleLinkTap(trimmedUrl, rawLabel),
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

  static String _shortWebUrlLabel(Uri uri, String host) {
    final segments = uri.pathSegments.where((s) => s.isNotEmpty).toList();
    if (segments.isEmpty) return host;
    if (segments.length == 1) return '$host/${segments.first}';
    return '$host/…/${segments.last}';
  }

  static const Set<String> _displayLatexEnvironments = <String>{
    'equation',
    'equation*',
    'align',
    'align*',
    'alignat',
    'alignat*',
    'gather',
    'gather*',
    'multline',
    'multline*',
    'flalign',
    'flalign*',
    'eqnarray',
    'eqnarray*',
    'xalignat',
    'xalignat*',
    'xxalignat',
    'aligned',
    'gathered',
    'subequations',
    'cases',
    'pmatrix',
    'bmatrix',
    'vmatrix',
    'Bmatrix',
    'Vmatrix',
    'matrix',
    'CD',
  };

  static final RegExp _latexBeginLinePattern = RegExp(
    r'^\s*\\begin\{([A-Za-z*]+)\}',
  );

  /// Wraps bare top-level LaTeX display environments (such as `\begin{align}...\end{align}`)
  /// outside fenced code blocks and existing `$$`/`\[` math blocks in `$$ ... $$`
  /// so `gpt_markdown` hands them directly to `val_latex` instead of treating
  /// them as plain Markdown paragraphs.
  static String _wrapBareLatexEnvironments(String input) {
    if (!input.contains(r'\begin{')) return input;
    final lines = input.split('\n');
    final out = StringBuffer();
    var inFence = false;
    var inDollarBlock = false;
    var inBracketBlock = false;
    String? activeEnv;
    var envDepth = 0;
    final envBuffer = <String>[];

    void emitLine(String line, {bool trailingNewline = true}) {
      out.write(line);
      if (trailingNewline) out.write('\n');
    }

    int envDelta(String line, String envName) {
      final escaped = RegExp.escape(envName);
      final opens = RegExp('\\\\begin\\{$escaped\\}').allMatches(line).length;
      final closes = RegExp('\\\\end\\{$escaped\\}').allMatches(line).length;
      return opens - closes;
    }

    for (var i = 0; i < lines.length; i++) {
      final line = lines[i];
      final trimmed = line.trim();
      final isLast = i == lines.length - 1;

      if (activeEnv == null) {
        if (!inDollarBlock &&
            !inBracketBlock &&
            (trimmed.startsWith('```') || trimmed.startsWith('~~~'))) {
          inFence = !inFence;
          emitLine(line, trailingNewline: !isLast);
          continue;
        }
        if (inFence) {
          emitLine(line, trailingNewline: !isLast);
          continue;
        }
        if (trimmed == r'$$') {
          inDollarBlock = !inDollarBlock;
          emitLine(line, trailingNewline: !isLast);
          continue;
        }
        if (!inDollarBlock && trimmed.startsWith(r'$$')) {
          if (trimmed.length > 2 && trimmed.endsWith(r'$$')) {
            emitLine(line, trailingNewline: !isLast);
            continue;
          }
          inDollarBlock = true;
          emitLine(line, trailingNewline: !isLast);
          continue;
        }
        if (inDollarBlock && trimmed.endsWith(r'$$')) {
          inDollarBlock = false;
          emitLine(line, trailingNewline: !isLast);
          continue;
        }
        if (!inDollarBlock && trimmed == r'\[') {
          inBracketBlock = true;
          emitLine(line, trailingNewline: !isLast);
          continue;
        }
        if (inBracketBlock && trimmed == r'\]') {
          inBracketBlock = false;
          emitLine(line, trailingNewline: !isLast);
          continue;
        }
        if (!inDollarBlock && !inBracketBlock) {
          final match = _latexBeginLinePattern.firstMatch(line);
          final envName = match?.group(1);
          if (envName != null && _displayLatexEnvironments.contains(envName)) {
            final delta = envDelta(line, envName);
            if (delta <= 0) {
              // Single-line bare environment, e.g. `\begin{equation}x=1\end{equation}`
              emitLine('\$\$\n$line\n\$\$', trailingNewline: !isLast);
              continue;
            }
            activeEnv = envName;
            envDepth = delta;
            envBuffer
              ..clear()
              ..add(line);
            continue;
          }
        }
        emitLine(line, trailingNewline: !isLast);
      } else {
        envBuffer.add(line);
        envDepth += envDelta(line, activeEnv);
        if (envDepth <= 0) {
          emitLine('\$\$');
          for (final buffered in envBuffer) {
            emitLine(buffered);
          }
          emitLine('\$\$', trailingNewline: !isLast);
          envBuffer.clear();
          activeEnv = null;
          envDepth = 0;
        }
      }
    }

    // If an environment was not closed yet (e.g. mid-stream), flush raw lines
    // untouched so partial LaTeX never breaks surrounding markdown.
    if (envBuffer.isNotEmpty) {
      for (var i = 0; i < envBuffer.length; i++) {
        emitLine(envBuffer[i], trailingNewline: i < envBuffer.length - 1);
      }
    }

    return out.toString();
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
      final decoded = _decodeDataUriImage(trimmed);
      if (decoded?.svgText != null) {
        final svgSize = _computeInlineSvgSize(
          decoded!.svgText!,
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
    } else {
      final resolved = DesktopWindow.resolveLocalPath(
        trimmed,
        workspacePath: workspacePath,
      );
      final file = File(resolved);
      if (!file.existsSync()) {
        imgWidget = _brokenImageTile(colors, trimmed);
      } else if (resolved.toLowerCase().endsWith('.svg')) {
        String? svgText;
        try {
          final text = file.readAsStringSync();
          if (text.trim().isNotEmpty) {
            svgText = text;
          }
        } catch (_) {
          // Fall back to SvgPicture.file below.
        }
        if (svgText != null) {
          final svgSize = _computeInlineSvgSize(
            svgText,
            requestedWidth: width,
            requestedHeight: height,
          );
          imgWidget = SvgPicture.string(
            svgText,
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
            file,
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
          file,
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

  static final RegExp _svgSegmentPattern = RegExp(
    r'^<svg(?:\s|>|$)',
    caseSensitive: false,
  );

  static final RegExp _svgOpenTagRe = RegExp(
    r'<svg\b([^>]*)>',
    caseSensitive: false,
    dotAll: true,
  );

  static final RegExp _svgWidthAttrRe = RegExp(
    r'''(?:^|\s)width\s*=\s*(?:"([^"]+)"|'([^']+)'|([^\s"'=<>`]+))''',
    caseSensitive: false,
  );

  static final RegExp _svgHeightAttrRe = RegExp(
    r'''(?:^|\s)height\s*=\s*(?:"([^"]+)"|'([^']+)'|([^\s"'=<>`]+))''',
    caseSensitive: false,
  );

  static final RegExp _svgViewBoxAttrRe = RegExp(
    r'''(?:^|\s)viewBox\s*=\s*(?:"([^"]+)"|'([^']+)')''',
    caseSensitive: false,
  );

  static final RegExp _svgDimensionRe = RegExp(
    r'^([+-]?(?:\d+\.?\d*|\.\d+)(?:e[+-]?\d+)?)\s*([a-z%]*)$',
    caseSensitive: false,
  );

  static final RegExp _strayPercentRe = RegExp(r'%(?![0-9A-Fa-f]{2})');

  /// Decodes `data:image/svg+xml` (both `;base64` and `;utf8`/URL-encoded/raw)
  /// as well as raster `data:image/*;base64,...` URIs without invoking
  /// `UriData.parse`, which throws on unencoded spaces, `#`, or `"`.
  static ({String mimeType, String? svgText, Uint8List? rasterBytes})?
  _decodeDataUriImage(String uri) {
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
      return (mimeType: 'image/svg+xml', svgText: svgText, rasterBytes: null);
    }

    if (mimeType.startsWith('image/')) {
      final bytes = _decodeBase64Bytes(payload);
      if (bytes == null || bytes.isEmpty) return null;
      return (mimeType: mimeType, svgText: null, rasterBytes: bytes);
    }

    return null;
  }

  static Uint8List? _decodeBase64Bytes(String payload) {
    final compact = payload
        .replaceAll(RegExp(r'\s+'), '')
        .replaceAll('-', '+')
        .replaceAll('_', '/');
    if (compact.isEmpty) return null;
    try {
      return base64Decode(base64.normalize(compact));
    } catch (_) {
      try {
        final unescaped = Uri.decodeComponent(compact)
            .replaceAll(RegExp(r'\s+'), '')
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
        return payload
            .replaceAll(RegExp(r'%3c', caseSensitive: false), '<')
            .replaceAll(RegExp(r'%3e', caseSensitive: false), '>')
            .replaceAll(RegExp(r'%20', caseSensitive: false), ' ')
            .replaceAll(RegExp(r'%22', caseSensitive: false), '"')
            .replaceAll(RegExp(r'%27', caseSensitive: false), "'")
            .replaceAll(RegExp(r'%23', caseSensitive: false), '#')
            .replaceAll(RegExp(r'%2f', caseSensitive: false), '/')
            .replaceAll(RegExp(r'%3a', caseSensitive: false), ':')
            .replaceAll(RegExp(r'%3d', caseSensitive: false), '=')
            .replaceAll(RegExp(r'%2c', caseSensitive: false), ',')
            .replaceAll(RegExp(r'%3b', caseSensitive: false), ';')
            .replaceAll(RegExp(r'%2b', caseSensitive: false), '+')
            .replaceAll(RegExp(r'%26', caseSensitive: false), '&')
            .replaceAll(RegExp(r'%0a', caseSensitive: false), '\n')
            .replaceAll(RegExp(r'%0d', caseSensitive: false), '\r')
            .replaceAll(RegExp(r'%09', caseSensitive: false), '\t')
            .replaceAll(RegExp(r'%25', caseSensitive: false), '%');
      }
    }
  }

  /// Parses intrinsic width/height from `<svg width="..." height="..." viewBox="...">`,
  /// ignoring `%` units so inline SVGs never collapse to `0×0` inside `GptMarkdown`.
  static Size? _parseSvgIntrinsicSize(String svg) {
    final openMatch = _svgOpenTagRe.firstMatch(svg);
    if (openMatch == null) return null;
    final attrs = openMatch.group(1) ?? '';

    final wMatch = _svgWidthAttrRe.firstMatch(attrs);
    final hMatch = _svgHeightAttrRe.firstMatch(attrs);
    final attrW = _parseSvgLength(
      wMatch?.group(1) ?? wMatch?.group(2) ?? wMatch?.group(3),
    );
    final attrH = _parseSvgLength(
      hMatch?.group(1) ?? hMatch?.group(2) ?? hMatch?.group(3),
    );

    double? vbW;
    double? vbH;
    final vbMatch = _svgViewBoxAttrRe.firstMatch(attrs);
    final vbRaw = (vbMatch?.group(1) ?? vbMatch?.group(2))?.trim();
    if (vbRaw != null && vbRaw.isNotEmpty) {
      final nums = vbRaw
          .split(RegExp(r'[\s,]+'))
          .map(double.tryParse)
          .toList();
      if (nums.length >= 4 &&
          nums[2] != null &&
          nums[3] != null &&
          nums[2]! > 0 &&
          nums[3]! > 0 &&
          nums[2]!.isFinite &&
          nums[3]!.isFinite) {
        vbW = nums[2];
        vbH = nums[3];
      }
    }

    if (attrW != null && attrH != null) return Size(attrW, attrH);
    if (attrW != null && vbW != null && vbH != null) {
      return Size(attrW, attrW * (vbH / vbW));
    }
    if (attrH != null && vbW != null && vbH != null) {
      return Size(attrH * (vbW / vbH), attrH);
    }
    if (vbW != null && vbH != null) return Size(vbW, vbH);
    if (attrW != null) return Size(attrW, attrW);
    if (attrH != null) return Size(attrH, attrH);
    return null;
  }

  static double? _parseSvgLength(String? raw) {
    if (raw == null) return null;
    final trimmed = raw.trim();
    if (trimmed.isEmpty || trimmed.endsWith('%')) return null;
    final m = _svgDimensionRe.firstMatch(trimmed);
    if (m == null) return null;
    final value = double.tryParse(m.group(1)!);
    if (value == null || !value.isFinite || value <= 0) return null;
    final unit = (m.group(2) ?? '').toLowerCase();
    return switch (unit) {
      '' || 'px' => value,
      'pt' => value * (4.0 / 3.0),
      'pc' => value * 16.0,
      'in' => value * 96.0,
      'cm' => value * (96.0 / 2.54),
      'mm' => value * (96.0 / 25.4),
      'em' || 'rem' => value * 16.0,
      _ => null,
    };
  }

  static Size _computeInlineSvgSize(
    String svg, {
    double? requestedWidth,
    double? requestedHeight,
    double maxWidth = 520,
    double maxHeight = 280,
  }) {
    final intrinsic = _parseSvgIntrinsicSize(svg) ?? const Size(240, 140);
    double w = intrinsic.width;
    double h = intrinsic.height;

    final reqW = requestedWidth != null &&
            requestedWidth.isFinite &&
            requestedWidth > 0
        ? requestedWidth
        : null;
    final reqH = requestedHeight != null &&
            requestedHeight.isFinite &&
            requestedHeight > 0
        ? requestedHeight
        : null;
    if (reqW != null && reqH != null) {
      w = reqW;
      h = reqH;
    } else if (reqW != null) {
      h = reqW * (h / w);
      w = reqW;
    } else if (reqH != null) {
      w = reqH * (w / h);
      h = reqH;
    }

    if (w > maxWidth || h > maxHeight) {
      final scale = math.min(maxWidth / w, maxHeight / h);
      w *= scale;
      h *= scale;
    }
    return Size(w.clamp(1.0, maxWidth), h.clamp(1.0, maxHeight));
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

  static final RegExp _rawHtmlPrecheck = RegExp(
    r'<(?:details|table|div|figure|iframe|svg)\b',
    caseSensitive: false,
  );

  static final RegExp _rawHtmlOpenTag = RegExp(
    r'^<(details|table|div|figure|iframe|svg)(?:\s|>|$)',
    caseSensitive: false,
  );

  static final RegExp _detailsOpenPattern = RegExp(
    r'^<details(\s[^>]*)?>',
    caseSensitive: false,
  );

  static final RegExp _detailsOpenAttrPattern = RegExp(
    r'''(?:^|\s)open(?:\s*=\s*(?:"[^"]*"|'[^']*'|\S+))?(?=\s|$)''',
    caseSensitive: false,
  );

  static final RegExp _detailsClosePattern = RegExp(
    r'</details\s*>\s*$',
    caseSensitive: false,
  );

  static final RegExp _summaryTagPattern = RegExp(
    r'^\s*<summary(?:\s[^>]*)?>([\s\S]*?)</summary\s*>',
    caseSensitive: false,
  );

  /// Extracts top-level standalone HTML container blocks (`<details>...</details>`,
  /// `<table>...</table>`, `<div>...</div>`, `<figure>`, `<iframe>`, `<svg>`)
  /// outside fenced code blocks so `<details>` renders with nested Markdown
  /// support and other HTML blocks render cleanly via
  /// `flutter_widget_from_html_core`.
  static List<({bool isHtmlBlock, String content})> _splitRawHtmlSegments(
    String input,
  ) {
    if (!_rawHtmlPrecheck.hasMatch(input)) {
      return [(isHtmlBlock: false, content: input)];
    }

    final lines = input.split('\n');
    final segments = <({bool isHtmlBlock, String content})>[];
    final buf = StringBuffer();
    var inFence = false;
    var inInnerFence = false;
    String? openHtmlTag;
    var htmlDepth = 0;

    void flush({required bool isHtml}) {
      final text = buf.toString();
      if (text.trim().isNotEmpty) {
        segments.add((isHtmlBlock: isHtml, content: text));
      }
      buf.clear();
    }

    for (var i = 0; i < lines.length; i++) {
      final line = lines[i];
      final trimmed = line.trim();
      if (openHtmlTag == null &&
          (trimmed.startsWith('```') || trimmed.startsWith('~~~'))) {
        inFence = !inFence;
      }

      if (!inFence && openHtmlTag == null) {
        final openMatch = _rawHtmlOpenTag.firstMatch(trimmed);
        if (openMatch != null) {
          flush(isHtml: false);
          openHtmlTag = openMatch.group(1)!.toLowerCase();
          inInnerFence = false;
          htmlDepth = _tagDepthDelta(line, openHtmlTag);
          buf.writeln(line);
          if (htmlDepth <= 0) {
            flush(isHtml: true);
            openHtmlTag = null;
          }
          continue;
        }
      } else if (openHtmlTag != null) {
        buf.writeln(line);
        if (openHtmlTag == 'details' &&
            (trimmed.startsWith('```') || trimmed.startsWith('~~~'))) {
          inInnerFence = !inInnerFence;
        } else if (!inInnerFence) {
          htmlDepth += _tagDepthDelta(line, openHtmlTag);
          if (htmlDepth <= 0) {
            flush(isHtml: true);
            openHtmlTag = null;
            inInnerFence = false;
          }
        }
        continue;
      }

      buf.writeln(line);
    }

    flush(isHtml: openHtmlTag != null);
    return segments.isEmpty
        ? [(isHtmlBlock: false, content: input)]
        : segments;
  }

  static int _tagDepthDelta(String line, String tag) {
    final opens = RegExp(
      '<$tag(?:\\s[^>]*)?(?<!/)>',
      caseSensitive: false,
    ).allMatches(line).length;
    final unclosedLineOpen = RegExp(
      '<$tag(?:\\s[^>]*)?\$',
      caseSensitive: false,
    ).hasMatch(line)
        ? 1
        : 0;
    final closes = RegExp(
      '</$tag\\s*>',
      caseSensitive: false,
    ).allMatches(line).length;
    return opens + unclosedLineOpen - closes;
  }

  static ({bool initiallyOpen, String summary, String body})? _parseDetailsBlock(
    String raw,
  ) {
    final trimmed = raw.trim();
    final openMatch = _detailsOpenPattern.firstMatch(trimmed);
    if (openMatch == null) return null;

    final attrs = openMatch.group(1) ?? '';
    final initiallyOpen = _detailsOpenAttrPattern.hasMatch(attrs);

    var inner = trimmed.substring(openMatch.end);
    final closeMatch = _detailsClosePattern.firstMatch(inner);
    if (closeMatch != null) {
      inner = inner.substring(0, closeMatch.start);
    }

    var summary = 'Details';
    final summaryMatch = _summaryTagPattern.firstMatch(inner);
    if (summaryMatch != null) {
      final extracted = _decodeBasicEntities(
        summaryMatch.group(1)!.replaceAll(RegExp(r'<[^>]+>'), ''),
      ).trim();
      if (extracted.isNotEmpty) {
        summary = extracted;
      }
      inner = inner.substring(summaryMatch.end);
    }

    return (initiallyOpen: initiallyOpen, summary: summary, body: inner.trim());
  }

  static String _decodeBasicEntities(String text) => text
      .replaceAll('&amp;', '&')
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&#39;', "'")
      .replaceAll('&nbsp;', ' ');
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
    required this.baseTextStyle,
  });

  final String summary;
  final String body;
  final bool initiallyOpen;
  final bool isStreaming;
  final String? workspacePath;
  final ValueChanged<FileLinkTarget>? onOpenFileLink;
  final ValueChanged<String>? onOpenImage;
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

/// Interactive Aerospace chip for raw/autolinked web URLs (`host/path ↗`),
/// matching Polyglot's `file://` chips with hover state, pointer cursor, and
/// full-URL tooltip.
final class _WebUrlChip extends StatefulWidget {
  const _WebUrlChip({
    required this.url,
    required this.label,
    required this.onTap,
    this.descriptor,
    this.iconPreference = WebChipIconPreference.bundledSvgFirst,
  });

  final String url;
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
    final radius = BorderRadius.circular(5);
    final d = widget.descriptor;
    final tooltipText = d?.tooltipSubtitle != null
        ? '${d!.tooltipSubtitle}\n${widget.url}'
        : widget.url;
    return SelectionContainer.disabled(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 1.5),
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
              onTap: widget.onTap,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 310),
                child: Stack(
                  fit: StackFit.passthrough,
                  children: [
                    Positioned.fill(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: colors.bgSubtle,
                          borderRadius: radius,
                          border: Border.all(
                            color: _hovered
                                ? colors.accentPrimary.withValues(alpha: 0.5)
                                : colors.borderSubtle.withValues(alpha: 0.9),
                          ),
                        ),
                      ),
                    ),
                    Positioned.fill(
                      child: AnimatedOpacity(
                        opacity: _hovered ? 1.0 : 0.0,
                        duration: PolyglotMotion.fast(context),
                        curve: PolyglotMotion.easeOut,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: colors.bgAccentSubtle.withValues(alpha: 0.45),
                            borderRadius: radius,
                          ),
                        ),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 2,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: [
                          WebChipIcon(
                            urlOrHost: widget.url,
                            brandIconId: d?.brandIconId,
                            size: 13,
                            iconPreference: widget.iconPreference,
                            fallbackColor: _hovered
                                ? colors.accentPrimary
                                : colors.textMuted,
                          ),
                          const SizedBox(width: 5),
                          if (d?.kindBadge != null) ...[
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 4,
                                vertical: 0.5,
                              ),
                              decoration: BoxDecoration(
                                color: colors.bgAccentSubtle,
                                borderRadius: BorderRadius.circular(3.5),
                              ),
                              child: Text(
                                d!.kindBadge!,
                                maxLines: 1,
                                softWrap: false,
                                style: PolyglotTypography.monoBadge(
                                  colors.accentPrimary,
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
                              style: PolyglotTypography.mono(
                                _hovered
                                    ? colors.accentPrimary
                                    : colors.textPrimary,
                                size: 11,
                                weight: FontWeight.w500,
                                height: 1.2,
                              ),
                            ),
                          ),
                          const SizedBox(width: 4),
                          Icon(
                            Icons.north_east_rounded,
                            size: 11,
                            color: colors.accentPrimary,
                          ),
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
    this.descriptor,
    this.iconPreference = WebChipIconPreference.bundledSvgFirst,
  });

  final String url;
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
    final radius = BorderRadius.circular(4);
    final d = widget.descriptor;
    final tooltipText = d?.tooltipSubtitle != null
        ? '${d!.tooltipSubtitle}\n${widget.url}'
        : widget.url;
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
              onTap: widget.onTap,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 196),
                child: Stack(
                  fit: StackFit.passthrough,
                  children: [
                    Positioned.fill(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: colors.bgSubtle,
                          borderRadius: radius,
                          border: Border.all(
                            color: _hovered
                                ? colors.accentPrimary.withValues(alpha: 0.45)
                                : colors.borderSubtle.withValues(alpha: 0.78),
                          ),
                        ),
                      ),
                    ),
                    Positioned.fill(
                      child: AnimatedOpacity(
                        opacity: _hovered ? 1.0 : 0.0,
                        duration: PolyglotMotion.fast(context),
                        curve: PolyglotMotion.easeOut,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: colors.bgAccentSubtle.withValues(alpha: 0.45),
                            borderRadius: radius,
                          ),
                        ),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 5,
                        vertical: 1.5,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          WebChipIcon(
                            urlOrHost: widget.url,
                            brandIconId: d?.brandIconId,
                            size: 10.5,
                            borderRadius: 2.5,
                            iconPreference: widget.iconPreference,
                            fallbackColor: _hovered
                                ? colors.accentPrimary
                                : colors.textMuted,
                          ),
                          const SizedBox(width: 3.5),
                          Flexible(
                            child: Text(
                              widget.host,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: PolyglotTypography.mono(
                                _hovered
                                    ? colors.accentPrimary
                                    : colors.textMuted,
                                size: 9.5,
                                weight: FontWeight.w500,
                                height: 1.2,
                              ),
                            ),
                          ),
                          const SizedBox(width: 2.5),
                          Icon(
                            Icons.north_east_rounded,
                            size: 9.5,
                            color: _hovered
                                ? colors.accentPrimary
                                : colors.textMuted,
                          ),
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
