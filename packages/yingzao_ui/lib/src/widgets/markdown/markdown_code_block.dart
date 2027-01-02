import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:re_highlight/languages/bash.dart';
import 'package:re_highlight/languages/cpp.dart';
import 'package:re_highlight/languages/css.dart';
import 'package:re_highlight/languages/dart.dart';
import 'package:re_highlight/languages/diff.dart';
import 'package:re_highlight/languages/go.dart';
import 'package:re_highlight/languages/javascript.dart';
import 'package:re_highlight/languages/json.dart';
import 'package:re_highlight/languages/markdown.dart';
import 'package:re_highlight/languages/powershell.dart';
import 'package:re_highlight/languages/python.dart';
import 'package:re_highlight/languages/rust.dart';
import 'package:re_highlight/languages/sql.dart';
import 'package:re_highlight/languages/typescript.dart';
import 'package:re_highlight/languages/xml.dart';
import 'package:re_highlight/languages/yaml.dart';
import 'package:re_highlight/re_highlight.dart';
import 'package:re_highlight/styles/atom-one-dark.dart';
import 'package:re_highlight/styles/atom-one-light.dart';

import '../theme/yingzao_theme.dart';

final Highlight _kHighlighter = _createHighlighter();

Highlight _createHighlighter() {
  final h = Highlight();
  h.registerLanguages(<String, Mode>{
    'dart': langDart,
    'rust': langRust,
    'rs': langRust,
    'python': langPython,
    'py': langPython,
    'typescript': langTypescript,
    'ts': langTypescript,
    'javascript': langJavascript,
    'js': langJavascript,
    'json': langJson,
    'yaml': langYaml,
    'yml': langYaml,
    'bash': langBash,
    'sh': langBash,
    'shell': langBash,
    'powershell': langPowershell,
    'ps1': langPowershell,
    'pwsh': langPowershell,
    'sql': langSql,
    'go': langGo,
    'cpp': langCpp,
    'c': langCpp,
    'xml': langXml,
    'html': langXml,
    'css': langCss,
    'diff': langDiff,
    'markdown': langMarkdown,
    'md': langMarkdown,
  });
  return h;
}

Map<String, TextStyle> _uprightSyntaxTheme(Map<String, TextStyle> raw) {
  final cleaned = <String, TextStyle>{};
  for (final entry in raw.entries) {
    if (entry.key == 'root') continue;
    cleaned[entry.key] = entry.value.copyWith(fontStyle: FontStyle.normal);
  }
  return cleaned;
}

final Map<String, TextStyle> _kDarkSyntaxTheme =
    _uprightSyntaxTheme(atomOneDarkTheme);
final Map<String, TextStyle> _kLightSyntaxTheme =
    _uprightSyntaxTheme(atomOneLightTheme);

/// Fenced code block with safe `re_highlight` coloring, header strip, and
/// one-click copy (`T01`, `T09`).
///
/// Unknown languages (including `mermaid` and `text`) bypass `re_highlight`
/// completely via `getLanguage()` check so `re_highlight 0.0.3` can never raise
/// an `AssertionError` or waste CPU on auto-detection.
class MarkdownCodeBlock extends StatefulWidget {
  const MarkdownCodeBlock({
    super.key,
    required this.code,
    this.language,
  });

  final String code;
  final String? language;

  @override
  State<MarkdownCodeBlock> createState() => _MarkdownCodeBlockState();
}

class _MarkdownCodeBlockState extends State<MarkdownCodeBlock> {
  bool _copied = false;
  TextSpan? _cachedSpan;
  String? _cachedCode;
  String? _cachedLang;
  bool? _cachedIsDark;
  Color? _cachedTextPrimary;

  void _copyCode() {
    Clipboard.setData(ClipboardData(text: widget.code));
    setState(() => _copied = true);
    Future<void>.delayed(const Duration(seconds: 2), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  TextSpan _getHighlightedSpan(YingzaoPalette palette) {
    final rawLang = widget.language?.trim().toLowerCase() ?? '';
    if (_cachedSpan != null &&
        _cachedCode == widget.code &&
        _cachedLang == rawLang &&
        _cachedIsDark == palette.isDark &&
        _cachedTextPrimary == palette.textPrimary) {
      return _cachedSpan!;
    }

    final baseStyle = palette.monoStyle(
      fontSize: 12.5,
      color: palette.textPrimary,
      height: 1.52,
    );

    TextSpan built;
    if (rawLang.isEmpty || _kHighlighter.getLanguage(rawLang) == null) {
      built = TextSpan(text: widget.code, style: baseStyle);
    } else {
      try {
        final result = _kHighlighter.highlight(
          code: widget.code,
          language: rawLang,
        );
        final renderer = TextSpanRenderer(
          baseStyle,
          palette.isDark ? _kDarkSyntaxTheme : _kLightSyntaxTheme,
        );
        result.render(renderer);
        built = renderer.span ?? TextSpan(text: widget.code, style: baseStyle);
      } catch (_) {
        built = TextSpan(text: widget.code, style: baseStyle);
      }
    }

    _cachedSpan = built;
    _cachedCode = widget.code;
    _cachedLang = rawLang;
    _cachedIsDark = palette.isDark;
    _cachedTextPrimary = palette.textPrimary;
    return built;
  }

  @override
  Widget build(BuildContext context) {
    final palette = YingzaoPalette.of(context);
    final langLabel = (widget.language ?? '').trim();

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Container(
        width: double.infinity,
        decoration: BoxDecoration(
          color: palette.codeBg,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: palette.hairline),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Container(
              height: 32,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              decoration: BoxDecoration(
                color: palette.codeHeaderBg,
                borderRadius: const BorderRadius.vertical(
                  top: Radius.circular(7),
                ),
                border: Border(bottom: BorderSide(color: palette.hairline)),
              ),
              child: Row(
                children: <Widget>[
                  Text(
                    langLabel.isEmpty ? 'plain' : langLabel,
                    style: palette.monoStyle(
                      fontSize: 11,
                      color: palette.textMuted,
                    ),
                  ),
                  const Spacer(),
                  InkWell(
                    onTap: _copyCode,
                    borderRadius: BorderRadius.circular(4),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 3,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          Icon(
                            _copied ? Icons.check_rounded : Icons.copy_rounded,
                            size: 12.5,
                            color: _copied ? palette.ok : palette.textMuted,
                          ),
                          const SizedBox(width: 4),
                          Text(
                            _copied ? 'Copied' : 'Copy',
                            style: palette.monoStyle(
                              fontSize: 11,
                              color: _copied ? palette.ok : palette.textMuted,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              child: Text.rich(
                _getHighlightedSpan(palette),
                // Uniform monospace line height strictly inside code blocks only.
                strutStyle: const StrutStyle(
                  fontFamily: kMonoFont,
                  fontSize: 12.5,
                  height: 1.52,
                  forceStrutHeight: true,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
