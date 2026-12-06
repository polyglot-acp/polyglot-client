import 'dart:typed_data';

import 'package:diff_view/diff_view.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:re_editor/re_editor.dart';
import 'package:re_highlight/languages/all.dart';
import 'package:re_highlight/re_highlight.dart';

import '../../design/polyglot_theme.dart';
import '../markdown/markdown_perf_cache.dart';

/// Shared syntax-highlighting bridge powering `re_editor`, `diff_view`, and
/// `PolyglotMarkdownView` code fences using one Aerospace color palette.
abstract final class PolyglotCodeHighlight {
  static final Highlight _highlight = Highlight()
    ..registerLanguages(builtinAllLanguages);

  /// Resolves a `re_highlight` language ID from a filename, extension, or
  /// Markdown fence label.
  static String? resolveLanguageId(String? hint) {
    if (hint == null || hint.trim().isEmpty) return null;
    final raw = hint.trim().toLowerCase();
    final ext = raw.contains('.')
        ? p.extension(raw).replaceFirst('.', '').toLowerCase()
        : raw;
    final mapped = switch (ext) {
      'dart' => 'dart',
      'ts' || 'tsx' || 'mts' || 'cts' => 'typescript',
      'js' || 'jsx' || 'mjs' || 'cjs' => 'javascript',
      'py' || 'pyw' => 'python',
      'rs' => 'rust',
      'go' => 'go',
      'java' => 'java',
      'kt' || 'kts' => 'kotlin',
      'swift' => 'swift',
      'c' || 'h' => 'c',
      'cpp' || 'cc' || 'cxx' || 'hpp' || 'hh' => 'cpp',
      'cs' => 'csharp',
      'rb' => 'ruby',
      'php' => 'php',
      'json' || 'arb' => 'json',
      'yaml' || 'yml' => 'yaml',
      'toml' => 'ini',
      'xml' || 'svg' || 'html' || 'htm' || 'plist' || 'entitlements' => 'xml',
      'css' => 'css',
      'scss' => 'scss',
      'sql' => 'sql',
      'sh' || 'bash' || 'zsh' => 'bash',
      'ps1' || 'psm1' || 'powershell' => 'powershell',
      'bat' || 'cmd' => 'dos',
      'md' || 'markdown' || 'mdx' => 'markdown',
      'dockerfile' => 'dockerfile',
      'makefile' => 'makefile',
      'gradle' => 'gradle',
      'diff' || 'patch' => 'diff',
      _ => ext,
    };
    return builtinAllLanguages.containsKey(mapped) ? mapped : null;
  }

  /// Aerospace-tuned `re_highlight` style map matching Deep Field / Flight Manual.
  static Map<String, TextStyle> themeMap(
    PolyglotColors colors, {
    required bool isDark,
  }) => CodeHighlightSpanCache.shared.getOrBuildThemeMap(
    isDark: isDark,
    textPrimaryArgb: colors.textPrimary.toARGB32(),
    textSecondaryArgb: colors.textSecondary.toARGB32(),
    textMutedArgb: colors.textMuted.toARGB32(),
    statusOkArgb: colors.statusOk.toARGB32(),
    statusDangerArgb: colors.statusDanger.toARGB32(),
    build: () {
      final kw = isDark ? const Color(0xFFE87A4E) : const Color(0xFFB84B21);
      final str = isDark ? const Color(0xFF7FD1A7) : const Color(0xFF1F7A4D);
      final numColor = isDark
          ? const Color(0xFFE5B567)
          : const Color(0xFF9A5B13);
      final fnColor = isDark
          ? const Color(0xFF8AB4F8)
          : const Color(0xFF235CA8);
      final typeColor = isDark
          ? const Color(0xFF7CC8D9)
          : const Color(0xFF196E82);
      final commentColor = colors.textMuted;

      return <String, TextStyle>{
        'root': TextStyle(color: colors.textPrimary),
        'keyword': TextStyle(color: kw, fontWeight: FontWeight.w500),
        'built_in': TextStyle(color: typeColor),
        'type': TextStyle(color: typeColor),
        'literal': TextStyle(color: numColor),
        'number': TextStyle(color: numColor),
        'string': TextStyle(color: str),
        'regexp': TextStyle(color: str),
        'symbol': TextStyle(color: numColor),
        'class': TextStyle(color: typeColor, fontWeight: FontWeight.w500),
        'title': TextStyle(color: fnColor),
        'title.function': TextStyle(color: fnColor),
        'title.class': TextStyle(color: typeColor, fontWeight: FontWeight.w500),
        'params': TextStyle(color: colors.textSecondary),
        'comment': TextStyle(color: commentColor, fontStyle: FontStyle.italic),
        'doctag': TextStyle(color: commentColor, fontWeight: FontWeight.w500),
        'meta': TextStyle(color: kw),
        'attr': TextStyle(color: fnColor),
        'attribute': TextStyle(color: fnColor),
        'variable': TextStyle(color: colors.textPrimary),
        'tag': TextStyle(color: kw),
        'name': TextStyle(color: kw),
        'section': TextStyle(color: fnColor, fontWeight: FontWeight.w600),
        'addition': TextStyle(color: colors.statusOk),
        'deletion': TextStyle(color: colors.statusDanger),
        'punctuation': TextStyle(color: colors.textSecondary),
        'operator': TextStyle(color: colors.textSecondary),
      };
    },
  );

  /// Builds a [CodeHighlightTheme] for `re_editor`, or `null` when no grammar
  /// matches [languageHint] (avoiding an empty language map in `re_editor`'s
  /// highlight isolate).
  static CodeHighlightTheme? editorTheme({
    required PolyglotColors colors,
    required bool isDark,
    String? languageHint,
  }) {
    final langId = resolveLanguageId(languageHint);
    final mode = langId != null ? builtinAllLanguages[langId] : null;
    if (langId == null || mode == null) return null;
    return CodeHighlightTheme(
      languages: <String, CodeHighlightThemeMode>{
        langId: CodeHighlightThemeMode(mode: mode),
      },
      theme: themeMap(colors, isDark: isDark),
    );
  }

  /// Highlights a code snippet into an Aerospace [TextSpan] for Markdown code
  /// blocks or read-only snippets (backed by [CodeHighlightSpanCache.shared]).
  static TextSpan highlightToTextSpan({
    required String code,
    required TextStyle baseStyle,
    required PolyglotColors colors,
    required bool isDark,
    String? languageHint,
  }) {
    final langId = resolveLanguageId(languageHint);
    if (langId == null || code.isEmpty) {
      return TextSpan(text: code, style: baseStyle);
    }
    return CodeHighlightSpanCache.shared.getOrHighlight(
      code: code,
      languageId: langId,
      isDark: isDark,
      textPrimaryArgb: colors.textPrimary.toARGB32(),
      textSecondaryArgb: colors.textSecondary.toARGB32(),
      textMutedArgb: colors.textMuted.toARGB32(),
      statusOkArgb: colors.statusOk.toARGB32(),
      statusDangerArgb: colors.statusDanger.toARGB32(),
      fontSize: baseStyle.fontSize,
      height: baseStyle.height,
      compute: () {
        try {
          final result = _highlight.highlight(code: code, language: langId);
          final renderer = TextSpanRenderer(
            baseStyle,
            themeMap(colors, isDark: isDark),
          );
          result.render(renderer);
          return renderer.span ?? TextSpan(text: code, style: baseStyle);
        } catch (_) {
          return TextSpan(text: code, style: baseStyle);
        }
      },
    );
  }

  /// Capture names indexed by [diffSyntaxSpansFor] and styled in [diffTheme].
  static const List<String> diffCaptureNames = <String>[
    'keyword',
    'string',
    'comment',
    'number',
    'function',
    'type',
  ];

  /// Builds an Aerospace [DiffThemeData] for `diff_view`.
  static DiffThemeData diffTheme({
    required PolyglotColors colors,
    required bool isDark,
    double fontSize = 11.5,
  }) {
    final base = isDark ? DiffThemeData.dark() : DiffThemeData.light();
    final kw = isDark ? const Color(0xFFE87A4E) : const Color(0xFFB84B21);
    final str = isDark ? const Color(0xFF7FD1A7) : const Color(0xFF1F7A4D);
    final numColor = isDark ? const Color(0xFFE5B567) : const Color(0xFF9A5B13);
    final fnColor = isDark ? const Color(0xFF8AB4F8) : const Color(0xFF235CA8);
    final typeColor = isDark
        ? const Color(0xFF7CC8D9)
        : const Color(0xFF196E82);

    return DiffThemeData(
      brightness: isDark ? Brightness.dark : Brightness.light,
      background: colors.bgCanvas,
      text: colors.textPrimary,
      gutterBackground: colors.bgSubtle,
      gutterText: colors.textMuted.withValues(alpha: 0.72),
      gutterTextChanged: colors.textSecondary,
      insertedLine: colors.statusOk.withValues(alpha: isDark ? 0.14 : 0.11),
      insertedWord: colors.statusOk.withValues(alpha: isDark ? 0.30 : 0.24),
      deletedLine: colors.statusDanger.withValues(alpha: isDark ? 0.15 : 0.11),
      deletedWord: colors.statusDanger.withValues(alpha: isDark ? 0.30 : 0.24),
      modifiedLine: colors.accentSecondary.withValues(
        alpha: isDark ? 0.12 : 0.10,
      ),
      modifiedWord: colors.accentSecondary.withValues(
        alpha: isDark ? 0.28 : 0.22,
      ),
      ribbonInserted: colors.statusOk.withValues(alpha: isDark ? 0.26 : 0.22),
      ribbonDeleted: colors.statusDanger.withValues(alpha: isDark ? 0.26 : 0.22),
      ribbonModified: colors.accentSecondary.withValues(
        alpha: isDark ? 0.24 : 0.20,
      ),
      dividerBackground: colors.bgSubtle,
      selection: colors.accentPrimary.withValues(alpha: isDark ? 0.28 : 0.22),
      selectionOverCap: base.selectionOverCap,
      foldPlaceholderBackground: colors.bgSubtle,
      foldPlaceholderText: colors.textMuted,
      loadingBar: colors.accentPrimary,
      hoverAffordance: colors.bgHover,
      unifiedDeletedLine: colors.statusDanger.withValues(
        alpha: isDark ? 0.15 : 0.11,
      ),
      unifiedDeletedWord: colors.statusDanger.withValues(
        alpha: isDark ? 0.30 : 0.24,
      ),
      textSelection: colors.accentPrimary.withValues(
        alpha: isDark ? 0.32 : 0.24,
      ),
      fontFamily: 'JetBrainsMono',
      fontFamilyFallback: const ['Consolas', 'Menlo', 'monospace'],
      fontSize: fontSize,
      lineHeightFactor: 1.48,
      dividerWidth: 20,
      syntax: <String, SyntaxStyle>{
        'keyword': SyntaxStyle(kw, bold: true),
        'string': SyntaxStyle(str),
        'comment': SyntaxStyle(colors.textMuted, italic: true),
        'number': SyntaxStyle(numColor),
        'function': SyntaxStyle(fnColor),
        'type': SyntaxStyle(typeColor),
      },
    );
  }

  // Sentinel colors encoding capture indices 0..5 for [diffSyntaxSpansFor].
  static const Map<String, TextStyle> _diffCaptureSentinelStyles =
      <String, TextStyle>{
        'keyword': TextStyle(color: Color(0xFF000001)),
        'meta': TextStyle(color: Color(0xFF000001)),
        'tag': TextStyle(color: Color(0xFF000001)),
        'name': TextStyle(color: Color(0xFF000001)),
        'string': TextStyle(color: Color(0xFF000002)),
        'regexp': TextStyle(color: Color(0xFF000002)),
        'comment': TextStyle(color: Color(0xFF000003)),
        'doctag': TextStyle(color: Color(0xFF000003)),
        'number': TextStyle(color: Color(0xFF000004)),
        'literal': TextStyle(color: Color(0xFF000004)),
        'symbol': TextStyle(color: Color(0xFF000004)),
        'title': TextStyle(color: Color(0xFF000005)),
        'title.function': TextStyle(color: Color(0xFF000005)),
        'attr': TextStyle(color: Color(0xFF000005)),
        'attribute': TextStyle(color: Color(0xFF000005)),
        'type': TextStyle(color: Color(0xFF000006)),
        'class': TextStyle(color: Color(0xFF000006)),
        'built_in': TextStyle(color: Color(0xFF000006)),
        'title.class': TextStyle(color: Color(0xFF000006)),
      };

  /// Creates a per-line [SyntaxSpans] callback for `diff_view`'s
  /// `TextDiff.compute` backed by `re_highlight` with a bounded per-session
  /// line cache so identical/repeated lines highlight once.
  static SyntaxSpans? diffSyntaxSpansFor(String? pathOrLang) {
    final langId = resolveLanguageId(pathOrLang);
    if (langId == null) return null;

    final lineCache = LruCache<String, ({Uint32List? spans})>(maxEntries: 2048);

    return (PaneSide _, String line) {
      if (line.trim().isEmpty || line.length > 800) return null;
      final cached = lineCache.get(line);
      if (cached != null) return cached.spans;
      Uint32List? computed;
      try {
        final result = _highlight.highlight(code: line, language: langId);
        final renderer = TextSpanRenderer(
          const TextStyle(color: Color(0xFF000000)),
          _diffCaptureSentinelStyles,
        );
        result.render(renderer);
        final root = renderer.span;
        if (root != null) {
          final packed = <int>[];
          var offset = 0;

          void walk(InlineSpan span, int inheritedCapture) {
            if (span is! TextSpan) return;
            final colorInt = span.style?.color?.toARGB32() ?? 0;
            final capture = (colorInt >= 0xFF000001 && colorInt <= 0xFF000006)
                ? (colorInt - 0xFF000001)
                : inheritedCapture;
            final text = span.text;
            if (text != null && text.isNotEmpty) {
              if (capture >= 0) {
                packed.add(offset);
                packed.add(text.length);
                packed.add(capture);
              }
              offset += text.length;
            }
            final children = span.children;
            if (children != null) {
              for (final child in children) {
                walk(child, capture);
              }
            }
          }

          walk(root, -1);
          if (packed.isNotEmpty) {
            computed = Uint32List.fromList(packed);
          }
        }
      } catch (_) {
        computed = null;
      }
      lineCache.put(line, (spans: computed));
      return computed;
    };
  }
}
