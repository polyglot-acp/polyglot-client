import 'dart:async';
import 'dart:io';

import 'package:acp/acp.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../agents/agent_connection.dart';
import '../../../agents/agent_registry.dart';
import '../../../agents/composer_attachment.dart';
import '../../../services/command_registry.dart';
import '../../../services/workspace_service.dart';
import '../../../session/goal_format.dart';
import '../../../session/session_controller.dart';
import '../../../session/transcript_models.dart';
import '../../design/file_icon_theme.dart';
import '../../design/polyglot_icons.dart';
import '../../design/polyglot_theme.dart';
import '../../design/primitives.dart';
import '../../design/provider_icon.dart';
import '../approval/approval_bar.dart';
import '../composer/composer_bar.dart';
import '../question/question_prompt_card.dart';
import 'markdown_view.dart';
import 'tool_call_row.dart';

/// Document-style streaming transcript paired with approval bar & docked composer.
final class TranscriptView extends StatefulWidget {
  const TranscriptView({
    super.key,
    required this.controller,
    required this.composerController,
    required this.composerFocusNode,
    required this.recentWorkspaces,
    required this.onOpenLog,
    required this.onOpenDiffInReview,
    required this.onRetryConnect,
    this.agentRegistry,
    this.showLogButton = false,
    this.onSelectModel,
    this.onSwitchProviderModel,
    this.onAddCustomAgent,
    this.onSelectThoughtLevel,
    this.onToggleFastMode,
    this.onSelectMode,
    this.onToggleCollaborationPlan,
    this.onAuthenticateAgent,
    this.onOpenUsage,
  });

  final SessionController controller;
  final TextEditingController composerController;
  final FocusNode composerFocusNode;
  final List<WorkspaceEntry> recentWorkspaces;
  final AgentRegistry? agentRegistry;
  final bool showLogButton;
  final VoidCallback onOpenLog;
  final ValueChanged<String> onOpenDiffInReview;
  final VoidCallback onRetryConnect;
  final ValueChanged<String>? onSelectModel;
  final void Function(String agentId, String? modelId)? onSwitchProviderModel;
  final VoidCallback? onAddCustomAgent;
  final ValueChanged<String>? onSelectThoughtLevel;
  final ValueChanged<bool>? onToggleFastMode;
  final ValueChanged<String>? onSelectMode;
  final ValueChanged<bool>? onToggleCollaborationPlan;
  final VoidCallback? onAuthenticateAgent;
  final VoidCallback? onOpenUsage;

  @override
  State<TranscriptView> createState() => _TranscriptViewState();
}

final class _TranscriptViewState extends State<TranscriptView> {
  final ScrollController _scrollController = ScrollController();
  int _lastEntryCount = 0;
  bool _pinnedToBottom = true;
  bool _scrollScheduled = false;

  @override
  void initState() {
    super.initState();
    _lastEntryCount = widget.controller.state.entries.length;
    widget.controller.addListener(_onSessionChanged);
  }

  @override
  void didUpdateWidget(covariant TranscriptView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onSessionChanged);
      widget.controller.addListener(_onSessionChanged);
      _lastEntryCount = widget.controller.state.entries.length;
      _pinnedToBottom = true;
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onSessionChanged);
    _scrollController.dispose();
    super.dispose();
  }

  bool _onScrollNotification(ScrollNotification notification) {
    if (notification is ScrollUpdateNotification ||
        notification is OverscrollNotification ||
        notification is ScrollEndNotification) {
      final metrics = notification.metrics;
      final distanceFromBottom = metrics.maxScrollExtent - metrics.pixels;
      _pinnedToBottom = distanceFromBottom <= 48;
    }
    return false;
  }

  void _onSessionChanged() {
    final entries = widget.controller.state.entries;
    final count = entries.length;
    final hasNewEntry = count > _lastEntryCount;
    final appendedUserPrompt = hasNewEntry && entries.last is UserPromptEntry;
    _lastEntryCount = count;

    if (appendedUserPrompt) {
      _pinnedToBottom = true;
    }

    if (!_pinnedToBottom) return;
    if (!hasNewEntry && !widget.controller.state.isBusy) return;
    if (_scrollScheduled) return;

    _scrollScheduled = true;
    final smooth = appendedUserPrompt || hasNewEntry;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scrollScheduled = false;
      if (!mounted || !_scrollController.hasClients || !_pinnedToBottom) return;
      final max = _scrollController.position.maxScrollExtent;
      final delta = (max - _scrollController.offset).abs();
      if (delta < 1) return;
      if (smooth && delta > 36) {
        unawaited(
          _scrollController.animateTo(
            max,
            duration: PolyglotMotion.fast(context),
            curve: PolyglotMotion.easeOut,
          ),
        );
      } else {
        // High-frequency streaming chunks stay rock-steady without stacking
        // overlapping animateTo curves.
        _scrollController.jumpTo(max);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        final state = widget.controller.state;
        final entries = state.entries;
        final error = state.error;
        final pending = state.pendingPermission;
        final isMac = Platform.isMacOS;

        final body = Column(
          children: [
            Expanded(
              child: NotificationListener<ScrollNotification>(
                onNotification: _onScrollNotification,
                child: ListView.builder(
                  controller: _scrollController,
                  padding: const EdgeInsets.fromLTRB(32, 26, 32, 24),
                  itemCount:
                      entries.length +
                      (error != null ? 1 : 0) +
                      (state.isBusy ? 1 : 0),
                  itemBuilder: (context, index) {
                    Widget item;
                    Key revealKey;
                    if (index < entries.length) {
                      final entry = entries[index];
                      item = _buildEntry(
                        entries,
                        index,
                        entry,
                        state.workspacePath,
                      );
                      revealKey = ValueKey<String>('entry-${entry.id}');
                    } else if (state.isBusy && index == entries.length) {
                      item = _StreamingIndicator(
                        isConnecting: state.status == SessionStatus.connecting,
                        isGoalRun: _isActiveTurnGoalRun(entries),
                      );
                      revealKey = const ValueKey<String>('__streaming__');
                    } else {
                      item = _ErrorBanner(
                        error: error!,
                        loginCommand:
                            widget.controller.profile.loginCommandHint ??
                            widget.controller.profile.command,
                        showLogButton: widget.showLogButton,
                        onSignIn: widget.onAuthenticateAgent,
                        onRetry: widget.onRetryConnect,
                        onOpenLog: widget.onOpenLog,
                      );
                      revealKey = const ValueKey<String>('__error__');
                    }
                    return Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 740),
                        child: SizedBox(
                          width: double.infinity,
                          child: Padding(
                            padding: const EdgeInsets.only(bottom: 16),
                            child: _EntryReveal(key: revealKey, child: item),
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
            Container(
              padding: const EdgeInsets.fromLTRB(32, 8, 32, 18),
              color: colors.bgCanvas,
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 740),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      AnimatedSize(
                        duration: PolyglotMotion.normal(context),
                        curve: PolyglotMotion.easeOut,
                        alignment: Alignment.bottomCenter,
                        child: state.pendingPermission != null
                            ? ApprovalBar(
                                pending: state.pendingPermission!,
                                workspacePath: state.workspacePath,
                                onSelectOption: (optionId) => widget.controller
                                    .respondToPermission(
                                      PermissionSelected(optionId),
                                    ),
                                onCancel: () => widget.controller
                                    .respondToPermission(
                                      const PermissionCancelled(),
                                    ),
                                onViewFullDiff: widget.onOpenDiffInReview,
                              )
                            : (state.pendingQuestion != null
                                  ? QuestionPromptCard(
                                      prompt: state.pendingQuestion!,
                                      onSubmit: (answers) => unawaited(
                                        widget.controller.submitQuestionAnswers(
                                          answers,
                                        ),
                                      ),
                                      onDismiss: () => widget.controller
                                          .dismissPendingQuestion(
                                            decline: false,
                                          ),
                                      onDecline: () => widget.controller
                                          .dismissPendingQuestion(
                                            decline: true,
                                          ),
                                    )
                                  : const SizedBox.shrink()),
                      ),
                      ComposerBar(
                        controller: widget.composerController,
                        focusNode: widget.composerFocusNode,
                        heroMode: false,
                        agentId: widget.controller.profile.id,
                        agentName: widget.controller.profile.name,
                        providerKind: widget.controller.profile.providerKind,
                        agentRegistry: widget.agentRegistry,
                        isAgentReady: state.isConnected || state.error == null,
                        isBusy: state.isBusy,
                        workspacePath: state.workspacePath,
                        recentWorkspaces: widget.recentWorkspaces,
                        onSubmit: (text, attachments) => unawaited(
                          widget.controller.sendPrompt(
                            text,
                            attachments: attachments,
                          ),
                        ),
                        onStop: widget.controller.cancelTurn,
                        modelLabel: state.currentModelLabel,
                        modelConfigOption: state.modelConfigOption,
                        legacyModels: state.models,
                        onSelectModel: (id) =>
                            (widget.onSelectModel ??
                                    (v) => unawaited(
                                      widget.controller.selectModel(v),
                                    ))
                                .call(id),
                        onSwitchProviderModel: widget.onSwitchProviderModel,
                        onAddCustomAgent: widget.onAddCustomAgent,
                        thoughtLevelConfigOption:
                            state.thoughtLevelConfigOption,
                        onSelectThoughtLevel: (level) =>
                            (widget.onSelectThoughtLevel ??
                                    (v) => unawaited(
                                      widget.controller.selectThoughtLevel(v),
                                    ))
                                .call(level),
                        speedConfigOption: state.speedConfigOption,
                        isFastModeEnabled: state.isFastModeEnabled,
                        onToggleFastMode: (enabled) =>
                            (widget.onToggleFastMode ??
                                    (v) => unawaited(
                                      widget.controller.setFastMode(v),
                                    ))
                                .call(enabled),
                        modeLabel: state.currentModeLabel,
                        currentModeId: state.currentModeId,
                        availableModes: state.availableModes,
                        onSelectMode: (modeId) =>
                            (widget.onSelectMode ??
                                    (v) => unawaited(
                                      widget.controller.selectMode(v),
                                    ))
                                .call(modeId),
                        collaborationModeConfigOption:
                            state.collaborationModeConfigOption,
                        isCollaborationPlanEnabled:
                            state.isCollaborationPlanEnabled,
                        onToggleCollaborationPlan: (enabled) =>
                            (widget.onToggleCollaborationPlan ??
                                    (v) => unawaited(
                                      widget.controller
                                          .setCollaborationPlanMode(v),
                                    ))
                                .call(enabled),
                        availableCommands: state.availableCommands,
                        contextUsed: state.usage.contextUsed,
                        contextSize: state.usage.contextSize,
                        onOpenUsage: widget.onOpenUsage,
                        hasPendingPermission: pending != null,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        );

        if (pending == null) return body;

        void allowOnce() {
          if (widget.composerController.text.trim().isNotEmpty) return;
          final allow = pending.request.primaryAllowOption;
          if (allow != null) {
            widget.controller.respondToPermission(
              PermissionSelected(allow.optionId),
            );
          }
        }

        void allowAlways() {
          final allow =
              pending.request.primaryAllowAlwaysOption ??
              pending.request.primaryAllowOption;
          if (allow != null) {
            widget.controller.respondToPermission(
              PermissionSelected(allow.optionId),
            );
          }
        }

        return CallbackShortcuts(
          bindings: <ShortcutActivator, VoidCallback>{
            const SingleActivator(LogicalKeyboardKey.enter): allowOnce,
            const SingleActivator(LogicalKeyboardKey.numpadEnter): allowOnce,
            SingleActivator(
              LogicalKeyboardKey.enter,
              meta: isMac,
              control: !isMac,
            ): allowAlways,
            SingleActivator(
              LogicalKeyboardKey.numpadEnter,
              meta: isMac,
              control: !isMac,
            ): allowAlways,
            const SingleActivator(LogicalKeyboardKey.escape): () {
              final reject = pending.request.primaryRejectOption;
              if (reject != null) {
                widget.controller.respondToPermission(
                  PermissionSelected(reject.optionId),
                );
              } else {
                widget.controller.respondToPermission(
                  const PermissionCancelled(),
                );
              }
            },
          },
          child: body,
        );
      },
    );
  }

  Widget _buildEntry(
    List<TranscriptEntry> entries,
    int index,
    TranscriptEntry entry,
    String workspacePath,
  ) => switch (entry) {
    final UserPromptEntry prompt => _UserPromptCard(entry: prompt),
    final ProviderHandoffEntry handoff => _ProviderHandoffDivider(
      entry: handoff,
    ),
    final ThoughtEntry thought => _ThoughtRow(
      key: ValueKey<String>(thought.id),
      entry: thought,
    ),
    final AssistantMessageEntry message => _buildAssistantMessage(
      entries,
      index,
      message,
    ),
    final ToolCallEntry tool => ToolCallRow(
      key: ValueKey<String>(tool.id),
      entry: tool,
      workspacePath: workspacePath,
      onOpenDiffInReview: widget.onOpenDiffInReview,
    ),
  };

  /// Shows a quiet provider + model tag ONLY when this turn's model/provider
  /// differs from the previous assistant turn (zero noise on single-model threads).
  Widget _buildAssistantMessage(
    List<TranscriptEntry> entries,
    int index,
    AssistantMessageEntry message,
  ) {
    String? prevAgentId;
    String? prevModelId;
    for (var i = index - 1; i >= 0; i--) {
      final prior = entries[i];
      if (prior is AssistantMessageEntry) {
        prevAgentId = prior.agentId;
        prevModelId = prior.modelId;
        break;
      }
    }

    final changedFromPrev =
        prevAgentId != null &&
        (prevAgentId != message.agentId ||
            (prevModelId != null &&
                message.modelId != null &&
                prevModelId != message.modelId));

    // In a multi-provider / multi-model relay thread, also label the initial
    // assistant turn so every participating provider's contribution is clear
    // (single-model threads remain completely headerless).
    final isFirstInMultiModelThread =
        prevAgentId == null &&
        entries.any(
          (e) =>
              e is ProviderHandoffEntry ||
              (e is AssistantMessageEntry &&
                  e.id != message.id &&
                  e.agentId != null &&
                  (e.agentId != message.agentId ||
                      (e.modelId != null &&
                          message.modelId != null &&
                          e.modelId != message.modelId))),
        );

    final goalOutcome = message.isStreaming
        ? null
        : GoalPromptFormat.detectOutcome(message.text);
    final md = PolyglotMarkdownView(
      key: ValueKey<String>(message.id),
      data: message.text,
      isStreaming: message.isStreaming,
    );
    final body = goalOutcome == null
        ? md
        : Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              md,
              const SizedBox(height: 10),
              Align(
                alignment: Alignment.centerLeft,
                child: _GoalOutcomePill(outcome: goalOutcome),
              ),
            ],
          );
    if ((!changedFromPrev && !isFirstInMultiModelThread) ||
        message.agentId == null) {
      return body;
    }

    final colors = context.colors;
    final providerName =
        widget.agentRegistry?.adapterById(message.agentId!)?.name ??
        switch (message.agentId) {
          'codex' => 'Codex',
          'grok' => 'Grok',
          'agy' => 'Antigravity',
          _ => message.agentId!,
        };
    final modelText = message.modelLabel;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: 7),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              ProviderIcon.forAgentId(
                message.agentId!,
                size: 12.5,
                branded: true,
              ),
              const SizedBox(width: 6),
              Text(
                providerName,
                style: PolyglotTypography.uiLabel(
                  colors.textSecondary,
                  size: 11.5,
                  weight: FontWeight.w600,
                ),
              ),
              if (modelText != null && modelText.isNotEmpty) ...[
                const SizedBox(width: 6),
                Text(
                  '· $modelText',
                  style: PolyglotTypography.mono(colors.textMuted, size: 10.5),
                ),
              ],
            ],
          ),
        ),
        body,
      ],
    );
  }

  bool _isActiveTurnGoalRun(List<TranscriptEntry> entries) {
    for (var i = entries.length - 1; i >= 0; i--) {
      final entry = entries[i];
      if (entry is UserPromptEntry) {
        return GoalPromptFormat.parseGoalTask(entry.text) != null;
      }
    }
    return false;
  }
}

/// Subtle one-shot entrance fade + 4px glide for newly appended transcript rows.
final class _EntryReveal extends StatefulWidget {
  const _EntryReveal({super.key, required this.child});
  final Widget child;

  @override
  State<_EntryReveal> createState() => _EntryRevealState();
}

final class _EntryRevealState extends State<_EntryReveal>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final Animation<double> _opacity;
  late final Animation<Offset> _slide;
  bool _initialized = false;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 140),
    );
    final curved = CurvedAnimation(
      parent: _controller,
      curve: PolyglotMotion.easeOut,
    );
    _opacity = curved;
    _slide = Tween<Offset>(
      begin: const Offset(0, 4),
      end: Offset.zero,
    ).animate(curved);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_initialized) {
      _initialized = true;
      if (MediaQuery.disableAnimationsOf(context)) {
        _controller.value = 1.0;
      } else {
        unawaited(_controller.forward());
      }
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _controller,
    builder: (context, child) => Opacity(
      opacity: _opacity.value,
      child: Transform.translate(offset: _slide.value, child: child),
    ),
    child: widget.child,
  );
}

final class _UserPromptCard extends StatelessWidget {
  const _UserPromptCard({required this.entry});

  final UserPromptEntry entry;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 13, 16, 13),
      decoration: BoxDecoration(
        color: colors.bgUserCard,
        borderRadius: BorderRadius.circular(10),
      ),
      child: IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              width: 2.5,
              decoration: BoxDecoration(
                color: colors.accentPrimary,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (entry.attachments.isNotEmpty) ...[
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final att in entry.attachments)
                          Container(
                            height: 24,
                            padding: const EdgeInsets.symmetric(horizontal: 7),
                            decoration: BoxDecoration(
                              color: colors.bgCanvas,
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (att.kind == ComposerAttachmentKind.folder)
                                  const PolyglotFolderIcon(size: 12.5)
                                else if (att.kind == ComposerAttachmentKind.file)
                                  PolyglotFileIcon(
                                    filePath: att.path ?? att.displayName,
                                    size: 12.5,
                                  )
                                else
                                  Icon(
                                    Icons.image_outlined,
                                    size: 12.5,
                                    color: colors.textMuted,
                                  ),
                                const SizedBox(width: 5),
                                Text(
                                  att.displayName,
                                  style: PolyglotTypography.uiLabel(
                                    colors.textSecondary,
                                    size: 11,
                                  ),
                                ),
                              ],
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 8),
                  ],
                  if (GoalPromptFormat.parseGoalTask(entry.text)
                      case final String goalTask) ...[
                    Container(
                      margin: const EdgeInsets.only(bottom: 6),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 7,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: colors.bgAccentSubtle,
                        borderRadius: BorderRadius.circular(5),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.flag_outlined,
                            size: 11.5,
                            color: colors.accentPrimary,
                          ),
                          const SizedBox(width: 4),
                          Text(
                            'GOAL',
                            style: PolyglotTypography.mono(
                              colors.accentPrimary,
                              size: 10,
                              weight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                    SelectableText(
                      goalTask.isNotEmpty ? goalTask : '/goal',
                      style: PolyglotTypography.body(colors.textPrimary),
                    ),
                  ] else
                    SelectableText(
                      entry.text,
                      style: PolyglotTypography.body(colors.textPrimary),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

final class _ProviderHandoffDivider extends StatelessWidget {
  const _ProviderHandoffDivider({required this.entry});

  final ProviderHandoffEntry entry;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: colors.statusOkSubtle.withValues(alpha: 0.72),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        children: [
          Icon(
            Icons.subdirectory_arrow_right_rounded,
            size: 13.5,
            color: colors.statusOk,
          ),
          const SizedBox(width: 5),
          Text(
            'Switched provider',
            style: PolyglotTypography.mono(
              colors.statusOk,
              size: 11,
              weight: FontWeight.w500,
            ),
          ),
          const SizedBox(width: 8),
          ProviderIcon.forAgentId(entry.toAgentId, size: 12.5, branded: true),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              [
                entry.toAgentName,
                if (entry.toModelLabel != null &&
                    entry.toModelLabel!.isNotEmpty)
                  entry.toModelLabel!,
                if (entry.summaryNote != null && entry.summaryNote!.isNotEmpty)
                  entry.summaryNote!,
              ].join(' · '),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: PolyglotTypography.mono(colors.textSecondary, size: 11),
            ),
          ),
        ],
      ),
    );
  }
}

final class _ThoughtRow extends StatefulWidget {
  const _ThoughtRow({super.key, required this.entry});

  final ThoughtEntry entry;

  @override
  State<_ThoughtRow> createState() => _ThoughtRowState();
}

final class _ThoughtRowState extends State<_ThoughtRow> {
  bool _expanded = false;
  Timer? _ticker;

  @override
  void initState() {
    super.initState();
    _syncTicker();
  }

  @override
  void didUpdateWidget(covariant _ThoughtRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.entry.isCompleted != widget.entry.isCompleted) {
      _syncTicker();
    }
  }

  void _syncTicker() {
    if (!widget.entry.isCompleted) {
      _ticker ??= Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted) setState(() {});
      });
    } else {
      _ticker?.cancel();
      _ticker = null;
    }
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final duration = widget.entry.durationAt(DateTime.now());
    final seconds = duration.inSeconds.clamp(1, 9999);
    final label = widget.entry.isCompleted
        ? 'Thought for ${seconds}s'
        : 'Thinking… (${seconds}s)';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Align(
          alignment: Alignment.centerLeft,
          child: MouseRegion(
            cursor: SystemMouseCursors.click,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => setState(() => _expanded = !_expanded),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 2),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    CelestialStarMark(color: colors.accentSecondary, size: 12),
                    const SizedBox(width: 7),
                    Flexible(
                      child: Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: PolyglotTypography.uiLabel(
                          colors.accentSecondary,
                          size: 12.5,
                        ),
                      ),
                    ),
                    const SizedBox(width: 4),
                    AnimatedRotation(
                      turns: _expanded ? 0.25 : 0.0,
                      duration: PolyglotMotion.fast(context),
                      curve: PolyglotMotion.easeOut,
                      child: Icon(
                        PolyglotIcons.chevronRight,
                        size: 14,
                        color: colors.textMuted,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        AnimatedCrossFade(
          duration: PolyglotMotion.normal(context),
          sizeCurve: PolyglotMotion.easeOut,
          alignment: Alignment.topLeft,
          crossFadeState: _expanded
              ? CrossFadeState.showSecond
              : CrossFadeState.showFirst,
          firstChild: const SizedBox(width: double.infinity),
          secondChild: Container(
            width: double.infinity,
            margin: const EdgeInsets.only(top: 8, left: 5.25),
            padding: const EdgeInsets.only(left: 12.25, top: 2, bottom: 2),
            decoration: BoxDecoration(
              border: Border(
                left: BorderSide(
                  color: colors.accentSecondary.withValues(alpha: 0.55),
                  width: 1.5,
                ),
              ),
            ),
            child: SelectableText(
              widget.entry.text.trim(),
              style: PolyglotTypography.body(colors.textMuted, size: 12.5),
            ),
          ),
        ),
      ],
    );
  }
}

final class _GoalOutcomePill extends StatelessWidget {
  const _GoalOutcomePill({required this.outcome});

  final GoalOutcome outcome;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final completed = outcome == GoalOutcome.completed;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: completed
            ? colors.statusOkSubtle.withValues(alpha: 0.78)
            : colors.bgSubtle,
        borderRadius: BorderRadius.circular(7),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            completed ? PolyglotIcons.check : Icons.flag_outlined,
            size: 12.5,
            color: completed ? colors.statusOk : colors.textSecondary,
          ),
          const SizedBox(width: 5),
          Text(
            completed ? 'Goal completed' : 'Goal cancelled',
            style: PolyglotTypography.mono(
              completed ? colors.statusOk : colors.textSecondary,
              size: 10.5,
              weight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}

final class _StreamingIndicator extends StatelessWidget {
  const _StreamingIndicator({
    required this.isConnecting,
    this.isGoalRun = false,
  });

  final bool isConnecting;
  final bool isGoalRun;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Row(
      children: [
        SizedBox(
          width: 12,
          child: Center(
            child: StatusDot(
              color: colors.accentPrimary,
              size: 6.5,
              pulsing: true,
            ),
          ),
        ),
        const SizedBox(width: 7),
        Flexible(
          child: Text(
            isConnecting
                ? 'Connecting to agent…'
                : (isGoalRun
                      ? 'Running goal autonomously… (${DefaultShortcuts.stopAgent.platformLabel} to stop)'
                      : 'Streaming response… (${DefaultShortcuts.stopAgent.platformLabel} to stop)'),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: PolyglotTypography.mono(colors.textMuted, size: 11),
          ),
        ),
      ],
    );
  }
}

final class _ErrorBanner extends StatefulWidget {
  const _ErrorBanner({
    required this.error,
    required this.loginCommand,
    required this.onRetry,
    required this.onOpenLog,
    this.showLogButton = false,
    this.onSignIn,
  });

  final AgentError error;
  final String loginCommand;
  final bool showLogButton;
  final VoidCallback? onSignIn;
  final VoidCallback onRetry;
  final VoidCallback onOpenLog;

  @override
  State<_ErrorBanner> createState() => _ErrorBannerState();
}

final class _ErrorBannerState extends State<_ErrorBanner> {
  bool _copied = false;

  Future<void> _copyLoginCommand() async {
    await Clipboard.setData(ClipboardData(text: widget.loginCommand));
    if (!mounted) return;
    setState(() => _copied = true);
    await Future<void>.delayed(const Duration(milliseconds: 1400));
    if (mounted) setState(() => _copied = false);
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: colors.bgElevated,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: colors.statusDanger.withValues(alpha: 0.55),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(PolyglotIcons.alert, size: 16, color: colors.statusDanger),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  widget.error.isAuthError
                      ? 'Authentication required'
                      : 'Agent connection error',
                  style: PolyglotTypography.uiLabel(
                    colors.textPrimary,
                    size: 13,
                    weight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          SelectableText(
            widget.error.message,
            style: PolyglotTypography.body(colors.textSecondary, size: 12.5),
          ),
          if (widget.error.fixHint != null) ...[
            const SizedBox(height: 4),
            Text(
              widget.error.fixHint!,
              style: PolyglotTypography.body(colors.textMuted, size: 12),
            ),
          ],
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (widget.error.isAuthError && widget.onSignIn != null)
                SizedBox(
                  height: 28,
                  child: PolyglotChip(
                    onTap: widget.onSignIn,
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    borderRadius: 7,
                    backgroundColor: colors.accentPrimary,
                    child: Center(
                      child: Text(
                        'Sign in…',
                        style: PolyglotTypography.uiLabel(
                          colors.accentOnPrimary,
                          size: 12,
                        ),
                      ),
                    ),
                  ),
                ),
              if (widget.error.isAuthError)
                SizedBox(
                  height: 28,
                  child: PolyglotChip(
                    onTap: _copyLoginCommand,
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    borderRadius: 7,
                    backgroundColor: colors.bgCanvas,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          '\$ ${widget.loginCommand}',
                          style: PolyglotTypography.monoBadge(
                            colors.textPrimary,
                            size: 11.5,
                          ),
                        ),
                        const SizedBox(width: 10),
                        if (_copied) ...[
                          Icon(
                            PolyglotIcons.check,
                            size: 12,
                            color: colors.statusOk,
                          ),
                          const SizedBox(width: 4),
                        ],
                        Text(
                          _copied ? 'Copied' : 'Copy',
                          style: PolyglotTypography.uiLabel(
                            _copied ? colors.statusOk : colors.accentPrimary,
                            size: 11.5,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              SizedBox(
                height: 28,
                child: PolyglotChip(
                  onTap: widget.onRetry,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  borderRadius: 7,
                  backgroundColor: widget.error.isAuthError &&
                          widget.onSignIn != null
                      ? colors.bgHover
                      : colors.accentPrimary,
                  child: Center(
                    child: Text(
                      'Retry',
                      style: PolyglotTypography.uiLabel(
                        widget.error.isAuthError && widget.onSignIn != null
                            ? colors.textPrimary
                            : colors.accentOnPrimary,
                        size: 12,
                      ),
                    ),
                  ),
                ),
              ),
              if (widget.showLogButton)
                SizedBox(
                  height: 28,
                  child: PolyglotChip(
                    onTap: widget.onOpenLog,
                    padding: const EdgeInsets.symmetric(horizontal: 11),
                    borderRadius: 7,
                    backgroundColor: colors.bgHover,
                    child: Center(
                      child: Text(
                        'Open Log',
                        style: PolyglotTypography.uiLabel(
                          colors.textSecondary,
                          size: 12,
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}
