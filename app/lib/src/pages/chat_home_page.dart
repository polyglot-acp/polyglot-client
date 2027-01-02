import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yingzao_ui/yingzao_ui.dart';

import '../shell/chat_shell_controller.dart';

/// Thin Desktop chat page: binds [ChatShellController] view models into
/// `yingzao_ui` widgets and handles Desktop keyboard submit (`Enter` / `Shift+Enter`).
class ChatHomePage extends StatefulWidget {
  const ChatHomePage({super.key, required this.controller});

  final ChatShellController controller;

  @override
  State<ChatHomePage> createState() => _ChatHomePageState();
}

class _ChatHomePageState extends State<ChatHomePage> {
  final TextEditingController _promptController = TextEditingController();
  late final TextEditingController _workspaceController;
  late final FocusNode _promptFocusNode;
  final Map<String, String> _draftsBySession = <String, String>{};
  String? _lastTrackedSessionKey;
  bool _preserveBlankDraftOnCreate = false;
  String _selectedNewProvider = 'agy';

  String _sessionDraftKey(String? sessionId) => sessionId ?? '__new__';

  @override
  void initState() {
    super.initState();
    _workspaceController = TextEditingController(
      text: widget.controller.state.workspacePath,
    );
    _lastTrackedSessionKey = _sessionDraftKey(
      widget.controller.state.activeSessionId,
    );
    _promptFocusNode = FocusNode(onKeyEvent: _handleComposerKey);
    widget.controller.addListener(_onControllerChanged);
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onControllerChanged);
    _promptController.dispose();
    _workspaceController.dispose();
    _promptFocusNode.dispose();
    super.dispose();
  }

  void _onControllerChanged() {
    final path = widget.controller.state.workspacePath;
    if (path.isNotEmpty && _workspaceController.text.isEmpty) {
      _workspaceController.text = path;
    }
    final nextKey = _sessionDraftKey(widget.controller.state.activeSessionId);
    if (nextKey != _lastTrackedSessionKey) {
      final prevKey = _lastTrackedSessionKey;
      _lastTrackedSessionKey = nextKey;
      // When transitioning from the blank landing screen (`__new__`) into a
      // newly created session (via Send or New Chat), keep the current composer
      // text so `_submitPrompt` can clear on success or preserve on failure,
      // and New Chat does not strand a blank-page draft in an unreachable key.
      if (_preserveBlankDraftOnCreate && prevKey == '__new__') {
        return;
      }
      // Single writer for per-session drafts: persist the outgoing session's
      // unsent text (skipping unreachable `__new__`) and restore the target's.
      if (prevKey != null && prevKey != '__new__') {
        final outgoing = _promptController.text;
        if (outgoing.isEmpty) {
          _draftsBySession.remove(prevKey);
        } else {
          _draftsBySession[prevKey] = outgoing;
        }
      }
      final restored = _draftsBySession[nextKey] ?? '';
      if (_promptController.text != restored) {
        _promptController.value = TextEditingValue(
          text: restored,
          selection: TextSelection.collapsed(offset: restored.length),
        );
      }
    }
  }

  KeyEventResult _handleComposerKey(FocusNode node, KeyEvent event) {
    if (event is KeyDownEvent &&
        event.logicalKey == LogicalKeyboardKey.enter &&
        !HardwareKeyboard.instance.isShiftPressed) {
      // Let active IME composition (e.g. Chinese/Japanese input) consume Enter.
      final composing = _promptController.value.composing;
      if (composing.isValid && !composing.isCollapsed) {
        return KeyEventResult.ignored;
      }
      _submitPrompt();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  Future<void> _submitPrompt() async {
    final draft = _promptController.text;
    if (draft.trim().isEmpty) return;
    final keyBefore = _sessionDraftKey(widget.controller.state.activeSessionId);
    _preserveBlankDraftOnCreate = true;
    final bool sent;
    try {
      sent = await widget.controller.sendPrompt(draft);
    } finally {
      _preserveBlankDraftOnCreate = false;
    }
    if (!mounted) return;
    // Preserve draft on any validation, launch, or cold-resume failure.
    if (sent) {
      _draftsBySession.remove(keyBefore);
      final keyAfter = _sessionDraftKey(widget.controller.state.activeSessionId);
      _draftsBySession.remove(keyAfter);
      if (_promptController.text == draft) {
        _promptController.clear();
      }
    }
  }

  Future<void> _createNewChat() async {
    final fromBlank = widget.controller.state.activeSessionId == null;
    if (fromBlank) _preserveBlankDraftOnCreate = true;
    try {
      await widget.controller.createNewSession(
        providerId: _selectedNewProvider,
        workspacePath: _workspaceController.text,
      );
    } finally {
      if (fromBlank) _preserveBlankDraftOnCreate = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        final state = widget.controller.state;
        final scheme = Theme.of(context).colorScheme;
        final canSend =
            state.engineConnected &&
            state.status != ChatSessionStatus.opening &&
            state.status != ChatSessionStatus.running &&
            state.status != ChatSessionStatus.awaitingHook;

        return Scaffold(
          body: Row(
            children: [
              _SessionSidebar(
                state: state,
                selectedProvider: _selectedNewProvider,
                workspaceController: _workspaceController,
                onProviderChanged: (id) {
                  setState(() => _selectedNewProvider = id);
                  widget.controller.setDraftProvider(id);
                },
                onWorkspaceChanged: widget.controller.setDraftWorkspace,
                onNewChat: _createNewChat,
                onSelectSession: widget.controller.selectSession,
                onLoadMoreSessions: widget.controller.loadMoreSessions,
              ),
              VerticalDivider(
                width: 1,
                color: scheme.outlineVariant.withValues(alpha: 0.35),
              ),
              Expanded(
                child: Column(
                  children: [
                    _TopHeaderBar(state: state),
                    if (state.statusNotice != null &&
                        state.statusNotice!.isNotEmpty)
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 20,
                          vertical: 8,
                        ),
                        color: scheme.errorContainer.withValues(alpha: 0.45),
                        child: Text(
                          state.statusNotice!,
                          style: TextStyle(
                            fontSize: 12.5,
                            color: scheme.onErrorContainer,
                          ),
                        ),
                      ),
                    Expanded(
                      child: ChatTranscriptView(
                        key: ValueKey<String>(
                          state.activeSessionId ?? '__empty__',
                        ),
                        completedBlocks: state.completedBlocks,
                        liveTailText: state.liveTailText,
                        pendingHooks: state.pendingHooks,
                        status: state.status,
                        onResolveHook: widget.controller.resolveHook,
                      ),
                    ),
                    ChatComposer(
                      controller: _promptController,
                      focusNode: _promptFocusNode,
                      enabled: canSend,
                      canCancel: state.canCancel,
                      onSend: _submitPrompt,
                      onCancel: widget.controller.cancelActiveTurn,
                      hintText: state.engineConnected
                          ? 'Message ${state.activeProviderId} (Enter to send, Shift+Enter for newline)...'
                          : 'Waiting for yingzao-acpd...',
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _SessionSidebar extends StatelessWidget {
  const _SessionSidebar({
    required this.state,
    required this.selectedProvider,
    required this.workspaceController,
    required this.onProviderChanged,
    required this.onWorkspaceChanged,
    required this.onNewChat,
    required this.onSelectSession,
    required this.onLoadMoreSessions,
  });

  final ChatViewState state;
  final String selectedProvider;
  final TextEditingController workspaceController;
  final ValueChanged<String> onProviderChanged;
  final ValueChanged<String> onWorkspaceChanged;
  final VoidCallback onNewChat;
  final ValueChanged<String> onSelectSession;
  final VoidCallback onLoadMoreSessions;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SizedBox(
      width: 248,
      child: ColoredBox(
        color: scheme.surfaceContainerLow,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 16, 14, 10),
              child: Text(
                'Polyglot Yingzao',
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  color: scheme.onSurface,
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: SegmentedButton<String>(
                segments: const <ButtonSegment<String>>[
                  ButtonSegment<String>(value: 'agy', label: Text('agy')),
                  ButtonSegment<String>(value: 'codex', label: Text('codex')),
                ],
                selected: <String>{selectedProvider},
                onSelectionChanged: (s) => onProviderChanged(s.first),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
              child: TextField(
                controller: workspaceController,
                onChanged: onWorkspaceChanged,
                style: const TextStyle(fontSize: 11.5),
                decoration: const InputDecoration(
                  labelText: 'New chat workspace CWD',
                  isDense: true,
                  border: OutlineInputBorder(),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: FilledButton.tonal(
                onPressed:
                    state.engineConnected &&
                        state.status != ChatSessionStatus.opening &&
                        state.status != ChatSessionStatus.running &&
                        state.status != ChatSessionStatus.awaitingHook
                    ? onNewChat
                    : null,
                child: const Text('+ New Chat'),
              ),
            ),
            const SizedBox(height: 10),
            Divider(height: 1, color: scheme.outlineVariant.withValues(alpha: 0.3)),
            Expanded(
              child: ListView.builder(
                padding: const EdgeInsets.symmetric(vertical: 6),
                itemCount:
                    state.sessions.length + (state.hasMoreSessions ? 1 : 0),
                itemBuilder: (context, index) {
                  if (index >= state.sessions.length) {
                    return Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 6,
                      ),
                      child: OutlinedButton(
                        onPressed: onLoadMoreSessions,
                        child: const Text('Load more'),
                      ),
                    );
                  }
                  final item = state.sessions[index];
                  final selected = item.sessionId == state.activeSessionId;
                  return ListTile(
                    dense: true,
                    selected: selected,
                    selectedTileColor: scheme.primaryContainer.withValues(alpha: 0.35),
                    title: Text(
                      item.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 13),
                    ),
                    subtitle: Text(
                      '${item.providerId} · ${item.status.name}',
                      style: TextStyle(
                        fontSize: 11,
                        color: scheme.onSurface.withValues(alpha: 0.55),
                      ),
                    ),
                    onTap: () => onSelectSession(item.sessionId),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _TopHeaderBar extends StatelessWidget {
  const _TopHeaderBar({required this.state});

  final ChatViewState state;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      height: 48,
      padding: const EdgeInsets.symmetric(horizontal: 20),
      decoration: BoxDecoration(
        border: Border(
          bottom: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.35)),
        ),
      ),
      child: Row(
        children: [
          Text(
            state.activeTitle,
            style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
          ),
          const SizedBox(width: 10),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
            decoration: BoxDecoration(
              color: scheme.secondaryContainer.withValues(alpha: 0.5),
              borderRadius: BorderRadius.circular(999),
            ),
            child: Text(
              '${state.activeProviderId} · ${state.status.name}',
              style: TextStyle(
                fontSize: 11.5,
                color: scheme.onSecondaryContainer,
              ),
            ),
          ),
          const Spacer(),
          Text(
            state.workspacePath,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 11.5,
              color: scheme.onSurface.withValues(alpha: 0.5),
            ),
          ),
        ],
      ),
    );
  }
}
