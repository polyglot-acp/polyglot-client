import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mermaid_flutter/mermaid_flutter.dart';

import '../design/polyglot_icons.dart';
import '../design/polyglot_theme.dart';
import '../design/primitives.dart';
import 'markdown_code_card.dart';

/// Pure-Dart Mermaid & process-graph card powered by `mermaid_flutter`
/// (28 diagram types, zero WebView), with `Diagram | Source` toggle, copy,
/// and graceful fallback during incomplete streaming chunks.
final class MarkdownMermaidCard extends StatefulWidget {
  const MarkdownMermaidCard({
    super.key,
    required this.source,
    this.isStreaming = false,
  });

  final String source;
  final bool isStreaming;

  /// Whether a Markdown code-fence language label should route to Mermaid.
  static bool handlesFenceLanguage(String rawLang) {
    final lang = rawLang.trim().toLowerCase();
    return lang == 'mermaid' || lang == 'mmd';
  }

  @override
  State<MarkdownMermaidCard> createState() => _MarkdownMermaidCardState();
}

final class _MarkdownMermaidCardState extends State<MarkdownMermaidCard> {
  static final MermaidTheme _darkMermaidTheme = MermaidTheme.darkTheme.copyWith(
    fontFamily: PolyglotTypography.packagedUiFamily,
    fontSize: 12.5,
  );
  static final MermaidTheme _lightMermaidTheme = MermaidTheme.defaultTheme
      .copyWith(fontFamily: PolyglotTypography.packagedUiFamily, fontSize: 12.5);

  bool _showSource = false;
  bool _copied = false;
  RenderScene? _lastGoodScene;
  MermaidTheme? _lastGoodTheme;
  String? _lastValidSource;

  Future<void> _copySource() async {
    await Clipboard.setData(ClipboardData(text: widget.source));
    if (!mounted) return;
    setState(() => _copied = true);
    await Future<void>.delayed(const Duration(milliseconds: 1400));
    if (mounted) setState(() => _copied = false);
  }

  Widget _streamingPlaceholder(PolyglotColors colors) => ConstrainedBox(
    constraints: const BoxConstraints(maxWidth: 640),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(PolyglotIcons.spark, size: 13, color: colors.textMuted),
        const SizedBox(width: 7),
        Text(
          'Streaming Mermaid diagram…',
          style: PolyglotTypography.uiLabel(colors.textMuted, size: 11.5),
        ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    if (_showSource) {
      return MarkdownCodeCard(
        language: 'mermaid',
        code: widget.source,
        trailingActions: [
          PolyglotChip(
            onTap: () => setState(() => _showSource = false),
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            borderRadius: 6,
            backgroundColor: colors.bgAccentSubtle,
            child: Text(
              'Diagram',
              style: PolyglotTypography.uiLabel(colors.accentPrimary, size: 11),
            ),
          ),
        ],
      );
    }

    final mermaidTheme = context.isDark
        ? _darkMermaidTheme
        : _lightMermaidTheme;

    return Container(
      margin: const EdgeInsets.symmetric(vertical: 4),
      decoration: BoxDecoration(
        color: colors.bgSubtle,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: colors.borderSubtle),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 7, 10, 7),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    'MERMAID DIAGRAM',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: PolyglotTypography.monoBadge(
                      colors.textMuted,
                      size: 10.5,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                PolyglotChip(
                  onTap: () => setState(() => _showSource = true),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 3,
                  ),
                  borderRadius: 6,
                  backgroundColor: colors.bgHover,
                  child: Text(
                    'Source',
                    style: PolyglotTypography.uiLabel(
                      colors.textSecondary,
                      size: 11,
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                PolyglotChip(
                  onTap: _copySource,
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
                        color: _copied ? colors.statusOk : colors.textSecondary,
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
              ],
            ),
          ),
          Divider(height: 1, thickness: 1, color: colors.borderSubtle),
          Padding(
            padding: const EdgeInsets.all(14),
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: MermaidDiagram(
                source: widget.source,
                theme: mermaidTheme,
                keepLastGoodSceneOnError: false,
                onSceneChanged: (scene) {
                  _lastGoodScene = scene;
                  _lastGoodTheme = mermaidTheme;
                  _lastValidSource = widget.source;
                },
                errorBuilder: (ctx, error) {
                  if (widget.isStreaming) {
                    final cachedScene = _lastGoodScene;
                    if (cachedScene != null && _lastGoodTheme == mermaidTheme) {
                      return SizedBox(
                        width: cachedScene.size.width,
                        height: cachedScene.size.height,
                        child: CustomPaint(
                          painter: ScenePainter(cachedScene),
                          size: Size(
                            cachedScene.size.width,
                            cachedScene.size.height,
                          ),
                        ),
                      );
                    }
                    final lastValid = _lastValidSource;
                    if (lastValid != null) {
                      return MermaidDiagram(
                        key: const ValueKey<String>('mermaid-last-valid'),
                        source: lastValid,
                        theme: mermaidTheme,
                        keepLastGoodSceneOnError: false,
                        onSceneChanged: (scene) {
                          _lastGoodScene = scene;
                          _lastGoodTheme = mermaidTheme;
                        },
                        errorBuilder: (ctx, _) => _streamingPlaceholder(colors),
                      );
                    }
                    return _streamingPlaceholder(colors);
                  }
                  return ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 640),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          'Diagram syntax preview unavailable — switch to Source to inspect.',
                          style: PolyglotTypography.uiLabel(
                            colors.textMuted,
                            size: 11.5,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          widget.source,
                          style: PolyglotTypography.mono(
                            colors.textSecondary,
                            size: 11.5,
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
          ),
        ],
      ),
    );
  }
}
