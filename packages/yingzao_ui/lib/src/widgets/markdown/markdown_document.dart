import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:markdown/markdown.dart' as md;
import 'package:material_ui/material_ui.dart';

import '../link_inspector_overlay.dart';
import '../theme/yingzao_theme.dart';
import '../uniform_selection_text.dart';
import 'markdown_code_block.dart';
import 'markdown_table_block.dart';

/// Custom block-level GFM Markdown renderer (`T01`, `T05`, `T06`, `T07`, `T08`, `K05`).
///
/// Key invariants:
/// - Zero `WidgetSpan` in prose (`inline code` and `links` are pure `TextSpan`s)
///   so drag-selection stays smooth and never fragments at inline boundaries.
/// - No global `forceStrutHeight: true` on prose (prevents CJK/Emoji vertical
///   clipping); uses clean minimum line-height constraints instead.
/// - Restrains `*emphasis*` via softened text tone instead of synthetic oblique
///   CJK slant (`T07`).
/// - Caches parsed GFM AST nodes per markdown text so frozen completed messages
///   avoid re-parsing on unrelated UI rebuilds.
class MarkdownDocument extends StatefulWidget {
  const MarkdownDocument({
    super.key,
    required this.markdown,
  });

  final String markdown;

  @override
  State<MarkdownDocument> createState() => _MarkdownDocumentState();
}

class _MarkdownDocumentState extends State<MarkdownDocument> {
  late List<md.Node> _nodes;

  @override
  void initState() {
    super.initState();
    _nodes = _parse(widget.markdown);
  }

  @override
  void didUpdateWidget(covariant MarkdownDocument oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.markdown != widget.markdown) {
      _nodes = _parse(widget.markdown);
    }
  }

  static List<md.Node> _parse(String source) {
    final doc = md.Document(
      extensionSet: md.ExtensionSet.gitHubFlavored,
      inlineSyntaxes: <md.InlineSyntax>[_CjkSafeAutolinkSyntax()],
      encodeHtml: false,
    );
    return doc.parseLines(source.replaceAll('\r\n', '\n').split('\n'));
  }

  @override
  Widget build(BuildContext context) {
    final palette = YingzaoPalette.of(context);
    if (_nodes.isEmpty) return const SizedBox.shrink();

    final children = <Widget>[];
    for (var i = 0; i < _nodes.length; i++) {
      final w = _buildBlock(_nodes[i], palette);
      if (w != null) {
        if (children.isNotEmpty) {
          children.add(const SizedBox(height: 8));
        }
        children.add(w);
      }
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: children,
    );
  }

  Widget? _buildBlock(md.Node node, YingzaoPalette palette) {
    if (node is md.Text) {
      final text = node.text.trim();
      if (text.isEmpty) return null;
      return _InteractiveProseParagraph(
        nodes: <md.Node>[node],
        baseStyle: palette.proseStyle(),
      );
    }
    if (node is! md.Element) return null;

    switch (node.tag) {
      case 'h1':
        return Padding(
          padding: const EdgeInsets.only(top: 10, bottom: 2),
          child: _InteractiveProseParagraph(
            nodes: node.children ?? const <md.Node>[],
            baseStyle: palette.editorialStyle(
              fontSize: 22,
              fontWeight: FontWeight.w600,
              height: 1.3,
            ),
          ),
        );
      case 'h2':
        return Padding(
          padding: const EdgeInsets.only(top: 9, bottom: 2),
          child: _InteractiveProseParagraph(
            nodes: node.children ?? const <md.Node>[],
            baseStyle: palette.editorialStyle(
              fontSize: 18.5,
              fontWeight: FontWeight.w600,
              height: 1.34,
            ),
          ),
        );
      case 'h3':
      case 'h4':
      case 'h5':
      case 'h6':
        return Padding(
          padding: const EdgeInsets.only(top: 7, bottom: 1),
          child: _InteractiveProseParagraph(
            nodes: node.children ?? const <md.Node>[],
            baseStyle: palette.proseStyle(
              fontSize: 15.5,
              fontWeight: FontWeight.w600,
              height: 1.4,
            ),
          ),
        );
      case 'p':
        return _InteractiveProseParagraph(
          nodes: node.children ?? const <md.Node>[],
          baseStyle: palette.proseStyle(),
        );
      case 'pre':
        return _buildCodeBlock(node);
      case 'blockquote':
        return _buildBlockquote(node, palette);
      case 'ul':
        return _buildList(node, palette, ordered: false);
      case 'ol':
        return _buildList(node, palette, ordered: true);
      case 'hr':
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Divider(height: 1, color: palette.hairline),
        );
      case 'table':
        return _buildTable(node, palette);
      default:
        final children = node.children;
        if (children == null || children.isEmpty) return null;
        return _InteractiveProseParagraph(
          nodes: children,
          baseStyle: palette.proseStyle(),
        );
    }
  }

  Widget _buildCodeBlock(md.Element preNode) {
    String? language;
    var code = preNode.textContent;
    final children = preNode.children;
    if (children != null && children.length == 1 && children.first is md.Element) {
      final codeEl = children.first as md.Element;
      if (codeEl.tag == 'code') {
        code = codeEl.textContent;
        final cls = codeEl.attributes['class'] ?? '';
        if (cls.startsWith('language-')) {
          language = cls.substring('language-'.length).trim();
        }
      }
    }
    if (code.endsWith('\n')) {
      code = code.substring(0, code.length - 1);
    }
    return MarkdownCodeBlock(code: code, language: language);
  }

  Widget _buildBlockquote(md.Element quoteNode, YingzaoPalette palette) {
    final inner = <Widget>[];
    for (final child in quoteNode.children ?? const <md.Node>[]) {
      final w = _buildBlock(child, palette);
      if (w != null) {
        if (inner.isNotEmpty) inner.add(const SizedBox(height: 6));
        inner.add(w);
      }
    }
    return Container(
      decoration: BoxDecoration(
        border: Border(
          left: BorderSide(color: palette.accent.withValues(alpha: 0.6), width: 2.5),
        ),
      ),
      padding: const EdgeInsets.only(left: 12, top: 2, bottom: 2),
      child: DefaultTextStyle.merge(
        style: TextStyle(color: palette.textSecondary),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: inner,
        ),
      ),
    );
  }

  Widget _buildList(
    md.Element listNode,
    YingzaoPalette palette, {
    required bool ordered,
  }) {
    final start = int.tryParse(listNode.attributes['start'] ?? '') ?? 1;
    final items = (listNode.children ?? const <md.Node>[])
        .whereType<md.Element>()
        .where((e) => e.tag == 'li')
        .toList(growable: false);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: List<Widget>.generate(items.length, (index) {
        final li = items[index];
        final marker = ordered ? '${start + index}.' : '•';
        final bodyWidgets = <Widget>[];
        final inlineBuffer = <md.Node>[];

        void flushInline() {
          if (inlineBuffer.isEmpty) return;
          bodyWidgets.add(
            _InteractiveProseParagraph(
              nodes: List<md.Node>.of(inlineBuffer),
              baseStyle: palette.proseStyle(),
            ),
          );
          inlineBuffer.clear();
        }

        for (final child in li.children ?? const <md.Node>[]) {
          if (child is md.Element &&
              const {'p', 'ul', 'ol', 'pre', 'blockquote', 'table', 'hr'}
                  .contains(child.tag)) {
            flushInline();
            final w = _buildBlock(child, palette);
            if (w != null) {
              if (bodyWidgets.isNotEmpty) {
                bodyWidgets.add(const SizedBox(height: 4));
              }
              bodyWidgets.add(w);
            }
          } else {
            inlineBuffer.add(child);
          }
        }
        flushInline();

        return Padding(
          padding: EdgeInsets.only(top: index == 0 ? 0 : 4),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              if (ordered)
                SizedBox(
                  width: 26,
                  child: Text(
                    marker,
                    style: palette.monoStyle(
                      fontSize: 12.5,
                      color: palette.textMuted,
                      height: 1.68,
                    ),
                  ),
                )
              else
                SizedBox(
                  width: 18,
                  height: 14.5 * 1.68,
                  child: Center(
                    child: Container(
                      width: 4.5,
                      height: 4.5,
                      decoration: BoxDecoration(
                        color: palette.accentSecondary.withValues(alpha: 0.85),
                        shape: BoxShape.circle,
                      ),
                    ),
                  ),
                ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: bodyWidgets,
                ),
              ),
            ],
          ),
        );
      }),
    );
  }

  Widget _buildTable(md.Element tableNode, YingzaoPalette palette) {
    final headers = <InlineSpan>[];
    final rows = <List<InlineSpan>>[];
    final alignments = <TextAlign>[];
    final maxLengths = <int>[];

    TextAlign parseAlign(String? raw) => switch (raw) {
      'center' => TextAlign.center,
      'right' => TextAlign.right,
      _ => TextAlign.left,
    };

    void recordLen(int col, String text) {
      while (maxLengths.length <= col) {
        maxLengths.add(4);
      }
      maxLengths[col] = math.max(maxLengths[col], text.trim().length);
    }

    for (final section in (tableNode.children ?? const <md.Node>[]).whereType<md.Element>()) {
      final trList = (section.children ?? const <md.Node>[])
          .whereType<md.Element>()
          .where((e) => e.tag == 'tr');
      if (section.tag == 'thead') {
        for (final tr in trList) {
          var col = 0;
          for (final th in (tr.children ?? const <md.Node>[]).whereType<md.Element>()) {
            alignments.add(parseAlign(th.attributes['align']));
            recordLen(col, th.textContent);
            headers.add(
              _buildStaticInlineSpan(
                th.children ?? const <md.Node>[],
                palette.proseStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  height: 1.45,
                ),
                palette,
              ),
            );
            col++;
          }
        }
      } else if (section.tag == 'tbody') {
        for (final tr in trList) {
          final cells = <InlineSpan>[];
          var col = 0;
          for (final td in (tr.children ?? const <md.Node>[]).whereType<md.Element>()) {
            recordLen(col, td.textContent);
            cells.add(
              _buildStaticInlineSpan(
                td.children ?? const <md.Node>[],
                palette.proseStyle(fontSize: 13.5, height: 1.5),
                palette,
              ),
            );
            col++;
          }
          rows.add(cells);
        }
      }
    }

    final weights = maxLengths
        .map((len) => math.min(math.max(len.toDouble(), 8.0), 48.0))
        .toList(growable: false);

    return MarkdownTableBlock(
      data: MarkdownTableData(
        headers: headers,
        rows: rows,
        alignments: alignments,
        columnWeights: weights,
      ),
    );
  }

  TextSpan _buildStaticInlineSpan(
    List<md.Node> nodes,
    TextStyle baseStyle,
    YingzaoPalette palette,
  ) {
    final spans = <InlineSpan>[];
    for (final node in nodes) {
      spans.add(_nodeToStaticSpan(node, baseStyle, palette));
    }
    return TextSpan(style: baseStyle, children: spans);
  }

  InlineSpan _nodeToStaticSpan(
    md.Node node,
    TextStyle style,
    YingzaoPalette palette,
  ) {
    if (node is md.Text) {
      return TextSpan(text: node.text, style: style);
    }
    if (node is! md.Element) {
      return const TextSpan(text: '');
    }
    switch (node.tag) {
      case 'strong':
        return _buildStaticInlineSpan(
          node.children ?? const <md.Node>[],
          style.copyWith(fontWeight: FontWeight.w600),
          palette,
        );
      case 'em':
        return _buildStaticInlineSpan(
          node.children ?? const <md.Node>[],
          style.copyWith(color: palette.textSecondary),
          palette,
        );
      case 'del':
        return _buildStaticInlineSpan(
          node.children ?? const <md.Node>[],
          style.copyWith(
            decoration: TextDecoration.lineThrough,
            color: palette.textMuted,
          ),
          palette,
        );
      case 'code':
        return TextSpan(
          text: ' ${node.textContent} ',
          style: palette
              .monoStyle(
                fontSize: (style.fontSize ?? 14) * 0.88,
                color: palette.inlineCodeText,
                height: style.height ?? 1.5,
              )
              .copyWith(backgroundColor: palette.inlineCodeBg),
        );
      case 'br':
        return const TextSpan(text: '\n');
      case 'a':
        return TextSpan(
          text: node.textContent,
          style: style.copyWith(
            color: palette.linkText,
            decoration: TextDecoration.underline,
            decorationColor: palette.linkText.withValues(alpha: 0.45),
          ),
        );
      default:
        return _buildStaticInlineSpan(
          node.children ?? const <md.Node>[],
          style,
          palette,
        );
    }
  }
}

/// Prose paragraph supporting pure `TextSpan` inline code (`T05`), zero-slant
/// emphasis (`T07`), and `K05` tap-to-inspect links without any `WidgetSpan`.
class _InteractiveProseParagraph extends StatefulWidget {
  const _InteractiveProseParagraph({
    required this.nodes,
    required this.baseStyle,
  });

  final List<md.Node> nodes;
  final TextStyle baseStyle;

  @override
  State<_InteractiveProseParagraph> createState() =>
      _InteractiveProseParagraphState();
}

class _InteractiveProseParagraphState
    extends State<_InteractiveProseParagraph> {
  final GlobalKey _textKey = GlobalKey();
  final List<TapGestureRecognizer> _recognizers = <TapGestureRecognizer>[];

  TextSpan? _cachedSpan;
  List<md.Node>? _cachedNodes;
  TextStyle? _cachedBaseStyle;
  bool? _cachedIsDark;
  Offset? _lastTapGlobalPosition;

  @override
  void dispose() {
    _disposeRecognizers();
    super.dispose();
  }

  void _disposeRecognizers() {
    for (final r in _recognizers) {
      r.dispose();
    }
    _recognizers.clear();
  }

  int _resolveClickedTextOffset(int startOffset, int endOffset) {
    final tapGlobal = _lastTapGlobalPosition;
    final renderObj = _textKey.currentContext?.findRenderObject();
    if (tapGlobal == null || renderObj == null || startOffset >= endOffset) {
      return startOffset;
    }

    RenderParagraph? paragraph;
    if (renderObj is RenderParagraph) {
      paragraph = renderObj;
    } else {
      void findPara(RenderObject obj) {
        if (paragraph != null) return;
        if (obj is RenderParagraph) {
          paragraph = obj;
          return;
        }
        obj.visitChildren(findPara);
      }

      renderObj.visitChildren(findPara);
    }

    if (paragraph == null || !paragraph!.hasSize) {
      return startOffset;
    }
    final localTap = paragraph!.globalToLocal(tapGlobal);
    final pos = paragraph!.getPositionForOffset(localTap).offset;
    return pos.clamp(startOffset, endOffset - 1);
  }

  void _onLinkTap({
    required Uri uri,
    required String label,
    required int startOffset,
    required int endOffset,
  }) {
    final host = LinkInspectorHost.maybeOf(context);
    if (host == null) return;
    final clickedOffset = _resolveClickedTextOffset(startOffset, endOffset);
    host.inspectLink(
      LinkTapAnchor(
        uri: uri,
        label: label,
        paragraphKey: _textKey,
        startOffset: startOffset,
        endOffset: endOffset,
        clickedTextOffset: clickedOffset,
      ),
    );
  }

  static bool _sameNodeSequence(List<md.Node>? a, List<md.Node> b) {
    if (a == null || a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!identical(a[i], b[i])) return false;
    }
    return true;
  }

  TextSpan _getOrBuildSpan(YingzaoPalette palette) {
    if (_cachedSpan != null &&
        _sameNodeSequence(_cachedNodes, widget.nodes) &&
        _cachedBaseStyle == widget.baseStyle &&
        _cachedIsDark == palette.isDark) {
      return _cachedSpan!;
    }

    _disposeRecognizers();
    var offset = 0;

    InlineSpan buildSpan(md.Node node, TextStyle style) {
      if (node is md.Text) {
        offset += node.text.length;
        return TextSpan(text: node.text, style: style);
      }
      if (node is! md.Element) {
        return const TextSpan(text: '');
      }
      switch (node.tag) {
        case 'strong':
          return TextSpan(
            children: (node.children ?? const <md.Node>[])
                .map(
                  (c) =>
                      buildSpan(c, style.copyWith(fontWeight: FontWeight.w600)),
                )
                .toList(growable: false),
          );
        case 'em':
          // T07: Upright Kaiti / WenKai emphasis with softened warm tone instead
          // of synthetic oblique CJK slant.
          return TextSpan(
            children: (node.children ?? const <md.Node>[])
                .map(
                  (c) => buildSpan(
                    c,
                    palette.emphasisStyle(
                      fontSize: style.fontSize ?? 14.5,
                      height: style.height ?? 1.68,
                    ),
                  ),
                )
                .toList(growable: false),
          );
        case 'del':
          return TextSpan(
            children: (node.children ?? const <md.Node>[])
                .map(
                  (c) => buildSpan(
                    c,
                    style.copyWith(
                      decoration: TextDecoration.lineThrough,
                      color: palette.textMuted,
                    ),
                  ),
                )
                .toList(growable: false),
          );
        case 'code':
          // T05: Restrained inline code via pure TextSpan (zero pill border, zero WidgetSpan).
          final raw = ' ${node.textContent} ';
          offset += raw.length;
          return TextSpan(
            text: raw,
            style: palette
                .monoStyle(
                  fontSize: (style.fontSize ?? 14.5) * 0.88,
                  color: palette.inlineCodeText,
                  height: style.height ?? 1.62,
                )
                .copyWith(backgroundColor: palette.inlineCodeBg),
          );
        case 'br':
          offset += 1;
          return const TextSpan(text: '\n');
        case 'a':
          final href = node.attributes['href'] ?? '';
          final uri = Uri.tryParse(href);
          final label = node.textContent;
          final start = offset;
          offset += label.length;
          final end = offset;

          TapGestureRecognizer? recognizer;
          if (uri != null && (uri.hasScheme || href.startsWith('http'))) {
            recognizer = TapGestureRecognizer()
              ..onTapDown = (details) {
                _lastTapGlobalPosition = details.globalPosition;
              }
              ..onTap = () => _onLinkTap(
                uri: uri,
                label: label,
                startOffset: start,
                endOffset: end,
              );
            _recognizers.add(recognizer);
          }

          return TextSpan(
            text: label,
            recognizer: recognizer,
            mouseCursor: recognizer != null ? SystemMouseCursors.click : null,
            style: style.copyWith(
              color: palette.linkText,
              decoration: TextDecoration.underline,
              decorationThickness: 0.9,
              decorationColor: palette.linkText.withValues(alpha: 0.42),
            ),
          );
        default:
          return TextSpan(
            children: (node.children ?? const <md.Node>[])
                .map((c) => buildSpan(c, style))
                .toList(growable: false),
          );
      }
    }

    final children = widget.nodes
        .map((n) => buildSpan(n, widget.baseStyle))
        .toList(growable: false);
    final built = TextSpan(style: widget.baseStyle, children: children);
    _cachedSpan = built;
    _cachedNodes = widget.nodes;
    _cachedBaseStyle = widget.baseStyle;
    _cachedIsDark = palette.isDark;
    return built;
  }

  @override
  Widget build(BuildContext context) {
    final palette = YingzaoPalette.of(context);
    return UniformSelectionRichText(
      _getOrBuildSpan(palette),
      key: _textKey,
      strutStyle: StrutStyle(height: widget.baseStyle.height ?? 1.68),
    );
  }
}

/// Bare `http(s)://` autolink syntax that respects CJK punctuation boundaries
/// while keeping GFM inline-delimiter rules and O(N) performance.
///
/// - Follows GFM's valid-preceding-char rule (`\n`, space, `*`, `_`, `~`, `(`,
///   `>`) extended with CJK/fullwidth punctuation (e.g. `：`, `（`, `【`), and
///   deliberately excludes `[` so explicit Markdown links such as
///   `[https://a.com/x](https://b.com/y)` stay owned by `LinkSyntax`.
/// - Stops before whitespace, `<>"'`, and CJK/fullwidth punctuation (`。`, `，`,
///   `）`, etc.) while allowing CJK characters inside URL paths/queries
///   (`https://zh.wikipedia.org/wiki/上海`, `?q=上海&hl=zh-CN`).
/// - Trims trailing GFM punctuation (`?!.,;:*_~`) and unbalanced trailing `)`
///   in a single linear pass.
final class _CjkSafeAutolinkSyntax extends md.InlineSyntax {
  _CjkSafeAutolinkSyntax()
      : super(
          'https?://[^\\s<>"\'\\u3000-\\u303F\\uFF00-\\uFFEF]+',
          caseSensitive: false,
        );

  static const Set<int> _kValidPrecedingAscii = <int>{
    0x0A, // \n
    0x0D, // \r
    0x20, // space
    0x09, // \t
    0x2A, // *
    0x5F, // _
    0x7E, // ~
    0x28, // (
    0x3E, // >
  };

  static const String _kTrailingTrimChars = '?!.,;:*_~';
  static final RegExp _kPercentEscape = RegExp(r'%[0-9A-Fa-f]{2}');

  static bool _isValidPrecedingUnit(int unit) {
    if (_kValidPrecedingAscii.contains(unit)) return true;
    // CJK symbols & punctuation (。，、：「」『』【】（）etc.) and fullwidth forms.
    if (unit >= 0x3000 && unit <= 0x303F) return true;
    if (unit >= 0xFF00 && unit <= 0xFFEF) return true;
    // Smart quotes / em-dash / ellipsis commonly adjacent to CJK prose.
    if (unit >= 0x2010 && unit <= 0x2027) return true;
    return false;
  }

  static String _encodeHref(String destination) {
    return destination.splitMapJoin(
      _kPercentEscape,
      onMatch: (m) => m.group(0)!,
      onNonMatch: Uri.encodeFull,
    );
  }

  @override
  bool tryMatch(md.InlineParser parser, [int? startMatchPos]) {
    final pos = startMatchPos ?? parser.pos;
    if (pos > 0 && !_isValidPrecedingUnit(parser.source.codeUnitAt(pos - 1))) {
      return false;
    }
    final startMatch = pattern.matchAsPrefix(parser.source, pos);
    if (startMatch == null) return false;

    final matched = startMatch.group(0)!;
    var openParens = 0;
    var closeParens = 0;
    for (var i = 0; i < matched.length; i++) {
      final u = matched.codeUnitAt(i);
      if (u == 0x28) {
        openParens++;
      } else if (u == 0x29) {
        closeParens++;
      }
    }

    var end = matched.length;
    while (end > 0) {
      final lastChar = matched[end - 1];
      if (_kTrailingTrimChars.contains(lastChar)) {
        end--;
        continue;
      }
      if (lastChar == ')' && closeParens > openParens) {
        closeParens--;
        end--;
        continue;
      }
      break;
    }

    final raw = matched.substring(0, end);
    final encoded = _encodeHref(raw);
    final uri = Uri.tryParse(encoded);
    if (uri == null || uri.host.isEmpty) return false;

    parser.writeText();
    final anchor = md.Element.text('a', raw);
    anchor.attributes['href'] = encoded;
    parser.addNode(anchor);
    parser.consume(raw.length);
    return true;
  }

  @override
  bool onMatch(md.InlineParser parser, Match match) => false;
}
