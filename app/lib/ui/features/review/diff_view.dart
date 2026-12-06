import 'dart:math' as math;

import 'package:diff_view/diff_view.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../design/file_icon_theme.dart';
import '../../design/polyglot_icons.dart';
import '../../design/polyglot_theme.dart';
import '../../design/primitives.dart';
import '../preview/code_highlight_bridge.dart';

/// Minimum logical width required to render two-pane side-by-side Split diff.
const double kPolyglotDiffSplitMinWidth = 520.0;

/// Layout presentation mode for full-viewport [PolyglotDiffView].
enum PolyglotDiffDisplayMode {
  /// Single-column unified diff with both old and new line numbers.
  unified,

  /// Two-pane JetBrains-style side-by-side diff with curved ribbons.
  split,
}

/// Aerospace diff viewer powered by `diff_view 0.4.0` (Myers diff, word-level
/// intraline highlights, unchanged-region folding, and shared `re_highlight`
/// syntax colors).
///
/// - Full viewport (`expandViewport: true`):
///   - `wordWrap == true` (default): wrapped Unified & Split renderer backed by
///     `_computedDiff` + `DiffViewController` folds and `SelectionArea` so long
///     lines never clip silently.
///   - `wordWrap == false`: JetBrains-style `UnifiedDiff` / `SideBySideDiff`
///     with an interactive bottom horizontal scrollbar and `Shift + MouseWheel`
///     horizontal scrolling.
/// - Compact inline cards (`expandViewport: false`, e.g. Approval Bar & Tool
///   Rows): wrapped bounded-height preview using the same Myers diff and shared
///   syntax + intraline highlight engine.
final class PolyglotDiffView extends StatefulWidget {
  const PolyglotDiffView({
    super.key,
    required this.displayPath,
    required this.newText,
    this.oldText,
    this.maxLines,
    this.showHeader = true,
    this.showFileName = true,
    this.borderless = true,
    this.expandViewport = false,
    this.initialSplitView = false,
    this.mode,
    this.onModeChanged,
    this.showLayoutToggle = true,
    this.wordWrap,
    this.onWordWrapChanged,
    this.showWrapToggle = true,
    this.backgroundColor,
    this.onViewFullDiff,
  });

  final String displayPath;
  final String? oldText;
  final String newText;
  final int? maxLines;
  final bool showHeader;

  /// Whether to render the file icon & path in the header. Set to `false` when
  /// embedded inside a parent container (like `FilePreviewPane`) that already
  /// displays the filename above.
  final bool showFileName;

  final bool borderless;
  final bool expandViewport;
  final bool initialSplitView;

  /// Optional controlled display mode (used when a parent such as `ReviewTab`
  /// renders its own `Unified | Split` toggle while `showHeader` is `false`).
  /// When `null`, [PolyglotDiffView] manages its own toggle state initialized
  /// from [initialSplitView].
  final PolyglotDiffDisplayMode? mode;

  /// Optional callback fired when the header's `Unified | Split` toggle changes.
  final ValueChanged<PolyglotDiffDisplayMode>? onModeChanged;

  final bool showLayoutToggle;

  /// Optional controlled line-wrap toggle. When `null`, [PolyglotDiffView]
  /// manages internal state defaulting to `true` so long lines never silently
  /// clip at the right edge.
  final bool? wordWrap;

  /// Optional callback fired when the header's word-wrap toggle changes.
  final ValueChanged<bool>? onWordWrapChanged;

  /// Whether to display the word-wrap toggle in full-viewport header chrome.
  final bool showWrapToggle;

  final Color? backgroundColor;
  final VoidCallback? onViewFullDiff;

  @override
  State<PolyglotDiffView> createState() => _PolyglotDiffViewState();
}

final class _PolyglotDiffViewState extends State<PolyglotDiffView> {
  late PolyglotDiffDisplayMode _internalMode;
  bool _internalWordWrap = true;
  bool _copied = false;
  DiffViewController? _controller;
  late TextDiff _computedDiff;
  int _addedCount = 0;
  int _removedCount = 0;
  (bool, int, int)? _diffThemeKey;
  DiffThemeData? _diffTheme;
  double? _lastDevicePixelRatio;
  bool _controllerInitialized = false;

  PolyglotDiffDisplayMode get _effectiveMode => widget.mode ?? _internalMode;
  bool get _effectiveWordWrap => widget.wordWrap ?? _internalWordWrap;

  void _setMode(PolyglotDiffDisplayMode next) {
    if (widget.mode == null && _internalMode != next) {
      setState(() => _internalMode = next);
    }
    widget.onModeChanged?.call(next);
  }

  void _setWordWrap(bool next) {
    if (widget.wordWrap == null && _internalWordWrap != next) {
      setState(() => _internalWordWrap = next);
    }
    widget.onWordWrapChanged?.call(next);
  }

  DiffThemeData _resolveDiffTheme(BuildContext context) {
    final colors = context.colors;
    final isDark = context.isDark;
    final key = (
      isDark,
      colors.bgCanvas.toARGB32(),
      colors.accentPrimary.toARGB32(),
    );
    final cached = _diffTheme;
    if (cached != null && _diffThemeKey == key) {
      return cached;
    }
    final next = PolyglotCodeHighlight.diffTheme(
      colors: colors,
      isDark: isDark,
    );
    _diffThemeKey = key;
    _diffTheme = next;
    return next;
  }

  @override
  void initState() {
    super.initState();
    _internalMode = widget.initialSplitView
        ? PolyglotDiffDisplayMode.split
        : PolyglotDiffDisplayMode.unified;
    _recomputeDiff();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final theme = _resolveDiffTheme(context);
    final dpr = MediaQuery.devicePixelRatioOf(context);
    if (!_controllerInitialized) {
      _lastDevicePixelRatio = dpr;
      _rebuildController(theme: theme, devicePixelRatio: dpr);
      _controllerInitialized = true;
    } else if (!identical(_controller?.resources.theme, theme) ||
        _lastDevicePixelRatio != dpr) {
      _lastDevicePixelRatio = dpr;
      _controller?.configure(theme: theme, devicePixelRatio: dpr);
    }
  }

  @override
  void didUpdateWidget(covariant PolyglotDiffView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.oldText != widget.oldText ||
        oldWidget.newText != widget.newText ||
        oldWidget.displayPath != widget.displayPath) {
      _recomputeDiff();
      final theme = _resolveDiffTheme(context);
      final dpr = MediaQuery.devicePixelRatioOf(context);
      _lastDevicePixelRatio = dpr;
      _rebuildController(theme: theme, devicePixelRatio: dpr);
    } else if (oldWidget.expandViewport != widget.expandViewport) {
      _controller?.textSelectionEnabled = widget.expandViewport;
    }
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  void _recomputeDiff() {
    final syntax = PolyglotCodeHighlight.diffSyntaxSpansFor(widget.displayPath);
    _computedDiff = TextDiff.compute(
      widget.oldText ?? '',
      widget.newText,
      path: widget.displayPath,
      syntax: syntax,
    );
    var added = 0;
    var removed = 0;
    for (final block in _computedDiff.document.blocks) {
      added += block.neu.end - block.neu.start;
      removed += block.old.end - block.old.start;
    }
    _addedCount = added;
    _removedCount = removed;
  }

  void _rebuildController({
    required DiffThemeData theme,
    required double devicePixelRatio,
  }) {
    _controller?.dispose();
    _controller = DiffViewController(
      document: _computedDiff.document,
      lines: _computedDiff.lines,
      theme: theme,
      captureNames: PolyglotCodeHighlight.diffCaptureNames,
      foldContext: 3,
      devicePixelRatio: devicePixelRatio,
      textSelectionEnabled: widget.expandViewport,
    );
  }

  Future<void> _copyNewText() async {
    await Clipboard.setData(ClipboardData(text: widget.newText));
    if (!mounted) return;
    setState(() => _copied = true);
    await Future<void>.delayed(const Duration(milliseconds: 1400));
    if (mounted) setState(() => _copied = false);
  }

  Widget _buildHeader(
    BuildContext context, {
    required PolyglotColors colors,
    required double maxWidth,
    required bool canSplit,
    required PolyglotDiffDisplayMode effectiveMode,
    required bool effectiveWrap,
  }) {
    final stats = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (_addedCount > 0)
          Text(
            '+$_addedCount',
            style: PolyglotTypography.monoBadge(colors.statusOk, size: 10.5),
          ),
        if (_addedCount > 0 && _removedCount > 0) const SizedBox(width: 5),
        if (_removedCount > 0)
          Text(
            '-$_removedCount',
            style: PolyglotTypography.monoBadge(
              colors.statusDanger,
              size: 10.5,
            ),
          ),
      ],
    );

    final showWrap = widget.expandViewport && widget.showWrapToggle;
    final showLayout = widget.expandViewport && widget.showLayoutToggle;

    final actionControls = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (showWrap)
          PolyglotDiffWrapToggle(
            wordWrap: effectiveWrap,
            onChanged: _setWordWrap,
          ),
        if (showWrap && showLayout) const SizedBox(width: 6),
        if (showLayout)
          PolyglotDiffModeToggle(
            mode: effectiveMode,
            canSplit: canSplit,
            onChanged: _setMode,
          ),
        if (widget.onViewFullDiff != null) ...[
          if (showWrap || showLayout) const SizedBox(width: 6),
          PolyglotChip(
            onTap: widget.onViewFullDiff,
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
            borderRadius: 5,
            backgroundColor: colors.bgHover,
            child: Text(
              'Review',
              style: PolyglotTypography.uiLabel(
                colors.accentPrimary,
                size: 10.5,
              ),
            ),
          ),
        ] else ...[
          const SizedBox(width: 6),
          PolyglotIconButton(
            icon: _copied ? PolyglotIcons.check : PolyglotIcons.copy,
            tooltip: _copied ? 'Copied' : 'Copy new content',
            size: 13,
            padding: const EdgeInsets.all(4.5),
            color: _copied ? colors.statusOk : null,
            onPressed: _copyNewText,
          ),
        ],
      ],
    );

    if (!widget.showFileName) {
      return Container(
        color: colors.bgSubtle,
        padding: const EdgeInsets.fromLTRB(12, 5, 10, 5),
        child: SizedBox(
          width: maxWidth,
          child: Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            runSpacing: 4,
            children: [stats, actionControls],
          ),
        ),
      );
    }

    final stackedControls = widget.expandViewport && maxWidth < 400;
    if (stackedControls) {
      return Container(
        color: colors.bgSubtle,
        padding: const EdgeInsets.fromLTRB(10, 6, 8, 6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                PolyglotFileIcon(filePath: widget.displayPath, size: 13.5),
                const SizedBox(width: 7),
                Expanded(
                  child: Text(
                    widget.displayPath,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: PolyglotTypography.monoBadge(
                      colors.textPrimary,
                      size: 11,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                stats,
              ],
            ),
            const SizedBox(height: 5),
            Align(alignment: Alignment.centerRight, child: actionControls),
          ],
        ),
      );
    }

    return Container(
      color: colors.bgSubtle,
      padding: const EdgeInsets.fromLTRB(10, 6, 8, 6),
      child: Row(
        children: [
          PolyglotFileIcon(filePath: widget.displayPath, size: 13.5),
          const SizedBox(width: 7),
          Expanded(
            child: Text(
              widget.displayPath,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: PolyglotTypography.monoBadge(colors.textPrimary, size: 11),
            ),
          ),
          const SizedBox(width: 8),
          stats,
          const SizedBox(width: 8),
          actionControls,
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final theme = _resolveDiffTheme(context);
    final controller = _controller;
    final hasChanges = _computedDiff.document.blocks.isNotEmpty;

    return Container(
      decoration: BoxDecoration(
        color: widget.backgroundColor ?? colors.bgCanvas,
        borderRadius: BorderRadius.circular(9),
        border: widget.borderless
            ? null
            : Border.all(color: colors.borderSubtle.withValues(alpha: 0.6)),
      ),
      clipBehavior: Clip.antiAlias,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final canSplit = constraints.maxWidth >= kPolyglotDiffSplitMinWidth;
          final effectiveMode = _effectiveMode;
          final effectiveWrap = _effectiveWordWrap;
          final useSplit =
              canSplit && effectiveMode == PolyglotDiffDisplayMode.split;

          return Column(
            mainAxisSize: widget.expandViewport
                ? MainAxisSize.max
                : MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (widget.showHeader) ...[
                _buildHeader(
                  context,
                  colors: colors,
                  maxWidth: constraints.maxWidth,
                  canSplit: canSplit,
                  effectiveMode: effectiveMode,
                  effectiveWrap: effectiveWrap,
                ),
                Divider(
                  height: 1,
                  thickness: 1,
                  color: colors.borderSubtle.withValues(alpha: 0.35),
                ),
              ],
              if (!hasChanges)
                Padding(
                  padding: const EdgeInsets.all(14),
                  child: Text(
                    'No textual line changes.',
                    style: PolyglotTypography.mono(
                      colors.textMuted,
                      size: 11.5,
                    ),
                  ),
                )
              else if (widget.expandViewport && controller != null)
                Expanded(
                  child: effectiveWrap
                      ? _WrappedDiffView(
                          document: _computedDiff.document,
                          lines: _computedDiff.lines,
                          controller: controller,
                          theme: theme,
                          useSplit: useSplit,
                          selectable: widget.expandViewport,
                        )
                      : _UnwrappedDiffSurface(
                          controller: controller,
                          theme: theme,
                          useSplit: useSplit,
                          viewportWidth: constraints.maxWidth,
                        ),
                )
              else if (controller != null)
                _CompactInlineDiffBody(
                  controller: controller,
                  lines: _computedDiff.lines,
                  theme: theme,
                  maxLines: widget.maxLines,
                  onViewFullDiff: widget.onViewFullDiff,
                ),
            ],
          );
        },
      ),
    );
  }
}

/// Reusable word-wrap icon button paired with [PolyglotDiffModeToggle].
final class PolyglotDiffWrapToggle extends StatelessWidget {
  const PolyglotDiffWrapToggle({
    super.key,
    required this.wordWrap,
    required this.onChanged,
  });

  final bool wordWrap;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) => PolyglotIconButton(
    icon: PolyglotIcons.wrapText,
    tooltip: wordWrap ? 'Disable line wrap' : 'Wrap long lines',
    active: wordWrap,
    size: 13.5,
    padding: const EdgeInsets.all(4.5),
    onPressed: () => onChanged(!wordWrap),
  );
}

// ---------------------------------------------------------------------------
// Shared wrapped diff entry models & syntax/intraline span builder
// ---------------------------------------------------------------------------

sealed class _WrappedRowEntry {
  const _WrappedRowEntry();
}

final class _WrappedUnifiedRow extends _WrappedRowEntry {
  const _WrappedUnifiedRow(this.row);
  final int row;
}

final class _WrappedSplitRow extends _WrappedRowEntry {
  const _WrappedSplitRow({
    required this.oldLine,
    required this.newLine,
    required this.blockKind,
  });

  final int? oldLine;
  final int? newLine;
  final BlockKind? blockKind;
}

final class _WrappedFoldRow extends _WrappedRowEntry {
  const _WrappedFoldRow({required this.region, required this.hiddenCount});

  final int region;
  final int hiddenCount;
}

List<_WrappedRowEntry> _buildWrappedUnifiedEntries(
  DiffViewController controller,
) {
  final unifiedRows = controller.unifiedRows;
  final hiddenSpans = controller.unifiedGeometry.hiddenSpans;
  final entries = <_WrappedRowEntry>[];
  var hiddenIdx = 0;
  var row = 0;

  while (row < unifiedRows.rowCount) {
    while (hiddenIdx < hiddenSpans.length &&
        hiddenSpans[hiddenIdx].end <= row) {
      hiddenIdx++;
    }
    if (hiddenIdx < hiddenSpans.length && hiddenSpans[hiddenIdx].start == row) {
      final span = hiddenSpans[hiddenIdx];
      final region = controller.unifiedFoldRegionAtSlot(span.start);
      entries.add(_WrappedFoldRow(region: region, hiddenCount: span.length));
      row = span.end;
      hiddenIdx++;
      continue;
    }
    entries.add(_WrappedUnifiedRow(row));
    row++;
  }
  return entries;
}

List<_WrappedRowEntry> _buildWrappedSplitEntries(
  DiffDocument document,
  FoldModel folds,
) {
  final entries = <_WrappedRowEntry>[];

  void emitContextRange(int oldStart, int oldEnd, int newStart, int newEnd) {
    final oldLen = oldEnd - oldStart;
    final newLen = newEnd - newStart;
    final count = math.max(oldLen, newLen);
    for (var i = 0; i < count; i++) {
      entries.add(
        _WrappedSplitRow(
          oldLine: i < oldLen ? oldStart + i : null,
          newLine: i < newLen ? newStart + i : null,
          blockKind: null,
        ),
      );
    }
  }

  void emitGap(int oldStart, int oldEnd, int newStart, int newEnd) {
    if (oldStart >= oldEnd && newStart >= newEnd) return;
    var region = -1;
    if (oldStart < oldEnd) {
      region = folds.regionAt(PaneSide.old, oldStart);
    }
    if (region < 0 && newStart < newEnd) {
      region = folds.regionAt(PaneSide.neu, newStart);
    }
    if (region < 0) {
      emitContextRange(oldStart, oldEnd, newStart, newEnd);
      return;
    }
    final oldHidden = folds.hiddenSpan(region, PaneSide.old);
    final newHidden = folds.hiddenSpan(region, PaneSide.neu);
    if (oldHidden == null && newHidden == null) {
      emitContextRange(oldStart, oldEnd, newStart, newEnd);
      return;
    }

    final leadOldEnd = oldHidden?.start ?? oldEnd;
    final leadNewEnd = newHidden?.start ?? newEnd;
    emitContextRange(oldStart, leadOldEnd, newStart, leadNewEnd);

    final hiddenCount = math.max(
      oldHidden?.length ?? 0,
      newHidden?.length ?? 0,
    );
    if (hiddenCount > 0) {
      entries.add(_WrappedFoldRow(region: region, hiddenCount: hiddenCount));
    }

    final trailOldStart = oldHidden?.end ?? oldEnd;
    final trailNewStart = newHidden?.end ?? newEnd;
    emitContextRange(trailOldStart, oldEnd, trailNewStart, newEnd);
  }

  var oldCursor = 0;
  var newCursor = 0;
  for (final block in document.blocks) {
    emitGap(oldCursor, block.old.start, newCursor, block.neu.start);
    final oldLen = block.old.length;
    final newLen = block.neu.length;
    final rows = math.max(oldLen, newLen);
    for (var i = 0; i < rows; i++) {
      entries.add(
        _WrappedSplitRow(
          oldLine: i < oldLen ? block.old.start + i : null,
          newLine: i < newLen ? block.neu.start + i : null,
          blockKind: block.kind,
        ),
      );
    }
    oldCursor = block.old.end;
    newCursor = block.neu.end;
  }
  emitGap(oldCursor, document.oldLineCount, newCursor, document.newLineCount);
  return entries;
}

bool _isBetweenSurrogates(String text, int index) =>
    index > 0 &&
    index < text.length &&
    (text.codeUnitAt(index - 1) & 0xFC00) == 0xD800 &&
    (text.codeUnitAt(index) & 0xFC00) == 0xDC00;

int _snapCodePointStart(String text, int index) =>
    _isBetweenSurrogates(text, index) ? index - 1 : index;

int _snapCodePointEnd(String text, int index) =>
    _isBetweenSurrogates(text, index) ? index + 1 : index;

SyntaxStyle? _syntaxStyleForCapture(DiffThemeData theme, int captureId) {
  if (captureId < 0 ||
      captureId >= PolyglotCodeHighlight.diffCaptureNames.length) {
    return null;
  }
  return theme.syntax[PolyglotCodeHighlight.diffCaptureNames[captureId]];
}

TextStyle _codeBaseTextStyle(DiffThemeData theme) => TextStyle(
  fontFamily: theme.fontFamily,
  fontFamilyFallback: theme.fontFamilyFallback,
  fontSize: theme.fontSize,
  height: theme.lineHeightFactor,
  color: theme.text,
  fontFeatures: const [
    FontFeature.disable('liga'),
    FontFeature.disable('calt'),
  ],
);

/// Builds a syntax-colored + intraline-highlighted [TextSpan] for [line] using
/// `DiffLine.syntax` and `DiffLine.inner`.
TextSpan _buildDiffLineTextSpan({
  required DiffLine? line,
  required DiffThemeData theme,
  required TextStyle baseStyle,
  Color? wordTint,
}) {
  if (line == null || line.text.isEmpty) {
    return TextSpan(text: '', style: baseStyle);
  }
  final rawText = line.text;
  final rawLen = rawText.length;
  final (expanded, columns) = expandTabs(rawText, theme.tabSize);
  final expLen = expanded.length;

  final synRuns = <(int, int, int)>[];
  if (line.syntax.isNotEmpty) {
    syntaxRuns(rawLen, line.syntax, columns, (es, ee, cap) {
      if (ee > es && es >= 0 && ee <= expLen) {
        synRuns.add((es, ee, cap));
      }
    });
  }

  final wordRuns = <(int, int)>[];
  if (wordTint != null && line.inner.isNotEmpty) {
    final inner = line.inner;
    for (var i = 0; i + 2 < inner.length; i += 3) {
      if ((inner[i + 2] & innerChanged) == 0) continue;
      final rawStart = _snapCodePointStart(rawText, inner[i].clamp(0, rawLen));
      final rawEnd = _snapCodePointEnd(
        rawText,
        (inner[i] + inner[i + 1]).clamp(0, rawLen),
      );
      if (rawEnd <= rawStart) continue;
      final es = columns == null ? rawStart : columns[rawStart];
      final ee = columns == null ? rawEnd : columns[rawEnd];
      if (ee > es && es >= 0 && ee <= expLen) {
        if (wordRuns.isNotEmpty && es <= wordRuns.last.$2) {
          final prev = wordRuns.removeLast();
          wordRuns.add((prev.$1, math.max(prev.$2, ee)));
        } else {
          wordRuns.add((es, ee));
        }
      }
    }
  }

  if (synRuns.isEmpty && wordRuns.isEmpty) {
    return TextSpan(text: expanded, style: baseStyle);
  }

  final children = <TextSpan>[];
  var si = 0;
  var wi = 0;
  var pos = 0;

  while (pos < expLen) {
    while (si < synRuns.length && synRuns[si].$2 <= pos) {
      si++;
    }
    while (wi < wordRuns.length && wordRuns[wi].$2 <= pos) {
      wi++;
    }
    final inSyn = si < synRuns.length && synRuns[si].$1 <= pos;
    final inWord = wi < wordRuns.length && wordRuns[wi].$1 <= pos;

    var next = expLen;
    if (inSyn) {
      next = math.min(next, synRuns[si].$2);
    } else if (si < synRuns.length) {
      next = math.min(next, synRuns[si].$1);
    }
    if (inWord) {
      next = math.min(next, wordRuns[wi].$2);
    } else if (wi < wordRuns.length) {
      next = math.min(next, wordRuns[wi].$1);
    }
    if (next <= pos) next = pos + 1;

    final synStyle = inSyn ? _syntaxStyleForCapture(theme, synRuns[si].$3) : null;
    final pieceStyle = (synStyle == null && !inWord)
        ? null
        : TextStyle(
            color: synStyle?.color,
            fontWeight: (synStyle?.bold ?? false) ? FontWeight.w600 : null,
            fontStyle: (synStyle?.italic ?? false) ? FontStyle.italic : null,
            backgroundColor: inWord ? wordTint : null,
          );
    children.add(TextSpan(text: expanded.substring(pos, next), style: pieceStyle));
    pos = next;
  }

  return TextSpan(style: baseStyle, children: children);
}

// ---------------------------------------------------------------------------
// Full-viewport wrapped Unified & Split diff renderer
// ---------------------------------------------------------------------------

final class _WrappedDiffView extends StatefulWidget {
  const _WrappedDiffView({
    required this.document,
    required this.lines,
    required this.controller,
    required this.theme,
    required this.useSplit,
    required this.selectable,
  });

  final DiffDocument document;
  final DiffLineSource lines;
  final DiffViewController controller;
  final DiffThemeData theme;
  final bool useSplit;
  final bool selectable;

  @override
  State<_WrappedDiffView> createState() => _WrappedDiffViewState();
}

final class _WrappedDiffViewState extends State<_WrappedDiffView> {
  final ScrollController _scrollController = ScrollController();

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final baseStyle = _codeBaseTextStyle(widget.theme);
    final strutStyle = StrutStyle.fromTextStyle(
      baseStyle,
      forceStrutHeight: true,
    );
    final maxLineNum = math.max(
      widget.document.oldLineCount,
      widget.document.newLineCount,
    );
    final digits = math.max(2, maxLineNum.toString().length);
    final singleNumWidth = math.max(22.0, digits * 7.2 + 8.0);

    return ListenableBuilder(
      listenable: Listenable.merge([
        widget.controller.geometryChanges,
        widget.controller,
      ]),
      builder: (context, _) {
        final entries = widget.useSplit
            ? _buildWrappedSplitEntries(widget.document, widget.controller.folds)
            : _buildWrappedUnifiedEntries(widget.controller);

        final listView = ListView.builder(
          controller: _scrollController,
          padding: const EdgeInsets.symmetric(vertical: 4),
          itemCount: entries.length,
          itemBuilder: (context, index) {
            final entry = entries[index];
            return switch (entry) {
              _WrappedFoldRow(:final region, :final hiddenCount) =>
                _WrappedFoldBar(
                  hiddenCount: hiddenCount,
                  theme: widget.theme,
                  onTap: region >= 0
                      ? () => widget.controller.toggleFold(
                          region,
                          all: HardwareKeyboard.instance.isAltPressed,
                        )
                      : null,
                ),
              _WrappedUnifiedRow(:final row) => _buildUnifiedRow(
                colors: colors,
                row: row,
                numWidth: singleNumWidth,
                baseStyle: baseStyle,
                strutStyle: strutStyle,
              ),
              _WrappedSplitRow(
                :final oldLine,
                :final newLine,
                :final blockKind,
              ) =>
                _buildSplitRow(
                  colors: colors,
                  oldLine: oldLine,
                  newLine: newLine,
                  blockKind: blockKind,
                  numWidth: singleNumWidth,
                  baseStyle: baseStyle,
                  strutStyle: strutStyle,
                ),
            };
          },
        );

        return Scrollbar(
          controller: _scrollController,
          interactive: true,
          child: widget.selectable ? SelectionArea(child: listView) : listView,
        );
      },
    );
  }

  Widget _buildUnifiedRow({
    required PolyglotColors colors,
    required int row,
    required double numWidth,
    required TextStyle baseStyle,
    required StrutStyle strutStyle,
  }) {
    final unifiedRows = widget.controller.unifiedRows;
    final kind = unifiedRows.kindAt(row);
    final oldLine = unifiedRows.oldLineAt(row);
    final newLine = unifiedRows.newLineAt(row);
    final side = unifiedRows.textSideAt(row);
    final lineIdx = unifiedRows.lineAt(side, row);
    final diffLine = widget.lines.lineAt(side, lineIdx);

    final (Color? rowBg, Color? wordTint, String marker, Color markerColor) =
        switch (kind) {
          UnifiedRowKind.inserted => (
            widget.theme.insertedLine,
            widget.theme.insertedWord,
            '+',
            colors.statusOk,
          ),
          UnifiedRowKind.deleted => (
            widget.theme.unifiedDeletedLine ?? widget.theme.deletedLine,
            widget.theme.unifiedDeletedWord ?? widget.theme.deletedWord,
            '−',
            colors.statusDanger,
          ),
          UnifiedRowKind.context => (null, null, ' ', Colors.transparent),
        };

    final numStyle = PolyglotTypography.mono(
      kind == UnifiedRowKind.context
          ? widget.theme.gutterText
          : widget.theme.gutterTextChanged,
      size: widget.theme.fontSize - 0.5,
      height: widget.theme.lineHeightFactor,
    );

    final span = _buildDiffLineTextSpan(
      line: diffLine,
      theme: widget.theme,
      baseStyle: baseStyle,
      wordTint: wordTint,
    );

    return ColoredBox(
      color: rowBg ?? Colors.transparent,
      child: IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SelectionContainer.disabled(
              child: Container(
                color: rowBg != null
                    ? Color.alphaBlend(rowBg, widget.theme.gutterBackground)
                    : widget.theme.gutterBackground,
                padding: const EdgeInsets.only(left: 4, right: 6, top: 1, bottom: 1),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox(
                      width: numWidth,
                      child: Text(
                        oldLine >= 0 ? '${oldLine + 1}' : '',
                        textAlign: TextAlign.right,
                        maxLines: 1,
                        softWrap: false,
                        style: numStyle,
                      ),
                    ),
                    const SizedBox(width: 4),
                    SizedBox(
                      width: numWidth,
                      child: Text(
                        newLine >= 0 ? '${newLine + 1}' : '',
                        textAlign: TextAlign.right,
                        maxLines: 1,
                        softWrap: false,
                        style: numStyle,
                      ),
                    ),
                    const SizedBox(width: 6),
                    SizedBox(
                      width: 11,
                      child: Text(
                        marker,
                        textAlign: TextAlign.center,
                        maxLines: 1,
                        softWrap: false,
                        style: PolyglotTypography.mono(
                          markerColor,
                          size: widget.theme.fontSize,
                          weight: FontWeight.w600,
                          height: widget.theme.lineHeightFactor,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 1),
                child: Text.rich(
                  span,
                  softWrap: true,
                  strutStyle: strutStyle,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSplitRow({
    required PolyglotColors colors,
    required int? oldLine,
    required int? newLine,
    required BlockKind? blockKind,
    required double numWidth,
    required TextStyle baseStyle,
    required StrutStyle strutStyle,
  }) {
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: _buildSplitHalf(
              colors: colors,
              side: PaneSide.old,
              lineIdx: oldLine,
              blockKind: blockKind,
              numWidth: numWidth,
              baseStyle: baseStyle,
              strutStyle: strutStyle,
            ),
          ),
          Container(
            width: 1,
            color: colors.borderSubtle.withValues(alpha: 0.45),
          ),
          Expanded(
            child: _buildSplitHalf(
              colors: colors,
              side: PaneSide.neu,
              lineIdx: newLine,
              blockKind: blockKind,
              numWidth: numWidth,
              baseStyle: baseStyle,
              strutStyle: strutStyle,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSplitHalf({
    required PolyglotColors colors,
    required PaneSide side,
    required int? lineIdx,
    required BlockKind? blockKind,
    required double numWidth,
    required TextStyle baseStyle,
    required StrutStyle strutStyle,
  }) {
    if (lineIdx == null) {
      return ColoredBox(
        color: colors.bgSubtle.withValues(alpha: 0.45),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SelectionContainer.disabled(
              child: Container(
                width: numWidth + 22,
                color: widget.theme.gutterBackground.withValues(alpha: 0.8),
              ),
            ),
            const Expanded(child: SizedBox.shrink()),
          ],
        ),
      );
    }

    final diffLine = widget.lines.lineAt(side, lineIdx);
    final lineKind = diffLine?.kind ?? LineKind.unchanged;
    final (Color? rowBg, Color? wordTint, String marker, Color markerColor) =
        switch (lineKind) {
          LineKind.added => (
            widget.theme.insertedLine,
            widget.theme.insertedWord,
            '+',
            colors.statusOk,
          ),
          LineKind.deleted => (
            widget.theme.deletedLine,
            widget.theme.deletedWord,
            '−',
            colors.statusDanger,
          ),
          LineKind.modified => (
            widget.theme.modifiedLine,
            widget.theme.modifiedWord,
            '~',
            colors.accentSecondary,
          ),
          LineKind.unchanged => (null, null, ' ', Colors.transparent),
        };

    final numStyle = PolyglotTypography.mono(
      lineKind == LineKind.unchanged
          ? widget.theme.gutterText
          : widget.theme.gutterTextChanged,
      size: widget.theme.fontSize - 0.5,
      height: widget.theme.lineHeightFactor,
    );

    final span = _buildDiffLineTextSpan(
      line: diffLine,
      theme: widget.theme,
      baseStyle: baseStyle,
      wordTint: wordTint,
    );

    return ColoredBox(
      color: rowBg ?? Colors.transparent,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SelectionContainer.disabled(
            child: Container(
              width: numWidth + 22,
              color: rowBg != null
                  ? Color.alphaBlend(rowBg, widget.theme.gutterBackground)
                  : widget.theme.gutterBackground,
              padding: const EdgeInsets.only(left: 4, right: 5, top: 1, bottom: 1),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: numWidth,
                    child: Text(
                      '${lineIdx + 1}',
                      textAlign: TextAlign.right,
                      maxLines: 1,
                      softWrap: false,
                      style: numStyle,
                    ),
                  ),
                  const SizedBox(width: 4),
                  SizedBox(
                    width: 9,
                    child: Text(
                      marker,
                      textAlign: TextAlign.center,
                      maxLines: 1,
                      softWrap: false,
                      style: PolyglotTypography.mono(
                        markerColor,
                        size: widget.theme.fontSize - 0.5,
                        weight: FontWeight.w600,
                        height: widget.theme.lineHeightFactor,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1),
              child: Text.rich(
                span,
                softWrap: true,
                strutStyle: strutStyle,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

final class _WrappedFoldBar extends StatefulWidget {
  const _WrappedFoldBar({
    required this.hiddenCount,
    required this.theme,
    required this.onTap,
  });

  final int hiddenCount;
  final DiffThemeData theme;
  final VoidCallback? onTap;

  @override
  State<_WrappedFoldBar> createState() => _WrappedFoldBarState();
}

final class _WrappedFoldBarState extends State<_WrappedFoldBar> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final clickable = widget.onTap != null;
    final label =
        '⋯  ${widget.hiddenCount} unchanged ${widget.hiddenCount == 1 ? 'line' : 'lines'}';

    return SelectionContainer.disabled(
      child: MouseRegion(
        cursor: clickable ? SystemMouseCursors.click : SystemMouseCursors.basic,
        onEnter: clickable ? (_) => setState(() => _hovered = true) : null,
        onExit: clickable ? (_) => setState(() => _hovered = false) : null,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
            decoration: BoxDecoration(
              color: _hovered
                  ? colors.bgHover
                  : widget.theme.foldPlaceholderBackground,
              border: Border.symmetric(
                horizontal: BorderSide(
                  color: colors.borderSubtle.withValues(alpha: 0.3),
                ),
              ),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: PolyglotTypography.mono(
                      widget.theme.foldPlaceholderText,
                      size: widget.theme.fontSize - 0.5,
                      height: 1.3,
                    ),
                  ),
                ),
                if (clickable)
                  Icon(
                    PolyglotIcons.chevronDown,
                    size: 13,
                    color: widget.theme.foldPlaceholderText,
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Unwrapped diff_view 0.4.0 surface + Shift+MouseWheel + horizontal scrollbar
// ---------------------------------------------------------------------------

final class _UnwrappedDiffSurface extends StatelessWidget {
  const _UnwrappedDiffSurface({
    required this.controller,
    required this.theme,
    required this.useSplit,
    required this.viewportWidth,
  });

  final DiffViewController controller;
  final DiffThemeData theme;
  final bool useSplit;
  final double viewportWidth;

  double _computeCodeWidth() {
    if (useSplit) {
      final halfWidth = math.max(0.0, (viewportWidth - theme.dividerWidth) / 2);
      return math.max(1.0, halfWidth - controller.resources.gutter.codeX);
    }
    return math.max(
      1.0,
      viewportWidth - controller.resources.unifiedGutter.codeX,
    );
  }

  @override
  Widget build(BuildContext context) {
    final codeWidth = _computeCodeWidth();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: Listener(
            onPointerSignal: (event) {
              if (event is PointerScrollEvent &&
                  HardwareKeyboard.instance.isShiftPressed) {
                final delta = event.scrollDelta.dx != 0
                    ? event.scrollDelta.dx
                    : event.scrollDelta.dy;
                if (delta != 0) {
                  controller.scrollHorizontally(delta, codeWidth: codeWidth);
                }
              }
            },
            child: useSplit
                ? SideBySideDiff(
                    controller: controller,
                    theme: theme,
                    inlayBuilder: (_, _) => const SizedBox.shrink(),
                  )
                : UnifiedDiff(
                    controller: controller,
                    theme: theme,
                    inlayBuilder: (_, _) => const SizedBox.shrink(),
                  ),
          ),
        ),
        _DiffHorizontalScrollbar(
          controller: controller,
          useSplit: useSplit,
          codeWidth: codeWidth,
        ),
      ],
    );
  }
}

final class _DiffHorizontalScrollbar extends StatefulWidget {
  const _DiffHorizontalScrollbar({
    required this.controller,
    required this.useSplit,
    required this.codeWidth,
  });

  final DiffViewController controller;
  final bool useSplit;
  final double codeWidth;

  @override
  State<_DiffHorizontalScrollbar> createState() =>
      _DiffHorizontalScrollbarState();
}

final class _DiffHorizontalScrollbarState
    extends State<_DiffHorizontalScrollbar> {
  bool _hovered = false;
  bool _dragging = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) setState(() {});
    });
  }

  double _measureMaxVisibleLineWidth() {
    final c = widget.controller;
    final res = c.resources;
    var maxW = 0.0;

    void scanGeometry(
      PaneGeometry g,
      ScrollController sc,
      (PaneSide, int) Function(int row) lineOf,
    ) {
      if (g.rowCount == 0) return;
      int first;
      int last;
      if (sc.hasClients && sc.position.hasContentDimensions) {
        final p = sc.position.pixels;
        first = g.index.hit(p).slot;
        last = g.index.hit(p + sc.position.viewportDimension).slot;
      } else {
        first = 0;
        last = math.min(g.rowCount - 1, 50);
      }
      for (
        var r = g.nextVisibleRow(first);
        r <= last && r < g.rowCount;
        r = g.nextVisibleRow(r + 1)
      ) {
        final (side, number) = lineOf(r);
        final line = c.lines.lineAt(side, number);
        if (line == null) continue;
        final layout = res.lines.getOrBuild(
          side.index | (number << 1),
          line,
          () => res.layouts.build(line),
        );
        if (layout.width > maxW) maxW = layout.width;
      }
    }

    if (widget.useSplit) {
      for (final side in PaneSide.values) {
        scanGeometry(c.geometry(side), c.scroll(side), (r) => (side, r));
      }
    } else {
      final rows = c.unifiedRows;
      scanGeometry(c.unifiedGeometry, c.unifiedScroll, (r) {
        final side = rows.textSideAt(r);
        return (side, rows.lineAt(side, r));
      });
    }
    return maxW;
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final c = widget.controller;

    return ListenableBuilder(
      listenable: Listenable.merge([
        c.horizontal,
        c.geometryChanges,
        c.unifiedScroll,
        c.scroll(PaneSide.old),
        c.scroll(PaneSide.neu),
      ]),
      builder: (context, _) {
        final maxLineW = _measureMaxVisibleLineWidth();
        final maxExtent = math.max(
          0.0,
          maxLineW - widget.codeWidth + 2 * c.resources.advance,
        );
        final offset = c.horizontal.value;
        if (maxExtent <= 0.5 && offset <= 0.5) {
          return const SizedBox.shrink();
        }
        final effectiveMax = math.max(maxExtent, offset);

        return LayoutBuilder(
          builder: (context, constraints) {
            final trackWidth = math.max(1.0, constraints.maxWidth - 8.0);
            final totalContent = widget.codeWidth + effectiveMax;
            final fraction = (widget.codeWidth / totalContent).clamp(0.05, 1.0);
            final thumbWidth = (trackWidth * fraction).clamp(28.0, trackWidth);
            final travel = math.max(1.0, trackWidth - thumbWidth);
            final scrollFraction = effectiveMax > 0
                ? (offset / effectiveMax).clamp(0.0, 1.0)
                : 0.0;
            final thumbLeft = scrollFraction * travel;

            return MouseRegion(
              cursor: SystemMouseCursors.grab,
              onEnter: (_) => setState(() => _hovered = true),
              onExit: (_) => setState(() => _hovered = false),
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTapDown: (details) {
                  final localX = (details.localPosition.dx - 4.0).clamp(
                    0.0,
                    trackWidth,
                  );
                  final targetThumbLeft = (localX - thumbWidth / 2).clamp(
                    0.0,
                    travel,
                  );
                  final targetOffset = (targetThumbLeft / travel) * effectiveMax;
                  c.scrollHorizontally(
                    targetOffset - c.horizontal.value,
                    codeWidth: widget.codeWidth,
                  );
                },
                onHorizontalDragStart: (_) => setState(() => _dragging = true),
                onHorizontalDragEnd: (_) => setState(() => _dragging = false),
                onHorizontalDragCancel: () => setState(() => _dragging = false),
                onHorizontalDragUpdate: (details) {
                  final deltaScroll = (details.delta.dx / travel) * effectiveMax;
                  c.scrollHorizontally(deltaScroll, codeWidth: widget.codeWidth);
                },
                child: Container(
                  height: 11,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 4,
                    vertical: 2.5,
                  ),
                  decoration: BoxDecoration(
                    color: colors.bgSubtle.withValues(alpha: 0.72),
                    border: Border(
                      top: BorderSide(
                        color: colors.borderSubtle.withValues(alpha: 0.35),
                      ),
                    ),
                  ),
                  child: Stack(
                    children: [
                      Positioned(
                        left: thumbLeft,
                        top: 0,
                        bottom: 0,
                        width: thumbWidth,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: colors.borderStrong.withValues(
                              alpha: (_dragging || _hovered) ? 0.92 : 0.62,
                            ),
                            borderRadius: BorderRadius.circular(4),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }
}

// ---------------------------------------------------------------------------
// Compact bounded-height wrapped inline diff body (ApprovalBar & ToolCallRow)
// ---------------------------------------------------------------------------

/// Bounded-height wrapped inline diff snippet used inside ApprovalBar &
/// ToolCallRow, sharing the exact same Myers diff, syntax highlights, and
/// word-level intraline highlights as full-viewport [PolyglotDiffView].
final class _CompactInlineDiffBody extends StatelessWidget {
  const _CompactInlineDiffBody({
    required this.controller,
    required this.lines,
    required this.theme,
    this.maxLines,
    this.onViewFullDiff,
  });

  final DiffViewController controller;
  final DiffLineSource lines;
  final DiffThemeData theme;
  final int? maxLines;
  final VoidCallback? onViewFullDiff;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final baseStyle = _codeBaseTextStyle(theme);
    final strutStyle = StrutStyle.fromTextStyle(
      baseStyle,
      forceStrutHeight: true,
    );

    return ListenableBuilder(
      listenable: controller.geometryChanges,
      builder: (context, _) {
        final allEntries = _buildWrappedUnifiedEntries(controller);
        final limit = maxLines ?? 14;
        final shownEntries = allEntries.length > limit
            ? allEntries.sublist(0, limit)
            : allEntries;
        final truncated = maxLines != null && allEntries.length > maxLines!;
        final remaining = math.max(0, allEntries.length - shownEntries.length);

        final maxLineNum = math.max(
          controller.document.oldLineCount,
          controller.document.newLineCount,
        );
        final digits = math.max(2, maxLineNum.toString().length);
        final numWidth = math.max(20.0, digits * 6.8 + 4.0);

        return LayoutBuilder(
          builder: (context, constraints) {
            final compactGutter = constraints.maxWidth < 310;

            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 280),
                  child: ClipRect(
                    child: ExcludeFocus(
                      child: IgnorePointer(
                        child: SingleChildScrollView(
                          physics: const NeverScrollableScrollPhysics(),
                          padding: const EdgeInsets.symmetric(vertical: 2),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              for (final entry in shownEntries)
                                switch (entry) {
                                  _WrappedFoldRow(:final hiddenCount) =>
                                    Container(
                                      color: theme.foldPlaceholderBackground,
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 10,
                                        vertical: 3,
                                      ),
                                      child: Text(
                                        '⋯  $hiddenCount unchanged ${hiddenCount == 1 ? 'line' : 'lines'}',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: PolyglotTypography.mono(
                                          theme.foldPlaceholderText,
                                          size: theme.fontSize - 1,
                                          height: 1.25,
                                        ),
                                      ),
                                    ),
                                  _WrappedUnifiedRow(:final row) =>
                                    _buildCompactRow(
                                      colors: colors,
                                      row: row,
                                      numWidth: numWidth,
                                      compactGutter: compactGutter,
                                      baseStyle: baseStyle,
                                      strutStyle: strutStyle,
                                    ),
                                  _WrappedSplitRow() => const SizedBox.shrink(),
                                },
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                if (truncated)
                  Container(
                    color: colors.bgSubtle,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 5,
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            '… $remaining more ${remaining == 1 ? 'line' : 'lines'}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: PolyglotTypography.monoBadge(
                              colors.textMuted,
                              size: 10.5,
                              weight: FontWeight.w400,
                            ),
                          ),
                        ),
                        if (onViewFullDiff != null) ...[
                          const SizedBox(width: 8),
                          MouseRegion(
                            cursor: SystemMouseCursors.click,
                            child: GestureDetector(
                              onTap: onViewFullDiff,
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    'View full diff',
                                    maxLines: 1,
                                    softWrap: false,
                                    style: PolyglotTypography.uiLabel(
                                      colors.accentPrimary,
                                      size: 11,
                                    ),
                                  ),
                                  const SizedBox(width: 2),
                                  Icon(
                                    PolyglotIcons.chevronRight,
                                    size: 13,
                                    color: colors.accentPrimary,
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
              ],
            );
          },
        );
      },
    );
  }

  Widget _buildCompactRow({
    required PolyglotColors colors,
    required int row,
    required double numWidth,
    required bool compactGutter,
    required TextStyle baseStyle,
    required StrutStyle strutStyle,
  }) {
    final unifiedRows = controller.unifiedRows;
    final kind = unifiedRows.kindAt(row);
    final oldLine = unifiedRows.oldLineAt(row);
    final newLine = unifiedRows.newLineAt(row);
    final side = unifiedRows.textSideAt(row);
    final lineIdx = unifiedRows.lineAt(side, row);
    final diffLine = lines.lineAt(side, lineIdx);

    final (Color? rowBg, Color? wordTint, String marker, Color markerColor) =
        switch (kind) {
          UnifiedRowKind.inserted => (
            theme.insertedLine,
            theme.insertedWord,
            '+',
            colors.statusOk,
          ),
          UnifiedRowKind.deleted => (
            theme.unifiedDeletedLine ?? theme.deletedLine,
            theme.unifiedDeletedWord ?? theme.deletedWord,
            '−',
            colors.statusDanger,
          ),
          UnifiedRowKind.context => (null, null, ' ', Colors.transparent),
        };

    final numStyle = PolyglotTypography.mono(
      kind == UnifiedRowKind.context
          ? theme.gutterText
          : theme.gutterTextChanged,
      size: theme.fontSize - 1,
      height: theme.lineHeightFactor,
    );

    final span = _buildDiffLineTextSpan(
      line: diffLine,
      theme: theme,
      baseStyle: baseStyle,
      wordTint: wordTint,
    );

    return ColoredBox(
      color: rowBg ?? Colors.transparent,
      child: IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              color: rowBg != null
                  ? Color.alphaBlend(rowBg, theme.gutterBackground)
                  : theme.gutterBackground,
              padding: const EdgeInsets.only(
                left: 4,
                right: 5,
                top: 1,
                bottom: 1,
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (compactGutter)
                    SizedBox(
                      width: numWidth,
                      child: Text(
                        newLine >= 0
                            ? '${newLine + 1}'
                            : (oldLine >= 0 ? '${oldLine + 1}' : ''),
                        textAlign: TextAlign.right,
                        maxLines: 1,
                        softWrap: false,
                        style: numStyle,
                      ),
                    )
                  else ...[
                    SizedBox(
                      width: numWidth,
                      child: Text(
                        oldLine >= 0 ? '${oldLine + 1}' : '',
                        textAlign: TextAlign.right,
                        maxLines: 1,
                        softWrap: false,
                        style: numStyle,
                      ),
                    ),
                    const SizedBox(width: 3),
                    SizedBox(
                      width: numWidth,
                      child: Text(
                        newLine >= 0 ? '${newLine + 1}' : '',
                        textAlign: TextAlign.right,
                        maxLines: 1,
                        softWrap: false,
                        style: numStyle,
                      ),
                    ),
                  ],
                  const SizedBox(width: 4),
                  SizedBox(
                    width: 10,
                    child: Text(
                      marker,
                      textAlign: TextAlign.center,
                      maxLines: 1,
                      softWrap: false,
                      style: PolyglotTypography.mono(
                        markerColor,
                        size: theme.fontSize - 0.5,
                        weight: FontWeight.w600,
                        height: theme.lineHeightFactor,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1),
                child: Text.rich(
                  span,
                  softWrap: true,
                  strutStyle: strutStyle,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Aerospace segmented `Unified | Split` diff mode toggle shared by
/// [PolyglotDiffView] and `ReviewTab`.
///
/// When [canSplit] is `false`, `Unified` is displayed as selected and `Split`
/// is dimmed and disabled with [disabledSplitTooltip].
final class PolyglotDiffModeToggle extends StatelessWidget {
  const PolyglotDiffModeToggle({
    super.key,
    required this.mode,
    required this.onChanged,
    this.canSplit = true,
    this.disabledSplitTooltip = 'Widen panel (≥520px) for Split diff',
  });

  final PolyglotDiffDisplayMode mode;
  final ValueChanged<PolyglotDiffDisplayMode> onChanged;
  final bool canSplit;
  final String disabledSplitTooltip;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final effectiveSplit = canSplit && mode == PolyglotDiffDisplayMode.split;
    final splitOption = _SegOption(
      label: 'Split',
      selected: effectiveSplit,
      enabled: canSplit,
      onTap: canSplit ? () => onChanged(PolyglotDiffDisplayMode.split) : null,
    );

    return Container(
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(
        color: colors.bgCanvas,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: colors.borderSubtle.withValues(alpha: 0.7)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _SegOption(
            label: 'Unified',
            selected: !effectiveSplit,
            enabled: true,
            onTap: () => onChanged(PolyglotDiffDisplayMode.unified),
          ),
          if (canSplit)
            splitOption
          else
            Tooltip(message: disabledSplitTooltip, child: splitOption),
        ],
      ),
    );
  }
}

final class _SegOption extends StatelessWidget {
  const _SegOption({
    required this.label,
    required this.selected,
    required this.enabled,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final bool enabled;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final textColor = !enabled
        ? colors.textMuted.withValues(alpha: 0.42)
        : (selected ? colors.accentPrimary : colors.textMuted);

    return MouseRegion(
      cursor: enabled && onTap != null
          ? SystemMouseCursors.click
          : SystemMouseCursors.basic,
      child: GestureDetector(
        onTap: enabled ? onTap : null,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
          decoration: BoxDecoration(
            color: selected ? colors.bgAccentSubtle : Colors.transparent,
            borderRadius: BorderRadius.circular(4),
          ),
          child: Text(
            label,
            maxLines: 1,
            softWrap: false,
            style: PolyglotTypography.uiLabel(
              textColor,
              size: 10.5,
              weight: selected ? FontWeight.w600 : FontWeight.w500,
            ),
          ),
        ),
      ),
    );
  }
}
