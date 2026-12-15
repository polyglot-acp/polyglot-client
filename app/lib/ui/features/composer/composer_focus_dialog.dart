import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../agents/agent_profile.dart';
import '../../../agents/composer_attachment.dart';
import '../../../infra/clipboard_image.dart';
import '../../../l10n/l10n.dart';
import '../../../services/app_settings.dart';
import '../../../session/slash_command_catalog.dart';
import '../../design/polyglot_icons.dart';
import '../../design/polyglot_theme.dart';
import '../../design/primitives.dart';
import '../../design/provider_icon.dart';
import '../transcript/markdown_view.dart';
import 'composer_overlays.dart';
import 'markdown_text_controller.dart';

/// Fixed-order drafting modes inside [ComposerFocusDialog].
enum ComposerFocusViewMode { write, split, preview }

/// Generous, responsive focused drafting & live Markdown preview overlay for
/// [ComposerBar], sharing the exact same [TextEditingController], attachments,
/// workflow mode pill, and submission pipeline.
final class ComposerFocusDialog extends StatefulWidget {
  const ComposerFocusDialog({
    super.key,
    required this.controller,
    required this.agentName,
    required this.providerKind,
    required this.onSubmit,
    required this.onStop,
    this.modelLabel,
    this.workspacePath,
    this.attachments = const [],
    this.onAddAttachments,
    this.onRemoveAttachment,
    this.onTapAttachment,
    this.activeWorkflowMode,
    this.onClearWorkflowMode,
    this.isBusy = false,
    this.isBusyListenable,
    this.busySubmitBehavior = BusySubmitBehavior.enterQueuesCtrlEnterSteers,
    this.supportsNativeSteer = false,
    this.queuedPromptCount = 0,
    this.onQueuePrompt,
    this.onInstantSend,
    this.initialPreviewActive = false,
    this.initialMode,
  });

  final TextEditingController controller;
  final String agentName;
  final AgentProviderKind providerKind;
  final String? modelLabel;
  final String? workspacePath;
  final List<ComposerAttachment> attachments;
  final ValueChanged<List<ComposerAttachment>>? onAddAttachments;
  final ValueChanged<String>? onRemoveAttachment;
  final ValueChanged<ComposerAttachment>? onTapAttachment;
  final ComposerWorkflowMode? activeWorkflowMode;
  final VoidCallback? onClearWorkflowMode;
  final bool isBusy;
  final ValueListenable<bool>? isBusyListenable;
  final BusySubmitBehavior busySubmitBehavior;
  final bool supportsNativeSteer;
  final int queuedPromptCount;
  final VoidCallback? onQueuePrompt;
  final VoidCallback? onInstantSend;
  final bool initialPreviewActive;
  final ComposerFocusViewMode? initialMode;
  final VoidCallback onSubmit;
  final VoidCallback onStop;

  /// Opens Focused Composer Mode with Aerospace fade+scale motion.
  ///
  /// Returns `true` if the user submitted the prompt, or `false` if collapsed
  /// via `Esc`, the Collapse control, or clicking outside the backdrop.
  static Future<bool> show(
    BuildContext context, {
    required TextEditingController controller,
    required String agentName,
    required AgentProviderKind providerKind,
    required VoidCallback onSubmit,
    required VoidCallback onStop,
    String? modelLabel,
    String? workspacePath,
    List<ComposerAttachment> attachments = const [],
    ValueChanged<List<ComposerAttachment>>? onAddAttachments,
    ValueChanged<String>? onRemoveAttachment,
    ValueChanged<ComposerAttachment>? onTapAttachment,
    ComposerWorkflowMode? activeWorkflowMode,
    VoidCallback? onClearWorkflowMode,
    bool isBusy = false,
    ValueListenable<bool>? isBusyListenable,
    BusySubmitBehavior busySubmitBehavior =
        BusySubmitBehavior.enterQueuesCtrlEnterSteers,
    bool supportsNativeSteer = false,
    int queuedPromptCount = 0,
    VoidCallback? onQueuePrompt,
    VoidCallback? onInstantSend,
    bool initialPreviewActive = false,
    ComposerFocusViewMode? initialMode,
  }) async {
    final result = await showGeneralDialog<bool>(
      context: context,
      barrierDismissible: true,
      barrierLabel: 'Collapse focused composer',
      barrierColor: Colors.black.withValues(
        alpha: context.isDark ? 0.56 : 0.36,
      ),
      transitionDuration: PolyglotMotion.fast(context),
      pageBuilder: (_, _, _) => ComposerFocusDialog(
        controller: controller,
        agentName: agentName,
        providerKind: providerKind,
        modelLabel: modelLabel,
        workspacePath: workspacePath,
        attachments: attachments,
        onAddAttachments: onAddAttachments,
        onRemoveAttachment: onRemoveAttachment,
        onTapAttachment: onTapAttachment,
        activeWorkflowMode: activeWorkflowMode,
        onClearWorkflowMode: onClearWorkflowMode,
        isBusy: isBusy,
        isBusyListenable: isBusyListenable,
        busySubmitBehavior: busySubmitBehavior,
        supportsNativeSteer: supportsNativeSteer,
        queuedPromptCount: queuedPromptCount,
        onQueuePrompt: onQueuePrompt,
        onInstantSend: onInstantSend,
        initialPreviewActive: initialPreviewActive,
        initialMode: initialMode,
        onSubmit: onSubmit,
        onStop: onStop,
      ),
      transitionBuilder: (_, animation, _, child) {
        final curved = CurvedAnimation(
          parent: animation,
          curve: PolyglotMotion.easeOut,
          reverseCurve: Curves.easeInCubic,
        );
        return FadeTransition(
          opacity: curved,
          child: ScaleTransition(
            scale: Tween<double>(begin: 0.97, end: 1.0).animate(curved),
            child: child,
          ),
        );
      },
    );
    return result ?? false;
  }

  @override
  State<ComposerFocusDialog> createState() => _ComposerFocusDialogState();
}

final class _ComposerFocusDialogState extends State<ComposerFocusDialog> {
  final FocusNode _editorFocusNode = FocusNode(
    debugLabel: 'ComposerFocusDialogEditor',
  );
  final FocusNode _previewFocusNode = FocusNode(
    debugLabel: 'ComposerFocusDialogPreview',
  );
  final ScrollController _editorScrollController = ScrollController();
  final ScrollController _previewScrollController = ScrollController();

  late ComposerFocusViewMode _mode;
  bool _modeInitialized = false;
  late List<ComposerAttachment> _attachments;
  int _attCounter = 0;
  ComposerWorkflowMode? _workflowMode;
  late bool _isBusy;
  TextSelection? _lastValidSelection;

  @override
  void initState() {
    super.initState();
    _attachments = List<ComposerAttachment>.of(widget.attachments);
    _workflowMode = widget.activeWorkflowMode;
    _isBusy = widget.isBusyListenable?.value ?? widget.isBusy;
    if (widget.controller.selection.isValid) {
      _lastValidSelection = widget.controller.selection;
    }
    widget.controller.addListener(_onControllerChanged);
    widget.isBusyListenable?.addListener(_onBusyChanged);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_modeInitialized) {
      _modeInitialized = true;
      if (widget.initialMode != null) {
        _mode = widget.initialMode!;
      } else {
        final viewportWidth = MediaQuery.sizeOf(context).width;
        final dialogWidth = math.min(
          math.max(0.0, viewportWidth - 48.0),
          1080.0,
        );
        if (dialogWidth >= 760.0) {
          _mode = ComposerFocusViewMode.split;
        } else if (widget.initialPreviewActive) {
          _mode = ComposerFocusViewMode.preview;
        } else {
          _mode = ComposerFocusViewMode.write;
        }
      }
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (_mode == ComposerFocusViewMode.preview) {
          _previewFocusNode.requestFocus();
        } else {
          _editorFocusNode.requestFocus();
        }
      });
    }
  }

  @override
  void didUpdateWidget(covariant ComposerFocusDialog oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onControllerChanged);
      widget.controller.addListener(_onControllerChanged);
    }
    if (oldWidget.isBusyListenable != widget.isBusyListenable) {
      oldWidget.isBusyListenable?.removeListener(_onBusyChanged);
      widget.isBusyListenable?.addListener(_onBusyChanged);
      _isBusy = widget.isBusyListenable?.value ?? widget.isBusy;
    } else if (widget.isBusyListenable == null &&
        oldWidget.isBusy != widget.isBusy) {
      _isBusy = widget.isBusy;
    }
    if (!listEquals(oldWidget.attachments, widget.attachments)) {
      _attachments = List<ComposerAttachment>.of(widget.attachments);
    }
    if (oldWidget.activeWorkflowMode != widget.activeWorkflowMode) {
      _workflowMode = widget.activeWorkflowMode;
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onControllerChanged);
    widget.isBusyListenable?.removeListener(_onBusyChanged);
    _editorFocusNode.dispose();
    _previewFocusNode.dispose();
    _editorScrollController.dispose();
    _previewScrollController.dispose();
    super.dispose();
  }

  void _onControllerChanged() {
    if (widget.controller.selection.isValid) {
      _lastValidSelection = widget.controller.selection;
    }
    if (mounted) setState(() {});
  }

  void _onBusyChanged() {
    final next = widget.isBusyListenable?.value ?? widget.isBusy;
    if (!mounted || _isBusy == next) return;
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final latest = widget.isBusyListenable?.value ?? widget.isBusy;
        if (mounted && _isBusy != latest) {
          setState(() => _isBusy = latest);
        }
      });
      return;
    }
    setState(() => _isBusy = next);
  }

  bool get _hasDraft {
    final mode = _workflowMode;
    if (mode != null) {
      return !mode.requiresArgument || widget.controller.text.trim().isNotEmpty;
    }
    return widget.controller.text.trim().isNotEmpty || _attachments.isNotEmpty;
  }

  bool get _canSend => !_isBusy && _hasDraft;

  bool get _canQueueWhileBusy =>
      _isBusy && _hasDraft && widget.onQueuePrompt != null;

  bool get _canInstantSendWhileBusy =>
      _isBusy && _hasDraft && widget.onInstantSend != null;

  void _setMode(ComposerFocusViewMode next) {
    if (_mode == next) return;
    setState(() => _mode = next);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (next == ComposerFocusViewMode.preview) {
        _previewFocusNode.requestFocus();
      } else {
        _editorFocusNode.requestFocus();
      }
    });
  }

  void _restoreSelectionIfNeeded() {
    final current = widget.controller.selection;
    final saved = _lastValidSelection;
    if (!current.isValid && saved != null && saved.isValid) {
      final len = widget.controller.text.length;
      widget.controller.selection = TextSelection(
        baseOffset: saved.baseOffset.clamp(0, len),
        extentOffset: saved.extentOffset.clamp(0, len),
      );
    }
  }

  void _collapse() {
    _restoreSelectionIfNeeded();
    if (mounted && Navigator.of(context).canPop()) {
      Navigator.of(context).pop(false);
    }
  }

  void _triggerSubmit() {
    if (!_canSend) return;
    final onSubmit = widget.onSubmit;
    if (mounted && Navigator.of(context).canPop()) {
      Navigator.of(context).pop(true);
    }
    onSubmit();
  }

  void _triggerQueue() {
    if (!_canQueueWhileBusy) return;
    final onQueue = widget.onQueuePrompt!;
    if (mounted && Navigator.of(context).canPop()) {
      Navigator.of(context).pop(true);
    }
    onQueue();
  }

  void _triggerInstantSend() {
    if (!_canInstantSendWhileBusy) return;
    final onInstant = widget.onInstantSend!;
    if (mounted && Navigator.of(context).canPop()) {
      Navigator.of(context).pop(true);
    }
    onInstant();
  }

  void _handleRemoveAttachment(String id) {
    setState(() => _attachments.removeWhere((a) => a.id == id));
    widget.onRemoveAttachment?.call(id);
  }

  Future<void> _pasteClipboardAttachments() async {
    if (_isBusy) return;
    final payload = await ClipboardImageReader.readNonTextAttachments();
    if (!mounted || payload == null || payload.isEmpty) return;
    final added = await ComposerAttachment.fromClipboardPayload(
      payload,
      nextId: () => 'focus-att-${++_attCounter}',
      workspacePath: widget.workspacePath,
    );
    if (!mounted || added.isEmpty) return;
    setState(() => _attachments.addAll(added));
    widget.onAddAttachments?.call(added);
  }

  void _handleClearWorkflowMode() {
    setState(() => _workflowMode = null);
    widget.onClearWorkflowMode?.call();
    if (_mode != ComposerFocusViewMode.preview) {
      _editorFocusNode.requestFocus();
    }
  }

  void _applyWrap(String prefix, String suffix) {
    MarkdownInputActions.wrapSelection(widget.controller, prefix, suffix);
    _editorFocusNode.requestFocus();
  }

  void _insertCodeBlock() {
    final text = widget.controller.text;
    final sel = widget.controller.selection;
    final start = sel.isValid ? sel.start.clamp(0, text.length) : text.length;
    final end = sel.isValid ? sel.end.clamp(0, text.length) : text.length;
    final selected = text.substring(start, end);

    final needsLeadingNewline = start > 0 && text[start - 1] != '\n';
    final needsTrailingNewline = end < text.length && text[end] != '\n';
    final prefix = '${needsLeadingNewline ? '\n' : ''}```\n';
    final suffix = '\n```${needsTrailingNewline ? '\n' : ''}';
    final updated =
        '${text.substring(0, start)}$prefix$selected$suffix${text.substring(end)}';
    final nextStart = start + prefix.length;
    final nextEnd = nextStart + selected.length;
    widget.controller.value = TextEditingValue(
      text: updated,
      selection: TextSelection(baseOffset: nextStart, extentOffset: nextEnd),
    );
    _editorFocusNode.requestFocus();
  }

  void _toggleLinePrefix(String prefix) {
    final text = widget.controller.text;
    final sel = widget.controller.selection;
    final rawStart = sel.isValid
        ? sel.start.clamp(0, text.length)
        : text.length;
    final rawEnd = sel.isValid ? sel.end.clamp(0, text.length) : text.length;
    final effectiveEnd =
        rawEnd > rawStart && rawEnd > 0 && text[rawEnd - 1] == '\n'
        ? rawEnd - 1
        : rawEnd;

    final prevNewline = rawStart > 0 ? text.lastIndexOf('\n', rawStart - 1) : -1;
    final lineStart = prevNewline >= 0 ? prevNewline + 1 : 0;
    final nextNewline = text.indexOf('\n', effectiveEnd);
    final lineEnd = nextNewline >= 0 ? nextNewline : text.length;

    final block = text.substring(lineStart, lineEnd);
    final lines = block.split('\n');
    final hasNonEmptyLine = lines.any((line) => line.trim().isNotEmpty);
    final allPrefixed = lines
        .where((line) => !hasNonEmptyLine || line.trim().isNotEmpty)
        .every((line) => line.startsWith(prefix));

    final updatedLines = <String>[];
    var firstLineDelta = 0;
    var totalDelta = 0;

    for (var i = 0; i < lines.length; i++) {
      final line = lines[i];
      if (allPrefixed) {
        if (line.startsWith(prefix)) {
          updatedLines.add(line.substring(prefix.length));
          if (i == 0) firstLineDelta = -prefix.length;
          totalDelta -= prefix.length;
        } else {
          updatedLines.add(line);
        }
      } else {
        if (!hasNonEmptyLine || line.trim().isNotEmpty) {
          updatedLines.add('$prefix$line');
          if (i == 0) firstLineDelta = prefix.length;
          totalDelta += prefix.length;
        } else {
          updatedLines.add(line);
        }
      }
    }

    final replacement = updatedLines.join('\n');
    final updated =
        '${text.substring(0, lineStart)}$replacement${text.substring(lineEnd)}';
    final nextStart = (rawStart + firstLineDelta).clamp(
      lineStart,
      lineStart + replacement.length,
    );
    final nextEnd = (rawEnd + totalDelta).clamp(
      nextStart,
      lineStart + replacement.length,
    );

    widget.controller.value = TextEditingValue(
      text: updated,
      selection: TextSelection(baseOffset: nextStart, extentOffset: nextEnd),
    );
    _editorFocusNode.requestFocus();
  }

  KeyEventResult _handleEditorKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;

    final composing = widget.controller.value.composing;
    final isComposing = composing.isValid && !composing.isCollapsed;

    if (event.logicalKey == LogicalKeyboardKey.escape) {
      if (isComposing) return KeyEventResult.ignored;
      _collapse();
      return KeyEventResult.handled;
    }

    final primaryDown = Platform.isMacOS
        ? HardwareKeyboard.instance.isMetaPressed
        : HardwareKeyboard.instance.isControlPressed;
    final altDown = HardwareKeyboard.instance.isAltPressed;
    final shiftDown = HardwareKeyboard.instance.isShiftPressed;

    final isEnter =
        event.logicalKey == LogicalKeyboardKey.enter ||
        event.logicalKey == LogicalKeyboardKey.numpadEnter;

    if (isEnter && primaryDown && !altDown) {
      if (isComposing) return KeyEventResult.ignored;
      if (_canSend) {
        _triggerSubmit();
      }
      return KeyEventResult.handled;
    }

    if (primaryDown && !altDown) {
      if (!shiftDown && event.logicalKey == LogicalKeyboardKey.keyV) {
        if (ClipboardImageReader.hasNonTextAttachmentSync()) {
          unawaited(_pasteClipboardAttachments());
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      }
      if (shiftDown && event.logicalKey == LogicalKeyboardKey.keyE) {
        _collapse();
        return KeyEventResult.handled;
      }
      if (!shiftDown && event.logicalKey == LogicalKeyboardKey.keyB) {
        MarkdownInputActions.wrapSelection(widget.controller, '**', '**');
        return KeyEventResult.handled;
      }
      if (!shiftDown && event.logicalKey == LogicalKeyboardKey.keyI) {
        MarkdownInputActions.wrapSelection(widget.controller, '*', '*');
        return KeyEventResult.handled;
      }
      if (!shiftDown && event.logicalKey == LogicalKeyboardKey.keyE) {
        MarkdownInputActions.wrapSelection(widget.controller, '`', '`');
        return KeyEventResult.handled;
      }
      if (shiftDown && event.logicalKey == LogicalKeyboardKey.keyK) {
        unawaited(MarkdownInputActions.insertLink(widget.controller));
        return KeyEventResult.handled;
      }
    }

    // Ergonomic long-form drafting: plain Enter (and Shift+Enter) inserts a
    // newline with smart Markdown list/blockquote continuation.
    if (isEnter && !primaryDown && !altDown) {
      if (isComposing) return KeyEventResult.ignored;
      if (MarkdownInputActions.handleSmartNewline(widget.controller)) {
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }

    return KeyEventResult.ignored;
  }

  KeyEventResult _handleDialogKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;

    final composing = widget.controller.value.composing;
    if (composing.isValid && !composing.isCollapsed) {
      return KeyEventResult.ignored;
    }

    if (event.logicalKey == LogicalKeyboardKey.escape) {
      _collapse();
      return KeyEventResult.handled;
    }

    final primaryDown = Platform.isMacOS
        ? HardwareKeyboard.instance.isMetaPressed
        : HardwareKeyboard.instance.isControlPressed;
    final altDown = HardwareKeyboard.instance.isAltPressed;
    final shiftDown = HardwareKeyboard.instance.isShiftPressed;

    final isEnter =
        event.logicalKey == LogicalKeyboardKey.enter ||
        event.logicalKey == LogicalKeyboardKey.numpadEnter;
    if (isEnter && primaryDown && !altDown) {
      if (_isBusy) {
        if (shiftDown && _canInstantSendWhileBusy) {
          _triggerInstantSend();
        } else if (widget.busySubmitBehavior ==
            BusySubmitBehavior.enterSteersCtrlEnterQueues) {
          if (_canInstantSendWhileBusy) {
            _triggerInstantSend();
          } else if (_canQueueWhileBusy) {
            _triggerQueue();
          }
        } else {
          if (_canQueueWhileBusy) {
            _triggerQueue();
          } else if (_canInstantSendWhileBusy) {
            _triggerInstantSend();
          }
        }
        return KeyEventResult.handled;
      }
      if (_canSend) {
        _triggerSubmit();
      }
      return KeyEventResult.handled;
    }

    if (primaryDown &&
        !altDown &&
        shiftDown &&
        event.logicalKey == LogicalKeyboardKey.keyE) {
      _collapse();
      return KeyEventResult.handled;
    }

    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final isDark = context.isDark;
    final viewport = MediaQuery.sizeOf(context);
    final availableHeight = math.max(260.0, viewport.height - 48.0);
    final targetHeight = (viewport.height * 0.84).clamp(380.0, 780.0);
    final dialogHeight = math.min(targetHeight, availableHeight);

    return Focus(
      skipTraversal: true,
      onKeyEvent: _handleDialogKeyEvent,
      child: Dialog(
        backgroundColor: Colors.transparent,
        elevation: 0,
        insetPadding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1080),
          child: SizedBox(
            width: double.infinity,
            height: dialogHeight,
            child: LayoutBuilder(
              builder: (context, constraints) {
                final dialogWidth = constraints.maxWidth;
                final showToolbar = _mode != ComposerFocusViewMode.preview;
                final hasContextStrip =
                    _workflowMode != null || _attachments.isNotEmpty;

                return Container(
                  decoration: BoxDecoration(
                    color: colors.bgElevated,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: colors.borderStrong.withValues(alpha: 0.85),
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(
                          alpha: isDark ? 0.52 : 0.16,
                        ),
                        offset: const Offset(0, 22),
                        blurRadius: 48,
                        spreadRadius: -10,
                      ),
                    ],
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _buildHeader(colors, dialogWidth: dialogWidth),
                      Divider(
                        height: 1,
                        thickness: 1,
                        color: colors.borderSubtle.withValues(alpha: 0.6),
                      ),
                      if (hasContextStrip)
                        _buildContextStrip(colors, dialogWidth: dialogWidth),
                      if (showToolbar) ...[
                        _buildFormattingToolbar(
                          colors,
                          isDark: isDark,
                          dialogWidth: dialogWidth,
                        ),
                        Divider(
                          height: 1,
                          thickness: 1,
                          color: colors.borderSubtle.withValues(alpha: 0.45),
                        ),
                      ],
                      Expanded(
                        child: _buildBody(
                          colors,
                          isDark: isDark,
                          dialogWidth: dialogWidth,
                        ),
                      ),
                      Divider(
                        height: 1,
                        thickness: 1,
                        color: colors.borderSubtle.withValues(alpha: 0.6),
                      ),
                      _buildFooter(colors, dialogWidth: dialogWidth),
                    ],
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildHeader(PolyglotColors colors, {required double dialogWidth}) {
    final compact = dialogWidth < 680;
    final showModel =
        widget.modelLabel != null &&
        widget.modelLabel!.trim().isNotEmpty &&
        dialogWidth >= 740;

    return Container(
      padding: EdgeInsets.fromLTRB(compact ? 12 : 16, 9, compact ? 10 : 12, 9),
      color: colors.bgSubtle,
      child: Row(
        children: [
          Expanded(
            child: Row(
              children: [
                ProviderIcon(
                  kind: widget.providerKind,
                  size: 15,
                  branded: true,
                ),
                const SizedBox(width: 8),
                Flexible(
                  child: Text(
                    widget.agentName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: PolyglotTypography.uiLabel(
                      colors.textPrimary,
                      size: 13,
                      weight: FontWeight.w600,
                    ),
                  ),
                ),
                if (showModel) ...[
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    child: Text(
                      '·',
                      style: PolyglotTypography.uiLabel(
                        colors.textMuted,
                        size: 12,
                      ),
                    ),
                  ),
                  Flexible(
                    child: Text(
                      widget.modelLabel!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: PolyglotTypography.uiLabel(
                        colors.textSecondary,
                        size: 12,
                        weight: FontWeight.w400,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: 10),
          _FocusModeSegmentedSwitcher(
            mode: _mode,
            compact: compact,
            onChanged: _setMode,
          ),
          const SizedBox(width: 8),
          PolyglotIconButton(
            icon: Icons.close_fullscreen_rounded,
            tooltip: 'Collapse focused mode (Esc)',
            size: 14.5,
            padding: const EdgeInsets.all(6),
            onPressed: _collapse,
          ),
        ],
      ),
    );
  }

  Widget _buildContextStrip(
    PolyglotColors colors, {
    required double dialogWidth,
  }) {
    final horizontalPad = dialogWidth < 680 ? 14.0 : 18.0;
    return Container(
      padding: EdgeInsets.fromLTRB(horizontalPad, 9, horizontalPad, 2),
      color: colors.bgElevated,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (_workflowMode != null) _buildWorkflowPill(colors, _workflowMode!),
          if (_attachments.isNotEmpty)
            ComposerAttachmentStrip(
              attachments: _attachments,
              onTapAttachment: widget.onTapAttachment,
              onRemove: _handleRemoveAttachment,
              maxVisible: dialogWidth >= 760 ? 5 : 3,
            ),
        ],
      ),
    );
  }

  Widget _buildWorkflowPill(PolyglotColors colors, ComposerWorkflowMode mode) {
    final icon = switch (mode) {
      ComposerWorkflowMode.goal => Icons.flag_outlined,
      ComposerWorkflowMode.plan => PolyglotIcons.plan,
      ComposerWorkflowMode.browser => Icons.language_rounded,
      ComposerWorkflowMode.schedule => Icons.schedule_rounded,
      ComposerWorkflowMode.teamwork => Icons.groups_outlined,
      ComposerWorkflowMode.boost => PolyglotIcons.spark,
    };
    return Padding(
      padding: const EdgeInsets.only(bottom: 7),
      child: Container(
        padding: const EdgeInsets.fromLTRB(8, 3.5, 6, 3.5),
        decoration: BoxDecoration(
          color: colors.bgAccentSubtle,
          borderRadius: BorderRadius.circular(7),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 13, color: colors.accentPrimary),
            const SizedBox(width: 5),
            Text(
              mode.label,
              style: PolyglotTypography.uiLabel(
                colors.accentPrimary,
                size: 11,
                weight: FontWeight.w600,
              ),
            ),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                mode.subtitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: PolyglotTypography.uiLabel(
                  colors.textSecondary,
                  size: 11,
                  weight: FontWeight.w400,
                ),
              ),
            ),
            if (widget.onClearWorkflowMode != null) ...[
              const SizedBox(width: 6),
              Tooltip(
                message: 'Exit ${mode.label}',
                child: MouseRegion(
                  cursor: SystemMouseCursors.click,
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: _handleClearWorkflowMode,
                    child: Padding(
                      padding: const EdgeInsets.all(2),
                      child: Icon(
                        PolyglotIcons.close,
                        size: 12,
                        color: colors.textMuted,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildFormattingToolbar(
    PolyglotColors colors, {
    required bool isDark,
    required double dialogWidth,
  }) {
    final mod = Platform.isMacOS ? '⌘' : 'Ctrl+';
    final horizontalPad = dialogWidth < 680 ? 12.0 : 16.0;

    return Container(
      padding: EdgeInsets.symmetric(horizontal: horizontalPad, vertical: 5),
      color: colors.bgSubtle.withValues(alpha: isDark ? 0.48 : 0.6),
      child: Row(
        children: [
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _FormatToolButton(
                    label: 'B',
                    tooltip: 'Bold (${mod}B)',
                    textStyle: PolyglotTypography.uiLabel(
                      colors.textPrimary,
                      size: 12,
                      weight: FontWeight.w700,
                    ),
                    onTap: () => _applyWrap('**', '**'),
                  ),
                  const SizedBox(width: 2),
                  _FormatToolButton(
                    label: 'I',
                    tooltip: 'Italic (${mod}I)',
                    textStyle: PolyglotTypography.displayTitle(
                      colors.textPrimary,
                    ).copyWith(
                      fontSize: 13.5,
                      height: 1.15,
                      fontWeight: FontWeight.w500,
                      fontStyle: FontStyle.italic,
                    ),
                    onTap: () => _applyWrap('*', '*'),
                  ),
                  const SizedBox(width: 2),
                  _FormatToolButton(
                    label: '`',
                    tooltip: 'Inline code (${mod}E)',
                    textStyle: PolyglotTypography.monoBadge(
                      colors.textPrimary,
                      size: 12,
                      weight: FontWeight.w600,
                    ),
                    onTap: () => _applyWrap('`', '`'),
                  ),
                  const SizedBox(width: 2),
                  _FormatToolButton(
                    label: '{ }',
                    tooltip: 'Fenced code block',
                    textStyle: PolyglotTypography.monoBadge(
                      colors.textPrimary,
                      size: 11,
                      weight: FontWeight.w500,
                    ),
                    onTap: _insertCodeBlock,
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    child: Container(
                      width: 1,
                      height: 14,
                      color: colors.borderSubtle.withValues(alpha: 0.7),
                    ),
                  ),
                  _FormatToolButton(
                    label: '•',
                    tooltip: 'Bullet list',
                    textStyle: PolyglotTypography.uiLabel(
                      colors.textPrimary,
                      size: 14,
                      weight: FontWeight.w600,
                    ),
                    onTap: () => _toggleLinePrefix('- '),
                  ),
                  const SizedBox(width: 2),
                  _FormatToolButton(
                    label: '>',
                    tooltip: 'Blockquote',
                    textStyle: PolyglotTypography.monoBadge(
                      colors.textPrimary,
                      size: 12,
                      weight: FontWeight.w600,
                    ),
                    onTap: () => _toggleLinePrefix('> '),
                  ),
                ],
              ),
            ),
          ),
          if (_mode == ComposerFocusViewMode.split && dialogWidth >= 680) ...[
            const SizedBox(width: 10),
            Text(
              'LIVE PREVIEW',
              style: PolyglotTypography.monoBadge(
                colors.textMuted,
                size: 10,
                weight: FontWeight.w500,
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildBody(
    PolyglotColors colors, {
    required bool isDark,
    required double dialogWidth,
  }) {
    final showEditor = _mode != ComposerFocusViewMode.preview;
    final showPreview = _mode != ComposerFocusViewMode.write;
    final isSplit = _mode == ComposerFocusViewMode.split;

    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (showEditor)
          Expanded(
            key: const ValueKey<String>('focus-editor-pane'),
            child: _buildEditorPane(
              colors,
              padding: EdgeInsets.all(isSplit && dialogWidth < 680 ? 16 : 20),
            ),
          ),
        if (isSplit)
          Container(
            key: const ValueKey<String>('focus-split-divider'),
            width: 1,
            color: colors.borderSubtle.withValues(alpha: 0.65),
          ),
        if (showPreview)
          Expanded(
            key: const ValueKey<String>('focus-preview-pane'),
            child: Focus(
              focusNode: _previewFocusNode,
              skipTraversal: showEditor,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: isSplit
                      ? colors.bgSubtle.withValues(alpha: isDark ? 0.36 : 0.42)
                      : colors.bgElevated,
                ),
                child: GestureDetector(
                  behavior: HitTestBehavior.translucent,
                  onTap: showEditor ? null : _previewFocusNode.requestFocus,
                  child: _buildPreviewPane(
                    colors,
                    padding: EdgeInsets.all(
                      isSplit ? (dialogWidth < 680 ? 16 : 20) : 24,
                    ),
                    constrainReadWidth: !isSplit,
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildEditorPane(
    PolyglotColors colors, {
    required EdgeInsets padding,
  }) => Focus(
    onKeyEvent: _handleEditorKeyEvent,
    child: Scrollbar(
      controller: _editorScrollController,
      child: TextField(
        controller: widget.controller,
        focusNode: _editorFocusNode,
        scrollController: _editorScrollController,
        expands: true,
        minLines: null,
        maxLines: null,
        textAlignVertical: TextAlignVertical.top,
        keyboardType: TextInputType.multiline,
        textInputAction: TextInputAction.newline,
        style: PolyglotTypography.body(colors.textPrimary, size: 14.5),
        decoration: InputDecoration(
          border: InputBorder.none,
          contentPadding: padding,
          hintText:
              _workflowMode?.hintText ??
              'Draft your prompt in Markdown… headings, lists, tables, code blocks, \$LaTeX\$, Mermaid diagrams',
          hintStyle: PolyglotTypography.body(colors.textMuted, size: 14.5),
        ),
      ),
    ),
  );

  Widget _buildPreviewPane(
    PolyglotColors colors, {
    required EdgeInsets padding,
    required bool constrainReadWidth,
  }) {
    final text = widget.controller.text;
    if (text.trim().isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(PolyglotIcons.read, size: 22, color: colors.textMuted),
              const SizedBox(height: 10),
              Text(
                'Live Markdown preview',
                style: PolyglotTypography.uiLabel(
                  colors.textSecondary,
                  size: 13,
                  weight: FontWeight.w500,
                ),
              ),
              const SizedBox(height: 4),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 320),
                child: Text(
                  'Headings, lists, tables, code cards, \$LaTeX\$, and Mermaid diagrams render here as you type.',
                  textAlign: TextAlign.center,
                  style: PolyglotTypography.uiLabel(
                    colors.textMuted,
                    size: 11.5,
                    weight: FontWeight.w400,
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }

    final view = PolyglotMarkdownView(
      data: text,
      workspacePath: widget.workspacePath,
      selectable: true,
    );

    return Scrollbar(
      controller: _previewScrollController,
      child: SingleChildScrollView(
        controller: _previewScrollController,
        padding: padding,
        child: constrainReadWidth
            ? Align(
                alignment: Alignment.topCenter,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 820),
                  child: SizedBox(width: double.infinity, child: view),
                ),
              )
            : SizedBox(width: double.infinity, child: view),
      ),
    );
  }

  Widget _buildFooter(PolyglotColors colors, {required double dialogWidth}) {
    final text = widget.controller.text;
    final lines = text.isEmpty ? 0 : text.split('\n').length;
    final words = _countWords(text);
    final chars = text.length;
    final countSummary =
        '${_formatInt(lines)} ${lines == 1 ? 'line' : 'lines'} · '
        '${_formatInt(words)} ${words == 1 ? 'word' : 'words'} · '
        '${_formatInt(chars)} ${chars == 1 ? 'char' : 'chars'}';

    final sendKey = Platform.isMacOS ? '⌘Enter' : 'Ctrl+Enter';
    final keyHint = _isBusy && widget.onQueuePrompt != null
        ? 'Enter newline · $sendKey queue · Esc collapse'
        : 'Enter newline · $sendKey send · Esc collapse';
    final wideFooter = dialogWidth >= 860;
    final compactButtons = dialogWidth < 460;

    return Container(
      padding: EdgeInsets.fromLTRB(
        dialogWidth < 680 ? 12 : 16,
        9,
        dialogWidth < 680 ? 12 : 14,
        9,
      ),
      color: colors.bgSubtle,
      child: Row(
        children: [
          Expanded(
            child: wideFooter
                ? Row(
                    children: [
                      Text(
                        countSummary,
                        maxLines: 1,
                        softWrap: false,
                        style: PolyglotTypography.monoBadge(
                          colors.textSecondary,
                          size: 11,
                          weight: FontWeight.w400,
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        child: Text(
                          '·',
                          style: PolyglotTypography.uiLabel(
                            colors.textMuted,
                            size: 11,
                          ),
                        ),
                      ),
                      Flexible(
                        child: Text(
                          keyHint,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: PolyglotTypography.uiLabel(
                            colors.textMuted,
                            size: 11,
                            weight: FontWeight.w400,
                          ),
                        ),
                      ),
                    ],
                  )
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        countSummary,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: PolyglotTypography.monoBadge(
                          colors.textSecondary,
                          size: 10.5,
                          weight: FontWeight.w400,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        keyHint,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: PolyglotTypography.uiLabel(
                          colors.textMuted,
                          size: 10.5,
                          weight: FontWeight.w400,
                        ),
                      ),
                    ],
                  ),
          ),
          const SizedBox(width: 12),
          _FooterCollapseButton(compact: compactButtons, onTap: _collapse),
          const SizedBox(width: 8),
          _FooterActionButton(
            isBusy: _isBusy,
            canSend: _canSend,
            canQueue: _canQueueWhileBusy,
            canInstantSend: _canInstantSendWhileBusy,
            supportsNativeSteer: widget.supportsNativeSteer,
            onSubmit: _triggerSubmit,
            onQueue: _triggerQueue,
            onInstantSend: _triggerInstantSend,
            onStop: widget.onStop,
          ),
        ],
      ),
    );
  }

  static int _countWords(String text) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return 0;
    return trimmed.split(RegExp(r'\s+')).length;
  }

  static String _formatInt(int value) {
    final s = value.toString();
    if (s.length <= 3) return s;
    final buf = StringBuffer();
    final lead = s.length % 3;
    if (lead > 0) {
      buf.write(s.substring(0, lead));
    }
    for (var i = lead; i < s.length; i += 3) {
      if (buf.isNotEmpty) buf.write(',');
      buf.write(s.substring(i, i + 3));
    }
    return buf.toString();
  }
}

/// Fixed-order segmented switcher (`Write | Split | Preview`).
/// Option order NEVER changes when clicked; only the active highlight moves.
final class _FocusModeSegmentedSwitcher extends StatelessWidget {
  const _FocusModeSegmentedSwitcher({
    required this.mode,
    required this.compact,
    required this.onChanged,
  });

  final ComposerFocusViewMode mode;
  final bool compact;
  final ValueChanged<ComposerFocusViewMode> onChanged;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Container(
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(
        color: colors.bgCanvas,
        borderRadius: BorderRadius.circular(7),
        border: Border.all(color: colors.borderSubtle.withValues(alpha: 0.7)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _SegmentPill(
            label: context.l10n.composerWriteTab,
            icon: compact ? null : PolyglotIcons.edit,
            selected: mode == ComposerFocusViewMode.write,
            onTap: () => onChanged(ComposerFocusViewMode.write),
          ),
          _SegmentPill(
            label: context.l10n.composerSplitTab,
            icon: compact ? null : PolyglotIcons.contextPanel,
            selected: mode == ComposerFocusViewMode.split,
            onTap: () => onChanged(ComposerFocusViewMode.split),
          ),
          _SegmentPill(
            label: context.l10n.composerPreviewTab,
            icon: compact ? null : PolyglotIcons.read,
            selected: mode == ComposerFocusViewMode.preview,
            onTap: () => onChanged(ComposerFocusViewMode.preview),
          ),
        ],
      ),
    );
  }
}

final class _SegmentPill extends StatefulWidget {
  const _SegmentPill({
    required this.label,
    required this.selected,
    required this.onTap,
    this.icon,
  });

  final String label;
  final IconData? icon;
  final bool selected;
  final VoidCallback onTap;

  @override
  State<_SegmentPill> createState() => _SegmentPillState();
}

final class _SegmentPillState extends State<_SegmentPill> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final fg = widget.selected
        ? colors.accentPrimary
        : (_hovered ? colors.textPrimary : colors.textSecondary);

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: Container(
          padding: EdgeInsets.symmetric(
            horizontal: widget.icon != null ? 9 : 8,
            vertical: 4,
          ),
          decoration: BoxDecoration(
            color: widget.selected
                ? colors.bgAccentSubtle
                : (_hovered
                      ? colors.bgHover.withValues(alpha: 0.65)
                      : Colors.transparent),
            borderRadius: BorderRadius.circular(5),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (widget.icon != null) ...[
                Icon(widget.icon, size: 12, color: fg),
                const SizedBox(width: 4.5),
              ],
              Text(
                widget.label,
                maxLines: 1,
                softWrap: false,
                style: PolyglotTypography.uiLabel(
                  fg,
                  size: 11.5,
                  weight: widget.selected ? FontWeight.w600 : FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

final class _FormatToolButton extends StatefulWidget {
  const _FormatToolButton({
    required this.label,
    required this.tooltip,
    required this.textStyle,
    required this.onTap,
  });

  final String label;
  final String tooltip;
  final TextStyle textStyle;
  final VoidCallback onTap;

  @override
  State<_FormatToolButton> createState() => _FormatToolButtonState();
}

final class _FormatToolButtonState extends State<_FormatToolButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Tooltip(
      message: widget.tooltip,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: Container(
            constraints: const BoxConstraints(minWidth: 26, minHeight: 24),
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: _hovered ? colors.bgHover : Colors.transparent,
              borderRadius: BorderRadius.circular(5),
            ),
            child: Text(
              widget.label,
              maxLines: 1,
              softWrap: false,
              style: widget.textStyle.copyWith(
                color: _hovered ? colors.textPrimary : colors.textSecondary,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

final class _FooterCollapseButton extends StatefulWidget {
  const _FooterCollapseButton({required this.compact, required this.onTap});

  final bool compact;
  final VoidCallback onTap;

  @override
  State<_FooterCollapseButton> createState() => _FooterCollapseButtonState();
}

final class _FooterCollapseButtonState extends State<_FooterCollapseButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final fg = _hovered ? colors.textPrimary : colors.textSecondary;

    return Tooltip(
      message: 'Collapse to inline composer (Esc)',
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: Container(
            padding: EdgeInsets.symmetric(
              horizontal: widget.compact ? 8 : 10,
              vertical: 6,
            ),
            decoration: BoxDecoration(
              color: _hovered
                  ? colors.bgHover
                  : colors.bgHover.withValues(alpha: 0.55),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.close_fullscreen_rounded, size: 13, color: fg),
                if (!widget.compact) ...[
                  const SizedBox(width: 5),
                  Text(
                    'Collapse',
                    maxLines: 1,
                    softWrap: false,
                    style: PolyglotTypography.uiLabel(
                      fg,
                      size: 12,
                      weight: FontWeight.w500,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

final class _FooterActionButton extends StatelessWidget {
  const _FooterActionButton({
    required this.isBusy,
    required this.canSend,
    required this.onSubmit,
    required this.onStop,
    this.canQueue = false,
    this.canInstantSend = false,
    this.supportsNativeSteer = false,
    this.onQueue,
    this.onInstantSend,
  });

  final bool isBusy;
  final bool canSend;
  final bool canQueue;
  final bool canInstantSend;
  final bool supportsNativeSteer;
  final VoidCallback onSubmit;
  final VoidCallback? onQueue;
  final VoidCallback? onInstantSend;
  final VoidCallback onStop;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    if (isBusy) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (canQueue && onQueue != null) ...[
            Tooltip(
              message: Platform.isMacOS
                  ? 'Queue follow-up prompt (⌘Enter)'
                  : 'Queue follow-up prompt (Ctrl+Enter)',
              child: MouseRegion(
                cursor: SystemMouseCursors.click,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: onQueue,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 6,
                    ),
                    decoration: BoxDecoration(
                      color: colors.accentPrimary,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.queue_play_next_rounded,
                          size: 13,
                          color: colors.accentOnPrimary,
                        ),
                        const SizedBox(width: 5),
                        Text(
                          'Queue',
                          style: PolyglotTypography.uiLabel(
                            colors.accentOnPrimary,
                            size: 12,
                            weight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 6),
          ],
          if (canInstantSend && onInstantSend != null) ...[
            Tooltip(
              message: supportsNativeSteer
                  ? 'Steer active turn immediately'
                  : 'Interrupt active turn & send immediately',
              child: MouseRegion(
                cursor: SystemMouseCursors.click,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: onInstantSend,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 9,
                      vertical: 6,
                    ),
                    decoration: BoxDecoration(
                      color: colors.bgAccentSubtle,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.keyboard_return_rounded,
                          color: colors.accentPrimary,
                          size: 13.5,
                        ),
                        const SizedBox(width: 4),
                        Text(
                          supportsNativeSteer ? 'Steer' : 'Send now',
                          style: PolyglotTypography.uiLabel(
                            colors.accentPrimary,
                            size: 12,
                            weight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 6),
          ],
          MouseRegion(
            cursor: SystemMouseCursors.click,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: onStop,
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 6,
                ),
                decoration: BoxDecoration(
                  color: colors.bgHover,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      PolyglotIcons.stop,
                      size: 13,
                      color: colors.statusDanger,
                    ),
                    const SizedBox(width: 5),
                    Text(
                      'Stop',
                      style: PolyglotTypography.uiLabel(
                        colors.textPrimary,
                        size: 12,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      );
    }

    final radius = BorderRadius.circular(8);
    return Tooltip(
      message: Platform.isMacOS ? 'Send prompt (⌘Enter)' : 'Send prompt (Ctrl+Enter)',
      child: MouseRegion(
        cursor: canSend ? SystemMouseCursors.click : SystemMouseCursors.basic,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: canSend ? onSubmit : null,
          child: Stack(
            fit: StackFit.passthrough,
            children: [
              Positioned.fill(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: colors.bgHover,
                    borderRadius: radius,
                  ),
                ),
              ),
              Positioned.fill(
                child: AnimatedOpacity(
                  opacity: canSend ? 1.0 : 0.0,
                  duration: PolyglotMotion.fast(context),
                  curve: PolyglotMotion.easeOut,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: colors.accentPrimary,
                      borderRadius: radius,
                    ),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      PolyglotIcons.send,
                      size: 13.5,
                      color: canSend
                          ? colors.accentOnPrimary
                          : colors.textMuted,
                    ),
                    const SizedBox(width: 5),
                    Text(
                      'Send',
                      maxLines: 1,
                      softWrap: false,
                      style: PolyglotTypography.uiLabel(
                        canSend ? colors.accentOnPrimary : colors.textMuted,
                        size: 12,
                        weight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
