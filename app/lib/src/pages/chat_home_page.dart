import 'dart:async';

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yingzao_ui/yingzao_ui.dart';

import '../shell/chat_shell_controller.dart';

/// Thin Desktop chat page binding [ChatShellController] to the shared
/// `yingzao_ui` components, keyboard shortcuts, and persisted per-key drafts.
///
/// Zero `polyglot_core`, `sqlite3`, or `dart:io` imports.
class ChatHomePage extends StatefulWidget {
  const ChatHomePage({super.key, required this.controller});

  final ChatShellController controller;

  @override
  State<ChatHomePage> createState() => _ChatHomePageState();
}

class _ChatHomePageState extends State<ChatHomePage> {
  final MarkdownEditingController _promptController =
      MarkdownEditingController();
  final ScrollController _composerScrollController = ScrollController();
  final LinkInspectorController _linkInspectorController =
      LinkInspectorController();
  final FocusScopeNode _pageFocusScope = FocusScopeNode();
  late final FocusNode _promptFocusNode;

  late String _trackedDraftKey;
  int _composerEpoch = 0;
  bool _submittingPrompt = false;
  bool _restoringDraft = false;
  bool _hasNonEmptyDraft = false;

  static final RegExp _kListPrefixRe = RegExp(r'^(\s*(?:[-*+]|(\d+)\.)\s+)');

  @override
  void initState() {
    super.initState();
    _trackedDraftKey = widget.controller.activeDraftKey;
    _promptFocusNode = FocusNode(onKeyEvent: _handleComposerKey);
    _promptController.addListener(_onPromptTextChanged);
    widget.controller.addListener(_onControllerChanged);
    _restoreDraftFor(_trackedDraftKey, resetEditor: false);
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onControllerChanged);
    _promptController.removeListener(_onPromptTextChanged);
    _linkInspectorController.dispose();
    _pageFocusScope.dispose();
    _promptController.dispose();
    _composerScrollController.dispose();
    _promptFocusNode.dispose();
    super.dispose();
  }

  void _onPromptTextChanged() {
    final nonEmpty = _promptController.text.trim().isNotEmpty;
    if (nonEmpty != _hasNonEmptyDraft) {
      setState(() => _hasNonEmptyDraft = nonEmpty);
    }
    if (!_restoringDraft) {
      widget.controller.saveDraft(_trackedDraftKey, _promptController.text);
    }
  }

  void _restoreDraftFor(String key, {required bool resetEditor}) {
    final restored = widget.controller.readDraft(key);
    _restoringDraft = true;
    try {
      _promptController.value = TextEditingValue(
        text: restored,
        selection: TextSelection.collapsed(offset: restored.length),
      );
    } finally {
      _restoringDraft = false;
    }
    _hasNonEmptyDraft = restored.trim().isNotEmpty;
    if (resetEditor) {
      // Incrementing the TextField key creates a fresh UndoHistory, selection,
      // composing state, and scroll viewport so Ctrl+Z never leaks across chats.
      setState(() => _composerEpoch++);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _composerScrollController.hasClients) {
          _composerScrollController.jumpTo(0.0);
        }
      });
    }
  }

  void _onControllerChanged() {
    final nextKey = widget.controller.activeDraftKey;
    if (nextKey == _trackedDraftKey) return;

    final prevKey = _trackedDraftKey;
    final wasBlank = prevKey.startsWith('w:');
    _trackedDraftKey = nextKey;

    if (_submittingPrompt && wasBlank && nextKey.startsWith('s:')) {
      // First-prompt submission migrated blank workspace draft -> new session:
      // keep the current composer live so edits made during handshake save
      // straight into the new session key.
      return;
    }

    _restoreDraftFor(nextKey, resetEditor: true);
  }

  /// Scrolls the Composer viewport just enough to keep the real caret visible
  /// (`C06`) — delegates to Flutter's `EditableTextState.bringIntoView` and
  /// compares scroll-adjusted `getLocalRectForCaret()` against `[0, viewport]`.
  void _scrollComposerToCaret(int caretOffset) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_composerScrollController.hasClients) return;
      final safeOffset = caretOffset.clamp(0, _promptController.text.length);
      final focusCtx = _promptFocusNode.context;
      if (focusCtx != null) {
        EditableTextState? editableState;
        void findEditableState(Element el) {
          if (editableState != null) return;
          if (el is StatefulElement && el.state is EditableTextState) {
            editableState = el.state as EditableTextState;
            return;
          }
          el.visitChildren(findEditableState);
        }

        if (focusCtx is Element) {
          findEditableState(focusCtx);
        }
        if (editableState != null) {
          editableState!.bringIntoView(TextPosition(offset: safeOffset));
          return;
        }

        RenderEditable? editable;
        void findEditable(RenderObject obj) {
          if (editable != null) return;
          if (obj is RenderEditable) {
            editable = obj;
            return;
          }
          obj.visitChildren(findEditable);
        }

        final ro = focusCtx.findRenderObject();
        if (ro != null) findEditable(ro);
        if (editable != null) {
          final pos = _composerScrollController.position;
          // getLocalRectForCaret() already subtracts scroll offset; compare
          // directly against [0, viewportDimension].
          final caretRect = editable!.getLocalRectForCaret(
            TextPosition(offset: safeOffset),
          );
          if (caretRect.bottom > pos.viewportDimension) {
            final delta = caretRect.bottom - pos.viewportDimension + 8.0;
            _composerScrollController.jumpTo(
              (pos.pixels + delta).clamp(0.0, pos.maxScrollExtent),
            );
          } else if (caretRect.top < 0.0) {
            final delta = caretRect.top - 8.0;
            _composerScrollController.jumpTo(
              (pos.pixels + delta).clamp(0.0, pos.maxScrollExtent),
            );
          }
          return;
        }
      }

      if (safeOffset >= _promptController.text.length) {
        _composerScrollController.jumpTo(
          _composerScrollController.position.maxScrollExtent,
        );
      }
    });
  }

  KeyEventResult _handleComposerKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;

    // Never intercept Enter while a CJK IME composition is active (`C03`).
    final composing = _promptController.value.composing;
    if (composing.isValid && !composing.isCollapsed) {
      return KeyEventResult.ignored;
    }

    if (event.logicalKey == LogicalKeyboardKey.enter) {
      if (HardwareKeyboard.instance.isShiftPressed) {
        return _handleShiftEnterListContinuation();
      }
      final st = widget.controller.state;
      final canSend =
          st.engineConnected &&
          st.status != ChatSessionStatus.opening &&
          st.status != ChatSessionStatus.running &&
          st.status != ChatSessionStatus.awaitingHook;
      if (canSend) {
        unawaited(_submitPrompt());
      }
      return KeyEventResult.handled;
    }

    return KeyEventResult.ignored;
  }

  KeyEventResult _handleShiftEnterListContinuation() {
    final val = _promptController.value;
    final sel = val.selection;
    if (!sel.isValid || !sel.isCollapsed) {
      return KeyEventResult.ignored;
    }
    final text = val.text;
    final cursor = sel.baseOffset.clamp(0, text.length);
    final lineStart = cursor == 0 ? 0 : text.lastIndexOf('\n', cursor - 1) + 1;
    final currentLine = text.substring(lineStart, cursor);
    final match = _kListPrefixRe.firstMatch(currentLine);

    final String insertion;
    if (match != null && currentLine.length > match.group(1)!.length) {
      final numStr = match.group(2);
      if (numStr != null) {
        final nextNum = (int.tryParse(numStr) ?? 1) + 1;
        final indent = currentLine.substring(
          0,
          currentLine.length - currentLine.trimLeft().length,
        );
        insertion = '\n$indent$nextNum. ';
      } else {
        insertion = '\n${match.group(1)!}';
      }
    } else {
      insertion = '\n';
    }

    final updated = text.replaceRange(cursor, cursor, insertion);
    final nextCursor = cursor + insertion.length;
    _promptController.value = TextEditingValue(
      text: updated,
      selection: TextSelection.collapsed(offset: nextCursor),
    );
    _scrollComposerToCaret(nextCursor);
    return KeyEventResult.handled;
  }

  Future<void> _submitPrompt() async {
    final submittedText = _promptController.text;
    if (submittedText.trim().isEmpty) return;

    final keyBefore = _trackedDraftKey;
    _submittingPrompt = true;
    final bool sent;
    try {
      sent = await widget.controller.sendPrompt(submittedText);
    } finally {
      _submittingPrompt = false;
    }
    if (!mounted) return;

    final keyAfter = _trackedDraftKey;
    if (sent) {
      if (_promptController.text == submittedText) {
        widget.controller.clearDraft(keyAfter);
        if (keyBefore != keyAfter) {
          widget.controller.clearDraft(keyBefore);
        }
        _restoringDraft = true;
        try {
          _promptController.clear();
        } finally {
          _restoringDraft = false;
        }
        if (_hasNonEmptyDraft) {
          setState(() => _hasNonEmptyDraft = false);
        }
      } else {
        // User edited a follow-up draft during handshake — confirm persistence
        // to the destination key BEFORE clearing the source blank key.
        final saved = widget.controller.saveDraft(
          keyAfter,
          _promptController.text,
        );
        if (saved && keyBefore != keyAfter) {
          widget.controller.clearDraft(keyBefore);
        }
      }
    } else {
      final saved = widget.controller.saveDraft(
        keyAfter,
        _promptController.text,
      );
      if (saved && keyBefore != keyAfter) {
        widget.controller.clearDraft(keyBefore);
      }
    }
  }

  void _openBlankChat({String? workspacePath}) {
    final ok = widget.controller.enterBlankDraft(workspacePath: workspacePath);
    if (ok) {
      _promptFocusNode.requestFocus();
    }
  }

  Future<void> _promptWorkspaceFolderDialog() async {
    final palette = YingzaoPalette.of(context);
    final input = TextEditingController(
      text: widget.controller.state.workspacePath,
    );
    try {
      final chosen = await showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: palette.elevated,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
            side: BorderSide(color: palette.hairline),
          ),
          title: Text(
            'Open workspace folder',
            style: palette.editorialStyle(fontSize: 18),
          ),
          content: SizedBox(
            width: 440,
            child: TextField(
              controller: input,
              autofocus: true,
              style: palette.monoStyle(fontSize: 12.5),
              decoration: InputDecoration(
                hintText: r'C:\path\to\repository',
                hintStyle: palette.monoStyle(
                  fontSize: 12.5,
                  color: palette.textMuted,
                ),
                border: const OutlineInputBorder(),
                isDense: true,
              ),
              onSubmitted: (v) => Navigator.of(ctx).pop(v),
            ),
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(ctx).pop(input.text),
              child: const Text('Open'),
            ),
          ],
        ),
      );
      if (!mounted || chosen == null || chosen.trim().isEmpty) return;
      _openBlankChat(workspacePath: chosen.trim());
    } finally {
      input.dispose();
    }
  }

  Future<void> _promptRenameDialog(String sessionId, String currentTitle) async {
    final palette = YingzaoPalette.of(context);
    final input = TextEditingController(text: currentTitle);
    try {
      final nextTitle = await showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: palette.elevated,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
            side: BorderSide(color: palette.hairline),
          ),
          title: Text(
            'Rename session',
            style: palette.editorialStyle(fontSize: 18),
          ),
          content: SizedBox(
            width: 380,
            child: TextField(
              controller: input,
              autofocus: true,
              style: palette.proseStyle(fontSize: 13.5),
              decoration: const InputDecoration(
                border: OutlineInputBorder(),
                isDense: true,
              ),
              onSubmitted: (v) => Navigator.of(ctx).pop(v),
            ),
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(ctx).pop(input.text),
              child: const Text('Save'),
            ),
          ],
        ),
      );
      if (!mounted || nextTitle == null || nextTitle.trim().isEmpty) return;
      widget.controller.renameSession(sessionId, nextTitle);
    } finally {
      input.dispose();
    }
  }

  KeyEventResult _handleGlobalKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if (event.logicalKey != LogicalKeyboardKey.escape) {
      return KeyEventResult.ignored;
    }
    // Respect dialogs/menus and active IME composition before dismissing card.
    if (ModalRoute.of(context)?.isCurrent != true) {
      return KeyEventResult.ignored;
    }
    final composing = _promptController.value.composing;
    if (composing.isValid && !composing.isCollapsed) {
      return KeyEventResult.ignored;
    }
    if (_linkInspectorController.isOpen) {
      _linkInspectorController.dismiss();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(
          LogicalKeyboardKey.keyB,
          control: true,
          includeRepeats: false,
        ): widget.controller.toggleSidebarCollapsed,
        const SingleActivator(
          LogicalKeyboardKey.keyN,
          control: true,
          includeRepeats: false,
        ): () => _openBlankChat(),
      },
      child: FocusScope(
        node: _pageFocusScope,
        autofocus: true,
        onKeyEvent: _handleGlobalKey,
        child: ListenableBuilder(
          listenable: widget.controller,
          builder: (context, _) {
            final state = widget.controller.state;
            final palette = YingzaoPalette.of(context);
            final canSend =
                state.engineConnected &&
                state.status != ChatSessionStatus.opening &&
                state.status != ChatSessionStatus.running &&
                state.status != ChatSessionStatus.awaitingHook;
            final sessionKey =
                state.activeSessionId ?? 'blank:${state.workspacePath}';

            return Scaffold(
              backgroundColor: palette.canvas,
              body: Row(
                children: <Widget>[
                  if (!state.sidebarCollapsed)
                    SessionSidebar(
                      state: state,
                      enableSecondaryTapMenu: true,
                      onNewBlankChat: () => _openBlankChat(),
                      onNewChatInWorkspace: (ws) =>
                          _openBlankChat(workspacePath: ws),
                      onAddWorkspace: _promptWorkspaceFolderDialog,
                      onSelectSession: widget.controller.selectSession,
                      onRenameSession: (item) =>
                          _promptRenameDialog(item.sessionId, item.title),
                      onDeleteSession: (item) =>
                          widget.controller.deleteSession(item.sessionId),
                      onLoadMoreSessions: widget.controller.loadMoreSessions,
                      onResizeDelta: (dx) => widget.controller.setSidebarWidth(
                        state.sidebarWidth + dx,
                      ),
                      onResizeEnd: () => widget.controller.setSidebarWidth(
                        state.sidebarWidth,
                        persist: true,
                      ),
                    ),
                  Expanded(
                    child: Column(
                      children: <Widget>[
                        Expanded(
                          child: Stack(
                            children: <Widget>[
                              Positioned.fill(
                                child: ChatTranscriptView(
                                  key: ValueKey<String>(sessionKey),
                                  sessionKey: sessionKey,
                                  completedBlocks: state.completedBlocks,
                                  liveTailText: state.liveTailText,
                                  status: state.status,
                                  workspaceShortName: state.workspaceShortName,
                                  linkInspectorController:
                                      _linkInspectorController,
                                  initialScrollOffset:
                                      state.activeSessionId == null
                                          ? null
                                          : widget.controller.readScrollOffset(
                                              state.activeSessionId!,
                                            ),
                                  onScrollOffsetChanged: (offset) {
                                    final sid = state.activeSessionId;
                                    if (sid != null) {
                                      widget.controller.saveScrollOffset(
                                        sid,
                                        offset,
                                      );
                                    }
                                  },
                                  onOpenExternalUrl:
                                      widget.controller.openExternalUrl,
                                ),
                              ),
                              Positioned.fill(
                                child: FloatingTopHud(
                                  state: state,
                                  onToggleSidebar:
                                      widget.controller.toggleSidebarCollapsed,
                                  onToggleTheme:
                                      widget.controller.toggleThemeMode,
                                  onChangeBlankWorkspace:
                                      _promptWorkspaceFolderDialog,
                                  onRenameActiveSession:
                                      state.activeSessionId == null
                                          ? null
                                          : () => _promptRenameDialog(
                                                state.activeSessionId!,
                                                state.activeTitle,
                                              ),
                                ),
                              ),
                            ],
                          ),
                        ),
                        if (state.statusNotice != null &&
                            state.statusNotice!.isNotEmpty)
                          Center(
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 740),
                              child: Padding(
                                padding: const EdgeInsets.fromLTRB(
                                  24,
                                  0,
                                  24,
                                  6,
                                ),
                                child: Container(
                                  width: double.infinity,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 12,
                                    vertical: 7,
                                  ),
                                  decoration: BoxDecoration(
                                    color: palette.danger.withValues(
                                      alpha: 0.12,
                                    ),
                                    borderRadius: BorderRadius.circular(7),
                                    border: Border.all(
                                      color: palette.danger.withValues(
                                        alpha: 0.32,
                                      ),
                                    ),
                                  ),
                                  child: Text(
                                    state.statusNotice!,
                                    style: palette.monoStyle(
                                      fontSize: 11.5,
                                      color: palette.danger,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ApprovalDock(
                          pendingHooks: state.pendingHooks,
                          onResolveHook: widget.controller.resolveHook,
                        ),
                        ComposerBar(
                          textFieldKey: ValueKey<int>(_composerEpoch),
                          controller: _promptController,
                          focusNode: _promptFocusNode,
                          scrollController: _composerScrollController,
                          providers: state.providers,
                          activeProviderId: state.activeProviderId,
                          canChangeProvider: state.isBlankDraft,
                          canSend: canSend,
                          canCancel: state.canCancel,
                          hasNonEmptyText: _hasNonEmptyDraft,
                          onSelectProvider: widget.controller.setDraftProvider,
                          onSubmit: _submitPrompt,
                          onCancel: widget.controller.cancelActiveTurn,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}
