import 'dart:async';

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
  late final FocusNode _promptFocusNode;

  late String _trackedDraftKey;
  bool _preserveBlankDraftOnSubmit = false;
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
    _restoreDraftFor(_trackedDraftKey);
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onControllerChanged);
    _promptController.removeListener(_onPromptTextChanged);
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
    if (!_preserveBlankDraftOnSubmit && !_restoringDraft) {
      widget.controller.saveDraft(_trackedDraftKey, _promptController.text);
    }
  }

  void _restoreDraftFor(String key) {
    final restored = widget.controller.readDraft(key);
    if (_promptController.text != restored) {
      _restoringDraft = true;
      try {
        _promptController.value = TextEditingValue(
          text: restored,
          selection: TextSelection.collapsed(offset: restored.length),
        );
      } finally {
        _restoringDraft = false;
      }
    }
    _hasNonEmptyDraft = _promptController.text.trim().isNotEmpty;
  }

  void _onControllerChanged() {
    final nextKey = widget.controller.activeDraftKey;
    if (nextKey == _trackedDraftKey) return;

    final prevKey = _trackedDraftKey;
    final wasBlank = prevKey.startsWith('w:');
    _trackedDraftKey = nextKey;

    if (_preserveBlankDraftOnSubmit && wasBlank && nextKey.startsWith('s:')) {
      return;
    }

    _restoreDraftFor(nextKey);
  }

  /// Ensures the Composer scroll view reveals the newly inserted cursor line
  /// when inserting newlines or list continuations (`C06`), without snapping
  /// middle-of-document edits to the bottom.
  void _scrollComposerToKeepCaretVisible(bool atEndOfDocument) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_composerScrollController.hasClients) return;
      final pos = _composerScrollController.position;
      if (atEndOfDocument) {
        _composerScrollController.jumpTo(pos.maxScrollExtent);
      } else {
        final target = (pos.pixels + 24.0).clamp(0.0, pos.maxScrollExtent);
        if (target > pos.pixels) {
          _composerScrollController.jumpTo(target);
        }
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
      // Single-semantic Enter: send when idle & connected; never mutate
      // behavior silently while busy (`C03`).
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
    final cursor = sel.baseOffset;
    final lineStart = text.lastIndexOf('\n', cursor > 0 ? cursor - 1 : 0) + 1;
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
    _scrollComposerToKeepCaretVisible(nextCursor >= updated.length);
    return KeyEventResult.handled;
  }

  Future<void> _submitPrompt() async {
    final draft = _promptController.text;
    if (draft.trim().isEmpty) return;

    final keyBefore = _trackedDraftKey;
    _preserveBlankDraftOnSubmit = true;
    final bool sent;
    try {
      sent = await widget.controller.sendPrompt(draft);
    } finally {
      _preserveBlankDraftOnSubmit = false;
    }
    if (!mounted) return;
    if (sent) {
      widget.controller.clearDraft(keyBefore);
      widget.controller.clearDraft(_trackedDraftKey);
      if (_promptController.text == draft) {
        _promptController.clear();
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

  @override
  Widget build(BuildContext context) {
    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.keyB, control: true):
            widget.controller.toggleSidebarCollapsed,
        const SingleActivator(LogicalKeyboardKey.keyN, control: true): () =>
            _openBlankChat(),
        const SingleActivator(LogicalKeyboardKey.escape): () {
          LinkInspectorHost.maybeOf(context)?.dismiss();
        },
      },
      child: Focus(
        autofocus: true,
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
