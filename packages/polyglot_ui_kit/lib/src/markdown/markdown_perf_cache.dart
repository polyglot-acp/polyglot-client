import 'dart:collection';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:gpt_markdown/gpt_markdown.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';

/// Generic bounded O(1) Least-Recently-Used cache backed by [LinkedHashMap].
///
/// Used across M4-H rendering pipelines (Markdown ASTs, syntax-highlighted
/// code spans, website chip preset resolutions, and local image probes) so
/// scrolling back over historical messages never repeats expensive CPU or I/O
/// work while keeping heap usage strictly bounded.
final class LruCache<K extends Object, V extends Object> {
  LruCache({
    required this.maxEntries,
    this.maxTotalWeight,
    this.weightOf,
  }) : assert(maxEntries > 0),
       assert(maxTotalWeight == null || maxTotalWeight > 0),
       assert(maxTotalWeight == null || weightOf != null);

  final int maxEntries;
  final int? maxTotalWeight;
  final int Function(V value)? weightOf;
  final LinkedHashMap<K, V> _map = LinkedHashMap<K, V>();

  int _hits = 0;
  int _misses = 0;
  int _evictions = 0;
  int _totalWeight = 0;

  int get length => _map.length;
  int get hits => _hits;
  int get misses => _misses;
  int get evictions => _evictions;
  int get totalWeight => _totalWeight;

  /// Looks up [key] without mutating hit/miss stats or LRU order.
  V? peek(K key) => _map[key];

  /// Looks up [key] and promotes it to the most-recently-used tail on hit.
  V? get(K key) {
    final existing = _map.remove(key);
    if (existing == null) {
      _misses++;
      return null;
    }
    _map[key] = existing;
    _hits++;
    return existing;
  }

  /// Inserts or promotes [key] -> [value], evicting the oldest entries if
  /// either [maxEntries] or [maxTotalWeight] is exceeded.
  void put(K key, V value) {
    final wf = weightOf;
    final removed = _map.remove(key);
    if (removed != null && wf != null) {
      _totalWeight -= wf(removed);
    }
    _map[key] = value;
    if (wf != null) {
      _totalWeight += wf(value);
    }
    final budget = maxTotalWeight;
    while (_map.length > maxEntries ||
        (budget != null && _map.length > 1 && _totalWeight > budget)) {
      final oldestKey = _map.keys.first;
      final evicted = _map.remove(oldestKey);
      if (evicted != null && wf != null) {
        _totalWeight -= wf(evicted);
      }
      _evictions++;
    }
    if (_totalWeight < 0) _totalWeight = 0;
  }

  void clear() {
    _map.clear();
    _totalWeight = 0;
  }

  void resetStats() {
    _hits = 0;
    _misses = 0;
    _evictions = 0;
  }
}

/// Parsed `<details><summary>...</summary>...</details>` metadata.
@immutable
final class DetailsBlockInfo {
  const DetailsBlockInfo({
    required this.initiallyOpen,
    required this.summary,
    required this.body,
  });

  final bool initiallyOpen;
  final String summary;
  final String body;
}

/// One top-level preprocessed segment inside a [CachedMarkdownDocument].
sealed class CachedMarkdownSegment {
  const CachedMarkdownSegment();
}

/// Standalone top-level HTML container segment (`<details>`, `<svg>`, `<table>`, ...).
@immutable
final class CachedHtmlSegment extends CachedMarkdownSegment {
  const CachedHtmlSegment({
    required this.html,
    this.details,
    required this.isSvg,
    this.svgIntrinsicSize,
  });

  final String html;
  final DetailsBlockInfo? details;
  final bool isSvg;
  final Size? svgIntrinsicSize;
}

/// Standard Markdown + LaTeX segment backed by pre-parsed `plusparse`
/// [MdDocument] AST slices so scroll-back rendering skips Markdown parsing.
@immutable
final class CachedGptMarkdownSegment extends CachedMarkdownSegment {
  const CachedGptMarkdownSegment({
    required this.preparedMarkdown,
    required this.astSegments,
  });

  final String preparedMarkdown;
  final List<MdDocument> astSegments;
}

/// Fully preprocessed & AST-parsed Markdown document independent of Flutter
/// theme colors (safe to share across Light/Dark toggles and scroll recycling).
@immutable
final class CachedMarkdownDocument {
  const CachedMarkdownDocument({
    required this.sanitized,
    required this.segments,
  });

  final String sanitized;
  final List<CachedMarkdownSegment> segments;

  bool get isEmpty => sanitized.trim().isEmpty;
}

/// Pure-Dart Markdown / HTML / SVG / LaTeX preprocessing with precompiled
/// regular expressions shared by [MarkdownDocumentCache] and
/// `PolyglotMarkdownView`.
abstract final class MarkdownPreprocessing {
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
  static final Map<String, ({RegExp open, RegExp close})> _latexEnvReCache =
      <String, ({RegExp open, RegExp close})>{};

  static final RegExp svgSegmentPattern = RegExp(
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
  static final RegExp _viewBoxSplitRe = RegExp(r'[\s,]+');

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
  static final RegExp _htmlTagStripRe = RegExp(r'<[^>]+>');
  static final Map<String, ({RegExp open, RegExp unclosed, RegExp close})>
  _tagDepthReCache =
      <String, ({RegExp open, RegExp unclosed, RegExp close})>{};

  /// Ensures UTF-16 surrogates are well-formed so Flutter's text layout never
  /// throws on truncated emoji sequences.
  static String wellFormedUtf16(String text) {
    final n = text.length;
    StringBuffer? out;
    var copied = 0;
    for (var i = 0; i < n; i++) {
      final c = text.codeUnitAt(i);
      if (c < 0xD800 || c > 0xDFFF) continue;
      final high = c <= 0xDBFF;
      if (high && i + 1 < n) {
        final next = text.codeUnitAt(i + 1);
        if (next >= 0xDC00 && next <= 0xDFFF) {
          i += 1;
          continue;
        }
      }
      out ??= StringBuffer();
      out.write(text.substring(copied, i));
      if (!(high && i == n - 1)) {
        out.write('\uFFFD');
      }
      copied = i + 1;
    }
    if (out == null) return text;
    out.write(text.substring(copied));
    return out.toString();
  }

  /// Normalizes line endings, trims, and strips malformed UTF-16 surrogates.
  static String normalizeForPlusparse(String input) {
    final lf = input.contains('\r')
        ? input.replaceAll('\r\n', '\n').replaceAll('\r', '\n')
        : input;
    return wellFormedUtf16(lf.trim());
  }

  /// Wraps bare top-level LaTeX display environments outside code fences and
  /// existing math blocks in `$$ ... $$`.
  static String wrapBareLatexEnvironments(String input) {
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
      final pair = _latexEnvReCache.putIfAbsent(envName, () {
        final escaped = RegExp.escape(envName);
        return (
          open: RegExp('\\\\begin\\{$escaped\\}'),
          close: RegExp('\\\\end\\{$escaped\\}'),
        );
      });
      final opens = pair.open.allMatches(line).length;
      final closes = pair.close.allMatches(line).length;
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

    if (envBuffer.isNotEmpty) {
      for (var i = 0; i < envBuffer.length; i++) {
        emitLine(envBuffer[i], trailingNewline: i < envBuffer.length - 1);
      }
    }

    return out.toString();
  }

  /// HTML syntax table extending [MarkdownHtml.defaults] with `<cjk-em>` so
  /// CJK emphasis spans render in upright Kaiti/WenKai rather than jagged
  /// synthetic oblique slanting.
  static final MarkdownHtml cjkHtmlSyntax = MarkdownHtml.defaults.extend(
    const <String, HtmlTagSyntax?>{'cjk-em': HtmlTagSyntax.inlineElement},
  );

  /// Matches Han/CJK characters and CJK punctuation.
  static final RegExp cjkCharPattern = RegExp(
    r'[\u3000-\u303F\u3400-\u4DBF\u4E00-\u9FFF\uF900-\uFAFF\uFF00-\uFFEF]',
  );

  /// Converts closed single-asterisk `*...*` emphasis spans that contain CJK
  /// characters into `<cjk-em>...</cjk-em>` while leaving pure-Latin `*...*`,
  /// `**bold**`, list bullets, inline code, fenced code, and LaTeX untouched.
  static String stylizeCjkEmphasis(String input) {
    if (!input.contains('*') || !cjkCharPattern.hasMatch(input)) {
      return input;
    }
    final lines = input.split('\n');
    final out = StringBuffer();
    var inFence = false;
    String? fenceChar;
    var fenceLen = 0;
    var inDollarBlock = false;
    var inBracketBlock = false;

    for (var lineIdx = 0; lineIdx < lines.length; lineIdx++) {
      final line = lines[lineIdx];
      final trimmed = line.trim();
      final isLast = lineIdx == lines.length - 1;

      void emit(String text) {
        out.write(text);
        if (!isLast) out.write('\n');
      }

      if (!inDollarBlock && !inBracketBlock) {
        final fenceMatch = RegExp(r'^(`{3,}|~{3,})').firstMatch(trimmed);
        if (fenceMatch != null) {
          final marker = fenceMatch.group(1)!;
          if (!inFence) {
            inFence = true;
            fenceChar = marker[0];
            fenceLen = marker.length;
          } else if (marker[0] == fenceChar &&
              marker.length >= fenceLen &&
              trimmed.length == marker.length) {
            inFence = false;
            fenceChar = null;
            fenceLen = 0;
          }
          emit(line);
          continue;
        }
      }

      if (inFence) {
        emit(line);
        continue;
      }

      if (trimmed == r'$$') {
        inDollarBlock = !inDollarBlock;
        emit(line);
        continue;
      }
      if (!inDollarBlock && trimmed == r'\[') {
        inBracketBlock = true;
        emit(line);
        continue;
      }
      if (inBracketBlock && trimmed == r'\]') {
        inBracketBlock = false;
        emit(line);
        continue;
      }
      if (inDollarBlock ||
          inBracketBlock ||
          !line.contains('*') ||
          !cjkCharPattern.hasMatch(line)) {
        emit(line);
        continue;
      }

      emit(_stylizeCjkEmphasisLine(line));
    }

    return out.toString();
  }

  static String _stylizeCjkEmphasisLine(String line) {
    final buf = StringBuffer();
    final len = line.length;
    var i = 0;

    while (i < len) {
      final ch = line[i];

      // Preserve backslash-escaped characters verbatim.
      if (ch == r'\' && i + 1 < len) {
        buf.write(line.substring(i, i + 2));
        i += 2;
        continue;
      }

      // Preserve inline code spans (`...`, ``...``, etc.).
      if (ch == '`') {
        var tickEnd = i;
        while (tickEnd < len && line[tickEnd] == '`') {
          tickEnd++;
        }
        final ticks = line.substring(i, tickEnd);
        final close = line.indexOf(ticks, tickEnd);
        if (close >= 0) {
          buf.write(line.substring(i, close + ticks.length));
          i = close + ticks.length;
        } else {
          buf.write(ticks);
          i = tickEnd;
        }
        continue;
      }

      // Preserve inline $...$ math spans.
      if (ch == r'$' && i + 1 < len && line[i + 1] != ' ') {
        final isDouble = line[i + 1] == r'$';
        final delim = isDouble ? r'$$' : r'$';
        final startAfter = i + delim.length;
        final close = line.indexOf(delim, startAfter);
        if (close > startAfter) {
          buf.write(line.substring(i, close + delim.length));
          i = close + delim.length;
          continue;
        }
      }

      // Skip runs of 2+ asterisks (**bold**, ***bold-italic***).
      if (ch == '*') {
        var starEnd = i;
        while (starEnd < len && line[starEnd] == '*') {
          starEnd++;
        }
        if (starEnd - i > 1) {
          buf.write(line.substring(i, starEnd));
          i = starEnd;
          continue;
        }

        // Single `*`: ignore bullet (`* item`) or whitespace-opening `*`.
        final nextIdx = i + 1;
        if (nextIdx >= len || _isSpace(line.codeUnitAt(nextIdx))) {
          buf.write('*');
          i++;
          continue;
        }

        // Find matching single closing `*` on this line, skipping inline code
        // and bold `**` spans inside.
        var j = nextIdx;
        var foundClose = -1;
        while (j < len) {
          final cj = line[j];
          if (cj == r'\' && j + 1 < len) {
            j += 2;
            continue;
          }
          if (cj == '`') {
            var te = j;
            while (te < len && line[te] == '`') {
              te++;
            }
            final t = line.substring(j, te);
            final tc = line.indexOf(t, te);
            if (tc >= 0) {
              j = tc + t.length;
              continue;
            }
            j = te;
            continue;
          }
          if (cj == '*') {
            var se = j;
            while (se < len && line[se] == '*') {
              se++;
            }
            if (se - j > 1) {
              j = se;
              continue;
            }
            if (j > nextIdx && !_isSpace(line.codeUnitAt(j - 1))) {
              foundClose = j;
              break;
            }
          }
          j++;
        }

        if (foundClose > nextIdx) {
          final inner = line.substring(nextIdx, foundClose);
          if (cjkCharPattern.hasMatch(inner)) {
            buf.write('<cjk-em>$inner</cjk-em>');
            i = foundClose + 1;
            continue;
          }
        }

        buf.write('*');
        i++;
        continue;
      }

      buf.write(ch);
      i++;
    }

    return buf.toString();
  }

  static bool _isSpace(int cu) => cu == 0x20 || cu == 0x09;

  /// Splits standalone HTML container blocks from standard Markdown runs.
  static List<({bool isHtmlBlock, String content})> splitRawHtmlSegments(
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
    final cached = _tagDepthReCache.putIfAbsent(
      tag,
      () => (
        open: RegExp('<$tag(?:\\s[^>]*)?(?<!/)>', caseSensitive: false),
        unclosed: RegExp('<$tag(?:\\s[^>]*)?\$', caseSensitive: false),
        close: RegExp('</$tag\\s*>', caseSensitive: false),
      ),
    );
    final opens = cached.open.allMatches(line).length;
    final unclosedLineOpen = cached.unclosed.hasMatch(line) ? 1 : 0;
    final closes = cached.close.allMatches(line).length;
    return opens + unclosedLineOpen - closes;
  }

  static DetailsBlockInfo? parseDetailsBlock(String raw) {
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
        summaryMatch.group(1)!.replaceAll(_htmlTagStripRe, ''),
      ).trim();
      if (extracted.isNotEmpty) {
        summary = extracted;
      }
      inner = inner.substring(summaryMatch.end);
    }

    return DetailsBlockInfo(
      initiallyOpen: initiallyOpen,
      summary: summary,
      body: inner.trim(),
    );
  }

  static String _decodeBasicEntities(String text) => text
      .replaceAll('&amp;', '&')
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&#39;', "'")
      .replaceAll('&nbsp;', ' ');

  static Size? parseSvgIntrinsicSize(String svg) {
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
          .split(_viewBoxSplitRe)
          .map(double.tryParse)
          .toList(growable: false);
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

  static Size computeInlineSvgSize(
    String svg, {
    Size? precomputedIntrinsic,
    double? requestedWidth,
    double? requestedHeight,
    double maxWidth = 520,
    double maxHeight = 280,
  }) {
    final intrinsic =
        precomputedIntrinsic ??
        parseSvgIntrinsicSize(svg) ??
        const Size(240, 140);
    double w = intrinsic.width;
    double h = intrinsic.height;

    final reqW =
        requestedWidth != null &&
            requestedWidth.isFinite &&
            requestedWidth > 0
        ? requestedWidth
        : null;
    final reqH =
        requestedHeight != null &&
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
}

/// Bounded LRU cache of preprocessed + `plusparse` AST-parsed finalized
/// Markdown documents.
///
/// Keyed by raw Markdown string; streaming partial messages bypass this cache
/// so intermediate tokens never evict settled transcript entries.
final class MarkdownDocumentCache {
  MarkdownDocumentCache({
    int maxEntries = 192,
    this.maxSourceChars = 262144,
    int maxTotalSourceChars = 4 * 1024 * 1024,
  }) : _cache = LruCache<String, CachedMarkdownDocument>(
         maxEntries: maxEntries,
         maxTotalWeight: maxTotalSourceChars,
         weightOf: (doc) => doc.sanitized.isNotEmpty ? doc.sanitized.length : 1,
       );

  static final MarkdownDocumentCache shared = MarkdownDocumentCache();

  final LruCache<String, CachedMarkdownDocument> _cache;
  final int maxSourceChars;
  final Map<String, Future<CachedMarkdownDocument>> _inFlightPrewarms =
      <String, Future<CachedMarkdownDocument>>{};

  int get length => _cache.length;
  int get hits => _cache.hits;
  int get misses => _cache.misses;
  int get evictions => _cache.evictions;
  int get totalSourceChars => _cache.totalWeight;

  void clear() {
    _cache.clear();
    _inFlightPrewarms.clear();
  }

  void resetStats() => _cache.resetStats();

  /// Returns the cached document if already parsed, without triggering a parse.
  CachedMarkdownDocument? peek(String rawMarkdown) => _cache.peek(rawMarkdown);

  /// Parses [rawMarkdown] off the UI thread via [Isolate.run] and populates
  /// this cache so the subsequent widget build hits the cache in microseconds.
  Future<CachedMarkdownDocument> prewarmAsync(String rawMarkdown) {
    final existing = _cache.peek(rawMarkdown);
    if (existing != null) {
      return Future<CachedMarkdownDocument>.value(existing);
    }
    final inFlight = _inFlightPrewarms[rawMarkdown];
    if (inFlight != null) return inFlight;

    final canCache = rawMarkdown.length <= maxSourceChars;
    final future = Isolate.run(() => parseDocument(rawMarkdown)).then((doc) {
      _inFlightPrewarms.remove(rawMarkdown);
      if (canCache) {
        _cache.put(rawMarkdown, doc);
      }
      return doc;
    }, onError: (Object err, StackTrace st) {
      _inFlightPrewarms.remove(rawMarkdown);
      Error.throwWithStackTrace(err, st);
    });
    _inFlightPrewarms[rawMarkdown] = future;
    return future;
  }

  /// Pure isolate-safe Markdown + HTML + SVG + LaTeX AST parser.
  static CachedMarkdownDocument parseDocument(String rawMarkdown) {
    final sanitized = GoalPromptFormat.stripHtmlComments(
      rawMarkdown,
      hideTrailingPartialGoalMarker: false,
    );
    if (sanitized.trim().isEmpty) {
      return CachedMarkdownDocument(
        sanitized: sanitized,
        segments: const <CachedMarkdownSegment>[],
      );
    }

    final rawSegments = MarkdownPreprocessing.splitRawHtmlSegments(sanitized);
    final parsedSegments = <CachedMarkdownSegment>[];
    for (final seg in rawSegments) {
      if (seg.isHtmlBlock) {
        final trimmed = seg.content.trim();
        final details = MarkdownPreprocessing.parseDetailsBlock(seg.content);
        final isSvg =
            details == null &&
            MarkdownPreprocessing.svgSegmentPattern.hasMatch(trimmed);
        final svgIntrinsic = isSvg
            ? MarkdownPreprocessing.parseSvgIntrinsicSize(trimmed)
            : null;
        parsedSegments.add(
          CachedHtmlSegment(
            html: seg.content,
            details: details,
            isSvg: isSvg,
            svgIntrinsicSize: svgIntrinsic,
          ),
        );
      } else {
        final wrapped = MarkdownPreprocessing.wrapBareLatexEnvironments(
          seg.content,
        );
        final stylized = MarkdownPreprocessing.stylizeCjkEmphasis(wrapped);
        final normalized = MarkdownPreprocessing.normalizeForPlusparse(stylized);
        if (normalized.isEmpty) continue;
        final blockTexts = splitStreamSegments(
          normalized,
          html: MarkdownPreprocessing.cjkHtmlSyntax,
        );
        final definitions = MarkdownDefinitions.collect(
          normalized,
          html: MarkdownPreprocessing.cjkHtmlSyntax,
        );
        final astDocs = <MdDocument>[
          for (final blockText in blockTexts)
            Plusparse.parse(
              blockText,
              useDollarSignsForLatex: true,
              definitions: definitions,
              html: MarkdownPreprocessing.cjkHtmlSyntax,
            ),
        ];
        parsedSegments.add(
          CachedGptMarkdownSegment(
            preparedMarkdown: normalized,
            astSegments: List<MdDocument>.unmodifiable(astDocs),
          ),
        );
      }
    }

    return CachedMarkdownDocument(
      sanitized: sanitized,
      segments: List<CachedMarkdownSegment>.unmodifiable(parsedSegments),
    );
  }

  CachedMarkdownDocument getOrParse(
    String rawMarkdown, {
    bool cacheable = true,
  }) {
    final canCache = cacheable && rawMarkdown.length <= maxSourceChars;
    if (canCache) {
      final hit = _cache.get(rawMarkdown);
      if (hit != null) return hit;
    }

    final doc = parseDocument(rawMarkdown);
    if (canCache) _cache.put(rawMarkdown, doc);
    return doc;
  }
}

typedef _HighlightSpanKey = (
  String code,
  String languageId,
  bool isDark,
  int textPrimaryArgb,
  int textSecondaryArgb,
  int textMutedArgb,
  int statusOkArgb,
  int statusDangerArgb,
  double? fontSize,
  double? height,
);

typedef _ThemeMapKey = (
  bool isDark,
  int textPrimaryArgb,
  int textSecondaryArgb,
  int textMutedArgb,
  int statusOkArgb,
  int statusDangerArgb,
);

/// Global bounded LRU cache for `re_highlight` theme maps and highlighted
/// [TextSpan]s, eliminating repeated tokenization when scrolling over code
/// blocks in `ListView.builder`.
final class CodeHighlightSpanCache {
  CodeHighlightSpanCache({
    int maxEntries = 128,
    this.maxCodeChars = 65536,
    int maxTotalCodeChars = 2 * 1024 * 1024,
    int maxThemeEntries = 16,
  }) : _spanCache = LruCache<_HighlightSpanKey, ({TextSpan span, int chars})>(
         maxEntries: maxEntries,
         maxTotalWeight: maxTotalCodeChars,
         weightOf: (entry) => entry.chars > 0 ? entry.chars : 1,
       ),
       _themeCache = LruCache<_ThemeMapKey, Map<String, TextStyle>>(
         maxEntries: maxThemeEntries,
       );

  static final CodeHighlightSpanCache shared = CodeHighlightSpanCache();

  final LruCache<_HighlightSpanKey, ({TextSpan span, int chars})> _spanCache;
  final LruCache<_ThemeMapKey, Map<String, TextStyle>> _themeCache;
  final int maxCodeChars;

  int get length => _spanCache.length;
  int get hits => _spanCache.hits;
  int get misses => _spanCache.misses;
  int get evictions => _spanCache.evictions;
  int get totalCodeChars => _spanCache.totalWeight;

  void clear() {
    _spanCache.clear();
    _themeCache.clear();
  }

  void resetStats() {
    _spanCache.resetStats();
    _themeCache.resetStats();
  }

  Map<String, TextStyle> getOrBuildThemeMap({
    required bool isDark,
    required int textPrimaryArgb,
    required int textSecondaryArgb,
    required int textMutedArgb,
    required int statusOkArgb,
    required int statusDangerArgb,
    required Map<String, TextStyle> Function() build,
  }) {
    final key = (
      isDark,
      textPrimaryArgb,
      textSecondaryArgb,
      textMutedArgb,
      statusOkArgb,
      statusDangerArgb,
    );
    final hit = _themeCache.get(key);
    if (hit != null) return hit;
    final built = Map<String, TextStyle>.unmodifiable(build());
    _themeCache.put(key, built);
    return built;
  }

  TextSpan getOrHighlight({
    required String code,
    required String languageId,
    required bool isDark,
    required int textPrimaryArgb,
    required int textSecondaryArgb,
    required int textMutedArgb,
    required int statusOkArgb,
    required int statusDangerArgb,
    required double? fontSize,
    required double? height,
    required TextSpan Function() compute,
  }) {
    if (code.length > maxCodeChars) {
      return compute();
    }
    final key = (
      code,
      languageId,
      isDark,
      textPrimaryArgb,
      textSecondaryArgb,
      textMutedArgb,
      statusOkArgb,
      statusDangerArgb,
      fontSize,
      height,
    );
    final hit = _spanCache.get(key);
    if (hit != null) return hit.span;
    final computed = compute();
    _spanCache.put(key, (span: computed, chars: code.length));
    return computed;
  }
}

/// Result of probing a local filesystem image reference for inline Markdown.
@immutable
final class LocalImageProbeResult {
  const LocalImageProbeResult({
    required this.exists,
    required this.checkedAt,
    this.svgText,
    this.svgIntrinsicSize,
  });

  final bool exists;
  final DateTime checkedAt;
  final String? svgText;
  final Size? svgIntrinsicSize;
}

/// Short-TTL bounded LRU cache avoiding repeated synchronous `File.existsSync`
/// and `File.readAsStringSync` disk syscalls on every build/scroll frame.
final class LocalImageProbeCache {
  LocalImageProbeCache({
    int maxEntries = 256,
    this.ttl = const Duration(seconds: 5),
    this.maxSvgBytes = 512 * 1024,
  }) : _cache = LruCache<String, LocalImageProbeResult>(maxEntries: maxEntries);

  static final LocalImageProbeCache shared = LocalImageProbeCache();

  final LruCache<String, LocalImageProbeResult> _cache;
  final Duration ttl;
  final int maxSvgBytes;

  int get length => _cache.length;
  int get hits => _cache.hits;
  int get misses => _cache.misses;

  void clear() => _cache.clear();
  void resetStats() => _cache.resetStats();

  LocalImageProbeResult probe(String resolvedPath, {DateTime? now}) {
    final ts = now ?? DateTime.now();
    final existing = _cache.get(resolvedPath);
    if (existing != null && ts.difference(existing.checkedAt) < ttl) {
      return existing;
    }

    final file = File(resolvedPath);
    final exists = file.existsSync();
    String? svgText;
    Size? svgIntrinsicSize;
    if (exists && resolvedPath.toLowerCase().endsWith('.svg')) {
      try {
        final stat = file.statSync();
        if (stat.size <= maxSvgBytes) {
          final text = file.readAsStringSync();
          if (text.trim().isNotEmpty) {
            svgText = text;
            svgIntrinsicSize = MarkdownPreprocessing.parseSvgIntrinsicSize(
              text,
            );
          }
        }
      } catch (_) {
        // Fall back to SvgPicture.file on unreadable SVG.
      }
    }
    final result = LocalImageProbeResult(
      exists: exists,
      checkedAt: ts,
      svgText: svgText,
      svgIntrinsicSize: svgIntrinsicSize,
    );
    _cache.put(resolvedPath, result);
    return result;
  }
}

/// Decoded `data:image/*` payload cached across scroll recycling.
@immutable
final class DecodedDataUriImage {
  const DecodedDataUriImage({
    required this.mimeType,
    this.svgText,
    this.svgIntrinsicSize,
    this.rasterBytes,
  });

  final String mimeType;
  final String? svgText;
  final Size? svgIntrinsicSize;
  final Uint8List? rasterBytes;
}

/// Bounded LRU cache for decoded `data:image/*` payloads (preventing repeated
/// base64/URL decoding during transcript scrolling).
final class DataUriImageCache {
  DataUriImageCache({int maxEntries = 64, this.maxUriChars = 512 * 1024})
    : _cache = LruCache<String, ({DecodedDataUriImage? value})>(
        maxEntries: maxEntries,
      );

  static final DataUriImageCache shared = DataUriImageCache();

  final LruCache<String, ({DecodedDataUriImage? value})> _cache;
  final int maxUriChars;

  int get hits => _cache.hits;
  int get misses => _cache.misses;

  void clear() => _cache.clear();
  void resetStats() => _cache.resetStats();

  DecodedDataUriImage? getOrDecode(
    String uri,
    DecodedDataUriImage? Function(String) decode,
  ) {
    if (uri.length > maxUriChars) {
      return decode(uri);
    }
    final hit = _cache.get(uri);
    if (hit != null) return hit.value;
    final decoded = decode(uri);
    _cache.put(uri, (value: decoded));
    return decoded;
  }
}
