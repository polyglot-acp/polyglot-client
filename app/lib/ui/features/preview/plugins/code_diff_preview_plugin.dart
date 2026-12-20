import 'dart:async';
import 'dart:math' as math;

import 'package:diff_view/diff_view.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:re_editor/re_editor.dart';

import '../../../../infra/file_preview_loader.dart';
import '../../../design/polyglot_icons.dart';
import '../../../design/polyglot_theme.dart';
import '../../../design/primitives.dart';
import '../../review/diff_view.dart';
import '../code_highlight_bridge.dart';
import '../preview_plugin.dart';

/// Semantic inline review change marker for a 1-based editor line relative to
/// the file's diff baseline (`HEAD` or explicit before-edit snapshot).
enum _InlineLineChangeKind { added, modified, deletedAfter }

/// Text Viewer, Code Editor (`re_editor 0.10.0` + `re_highlight`) and Diff
/// (`diff_view 0.4.0`) plugin for Polyglot's Preview Plugin Hub.
///
/// Customizable Aerospace wrapper exposing:
/// - Line-number gutters + inline review change bars + code folding +
///   `#Lstart-Lend` target line focus rail
/// - Live editing with dirty tracking, `Ctrl/Cmd+S` save to disk, and Revert
/// - Live external disk edit/deletion sync & non-destructive conflict banner
/// - Built-in Find & Replace bar (`Ctrl/Cmd+F`)
/// - Instant `Code | Diff` switch comparing working text against git HEAD or
///   an explicit diff baseline
final class CodeDiffPreviewPlugin extends FilePreviewPlugin {
  const CodeDiffPreviewPlugin();

  static const String pluginId = 'code-editor';

  @override
  String get id => pluginId;

  @override
  String get displayName => 'Code & Diff';

  @override
  IconData get icon => PolyglotIcons.file;

  @override
  bool get supportsEdit => true;

  @override
  bool get supportsDiff => true;

  @override
  int matchPriority(FilePreviewDescriptor file) {
    if (file.isBinary) return 0;
    if (file.isMarkdown || file.isSvg) return 50; // Secondary preset (Code view)
    return 95;
  }

  @override
  Widget buildView(BuildContext context, PreviewPluginContext pluginContext) =>
      _CodeDiffPreviewView(
        key: ValueKey<String>(
          'code-diff:${pluginContext.request.remoteNodeId ?? 'local'}:${pluginContext.request.path}',
        ),
        pluginContext: pluginContext,
      );
}

final class _CodeDiffPreviewView extends StatefulWidget {
  const _CodeDiffPreviewView({super.key, required this.pluginContext});

  final PreviewPluginContext pluginContext;

  @override
  State<_CodeDiffPreviewView> createState() => _CodeDiffPreviewViewState();
}

final class _CodeDiffPreviewViewState extends State<_CodeDiffPreviewView> {
  late CodeLineEditingController _codeController;
  late CodeFindController _findController;
  late CodeScrollController _scrollController;
  late String _savedText;
  late bool _diffMode;
  bool _hadCrLf = false;
  bool _wordWrap = true;
  bool _readOnly = false;
  bool _dirty = false;
  bool _saving = false;
  bool _statusIsError = false;
  bool _suppressTextListener = false;
  bool _pendingForceReload = false;
  double _savedVerticalOffset = 0;
  double _savedHorizontalOffset = 0;
  String? _statusMessage;

  // Cached inline gutter change map against diffBaselineText.
  String? _cachedInlineBaseline;
  String? _cachedInlineCurrent;
  Map<int, _InlineLineChangeKind> _inlineLineChanges = const {};
  Timer? _inlineDiffDebounce;

  static String _normalizeLf(String text) =>
      text.replaceAll('\r\n', '\n').replaceAll('\r', '\n');

  @override
  void initState() {
    super.initState();
    final raw = widget.pluginContext.payload.text ?? '';
    _hadCrLf = raw.contains('\r\n');
    _diffMode =
        widget.pluginContext.showDiffMode &&
        widget.pluginContext.payload.diffBaselineText != null;
    _readOnly = widget.pluginContext.payload.truncated;
    _codeController = CodeLineEditingController.fromText(raw);
    _savedText = _codeController.text;
    _findController = CodeFindController(_codeController);
    _scrollController = CodeScrollController(
      verticalScroller: ScrollController(),
      horizontalScroller: ScrollController(),
    );
    _codeController.addListener(_onTextChanged);
    _recomputeInlineLineChanges(notify: false);

    final startLine = widget.pluginContext.request.startLine;
    if (startLine != null && startLine > 0) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _jumpToTargetLine(startLine, widget.pluginContext.request.endLine);
      });
    }
  }

  @override
  void didUpdateWidget(covariant _CodeDiffPreviewView oldWidget) {
    super.didUpdateWidget(oldWidget);
    final pathChanged =
        oldWidget.pluginContext.request.path !=
        widget.pluginContext.request.path;
    final baselineChanged =
        oldWidget.pluginContext.payload.diffBaselineText !=
        widget.pluginContext.payload.diffBaselineText;

    if (oldWidget.pluginContext.showDiffMode !=
            widget.pluginContext.showDiffMode &&
        widget.pluginContext.payload.diffBaselineText != null) {
      final nextDiff = widget.pluginContext.showDiffMode;
      if (nextDiff != _diffMode) {
        if (nextDiff) {
          _captureScrollOffsets();
        }
        _diffMode = nextDiff;
        if (!nextDiff) {
          _restoreScrollOffsets();
        }
      }
    }

    final rawNewText = widget.pluginContext.payload.text ?? '';
    final normalizedNewText = _normalizeLf(rawNewText);
    final forceReloadNow =
        _pendingForceReload &&
        !widget.pluginContext.hasExternalConflict &&
        !widget.pluginContext.externallyDeleted;
    final cleanDiskUpdate = !_dirty && normalizedNewText != _savedText;

    if (pathChanged || forceReloadNow || cleanDiskUpdate) {
      final preserveScroll = !pathChanged;
      if (preserveScroll) {
        _captureScrollOffsets();
      } else {
        _savedVerticalOffset = 0;
        _savedHorizontalOffset = 0;
      }

      _hadCrLf = rawNewText.contains('\r\n');
      _readOnly = widget.pluginContext.payload.truncated;
      _savedText = normalizedNewText;
      final wasDirty = _dirty;
      _dirty = false;
      _pendingForceReload = false;
      _statusMessage = null;
      _statusIsError = false;

      void applyControllerText() {
        if (!mounted) return;
        _suppressTextListener = true;
        try {
          _codeController.text = rawNewText;
          _savedText = _codeController.text;
        } finally {
          _suppressTextListener = false;
        }
        _recomputeInlineLineChanges(notify: true);
        if (wasDirty) {
          widget.pluginContext.onDirtyChanged(false);
        }
        if (preserveScroll && !_diffMode) {
          _restoreScrollOffsets();
        }
      }

      if (SchedulerBinding.instance.schedulerPhase ==
          SchedulerPhase.persistentCallbacks) {
        WidgetsBinding.instance.addPostFrameCallback(
          (_) => applyControllerText(),
        );
      } else {
        applyControllerText();
      }
    } else if (baselineChanged) {
      _recomputeInlineLineChanges(notify: false);
    }

    final lineTargetChanged =
        oldWidget.pluginContext.request.startLine !=
            widget.pluginContext.request.startLine ||
        oldWidget.pluginContext.request.endLine !=
            widget.pluginContext.request.endLine;
    final nextStartLine = widget.pluginContext.request.startLine;
    if (lineTargetChanged && nextStartLine != null && nextStartLine > 0) {
      final nextEndLine = widget.pluginContext.request.endLine;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _jumpToTargetLine(nextStartLine, nextEndLine);
        }
      });
    }
  }

  @override
  void dispose() {
    _inlineDiffDebounce?.cancel();
    _codeController.removeListener(_onTextChanged);
    _findController.dispose();
    _codeController.dispose();
    _scrollController.verticalScroller.dispose();
    _scrollController.horizontalScroller.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _captureScrollOffsets() {
    if (_scrollController.verticalScroller.hasClients) {
      _savedVerticalOffset = _scrollController.verticalScroller.offset;
    }
    if (_scrollController.horizontalScroller.hasClients) {
      _savedHorizontalOffset = _scrollController.horizontalScroller.offset;
    }
  }

  void _restoreScrollOffsets() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _diffMode) return;
      final v = _scrollController.verticalScroller;
      if (v.hasClients && _savedVerticalOffset > 0) {
        v.jumpTo(
          _savedVerticalOffset.clamp(
            v.position.minScrollExtent,
            v.position.maxScrollExtent,
          ),
        );
      }
      final h = _scrollController.horizontalScroller;
      if (h.hasClients && _savedHorizontalOffset > 0) {
        h.jumpTo(
          _savedHorizontalOffset.clamp(
            h.position.minScrollExtent,
            h.position.maxScrollExtent,
          ),
        );
      }
    });
  }

  void _setDiffMode(bool next) {
    if (_diffMode == next) return;
    if (next) {
      _captureScrollOffsets();
    }
    setState(() => _diffMode = next);
    if (!next) {
      _restoreScrollOffsets();
    }
  }

  void _scheduleInlineLineChangesRecompute() {
    if (widget.pluginContext.payload.diffBaselineText == null) return;
    final current = _codeController.text;
    // Debounce only large files so typical edits update the gutter immediately.
    if (current.length > 60000) {
      _inlineDiffDebounce?.cancel();
      _inlineDiffDebounce = Timer(const Duration(milliseconds: 120), () {
        if (mounted) _recomputeInlineLineChanges(notify: true);
      });
    } else {
      _recomputeInlineLineChanges(notify: true);
    }
  }

  void _recomputeInlineLineChanges({required bool notify}) {
    final rawBaseline = widget.pluginContext.payload.diffBaselineText;
    if (rawBaseline == null) {
      if (_inlineLineChanges.isNotEmpty) {
        _cachedInlineBaseline = null;
        _cachedInlineCurrent = null;
        _inlineLineChanges = const {};
        if (notify && mounted) setState(() {});
      }
      return;
    }
    final baseline = _normalizeLf(rawBaseline);
    final current = _normalizeLf(_codeController.text);
    if (_cachedInlineBaseline == baseline && _cachedInlineCurrent == current) {
      return;
    }
    _cachedInlineBaseline = baseline;
    _cachedInlineCurrent = current;

    final next = _computeInlineLineChanges(baseline, current);
    if (!mapEquals(_inlineLineChanges, next)) {
      _inlineLineChanges = next;
      if (notify && mounted) setState(() {});
    }
  }

  static Map<int, _InlineLineChangeKind> _computeInlineLineChanges(
    String baseline,
    String current,
  ) {
    if (baseline == current) return const {};
    final diff = TextDiff.compute(baseline, current);
    if (diff.document.blocks.isEmpty) return const {};

    final changes = <int, _InlineLineChangeKind>{};
    final newLineCount = diff.document.newLineCount;
    for (final block in diff.document.blocks) {
      switch (block.kind) {
        case BlockKind.inserted:
          for (var line = block.neu.start; line < block.neu.end; line++) {
            changes[line + 1] = _InlineLineChangeKind.added;
          }
        case BlockKind.modified:
          for (var line = block.neu.start; line < block.neu.end; line++) {
            changes[line + 1] = _InlineLineChangeKind.modified;
          }
        case BlockKind.deleted:
          if (newLineCount > 0) {
            final anchorLine = block.neu.start > 0 ? block.neu.start : 1;
            changes.putIfAbsent(
              anchorLine,
              () => _InlineLineChangeKind.deletedAfter,
            );
          }
      }
    }
    return Map<int, _InlineLineChangeKind>.unmodifiable(changes);
  }

  void _onTextChanged() {
    if (_suppressTextListener) return;
    final nextDirty = _codeController.text != _savedText;

    void apply() {
      if (!mounted) return;
      _scheduleInlineLineChangesRecompute();
      final currentDirty = _codeController.text != _savedText;
      if (currentDirty == _dirty) return;
      setState(() {
        _dirty = currentDirty;
        if (currentDirty) {
          _statusMessage = null;
          _statusIsError = false;
        } else if (widget.pluginContext.payload.diffBaselineText == null) {
          _diffMode = false;
        }
      });
      widget.pluginContext.onDirtyChanged(currentDirty);
    }

    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      WidgetsBinding.instance.addPostFrameCallback((_) => apply());
    } else if (nextDirty != _dirty ||
        widget.pluginContext.payload.diffBaselineText != null) {
      apply();
    }
  }

  void _jumpToTargetLine(int startLine, int? endLine) {
    final total = _codeController.lineCount;
    if (total == 0) return;
    final startIdx = (startLine - 1).clamp(0, total - 1);
    final endIdx = ((endLine ?? startLine) - 1).clamp(startIdx, total - 1);
    final endLen = _codeController.codeLines[endIdx].length;
    _codeController.selection = CodeLineSelection(
      baseIndex: startIdx,
      baseOffset: 0,
      extentIndex: endIdx,
      extentOffset: endLen,
    );
    _codeController.makeCursorCenterIfInvisible();
  }

  void _handleReloadFromDisk() {
    _pendingForceReload = true;
    widget.pluginContext.onReloadFromDisk?.call();
  }

  Future<void> _saveFile({bool force = false}) async {
    final allowRecreate = force || widget.pluginContext.externallyDeleted;
    if (_readOnly || (!_dirty && !allowRecreate) || _saving) return;
    setState(() => _saving = true);
    try {
      final normalizedText = _codeController.text;
      final diskText = _hadCrLf
          ? _normalizeLf(normalizedText).replaceAll('\n', '\r\n')
          : normalizedText;
      final remoteSave = widget.pluginContext.onRemoteSave;
      if (remoteSave != null) {
        await remoteSave(diskText);
      } else {
        await FilePreviewLoader.saveText(
          widget.pluginContext.request.path,
          diskText,
          workspacePath: widget.pluginContext.request.workspacePath,
        );
      }
      if (!mounted) return;
      final shouldExitDiff =
          _diffMode && widget.pluginContext.payload.diffBaselineText == null;
      setState(() {
        _savedText = normalizedText;
        _dirty = false;
        _saving = false;
        _statusMessage = allowRecreate ? 'Recreated' : 'Saved';
        _statusIsError = false;
        if (widget.pluginContext.payload.diffBaselineText == null) {
          _diffMode = false;
        }
      });
      _recomputeInlineLineChanges(notify: true);
      if (shouldExitDiff) {
        _restoreScrollOffsets();
      }
      widget.pluginContext.onDirtyChanged(false);
      widget.pluginContext.onSaved(diskText);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _statusMessage = 'Save failed: $e';
        _statusIsError = true;
      });
    }
  }

  void _revert() {
    _suppressTextListener = true;
    try {
      _codeController.text = _savedText;
    } finally {
      _suppressTextListener = false;
    }
    final shouldExitDiff =
        _diffMode && widget.pluginContext.payload.diffBaselineText == null;
    setState(() {
      _dirty = false;
      _statusMessage = 'Reverted';
      _statusIsError = false;
      if (widget.pluginContext.payload.diffBaselineText == null) {
        _diffMode = false;
      }
    });
    _recomputeInlineLineChanges(notify: true);
    if (shouldExitDiff) {
      _restoreScrollOffsets();
    }
    widget.pluginContext.onDirtyChanged(false);
  }

  Widget _buildConflictBanner(PolyglotColors colors, bool isDark) {
    final deleted = widget.pluginContext.externallyDeleted;
    final accent = deleted ? colors.statusDanger : colors.accentSecondary;
    final bg = accent.withValues(alpha: isDark ? 0.14 : 0.10);

    return Container(
      padding: const EdgeInsets.fromLTRB(12, 6, 10, 6),
      decoration: BoxDecoration(
        color: bg,
        border: Border(
          bottom: BorderSide(color: colors.borderSubtle.withValues(alpha: 0.35)),
        ),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final messageRow = Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                deleted ? PolyglotIcons.alert : PolyglotIcons.refresh,
                size: 13,
                color: accent,
              ),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  deleted
                      ? 'File was deleted on disk'
                      : 'File updated on disk',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: PolyglotTypography.uiLabel(
                    colors.textPrimary,
                    size: 11,
                    weight: FontWeight.w500,
                  ),
                ),
              ),
            ],
          );

          final actions = Wrap(
            spacing: 6,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: deleted
                ? [
                    PolyglotChip(
                      onTap: _saving
                          ? null
                          : () => unawaited(_saveFile(force: true)),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 3,
                      ),
                      borderRadius: 5,
                      backgroundColor: colors.accentPrimary,
                      child: Text(
                        _saving ? 'Saving…' : 'Save to recreate',
                        style: PolyglotTypography.uiLabel(
                          Colors.white,
                          size: 10.5,
                          weight: FontWeight.w600,
                        ),
                      ),
                    ),
                    if (widget.pluginContext.onKeepLocalEdits != null)
                      PolyglotChip(
                        onTap: widget.pluginContext.onKeepLocalEdits,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 3,
                        ),
                        borderRadius: 5,
                        backgroundColor: colors.bgHover,
                        child: Text(
                          'Keep in buffer',
                          style: PolyglotTypography.uiLabel(
                            colors.textSecondary,
                            size: 10.5,
                          ),
                        ),
                      ),
                    if (widget.pluginContext.onReloadFromDisk != null)
                      PolyglotChip(
                        onTap: _handleReloadFromDisk,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 3,
                        ),
                        borderRadius: 5,
                        backgroundColor: colors.bgHover,
                        child: Text(
                          'Reload',
                          style: PolyglotTypography.uiLabel(
                            colors.textSecondary,
                            size: 10.5,
                          ),
                        ),
                      ),
                  ]
                : [
                    if (widget.pluginContext.onReloadFromDisk != null)
                      PolyglotChip(
                        onTap: _handleReloadFromDisk,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 3,
                        ),
                        borderRadius: 5,
                        backgroundColor: colors.accentPrimary,
                        child: Text(
                          'Reload disk',
                          style: PolyglotTypography.uiLabel(
                            Colors.white,
                            size: 10.5,
                            weight: FontWeight.w600,
                          ),
                        ),
                      ),
                    if (widget.pluginContext.onKeepLocalEdits != null)
                      PolyglotChip(
                        onTap: widget.pluginContext.onKeepLocalEdits,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 3,
                        ),
                        borderRadius: 5,
                        backgroundColor: colors.bgHover,
                        child: Text(
                          'Keep mine',
                          style: PolyglotTypography.uiLabel(
                            colors.textSecondary,
                            size: 10.5,
                          ),
                        ),
                      ),
                  ],
          );

          return SizedBox(
            width: constraints.maxWidth,
            child: Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 8,
              runSpacing: 6,
              children: [
                ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: constraints.maxWidth),
                  child: messageRow,
                ),
                actions,
              ],
            ),
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final isDark = context.isDark;
    final payload = widget.pluginContext.payload;
    final hasBaseline = payload.diffBaselineText != null || _dirty;
    final effectiveDiffMode = _diffMode && hasBaseline;
    final rawBaseline = payload.diffBaselineText;
    final normalizedBaseline =
        rawBaseline == null ? null : _normalizeLf(rawBaseline);
    final diffOldText = _dirty
        ? _savedText
        : (normalizedBaseline ?? _savedText);
    final startLine = widget.pluginContext.request.startLine;
    final endLine = widget.pluginContext.request.endLine ?? startLine;
    final showConflictBanner =
        widget.pluginContext.hasExternalConflict ||
        widget.pluginContext.externallyDeleted;
    final externalNotice = widget.pluginContext.externalNotice;

    final editorWidget = CodeEditor(
      controller: _codeController,
      scrollController: _scrollController,
      findController: _findController,
      autofocus: false,
      readOnly: _readOnly,
      wordWrap: _wordWrap,
      padding: const EdgeInsets.only(left: 0, right: 8, top: 8, bottom: 12),
      scrollbarBuilder: (context, child, details) {
        final isHorizontal =
            details.direction == AxisDirection.right ||
            details.direction == AxisDirection.left;
        return Scrollbar(
          controller: details.controller,
          thumbVisibility: isHorizontal ? !_wordWrap : true,
          interactive: true,
          scrollbarOrientation: isHorizontal
              ? ScrollbarOrientation.bottom
              : ScrollbarOrientation.right,
          child: child,
        );
      },
      style: CodeEditorStyle(
        fontFamily: PolyglotTypography.packagedMonoFamily,
        fontSize: 12.0,
        fontHeight: 1.55,
        textColor: colors.textPrimary,
        backgroundColor: colors.bgCanvas,
        cursorColor: colors.accentPrimary,
        selectionColor: colors.accentPrimary.withValues(
          alpha: isDark ? 0.28 : 0.20,
        ),
        highlightColor: colors.accentPrimary.withValues(
          alpha: isDark ? 0.16 : 0.12,
        ),
        codeTheme: PolyglotCodeHighlight.editorTheme(
          colors: colors,
          isDark: isDark,
          languageHint: payload.descriptor.displayName,
        ),
      ),
      indicatorBuilder:
          (context, editingController, chunkController, notifier) {
            return Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                _TargetRangeGutter(
                  controller: editingController,
                  notifier: notifier,
                  startLine: startLine,
                  endLine: endLine,
                  lineChanges: _inlineLineChanges,
                ),
                DefaultCodeChunkIndicator(
                  width: 16,
                  controller: chunkController,
                  notifier: notifier,
                ),
              ],
            );
          },
      findBuilder: (context, controller, readOnly) =>
          _PolyglotFindBar(controller: controller, readOnly: readOnly),
    );

    final wrappedEditor = _wordWrap
        ? editorWidget
        : Listener(
            onPointerSignal: (event) {
              if (event is PointerScrollEvent &&
                  HardwareKeyboard.instance.isShiftPressed &&
                  _scrollController.horizontalScroller.hasClients) {
                final delta = event.scrollDelta.dx != 0
                    ? event.scrollDelta.dx
                    : event.scrollDelta.dy;
                if (delta != 0) {
                  final pos = _scrollController.horizontalScroller.position;
                  final target = (pos.pixels + delta).clamp(
                    pos.minScrollExtent,
                    pos.maxScrollExtent,
                  );
                  if (target != pos.pixels) {
                    _scrollController.horizontalScroller.jumpTo(target);
                  }
                }
              }
            },
            child: editorWidget,
          );

    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.keyS, control: true): () =>
            unawaited(_saveFile()),
        const SingleActivator(LogicalKeyboardKey.keyS, meta: true): () =>
            unawaited(_saveFile()),
        const SingleActivator(LogicalKeyboardKey.keyF, control: true): () =>
            _findController.findMode(),
        const SingleActivator(LogicalKeyboardKey.keyF, meta: true): () =>
            _findController.findMode(),
      },
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Slim customizable editor/diff toolbar
          Container(
            padding: const EdgeInsets.fromLTRB(12, 6, 10, 6),
            color: colors.bgSubtle.withValues(alpha: 0.65),
            child: LayoutBuilder(
              builder: (context, constraints) {
                final leftControls = Wrap(
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 6,
                  runSpacing: 4,
                  children: [
                    if (hasBaseline)
                      Container(
                        padding: const EdgeInsets.all(2),
                        decoration: BoxDecoration(
                          color: colors.bgCanvas,
                          borderRadius: BorderRadius.circular(6),
                          border: Border.all(
                            color: colors.borderSubtle.withValues(alpha: 0.7),
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            _MiniSeg(
                              label: 'Code',
                              selected: !effectiveDiffMode,
                              onTap: () => _setDiffMode(false),
                            ),
                            _MiniSeg(
                              label: _dirty ? 'Unsaved diff' : 'Diff',
                              selected: effectiveDiffMode,
                              onTap: () => _setDiffMode(true),
                            ),
                          ],
                        ),
                      ),
                    if (!effectiveDiffMode)
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          PolyglotIconButton(
                            icon: PolyglotIcons.search,
                            tooltip: 'Find in file (Ctrl+F)',
                            size: 13,
                            padding: const EdgeInsets.all(4.5),
                            onPressed: _findController.findMode,
                          ),
                          const SizedBox(width: 2),
                          PolyglotIconButton(
                            icon: PolyglotIcons.wrapText,
                            tooltip: _wordWrap
                                ? 'Disable word wrap'
                                : 'Enable word wrap',
                            active: _wordWrap,
                            size: 13,
                            padding: const EdgeInsets.all(4.5),
                            onPressed: () =>
                                setState(() => _wordWrap = !_wordWrap),
                          ),
                        ],
                      ),
                  ],
                );

                final rightControls = ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: constraints.maxWidth),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (_statusMessage != null) ...[
                        Flexible(
                          child: Tooltip(
                            message: _statusMessage!,
                            child: Text(
                              _statusMessage!,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: PolyglotTypography.monoBadge(
                                _statusIsError
                                    ? colors.statusDanger
                                    : colors.statusOk,
                                size: 10.5,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                      ] else if (externalNotice != null && !_dirty) ...[
                        Flexible(
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: colors.statusOk.withValues(
                                alpha: isDark ? 0.14 : 0.12,
                              ),
                              borderRadius: BorderRadius.circular(4),
                            ),
                            child: Text(
                              externalNotice,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: PolyglotTypography.monoBadge(
                                colors.statusOk,
                                size: 10,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                      ],
                      if (_dirty) ...[
                        PolyglotChip(
                          onTap: _revert,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 3,
                          ),
                          borderRadius: 5,
                          backgroundColor: colors.bgHover,
                          child: Text(
                            'Revert',
                            style: PolyglotTypography.uiLabel(
                              colors.textSecondary,
                              size: 10.5,
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        PolyglotChip(
                          onTap: _saving ? null : () => unawaited(_saveFile()),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 3,
                          ),
                          borderRadius: 5,
                          backgroundColor: colors.accentPrimary,
                          child: Text(
                            _saving ? 'Saving…' : 'Save',
                            style: PolyglotTypography.uiLabel(
                              Colors.white,
                              size: 10.5,
                              weight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ] else if (payload.truncated)
                        Flexible(
                          child: Text(
                            'Truncated >2 MB · Read-only',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: PolyglotTypography.monoBadge(
                              colors.textMuted,
                              size: 10,
                              weight: FontWeight.w400,
                            ),
                          ),
                        )
                      else
                        Text(
                          _readOnly ? 'Read-only' : 'Editable',
                          style: PolyglotTypography.monoBadge(
                            colors.textMuted,
                            size: 10,
                            weight: FontWeight.w400,
                          ),
                        ),
                    ],
                  ),
                );

                return SizedBox(
                  width: constraints.maxWidth,
                  child: Wrap(
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 8,
                    runSpacing: 6,
                    children: [leftControls, rightControls],
                  ),
                );
              },
            ),
          ),
          Divider(
            height: 1,
            thickness: 1,
            color: colors.borderSubtle.withValues(alpha: 0.35),
          ),
          if (showConflictBanner) _buildConflictBanner(colors, isDark),
          Expanded(
            child: effectiveDiffMode
                ? PolyglotDiffView(
                    displayPath: payload.descriptor.displayName,
                    oldText: diffOldText,
                    newText: _codeController.text,
                    showHeader: true,
                    showFileName: false,
                    showWrapToggle: true,
                    wordWrap: _wordWrap,
                    onWordWrapChanged: (next) =>
                        setState(() => _wordWrap = next),
                    expandViewport: true,
                    borderless: true,
                  )
                : wrappedEditor,
          ),
        ],
      ),
    );
  }
}

/// Custom `re_editor` line-number gutter with:
/// - A seamless continuous left accent rail + warm band whenever `#Lstart-Lend`
///   target range is active
/// - Sleek `2.5px` right-edge inline review change bars (`statusOk` green for
///   added lines, `accentSecondary` for modified lines, crimson tick for
///   deletions) relative to HEAD / diff baseline.
final class _TargetRangeGutter extends LeafRenderObjectWidget {
  const _TargetRangeGutter({
    required this.controller,
    required this.notifier,
    this.startLine,
    this.endLine,
    this.lineChanges = const {},
  });

  final CodeLineEditingController controller;
  final CodeIndicatorValueNotifier notifier;
  final int? startLine;
  final int? endLine;
  final Map<int, _InlineLineChangeKind> lineChanges;

  @override
  RenderObject createRenderObject(BuildContext context) {
    final colors = context.colors;
    final isDark = context.isDark;
    return _PolyglotRangeGutterRenderObject(
      controller: controller,
      notifier: notifier,
      textStyle: PolyglotTypography.mono(
        colors.textMuted.withValues(alpha: 0.7),
        size: 11,
      ),
      focusedTextStyle: PolyglotTypography.mono(
        colors.accentPrimary,
        size: 11,
        weight: FontWeight.w600,
      ),
      railColor: colors.accentPrimary,
      rangeTintColor: colors.accentPrimary.withValues(
        alpha: isDark ? 0.14 : 0.08,
      ),
      addedBarColor: colors.statusOk,
      modifiedBarColor: colors.accentSecondary,
      deletedMarkerColor: colors.statusDanger,
      startLine: startLine,
      endLine: endLine,
      lineChanges: lineChanges,
    );
  }

  @override
  void updateRenderObject(
    BuildContext context,
    covariant _PolyglotRangeGutterRenderObject renderObject,
  ) {
    final colors = context.colors;
    final isDark = context.isDark;
    renderObject
      ..controller = controller
      ..notifier = notifier
      ..textStyle = PolyglotTypography.mono(
        colors.textMuted.withValues(alpha: 0.7),
        size: 11,
      )
      ..focusedTextStyle = PolyglotTypography.mono(
        colors.accentPrimary,
        size: 11,
        weight: FontWeight.w600,
      )
      ..railColor = colors.accentPrimary
      ..rangeTintColor = colors.accentPrimary.withValues(
        alpha: isDark ? 0.14 : 0.08,
      )
      ..addedBarColor = colors.statusOk
      ..modifiedBarColor = colors.accentSecondary
      ..deletedMarkerColor = colors.statusDanger
      ..startLine = startLine
      ..endLine = endLine
      ..lineChanges = lineChanges;
  }
}

final class _PolyglotRangeGutterRenderObject extends RenderBox {
  _PolyglotRangeGutterRenderObject({
    required CodeLineEditingController controller,
    required this._notifier,
    required this._textStyle,
    required this._focusedTextStyle,
    required this._railColor,
    required this._rangeTintColor,
    required this._addedBarColor,
    required this._modifiedBarColor,
    required this._deletedMarkerColor,
    this._startLine,
    this._endLine,
    this._lineChanges = const {},
  }) : _controller = controller,
       _allLineCount = controller.lineCount,
       _textPainter = TextPainter(textDirection: TextDirection.ltr);

  static const double _leftRailWidth = 3.0;
  static const double _changeBarWidth = 2.5;
  static const double _leftPad = 10.0;
  static const double _rightPad = 10.0;
  static const int _minDigits = 3;

  CodeLineEditingController _controller;
  CodeIndicatorValueNotifier _notifier;
  TextStyle _textStyle;
  TextStyle _focusedTextStyle;
  Color _railColor;
  Color _rangeTintColor;
  Color _addedBarColor;
  Color _modifiedBarColor;
  Color _deletedMarkerColor;
  int? _startLine;
  int? _endLine;
  Map<int, _InlineLineChangeKind> _lineChanges;
  int _allLineCount;
  final TextPainter _textPainter;

  int? get startLine => _startLine;
  set startLine(int? value) {
    if (_startLine == value) return;
    _startLine = value;
    markNeedsPaint();
  }

  int? get endLine => _endLine;
  set endLine(int? value) {
    if (_endLine == value) return;
    _endLine = value;
    markNeedsPaint();
  }

  set lineChanges(Map<int, _InlineLineChangeKind> value) {
    if (identical(_lineChanges, value) || mapEquals(_lineChanges, value)) {
      return;
    }
    _lineChanges = value;
    markNeedsPaint();
  }

  set controller(CodeLineEditingController value) {
    if (_controller == value) return;
    if (attached) _controller.removeListener(_onCodeChanged);
    _controller = value;
    if (attached) _controller.addListener(_onCodeChanged);
    _onCodeChanged();
  }

  set notifier(CodeIndicatorValueNotifier value) {
    if (_notifier == value) return;
    if (attached) _notifier.removeListener(markNeedsPaint);
    _notifier = value;
    if (attached) _notifier.addListener(markNeedsPaint);
    markNeedsPaint();
  }

  set textStyle(TextStyle value) {
    if (_textStyle == value) return;
    _textStyle = value;
    markNeedsLayout();
  }

  set focusedTextStyle(TextStyle value) {
    if (_focusedTextStyle == value) return;
    _focusedTextStyle = value;
    markNeedsPaint();
  }

  set railColor(Color value) {
    if (_railColor == value) return;
    _railColor = value;
    markNeedsPaint();
  }

  set rangeTintColor(Color value) {
    if (_rangeTintColor == value) return;
    _rangeTintColor = value;
    markNeedsPaint();
  }

  set addedBarColor(Color value) {
    if (_addedBarColor == value) return;
    _addedBarColor = value;
    markNeedsPaint();
  }

  set modifiedBarColor(Color value) {
    if (_modifiedBarColor == value) return;
    _modifiedBarColor = value;
    markNeedsPaint();
  }

  set deletedMarkerColor(Color value) {
    if (_deletedMarkerColor == value) return;
    _deletedMarkerColor = value;
    markNeedsPaint();
  }

  @override
  bool hitTestSelf(Offset position) => true;

  @override
  void handleEvent(PointerEvent event, BoxHitTestEntry entry) {
    if (event is PointerDownEvent) {
      final local = globalToLocal(event.position);
      final value = _notifier.value;
      if (value != null) {
        for (final paragraph in value.paragraphs) {
          final top = paragraph.offset.dy;
          final bottom = top + paragraph.height;
          if (local.dy >= top && local.dy <= bottom) {
            _controller.selectLine(paragraph.index);
            break;
          }
        }
      }
    }
    super.handleEvent(event, entry);
  }

  @override
  void attach(PipelineOwner owner) {
    _controller.addListener(_onCodeChanged);
    _notifier.addListener(markNeedsPaint);
    super.attach(owner);
  }

  @override
  void detach() {
    _controller.removeListener(_onCodeChanged);
    _notifier.removeListener(markNeedsPaint);
    super.detach();
  }

  void _onCodeChanged() {
    if (!attached) return;
    final nextCount = _controller.lineCount;
    final prevDigits = math.max(_minDigits, _allLineCount.toString().length);
    final nextDigits = math.max(_minDigits, nextCount.toString().length);
    _allLineCount = nextCount;
    if (prevDigits != nextDigits) {
      markNeedsLayout();
    } else {
      markNeedsPaint();
    }
  }

  @override
  void performLayout() {
    final digits = math.max(_minDigits, _allLineCount.toString().length);
    _textPainter.text = TextSpan(text: '0' * digits, style: _textStyle);
    _textPainter.layout();
    size = Size(
      _leftPad + _textPainter.width + _rightPad,
      constraints.maxHeight,
    );
  }

  bool _isInTargetRange(int oneBasedLine) {
    final s = _startLine;
    if (s == null) return false;
    final e = _endLine ?? s;
    return oneBasedLine >= s && oneBasedLine <= e;
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final value = _notifier.value;
    if (value == null || value.paragraphs.isEmpty) return;

    final canvas = context.canvas;
    canvas.save();
    canvas.clipRect(Rect.fromLTWH(offset.dx, offset.dy, size.width, size.height));

    final railPaint = Paint()..color = _railColor;
    final tintPaint = Paint()..color = _rangeTintColor;
    final addedPaint = Paint()..color = _addedBarColor;
    final modifiedPaint = Paint()..color = _modifiedBarColor;
    final deletedPaint = Paint()..color = _deletedMarkerColor;
    final rightEdge = offset.dx + size.width;

    var firstLineIndex = _controller.index2lineIndex(
      value.paragraphs.first.index,
    );
    double? rangeTop;
    double? rangeBottom;

    for (final paragraph in value.paragraphs) {
      final lineNo = firstLineIndex + 1;
      final inRange = _isInTargetRange(lineNo);
      final lineTop = offset.dy + paragraph.offset.dy;
      final lineBottom = lineTop + paragraph.height;

      if (inRange) {
        rangeTop ??= lineTop;
        rangeBottom = lineBottom;
      }

      // Paint inline review diff gutter bar on the right edge of the gutter.
      final change = _lineChanges[lineNo];
      if (change != null) {
        switch (change) {
          case _InlineLineChangeKind.added:
            canvas.drawRect(
              Rect.fromLTRB(
                rightEdge - _changeBarWidth,
                lineTop,
                rightEdge,
                lineBottom,
              ),
              addedPaint,
            );
          case _InlineLineChangeKind.modified:
            canvas.drawRect(
              Rect.fromLTRB(
                rightEdge - _changeBarWidth,
                lineTop,
                rightEdge,
                lineBottom,
              ),
              modifiedPaint,
            );
          case _InlineLineChangeKind.deletedAfter:
            final tickPath = Path()
              ..moveTo(rightEdge - 4.5, lineBottom - 2.5)
              ..lineTo(rightEdge, lineBottom)
              ..lineTo(rightEdge - 4.5, lineBottom + 2.5)
              ..close();
            canvas.drawPath(tickPath, deletedPaint);
        }
      }

      final isFocused = inRange || paragraph.index == value.focusedIndex;
      _textPainter.text = TextSpan(
        text: '$lineNo',
        style: isFocused ? _focusedTextStyle : _textStyle,
      );
      _textPainter.layout();
      final textY =
          lineTop + ((paragraph.preferredLineHeight - _textPainter.height) / 2);
      _textPainter.paint(
        canvas,
        Offset(
          offset.dx + size.width - _rightPad - _textPainter.width,
          math.max(lineTop, textY),
        ),
      );
      firstLineIndex += _controller.codeLines[paragraph.index].lineCount;
    }

    // Paint one continuous seamless range wash + left accent rail across the
    // entire visible portion of startLine..endLine (zero seams between lines).
    if (rangeTop != null && rangeBottom != null && rangeBottom > rangeTop) {
      canvas.drawRect(
        Rect.fromLTRB(
          offset.dx,
          rangeTop,
          offset.dx + size.width,
          rangeBottom,
        ),
        tintPaint,
      );
      canvas.drawRect(
        Rect.fromLTRB(
          offset.dx,
          rangeTop,
          offset.dx + _leftRailWidth,
          rangeBottom,
        ),
        railPaint,
      );
    }

    canvas.restore();
  }
}

final class _PolyglotFindBar extends StatelessWidget
    implements PreferredSizeWidget {
  const _PolyglotFindBar({required this.controller, required this.readOnly});

  final CodeFindController controller;
  final bool readOnly;

  @override
  Size get preferredSize =>
      Size(double.infinity, controller.value == null ? 0 : 40);

  @override
  Widget build(BuildContext context) {
    final value = controller.value;
    if (value == null) return const SizedBox.shrink();
    final colors = context.colors;
    final matchCount = value.result?.matches.length ?? 0;
    final currentIdx = value.result != null && matchCount > 0
        ? value.result!.index + 1
        : 0;

    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.escape): controller.close,
        const SingleActivator(LogicalKeyboardKey.enter, shift: true): () {
          controller.previousMatch();
          controller.findInputFocusNode.requestFocus();
        },
      },
      child: Container(
        height: 40,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        decoration: BoxDecoration(
          color: colors.bgSubtle,
          border: Border(bottom: BorderSide(color: colors.borderSubtle)),
        ),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final ultraCompact = constraints.maxWidth < 210;
            final btnPadding = EdgeInsets.all(ultraCompact ? 2 : 4);
            return Row(
              children: [
                if (!ultraCompact) ...[
                  Icon(PolyglotIcons.search, size: 13, color: colors.textMuted),
                  const SizedBox(width: 6),
                ],
                Expanded(
                  child: TextField(
                    controller: controller.findInputController,
                    focusNode: controller.findInputFocusNode,
                    maxLines: 1,
                    style: PolyglotTypography.mono(
                      colors.textPrimary,
                      size: 11.5,
                    ),
                    onSubmitted: (_) {
                      if (HardwareKeyboard.instance.isShiftPressed) {
                        controller.previousMatch();
                      } else {
                        controller.nextMatch();
                      }
                      controller.findInputFocusNode.requestFocus();
                    },
                    decoration: InputDecoration(
                      isDense: true,
                      border: InputBorder.none,
                      hintText: 'Find in file…',
                      hintStyle: PolyglotTypography.mono(
                        colors.textMuted,
                        size: 11.5,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 4),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 58),
                  child: Text(
                    matchCount > 0 ? '$currentIdx/$matchCount' : '0/0',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: PolyglotTypography.monoBadge(
                      colors.textMuted,
                      size: 10.5,
                      weight: FontWeight.w400,
                    ),
                  ),
                ),
                const SizedBox(width: 4),
                PolyglotIconButton(
                  icon: PolyglotIcons.chevronUp,
                  tooltip: 'Previous match (Shift+Enter)',
                  size: 13,
                  padding: btnPadding,
                  onPressed: controller.previousMatch,
                ),
                PolyglotIconButton(
                  icon: PolyglotIcons.chevronDown,
                  tooltip: 'Next match (Enter)',
                  size: 13,
                  padding: btnPadding,
                  onPressed: controller.nextMatch,
                ),
                PolyglotIconButton(
                  icon: PolyglotIcons.close,
                  tooltip: 'Close find (Esc)',
                  size: 13,
                  padding: btnPadding,
                  onPressed: controller.close,
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

final class _MiniSeg extends StatelessWidget {
  const _MiniSeg({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
          decoration: BoxDecoration(
            color: selected ? colors.bgAccentSubtle : Colors.transparent,
            borderRadius: BorderRadius.circular(4),
          ),
          child: Text(
            label,
            style: PolyglotTypography.uiLabel(
              selected ? colors.accentPrimary : colors.textMuted,
              size: 10.5,
              weight: selected ? FontWeight.w600 : FontWeight.w500,
            ),
          ),
        ),
      ),
    );
  }
}
