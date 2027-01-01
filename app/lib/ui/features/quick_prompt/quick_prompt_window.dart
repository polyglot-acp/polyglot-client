import 'dart:async';
import 'dart:io';

import 'package:acp/acp.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:window_manager/window_manager.dart';

import '../../../agents/agent_adapter.dart';
import '../../../agents/agent_registry.dart';
import '../../../agents/composer_attachment.dart';
import '../../../infra/clipboard_image.dart';
import '../../../infra/desktop_window.dart';
import '../../../l10n/l10n.dart';
import '../../../services/app_settings.dart';
import '../../../services/command_registry.dart';
import '../../../session/agent_state_event.dart';
import '../../../session/session_controller.dart';
import '../../../session/session_manager.dart';
import '../../../session/transcript_models.dart';
import '../../design/polyglot_icons.dart';
import '../../design/polyglot_theme.dart';
import '../../design/primitives.dart';
import '../../design/provider_icon.dart';
import '../composer/composer_overlays.dart';
import '../transcript/markdown_view.dart';

/// Compact always-on-top Quick-Prompt floating window surface (M4-G).
///
/// Targets either the most recent active session or a fresh folderless General
/// thread (switchable inline), streams the latest assistant response with
/// Markdown rendering, supports CJK IME composition, clipboard image paste,
/// OS drag-and-drop, and 1-key `Ctrl+Enter` / `⌘↵` expansion into the full
/// Polyglot main window.
final class QuickPromptWindow extends StatefulWidget {
  static const double compactHeight = 168.0;
  static const double expandedHeight = 470.0;

  /// Whether [state] already has live or historical content that warrants the
  /// expanded response viewport on initial open.
  static bool shouldShowResponsePane(SessionSnapshot? state) {
    if (state == null) return false;
    if (state.isBusy ||
        state.pendingPermission != null ||
        state.pendingQuestion != null) {
      return true;
    }
    for (var i = state.entries.length - 1; i >= 0; i--) {
      final entry = state.entries[i];
      if (entry is AssistantMessageEntry && entry.text.trim().isNotEmpty) {
        return true;
      }
    }
    return false;
  }

  /// Preferred window height for [state] so the host window can open directly
  /// at the right size without an extra post-mount resize.
  static double preferredHeightFor(SessionSnapshot? state) =>
      shouldShowResponsePane(state) ? expandedHeight : compactHeight;

  const QuickPromptWindow({
    super.key,
    required this.sessionManager,
    required this.agentRegistry,
    required this.settingsService,
    required this.onSubmitPrompt,
    required this.onExpandToMain,
    required this.onDismiss,
    this.initialTargetSessionId,
    this.initialWindowHeight = compactHeight,
    this.initialAttachmentPaths = const <String>[],
    this.droppedFilesStream,
    this.onPreferredHeightChanged,
  });

  final SessionManager sessionManager;
  final AgentRegistry agentRegistry;
  final SettingsService settingsService;

  /// Submits [text] + [attachments] to [targetSessionId] (or creates a new
  /// folderless General session when `null`), returning the active controller.
  final Future<SessionController?> Function({
    required String text,
    required List<ComposerAttachment> attachments,
    required String? targetSessionId,
    required String agentId,
  })
  onSubmitPrompt;

  /// Expands back to the full main window focused on [sessionId] if non-null.
  final ValueChanged<String?> onExpandToMain;

  /// Dismisses Quick-Prompt floating mode.
  final VoidCallback onDismiss;

  /// Optional initial session ID (`null` means new folderless General thread).
  final String? initialTargetSessionId;

  /// Initial height already applied to the host window before mounting.
  final double initialWindowHeight;

  /// Optional prefilled local file/folder paths (e.g. dropped onto the desktop pet).
  final List<String> initialAttachmentPaths;

  /// Optional stream of local paths dropped onto the floating window.
  final Stream<List<String>>? droppedFilesStream;

  /// Notifies the host window whenever the floating surface wants a taller or
  /// tighter height (e.g., when streaming a response starts).
  final ValueChanged<double>? onPreferredHeightChanged;

  @override
  State<QuickPromptWindow> createState() => _QuickPromptWindowState();
}

final class _QuickPromptWindowState extends State<QuickPromptWindow> {
  final TextEditingController _inputController = TextEditingController();
  final FocusNode _inputFocusNode = FocusNode(debugLabel: 'quick-prompt-input');
  final ScrollController _responseScrollController = ScrollController();

  final List<ComposerAttachment> _attachments = <ComposerAttachment>[];
  int _attCounter = 0;
  String? _targetSessionId;
  late String _selectedAgentId;
  bool _hasSubmittedInSession = false;
  late double _lastReportedHeight;
  Timer? _heightResizeTimer;
  StreamSubscription<List<String>>? _droppedFilesSub;
  late Listenable _mergedListenable;

  SessionController? get _targetSession {
    final id = _targetSessionId;
    if (id == null) return null;
    for (final session in widget.sessionManager.sessions) {
      if (session.state.id == id) return session;
    }
    return null;
  }

  @override
  void initState() {
    super.initState();
    _mergedListenable = Listenable.merge([
      widget.sessionManager,
      widget.agentRegistry,
      widget.settingsService,
    ]);
    _targetSessionId = widget.initialTargetSessionId;
    _lastReportedHeight = widget.initialWindowHeight;
    _selectedAgentId = widget.settingsService.settings.defaultAgentId;
    _inputController.addListener(_onInputChanged);
    _droppedFilesSub = widget.droppedFilesStream?.listen((paths) {
      if (!mounted || paths.isEmpty) return;
      unawaited(_attachLocalPaths(paths));
    });
    if (widget.initialAttachmentPaths.isNotEmpty) {
      unawaited(_attachLocalPaths(widget.initialAttachmentPaths));
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _inputFocusNode.requestFocus();
    });
  }

  @override
  void didUpdateWidget(covariant QuickPromptWindow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.sessionManager != widget.sessionManager ||
        oldWidget.agentRegistry != widget.agentRegistry ||
        oldWidget.settingsService != widget.settingsService) {
      _mergedListenable = Listenable.merge([
        widget.sessionManager,
        widget.agentRegistry,
        widget.settingsService,
      ]);
    }
    if (oldWidget.droppedFilesStream != widget.droppedFilesStream) {
      unawaited(_droppedFilesSub?.cancel());
      _droppedFilesSub = widget.droppedFilesStream?.listen((paths) {
        if (!mounted || paths.isEmpty) return;
        unawaited(_attachLocalPaths(paths));
      });
    }
  }

  @override
  void dispose() {
    _heightResizeTimer?.cancel();
    _heightResizeTimer = null;
    unawaited(_droppedFilesSub?.cancel());
    _inputController
      ..removeListener(_onInputChanged)
      ..dispose();
    _inputFocusNode.dispose();
    _responseScrollController.dispose();
    super.dispose();
  }

  void _onInputChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _attachLocalPaths(List<String> paths) async {
    final added = await ComposerAttachment.fromLocalPaths(
      paths,
      nextId: () => 'qp-att-${++_attCounter}',
      workspacePath: _targetSession?.state.workspacePath,
    );
    if (!mounted || added.isEmpty) return;
    setState(() {
      for (final att in added) {
        final dup =
            att.path != null &&
            _attachments.any(
              (existing) =>
                  existing.path != null &&
                  existing.path == att.path &&
                  existing.kind == att.kind,
            );
        if (!dup) _attachments.add(att);
      }
    });
  }

  Future<void> _pasteClipboardAttachments() async {
    final payload = await ClipboardImageReader.readNonTextAttachments();
    if (!mounted || payload == null || payload.isEmpty) return;
    final added = await ComposerAttachment.fromClipboardPayload(
      payload,
      nextId: () => 'qp-att-${++_attCounter}',
      workspacePath: _targetSession?.state.workspacePath,
    );
    if (!mounted || added.isEmpty) return;
    setState(() => _attachments.addAll(added));
  }

  Future<void> _submit() async {
    final target = _targetSession;
    if (target != null && target.state.isBusy) return;
    final text = _inputController.text.trim();
    if (text.isEmpty && _attachments.isEmpty) return;

    final snapshot = List<ComposerAttachment>.unmodifiable(_attachments);
    _inputController.clear();
    setState(() {
      _attachments.clear();
      _hasSubmittedInSession = true;
    });

    final activeController = await widget.onSubmitPrompt(
      text: text,
      attachments: snapshot,
      targetSessionId: _targetSessionId,
      agentId: _selectedAgentId,
    );
    if (!mounted) return;
    if (activeController != null &&
        _targetSessionId != activeController.state.id) {
      setState(() => _targetSessionId = activeController.state.id);
    }
    _syncPreferredWindowHeight(showResponse: true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _inputFocusNode.requestFocus();
    });
  }

  void _syncPreferredWindowHeight({required bool showResponse}) {
    final desired = showResponse
        ? QuickPromptWindow.expandedHeight
        : QuickPromptWindow.compactHeight;
    if ((desired - _lastReportedHeight).abs() < 10) return;
    _lastReportedHeight = desired;
    // Defer strictly to a fresh event-loop turn (SchedulerPhase.idle) so
    // native Win32 SetWindowPos never re-enters SchedulerBinding.handleDrawFrame.
    _heightResizeTimer?.cancel();
    _heightResizeTimer = Timer(Duration.zero, () {
      _heightResizeTimer = null;
      if (!mounted) return;
      widget.onPreferredHeightChanged?.call(desired);
    });
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;

    // CJK IME safety: never dismiss or submit while composing Pinyin/Kanji.
    final composing = _inputController.value.composing;
    if (composing.isValid && !composing.isCollapsed) {
      return KeyEventResult.ignored;
    }

    if (event.logicalKey == LogicalKeyboardKey.escape) {
      widget.onDismiss();
      return KeyEventResult.handled;
    }

    final primaryDown = Platform.isMacOS
        ? HardwareKeyboard.instance.isMetaPressed
        : HardwareKeyboard.instance.isControlPressed;
    final shiftDown = HardwareKeyboard.instance.isShiftPressed;
    final altDown = HardwareKeyboard.instance.isAltPressed;

    if (primaryDown && !altDown && !shiftDown && event.logicalKey == LogicalKeyboardKey.keyV) {
      if (ClipboardImageReader.hasNonTextAttachmentSync()) {
        unawaited(_pasteClipboardAttachments());
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }

    final isEnter =
        event.logicalKey == LogicalKeyboardKey.enter ||
        event.logicalKey == LogicalKeyboardKey.numpadEnter;
    if (isEnter && primaryDown && !altDown) {
      widget.onExpandToMain(_targetSessionId);
      return KeyEventResult.handled;
    }
    if (isEnter && !shiftDown && !primaryDown && !altDown) {
      unawaited(_submit());
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  AssistantMessageEntry? _latestAssistantMessage(SessionSnapshot state) {
    for (var i = state.entries.length - 1; i >= 0; i--) {
      final entry = state.entries[i];
      if (entry is AssistantMessageEntry && entry.text.trim().isNotEmpty) {
        return entry;
      }
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final l10n = context.l10n;

    return ListenableBuilder(
      listenable: _mergedListenable,
      builder: (context, _) {
        final target = _targetSession;
        if (target == null) {
          _syncPreferredWindowHeight(showResponse: false);
          return _buildFrame(context, colors, l10n, target: null, state: null);
        }
        return ListenableBuilder(
          listenable: target,
          builder: (context, _) {
            final state = target.state;
            final latestReply = _latestAssistantMessage(state);
            final showResponse =
                _hasSubmittedInSession ||
                state.isBusy ||
                state.pendingPermission != null ||
                state.pendingQuestion != null ||
                latestReply != null;
            _syncPreferredWindowHeight(showResponse: showResponse);
            if (state.isBusy) {
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (mounted && _responseScrollController.hasClients) {
                  _responseScrollController.jumpTo(
                    _responseScrollController.position.maxScrollExtent,
                  );
                }
              });
            }
            return _buildFrame(
              context,
              colors,
              l10n,
              target: target,
              state: state,
            );
          },
        );
      },
    );
  }

  Widget _buildFrame(
    BuildContext context,
    PolyglotColors colors,
    AppLocalizations l10n, {
    required SessionController? target,
    required SessionSnapshot? state,
  }) {
    final isBusy = state?.isBusy ?? false;
    final latestReply = state != null ? _latestAssistantMessage(state) : null;
    final hasPendingPermission = state?.pendingPermission != null;
    final hasPendingQuestion = state?.pendingQuestion != null;
    final showResponsePane =
        state != null &&
        (_hasSubmittedInSession ||
            isBusy ||
            hasPendingPermission ||
            hasPendingQuestion ||
            latestReply != null);

    final activeAdapter =
        widget.agentRegistry.adapterById(
          target?.profile.id ?? _selectedAgentId,
        ) ??
        widget.agentRegistry.defaultAdapter;

    final canSend =
        !isBusy &&
        (_inputController.text.trim().isNotEmpty || _attachments.isNotEmpty);

    final dividerColor = colors.borderSubtle.withValues(alpha: 0.48);

    Widget buildComposerField({required bool expanded}) => Focus(
      onKeyEvent: _handleKeyEvent,
      child: TextField(
        controller: _inputController,
        focusNode: _inputFocusNode,
        minLines: 1,
        maxLines: expanded ? 3 : 4,
        keyboardType: TextInputType.multiline,
        textInputAction: TextInputAction.newline,
        style: PolyglotTypography.body(
          colors.textPrimary,
          size: expanded ? 13.5 : 14.5,
        ).copyWith(height: 1.45),
        decoration: InputDecoration(
          isDense: true,
          border: InputBorder.none,
          contentPadding: EdgeInsets.zero,
          hintText: l10n.quickPromptPlaceholder,
          hintStyle: PolyglotTypography.body(
            colors.textMuted,
            size: expanded ? 13.5 : 14.5,
          ).copyWith(height: 1.45),
        ),
      ),
    );

    return Scaffold(
      backgroundColor: colors.bgCanvas,
      body: Container(
        decoration: BoxDecoration(
          color: colors.bgCanvas,
          border: Border.all(
            color: colors.borderStrong.withValues(alpha: 0.8),
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // ── Compact draggable header bar ──────────────────────────────
            _buildHeaderBar(
              context,
              colors,
              l10n,
              target: target,
              state: state,
              adapter: activeAdapter,
            ),
            Divider(height: 1, thickness: 1, color: dividerColor),

            // ── Inline live streaming response area or direct composer ───
            if (showResponsePane) ...[
              Expanded(
                child: _buildResponseViewport(
                  context,
                  colors,
                  l10n,
                  state: state,
                  latestReply: latestReply,
                ),
              ),
              Divider(height: 1, thickness: 1, color: dividerColor),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (_attachments.isNotEmpty) ...[
                      ComposerAttachmentStrip(
                        attachments: _attachments,
                        onRemove: (id) => setState(
                          () => _attachments.removeWhere((a) => a.id == id),
                        ),
                      ),
                      const SizedBox(height: 6),
                    ],
                    buildComposerField(expanded: true),
                  ],
                ),
              ),
            ] else
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 10),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (_attachments.isNotEmpty) ...[
                        ComposerAttachmentStrip(
                          attachments: _attachments,
                          onRemove: (id) => setState(
                            () => _attachments.removeWhere((a) => a.id == id),
                          ),
                        ),
                        const SizedBox(height: 8),
                      ],
                      Expanded(child: buildComposerField(expanded: false)),
                    ],
                  ),
                ),
              ),
            Divider(height: 1, thickness: 1, color: dividerColor),

            // ── Unified footer bar with keycaps & aligned action button ──
            Container(
              height: 42,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              color: colors.bgElevated.withValues(alpha: 0.78),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      l10n.quickPromptFooterHint(
                        DefaultShortcuts.expandQuickPrompt.platformLabel,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: PolyglotTypography.uiLabel(
                        colors.textMuted,
                        size: 11,
                        weight: FontWeight.w400,
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  if (isBusy)
                    PolyglotChip(
                      onTap: () => target?.cancelTurn(),
                      borderRadius: 7,
                      backgroundColor: colors.statusDanger.withValues(
                        alpha: context.isDark ? 0.18 : 0.12,
                      ),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 5,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            PolyglotIcons.stop,
                            size: 13,
                            color: colors.statusDanger,
                          ),
                          const SizedBox(width: 4),
                          Text(
                            l10n.commonStop,
                            style: PolyglotTypography.uiLabel(
                              colors.statusDanger,
                              size: 11.5,
                              weight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    )
                  else
                    PolyglotChip(
                      onTap: canSend ? () => unawaited(_submit()) : null,
                      borderRadius: 7,
                      backgroundColor: canSend
                          ? colors.accentPrimary
                          : colors.bgCanvas,
                      borderColor: canSend
                          ? colors.accentPrimary
                          : colors.borderSubtle,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 11,
                        vertical: 5,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            PolyglotIcons.send,
                            size: 13,
                            color: canSend
                                ? colors.accentOnPrimary
                                : colors.textMuted,
                          ),
                          const SizedBox(width: 5),
                          Text(
                            l10n.commonSend,
                            style: PolyglotTypography.uiLabel(
                              canSend
                                  ? colors.accentOnPrimary
                                  : colors.textMuted,
                              size: 11.5,
                              weight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildHeaderBar(
    BuildContext context,
    PolyglotColors colors,
    AppLocalizations l10n, {
    required SessionController? target,
    required SessionSnapshot? state,
    required AgentAdapter adapter,
  }) {
    final targetLabel = target != null
        ? (state?.title?.trim().isNotEmpty == true
              ? state!.title!.trim()
              : l10n.quickPromptTargetRecent)
        : l10n.quickPromptTargetNewGeneral;

    final headerRow = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      child: Row(
        children: [
          Icon(Icons.bolt_rounded, size: 15, color: colors.accentPrimary),
          const SizedBox(width: 6),
          Text(
            l10n.quickPromptTitle,
            style: PolyglotTypography.uiLabel(
              colors.textPrimary,
              size: 12.5,
              weight: FontWeight.w600,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Row(
              children: [
                // Target session switcher pill
                Flexible(
                  child: PopupMenuButton<String>(
                    tooltip: l10n.quickPromptSwitchTargetTooltip,
                    onSelected: (choice) {
                      setState(() {
                        if (choice == '__new_general__') {
                          _targetSessionId = null;
                          _hasSubmittedInSession = false;
                        } else {
                          _targetSessionId = choice;
                        }
                      });
                      _inputFocusNode.requestFocus();
                    },
                    itemBuilder: (context) {
                      final sessions = widget.sessionManager.sessions.take(6);
                      return <PopupMenuEntry<String>>[
                        PopupMenuItem<String>(
                          value: '__new_general__',
                          child: Text(l10n.quickPromptTargetNewGeneral),
                        ),
                        if (sessions.isNotEmpty) const PopupMenuDivider(),
                        for (final s in sessions)
                          PopupMenuItem<String>(
                            value: s.state.id,
                            child: Text(
                              s.state.title?.trim().isNotEmpty == true
                                  ? s.state.title!.trim()
                                  : l10n.newSession,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                      ];
                    },
                    child: Container(
                      height: 26,
                      padding: const EdgeInsets.symmetric(horizontal: 8.5),
                      decoration: BoxDecoration(
                        color: colors.bgCanvas,
                        borderRadius: BorderRadius.circular(6.5),
                        border: Border.all(
                          color: colors.borderSubtle.withValues(alpha: 0.78),
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          StatusDot(
                            color: state != null
                                ? (state.isBusy
                                      ? colors.accentPrimary
                                      : colors.statusOk)
                                : colors.accentPrimary,
                            size: 6,
                            pulsing: state?.isBusy ?? false,
                          ),
                          const SizedBox(width: 6),
                          Flexible(
                            child: Text(
                              targetLabel,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: PolyglotTypography.uiLabel(
                                colors.textSecondary,
                                size: 11.5,
                                weight: FontWeight.w500,
                              ),
                            ),
                          ),
                          const SizedBox(width: 4),
                          Icon(
                            Icons.keyboard_arrow_down_rounded,
                            size: 13.5,
                            color: colors.textMuted,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                // Provider indicator (switchable when starting a new General thread)
                PopupMenuButton<String>(
                  enabled: target == null,
                  onSelected: (agentId) {
                    setState(() => _selectedAgentId = agentId);
                    unawaited(widget.settingsService.setDefaultAgentId(agentId));
                  },
                  itemBuilder: (context) => [
                    for (final item in widget.agentRegistry.adapters)
                      PopupMenuItem<String>(
                        value: item.id,
                        child: Row(
                          children: [
                            ProviderIcon(
                              kind: item.providerKind,
                              size: 13,
                              branded: true,
                            ),
                            const SizedBox(width: 8),
                            Text(item.name),
                          ],
                        ),
                      ),
                  ],
                  child: Container(
                    height: 26,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    decoration: BoxDecoration(
                      color: colors.bgCanvas,
                      borderRadius: BorderRadius.circular(6.5),
                      border: Border.all(
                        color: colors.borderSubtle.withValues(alpha: 0.78),
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        ProviderIcon(
                          kind: adapter.providerKind,
                          size: 12.5,
                          branded: true,
                        ),
                        const SizedBox(width: 5.5),
                        Text(
                          adapter.name,
                          style: PolyglotTypography.uiLabel(
                            colors.textSecondary,
                            size: 11.5,
                            weight: FontWeight.w500,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          PolyglotIconButton(
            icon: Icons.open_in_full_rounded,
            tooltip: l10n.quickPromptExpandMain,
            size: 14,
            padding: const EdgeInsets.all(5),
            onPressed: () => widget.onExpandToMain(_targetSessionId),
          ),
          const SizedBox(width: 2),
          PolyglotIconButton(
            icon: PolyglotIcons.close,
            tooltip: l10n.quickPromptDismissTooltip,
            size: 14.5,
            padding: const EdgeInsets.all(5),
            onPressed: widget.onDismiss,
          ),
        ],
      ),
    );

    return Container(
      color: colors.bgSubtle,
      height: 40,
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (DesktopWindow.isSupported)
            Positioned.fill(
              child: DragToMoveArea(
                window: DesktopWindow.current,
                child: const ColoredBox(color: Colors.transparent),
              ),
            ),
          headerRow,
        ],
      ),
    );
  }

  Widget _buildResponseViewport(
    BuildContext context,
    PolyglotColors colors,
    AppLocalizations l10n, {
    required SessionSnapshot state,
    required AssistantMessageEntry? latestReply,
  }) {
    final pendingPerm = state.pendingPermission;
    final pendingQ = state.pendingQuestion;
    final statusLabel = switch (state.activityState) {
      AgentActivityState.thinking => l10n.quickPromptThinking,
      AgentActivityState.working => l10n.quickPromptWorking,
      _ => null,
    };

    return SingleChildScrollView(
      controller: _responseScrollController,
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (pendingPerm != null) ...[
            Container(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
              decoration: BoxDecoration(
                color: colors.bgAccentSubtle,
                borderRadius: BorderRadius.circular(9),
                border: Border.all(
                  color: colors.accentPrimary.withValues(alpha: 0.42),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      Icon(
                        PolyglotIcons.shield,
                        size: 15,
                        color: colors.accentPrimary,
                      ),
                      const SizedBox(width: 7),
                      Expanded(
                        child: Text(
                          (pendingPerm.request.title ??
                                  pendingPerm.request.toolName ??
                                  l10n.quickPromptApprovalNotice)
                              .trim(),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: PolyglotTypography.uiLabel(
                            colors.textPrimary,
                            size: 12.5,
                            weight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (pendingPerm.request.commandPreview != null &&
                      pendingPerm.request.commandPreview!.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 5,
                      ),
                      decoration: BoxDecoration(
                        color: colors.bgCanvas.withValues(alpha: 0.85),
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(
                          color: colors.borderSubtle.withValues(alpha: 0.65),
                        ),
                      ),
                      child: Text(
                        pendingPerm.request.commandPreview!,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: PolyglotTypography.mono(
                          colors.textSecondary,
                          size: 11,
                        ),
                      ),
                    ),
                  ],
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      if (pendingPerm.request.primaryAllowOption != null)
                        PolyglotChip(
                          backgroundColor: colors.accentPrimary,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 5,
                          ),
                          onTap: () => _targetSession?.respondToPermission(
                            PermissionSelected(
                              pendingPerm.request.primaryAllowOption!.optionId,
                            ),
                          ),
                          child: Text(
                            pendingPerm.request.primaryAllowOption!.name
                                    .trim()
                                    .isNotEmpty
                                ? pendingPerm.request.primaryAllowOption!.name
                                : l10n.permissionAllowOnce,
                            style: PolyglotTypography.uiLabel(
                              colors.accentOnPrimary,
                              size: 11.5,
                              weight: FontWeight.w600,
                            ),
                          ),
                        ),
                      if (pendingPerm.request.primaryAllowAlwaysOption != null)
                        PolyglotChip(
                          backgroundColor: colors.bgElevated,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 5,
                          ),
                          onTap: () => _targetSession?.respondToPermission(
                            PermissionSelected(
                              pendingPerm
                                  .request
                                  .primaryAllowAlwaysOption!
                                  .optionId,
                            ),
                          ),
                          child: Text(
                            pendingPerm.request.primaryAllowAlwaysOption!.name
                                    .trim()
                                    .isNotEmpty
                                ? pendingPerm
                                      .request
                                      .primaryAllowAlwaysOption!
                                      .name
                                : l10n.permissionAllowAlways,
                            style: PolyglotTypography.uiLabel(
                              colors.textPrimary,
                              size: 11.5,
                              weight: FontWeight.w500,
                            ),
                          ),
                        ),
                      PolyglotChip(
                        backgroundColor: colors.statusDanger.withValues(
                          alpha: 0.14,
                        ),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 5,
                        ),
                        onTap: () {
                          final rej = pendingPerm.request.primaryRejectOption;
                          if (rej != null) {
                            _targetSession?.respondToPermission(
                              PermissionSelected(rej.optionId),
                            );
                          } else {
                            _targetSession?.respondToPermission(
                              const PermissionCancelled(),
                            );
                          }
                        },
                        child: Text(
                          (pendingPerm.request.primaryRejectOption?.name ?? '')
                                  .trim()
                                  .isNotEmpty
                              ? pendingPerm.request.primaryRejectOption!.name
                              : l10n.permissionDeny,
                          style: PolyglotTypography.uiLabel(
                            colors.statusDanger,
                            size: 11.5,
                            weight: FontWeight.w600,
                          ),
                        ),
                      ),
                      PolyglotChip(
                        backgroundColor: colors.bgSubtle,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 9,
                          vertical: 5,
                        ),
                        onTap: () => widget.onExpandToMain(state.id),
                        child: Text(
                          l10n.quickPromptExpandMain,
                          style: PolyglotTypography.uiLabel(
                            colors.textSecondary,
                            size: 11.5,
                            weight: FontWeight.w500,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: 10),
          ],
          if (pendingQ != null) ...[
            _QuickAttentionBanner(
              icon: Icons.help_outline_rounded,
              color: colors.accentPrimary,
              label: l10n.quickPromptQuestionNotice,
              actionLabel: l10n.quickPromptExpandMain,
              onTap: () => widget.onExpandToMain(state.id),
            ),
            const SizedBox(height: 10),
          ],
          if (latestReply != null)
            PolyglotMarkdownView(
              data: latestReply.text,
              isStreaming: latestReply.isStreaming,
              workspacePath: state.hasWorkspace ? state.workspacePath : null,
            )
          else if (statusLabel != null)
            Row(
              children: [
                StatusDot(color: colors.accentPrimary, size: 6, pulsing: true),
                const SizedBox(width: 8),
                Text(
                  statusLabel,
                  style: PolyglotTypography.uiLabel(
                    colors.textMuted,
                    size: 12.5,
                    weight: FontWeight.w400,
                  ),
                ),
              ],
            ),
          if (state.error != null &&
              state.error!.message.trim().isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(
              state.error!.message,
              style: PolyglotTypography.uiLabel(
                colors.statusDanger,
                size: 12,
                weight: FontWeight.w400,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

final class _QuickAttentionBanner extends StatelessWidget {
  const _QuickAttentionBanner({
    required this.icon,
    required this.color,
    required this.label,
    required this.actionLabel,
    required this.onTap,
  });

  final IconData icon;
  final Color color;
  final String label;
  final String actionLabel;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: BoxDecoration(
            color: color.withValues(alpha: context.isDark ? 0.14 : 0.10),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: color.withValues(alpha: 0.4)),
          ),
          child: Row(
            children: [
              Icon(icon, size: 14, color: color),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: PolyglotTypography.uiLabel(
                    colors.textPrimary,
                    size: 11.5,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Text(
                actionLabel,
                style: PolyglotTypography.uiLabel(
                  color,
                  size: 11,
                  weight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
