import 'dart:async';

import 'package:acp/acp.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../agents/agent_profile.dart';
import '../../../agents/agent_registry.dart';
import '../../../agents/composer_attachment.dart';
import '../../../infra/hub_protocol.dart';
import '../../../services/app_settings.dart';
import '../../../services/composer_history_service.dart';
import '../../../services/shell_assistant_service.dart';
import '../../../services/skills_registry.dart';
import '../../../services/workspace_file_indexer.dart';
import '../../../services/workspace_service.dart';
import '../../../session/slash_command_catalog.dart';
import '../../../session/transcript_models.dart';
import '../graph/branch_dialogs.dart';
import 'broadcast_config_tray.dart';
import 'composer_focus_dialog.dart';
import 'composer_overlays.dart';
import 'controllers/composer_attachment_coordinator.dart';
import 'controllers/composer_draft_actions.dart';
import 'controllers/composer_history_coordinator.dart';
import 'controllers/composer_keyboard_handler.dart';
import 'controllers/composer_popover_coordinator.dart';
import 'widgets/composer_action_button.dart';
import 'widgets/composer_input_surface.dart';
import 'widgets/composer_pickers.dart';
import 'widgets/composer_popover_overlay.dart';
import 'widgets/composer_toolbar.dart';

export 'controllers/composer_popover_coordinator.dart' show ComposerShellMode;

/// Aerospace Composer supporting Hero (empty state) and Docked (active
/// transcript) presentations with:
/// - Uniform 28px single-line attachment strip + `+N more ⌄` overflow
/// - Live `/` slash commands & `@` workspace file/folder picker (Catppuccin SVGs)
/// - Unified `[ProviderIcon Model ⌄]` picker across all registered ACP agents
/// - N-level lunar effort + tucked-in `Fast mode` toggle (`FastBoltGlyph`)
/// - Semantically grouped Mode + folded Codex `Plan` (`collaboration_mode`)
/// - Safe CJK IME submission and unified stroke chevrons everywhere
///
/// Origin: ADR 0010 (Wave 2c) — thin widget shell delegating attachment staging,
/// history recall, inline popovers, pickers, toolbar, and action buttons to
/// `composer/controllers/*` and `composer/widgets/*`.
final class ComposerBar extends StatefulWidget {
  const ComposerBar({
    super.key,
    required this.controller,
    required this.focusNode,
    required this.heroMode,
    required this.agentId,
    required this.agentName,
    required this.providerKind,
    required this.isAgentReady,
    required this.isBusy,
    required this.workspacePath,
    required this.recentWorkspaces,
    required this.onSubmit,
    required this.onStop,
    this.onBroadcast,
    this.defaultBroadcastSingleRound = true,
    this.defaultBranchReturnPolicy = BranchReturnPolicy.direct,
    this.savedBroadcastTargets = const <BroadcastTargetSlot>[],
    this.onSavedBroadcastTargetsChanged,
    this.pendingForkAnchor,
    this.onCancelFork,
    this.onForkSubmit,
    this.requireBranchBypassConsent = false,
    this.onDismissBranchBypassConsent,
    this.agentRegistry,
    this.onSelectWorkspace,
    this.modelLabel,
    this.modelConfigOption,
    this.legacyModels,
    this.onSelectModel,
    this.onSwitchProviderModel,
    this.onAddCustomAgent,
    this.thoughtLevelConfigOption,
    this.onSelectThoughtLevel,
    this.speedConfigOption,
    this.isFastModeEnabled = false,
    this.onToggleFastMode,
    this.modeLabel,
    this.currentModeId,
    this.availableModes = const [],
    this.onSelectMode,
    this.collaborationModeConfigOption,
    this.isCollaborationPlanEnabled = false,
    this.onToggleCollaborationPlan,
    this.availableCommands = const [],
    this.hubSkills = const [],
    this.onUniversalCommand,
    this.activeGoal,
    this.onControlGoal,
    this.contextUsed = 0,
    this.contextSize = 0,
    this.contextEffectiveLimit,
    this.contextUsagePendingRefresh = false,
    this.showContextMeter = true,
    this.onOpenUsage,
    this.hasPendingPermission = false,
    this.hasPendingQuestion = false,
    this.initialAttachments = const [],
    this.droppedFilesStream,
    this.queuedPrompts = const [],
    this.isQueuePaused = false,
    this.queuePauseReason = PromptQueuePauseReason.none,
    this.steerPhase = SteerPhase.idle,
    this.steerBuffer = const [],
    this.backgroundTasks = const [],
    this.onCancelBackgroundTask,
    this.busySubmitBehavior = BusySubmitBehavior.enterQueuesCtrlEnterSteers,
    this.supportsNativeSteer = false,
    this.onQueuePrompt,
    this.onInstantSend,
    this.onForceInterruptSteer,
    this.onRemoveQueuedPrompt,
    this.onClearQueuedPrompts,
    this.onPauseQueue,
    this.onResumeQueue,
    this.availableSessions = const <SessionReferenceOption>[],
    this.existingSessionIds,
    this.attachmentInbox,
    this.onRunShellCommand,
    this.shellAssistant,
    this.remoteShellTargetLabel,
    this.inputHistory,
    this.remoteNodes = const <HubNodeInfo>[],
    this.remoteAgents = const <HubRemoteAgent>[],
    this.selectedRemoteNodeId,
    this.onSelectRemoteTarget,
    this.onUploadRemoteFile,
    this.onAbortRemoteFileTransfer,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final bool heroMode;
  final String agentId;
  final String agentName;
  final AgentProviderKind providerKind;
  final bool isAgentReady;
  final bool isBusy;
  final String? workspacePath;
  final List<WorkspaceEntry> recentWorkspaces;
  final List<SessionReferenceOption> availableSessions;
  final Set<String>? existingSessionIds;
  final ComposerAttachmentInbox? attachmentInbox;

  /// Callback invoked when submitting an inline `!cmd` (`sharedWithAgent: true`)
  /// or `!!cmd` (`sharedWithAgent: false`) local shell command.
  final void Function(String command, {required bool sharedWithAgent})?
  onRunShellCommand;

  /// Optional shell intelligence provider powering real syntax-highlighting
  /// plugin integration and cross-platform `Tab` completion in `!` / `!!` mode
  /// (local [ShellAssistantService] or remote L2 proxy).
  final ShellAssistantProvider? shellAssistant;

  /// When non-null, `!` / `!!` shell commands execute on a remote Relay node
  /// (e.g. `macOS · zsh · MacBook Pro`) rather than on this local machine.
  final String? remoteShellTargetLabel;

  /// Optional shared input history store powering terminal-style `↑` / `↓`
  /// recall across prompts and inline `!` / `!!` shell commands.
  final ComposerHistoryService? inputHistory;
  final AgentRegistry? agentRegistry;

  /// Online remote peer nodes available for launching a new remote session
  /// directly from the hero composer without visiting Settings.
  final List<HubNodeInfo> remoteNodes;

  /// When non-empty (remote Hero or remote session), the provider + model menu
  /// lists the remote node's advertised agents instead of local [agentRegistry].
  final List<HubRemoteAgent> remoteAgents;

  /// Currently selected remote node ID for hero session creation (`null` = local).
  final String? selectedRemoteNodeId;

  /// Invoked when the user switches target device (`nodeId == null` for local)
  /// or picks a remote/local project folder inside the unified workspace picker.
  final void Function(String? nodeId, {String? workspacePath})?
  onSelectRemoteTarget;

  /// When non-null (remote session or remote Hero draft), local files and
  /// images added via paste, drop, or file picker are automatically staged onto
  /// the remote node via `node.file.transfer.*` chunked upload.
  final RemoteFileUploader? onUploadRemoteFile;

  /// Best-effort abort hook invoked when a pending remote file upload is
  /// removed or cancelled.
  final RemoteFileTransferAborter? onAbortRemoteFileTransfer;

  /// Null when in an active session whose workspace `cwd` is fixed.
  final ValueChanged<String>? onSelectWorkspace;
  final void Function(String text, List<ComposerAttachment> attachments)
  onSubmit;
  final VoidCallback onStop;

  /// Optional multi-agent parallel broadcast callback (ADR 0007).
  final void Function(
    String text,
    List<BroadcastTargetSlot> targets, {
    required bool autoLand,
    required BranchReturnPolicy returnPolicy,
    required bool singleRound,
    List<ComposerAttachment> attachments,
  })?
  onBroadcast;
  final bool defaultBroadcastSingleRound;
  final BranchReturnPolicy defaultBranchReturnPolicy;
  final List<BroadcastTargetSlot> savedBroadcastTargets;
  final ValueChanged<List<BroadcastTargetSlot>>? onSavedBroadcastTargetsChanged;
  final ComposerForkAnchor? pendingForkAnchor;
  final VoidCallback? onCancelFork;
  final void Function(
    ComposerForkAnchor anchor,
    String? prompt,
    List<BroadcastTargetSlot> targets, {
    required bool autoLand,
    required BranchReturnPolicy returnPolicy,
    List<ComposerAttachment> attachments,
  })?
  onForkSubmit;
  final bool requireBranchBypassConsent;
  final VoidCallback? onDismissBranchBypassConsent;
  final String? modelLabel;
  final ConfigOption? modelConfigOption;
  final SessionModels? legacyModels;
  final ValueChanged<String>? onSelectModel;

  /// Invoked when the user picks a model belonging to a DIFFERENT ACP provider.
  final void Function(String agentId, String? modelId)? onSwitchProviderModel;
  final VoidCallback? onAddCustomAgent;

  final ConfigOption? thoughtLevelConfigOption;
  final ValueChanged<String>? onSelectThoughtLevel;
  final ConfigOption? speedConfigOption;
  final bool isFastModeEnabled;
  final ValueChanged<bool>? onToggleFastMode;

  final String? modeLabel;
  final String? currentModeId;
  final List<ModeInfo> availableModes;
  final ValueChanged<String>? onSelectMode;
  final ConfigOption? collaborationModeConfigOption;
  final bool isCollaborationPlanEnabled;
  final ValueChanged<bool>? onToggleCollaborationPlan;

  final List<AvailableCommand> availableCommands;
  final List<PolyglotSkill> hubSkills;
  final void Function(String actionId, String args)? onUniversalCommand;
  final GoalSnapshot? activeGoal;
  final ValueChanged<String>? onControlGoal;
  final int contextUsed;
  final int contextSize;
  final int? contextEffectiveLimit;
  final bool contextUsagePendingRefresh;
  final bool showContextMeter;
  final VoidCallback? onOpenUsage;
  final bool hasPendingPermission;
  final bool hasPendingQuestion;
  final List<ComposerAttachment> initialAttachments;
  final List<QueuedPromptItem> queuedPrompts;
  final bool isQueuePaused;
  final PromptQueuePauseReason queuePauseReason;
  final SteerPhase steerPhase;
  final List<QueuedPromptItem> steerBuffer;
  final List<BackgroundTaskItem> backgroundTasks;
  final ValueChanged<String>? onCancelBackgroundTask;
  final BusySubmitBehavior busySubmitBehavior;
  final bool supportsNativeSteer;
  final void Function(
    String text,
    List<ComposerAttachment> attachments,
    String? workflowModeName,
  )?
  onQueuePrompt;
  final void Function(String text, List<ComposerAttachment> attachments)?
  onInstantSend;
  final VoidCallback? onForceInterruptSteer;
  final ValueChanged<String>? onRemoveQueuedPrompt;
  final VoidCallback? onClearQueuedPrompts;
  final VoidCallback? onPauseQueue;
  final VoidCallback? onResumeQueue;

  /// Optional stream of local paths dropped onto the host window (M4-F).
  final Stream<List<String>>? droppedFilesStream;

  @override
  State<ComposerBar> createState() => _ComposerBarState();
}

final class _ComposerBarState extends State<ComposerBar> {
  final GlobalKey _composerBoxKey = GlobalKey();
  final LayerLink _composerLayerLink = LayerLink();
  final OverlayPortalController _popoverPortalController =
      OverlayPortalController();
  final FocusNode _previewFocusNode = FocusNode();

  final GlobalKey _attachKey = GlobalKey();
  final GlobalKey _workspaceKey = GlobalKey();
  final GlobalKey _modelKey = GlobalKey();
  final GlobalKey _thoughtKey = GlobalKey();
  final GlobalKey _modeKey = GlobalKey();

  late final ComposerAttachmentCoordinator _attachments;
  late final ComposerHistoryCoordinator _history;
  late final ComposerPopoverCoordinator _popovers;

  bool _focused = false;
  StreamSubscription<List<String>>? _droppedFilesSub;
  ComposerWorkflowMode? _activeWorkflowMode;
  bool _markdownPreviewMode = false;
  bool _focusDialogOpen = false;
  late final ValueNotifier<bool> _isBusyNotifier = ValueNotifier<bool>(
    widget.isBusy,
  );

  Size? _lastOverlayScreenSize;
  bool _overlayRepositionScheduled = false;
  bool _pendingPostFramePopoverUpdate = false;
  bool _broadcastMode = false;
  late BranchReturnPolicy _broadcastReturnPolicy;
  List<BroadcastTargetSlot> _broadcastSlots = <BroadcastTargetSlot>[];

  bool _supportsWorkflowMode(ComposerWorkflowMode mode) {
    if (mode == ComposerWorkflowMode.plan) return true;
    if (mode == ComposerWorkflowMode.goal) {
      return widget.availableCommands.any(
            (c) => c.name.toLowerCase() == 'goal',
          ) ||
          widget.providerKind == AgentProviderKind.antigravity ||
          widget.providerKind == AgentProviderKind.codex ||
          widget.providerKind == AgentProviderKind.grok;
    }
    return widget.availableCommands.any(
          (c) => c.name.toLowerCase() == mode.slashName,
        ) ||
        (widget.availableCommands.isEmpty &&
            widget.providerKind == AgentProviderKind.antigravity);
  }

  ComposerPopoverContext _popoverContext() => (
    controller: widget.controller,
    focusDialogOpen: _focusDialogOpen,
    heroMode: widget.heroMode,
    canRunShellCommand: widget.onRunShellCommand != null,
    activeWorkflowMode: _activeWorkflowMode,
    providerKind: widget.providerKind,
    agentName: widget.agentName,
    availableCommands: widget.availableCommands,
    availableProfiles: widget.agentRegistry?.profiles ?? const <AgentProfile>[],
    hubSkills: widget.hubSkills,
    workspacePath: widget.workspacePath,
    availableSessions: widget.availableSessions,
    shellAssistant: widget.shellAssistant,
    supportsWorkflowMode: _supportsWorkflowMode,
    onSchedulePostFrameUpdate: _schedulePostFramePopoverUpdate,
    onExitMarkdownPreview: () => _markdownPreviewMode = false,
    onPromoteWorkflowMode: (mode) => _activeWorkflowMode = mode,
  );

  @override
  void initState() {
    super.initState();
    _attachments = ComposerAttachmentCoordinator(
      initialAttachments: widget.initialAttachments,
      uploadRemoteFileProvider: () => widget.onUploadRemoteFile,
      abortRemoteFileTransferProvider: () => widget.onAbortRemoteFileTransfer,
      workspacePathProvider: () => widget.workspacePath,
    );
    _history = ComposerHistoryCoordinator(
      historyProvider: () => widget.inputHistory,
    );
    _popovers = ComposerPopoverCoordinator();

    _attachments.addListener(_onCoordinatorChanged);
    _popovers.addListener(_onCoordinatorChanged);

    _broadcastReturnPolicy = widget.defaultBranchReturnPolicy.normalizedUiMode;
    if (widget.pendingForkAnchor != null) {
      _hydrateBroadcastSlots();
    }
    widget.focusNode.addListener(_onFocusChange);
    _previewFocusNode.addListener(_onFocusChange);
    widget.controller.addListener(_onTextChange);
    _subscribeDroppedFiles();
    widget.attachmentInbox?.addListener(_drainAttachmentInbox);
    widget.shellAssistant?.addListener(_onShellAssistantChanged);
    _drainAttachmentInbox(focusComposer: false);
  }

  void _onCoordinatorChanged() {
    if (!mounted) return;
    if (SchedulerBinding.instance.schedulerPhase !=
        SchedulerPhase.persistentCallbacks) {
      setState(() {});
    }
    _syncPopoverOverlay();
  }

  void _drainAttachmentInbox({bool focusComposer = true}) {
    final inbox = widget.attachmentInbox;
    if (inbox == null || !inbox.hasPending || !mounted) return;
    final addedQuoteId = _attachments.drainInbox(inbox);
    if (addedQuoteId == null && focusComposer) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) widget.focusNode.requestFocus();
      });
    }
  }

  void _subscribeDroppedFiles() {
    unawaited(_droppedFilesSub?.cancel());
    _droppedFilesSub = widget.droppedFilesStream?.listen((paths) {
      if (!mounted || paths.isEmpty) return;
      unawaited(_attachments.attachDroppedPaths(paths));
    });
  }

  @override
  void didUpdateWidget(covariant ComposerBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.focusNode != widget.focusNode) {
      oldWidget.focusNode.removeListener(_onFocusChange);
      widget.focusNode.addListener(_onFocusChange);
    }
    final controllerChanged = oldWidget.controller != widget.controller;
    if (controllerChanged) {
      oldWidget.controller.removeListener(_onTextChange);
      widget.controller.addListener(_onTextChange);
    }
    if (oldWidget.droppedFilesStream != widget.droppedFilesStream) {
      _subscribeDroppedFiles();
    }
    if (oldWidget.attachmentInbox != widget.attachmentInbox) {
      oldWidget.attachmentInbox?.removeListener(_drainAttachmentInbox);
      widget.attachmentInbox?.addListener(_drainAttachmentInbox);
      _drainAttachmentInbox(focusComposer: false);
    }
    final shellAssistantChanged =
        oldWidget.shellAssistant != widget.shellAssistant;
    if (shellAssistantChanged) {
      oldWidget.shellAssistant?.removeListener(_onShellAssistantChanged);
      widget.shellAssistant?.addListener(_onShellAssistantChanged);
    }
    if (controllerChanged || shellAssistantChanged) {
      _popovers.invalidateShellRequests();
      if (_popovers.shellMode != null) {
        _syncShellHighlight(immediate: true, force: true);
      }
    }
    if (oldWidget.isBusy != widget.isBusy) {
      final nextBusy = widget.isBusy;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _isBusyNotifier.value != nextBusy) {
          _isBusyNotifier.value = nextBusy;
        }
      });
    }
    if (_activeWorkflowMode != null &&
        !_supportsWorkflowMode(_activeWorkflowMode!)) {
      _activeWorkflowMode = null;
    }
    if (oldWidget.defaultBranchReturnPolicy !=
            widget.defaultBranchReturnPolicy &&
        !_broadcastMode &&
        widget.pendingForkAnchor == null) {
      _broadcastReturnPolicy =
          widget.defaultBranchReturnPolicy.normalizedUiMode;
    }
    if (oldWidget.pendingForkAnchor?.entryId !=
            widget.pendingForkAnchor?.entryId &&
        widget.pendingForkAnchor != null) {
      _broadcastReturnPolicy =
          widget.defaultBranchReturnPolicy.normalizedUiMode;
      _hydrateBroadcastSlots();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) widget.focusNode.requestFocus();
      });
    }
    if (oldWidget.savedBroadcastTargets != widget.savedBroadcastTargets &&
        !_broadcastMode &&
        widget.pendingForkAnchor == null) {
      _broadcastSlots = <BroadcastTargetSlot>[];
    }
    if (oldWidget.selectedRemoteNodeId != widget.selectedRemoteNodeId) {
      _broadcastSlots = <BroadcastTargetSlot>[];
      _attachments.handleRemoteTargetChanged(
        previousAborter: oldWidget.onAbortRemoteFileTransfer,
      );
    }
    if (oldWidget.agentId != widget.agentId ||
        oldWidget.providerKind != widget.providerKind ||
        oldWidget.agentName != widget.agentName ||
        oldWidget.availableCommands != widget.availableCommands ||
        oldWidget.hubSkills != widget.hubSkills ||
        oldWidget.workspacePath != widget.workspacePath) {
      _popovers.updateInlinePopovers(
        _popoverContext(),
        allowControllerMutation: false,
      );
      if (_popovers.shellMode != null &&
          oldWidget.workspacePath != widget.workspacePath) {
        _syncShellHighlight(immediate: true);
      }
      _syncPopoverOverlay();
    }
  }

  @override
  void dispose() {
    _attachments.removeListener(_onCoordinatorChanged);
    _popovers.removeListener(_onCoordinatorChanged);
    _attachments.dispose();
    _history.dispose();
    _popovers.dispose();
    widget.shellAssistant?.removeListener(_onShellAssistantChanged);
    widget.attachmentInbox?.removeListener(_drainAttachmentInbox);
    unawaited(_droppedFilesSub?.cancel());
    widget.focusNode.removeListener(_onFocusChange);
    _previewFocusNode.removeListener(_onFocusChange);
    _previewFocusNode.dispose();
    _isBusyNotifier.dispose();
    widget.controller.removeListener(_onTextChange);
    super.dispose();
  }

  void _onFocusChange() {
    final hasFocus = widget.focusNode.hasFocus || _previewFocusNode.hasFocus;
    if (mounted && _focused != hasFocus) {
      setState(() => _focused = hasFocus);
    }
  }

  void _onTextChange() {
    if (_focusDialogOpen) return;
    _history.handleTextChanged(widget.controller.text);
    _popovers.updateInlinePopovers(_popoverContext());
    if (mounted) setState(() {});
    _syncPopoverOverlay();
  }

  void _onShellAssistantChanged() {
    if (!mounted || _popovers.shellMode == null) return;
    _syncShellHighlight(immediate: true, force: true);
  }

  void _syncShellHighlight({bool immediate = false, bool force = false}) {
    _popovers.syncShellHighlight(
      controller: widget.controller,
      shellAssistant: widget.shellAssistant,
      workspacePath: widget.workspacePath,
      immediate: immediate,
      force: force,
    );
  }

  void _syncPopoverOverlay() {
    if (!mounted) return;
    final shouldShow = _popovers.hasAnyPopover && !_focusDialogOpen;
    if (_popoverPortalController.isShowing == shouldShow) return;
    final phase = SchedulerBinding.instance.schedulerPhase;
    if (phase == SchedulerPhase.idle ||
        phase == SchedulerPhase.postFrameCallbacks) {
      if (shouldShow) {
        _popoverPortalController.show();
      } else {
        _popoverPortalController.hide();
      }
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final wantShow = _popovers.hasAnyPopover && !_focusDialogOpen;
      if (wantShow && !_popoverPortalController.isShowing) {
        _popoverPortalController.show();
      } else if (!wantShow && _popoverPortalController.isShowing) {
        _popoverPortalController.hide();
      }
    });
  }

  void _schedulePostFramePopoverUpdate() {
    if (_pendingPostFramePopoverUpdate) return;
    _pendingPostFramePopoverUpdate = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _pendingPostFramePopoverUpdate = false;
      if (!mounted) return;
      setState(() => _popovers.updateInlinePopovers(_popoverContext()));
      _syncPopoverOverlay();
    });
  }

  void _scheduleOverlayReposition() {
    if (_overlayRepositionScheduled) return;
    _overlayRepositionScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _overlayRepositionScheduled = false;
      if (mounted && _popoverPortalController.isShowing) {
        setState(() {});
      }
    });
  }

  void _applyHistoryRecall(ComposerHistoryRecallResult recall) {
    final safeWorkflow =
        (recall.shellMode == null &&
            recall.workflowMode != null &&
            _supportsWorkflowMode(recall.workflowMode!))
        ? recall.workflowMode
        : null;
    _history.suppressResetOnTextChange = true;
    try {
      _popovers.clearSlashState();
      _popovers.clearMentionState();
      _popovers.clearShellCompletionState();
      _popovers.clearUnsupportedNotice();
      if (recall.shellMode == null) {
        _popovers.exitShellMode(widget.controller);
        _activeWorkflowMode = safeWorkflow;
      } else {
        _activeWorkflowMode = null;
        _markdownPreviewMode = false;
        _popovers.setShellMode(recall.shellMode);
      }
      if (recall.isHistoryRecall) {
        _popovers.suppressPopoversForRecalledText(recall.text);
        _history.markRecalledText(recall.text);
      } else {
        _popovers.clearDismissedTokens();
      }
      widget.controller.value = TextEditingValue(
        text: recall.text,
        selection: TextSelection.collapsed(offset: recall.text.length),
      );
      if (recall.shellMode != null) {
        _syncShellHighlight(immediate: true);
      }
      setState(() {});
      _syncPopoverOverlay();
    } finally {
      _history.suppressResetOnTextChange = false;
    }
  }

  bool _handleHistoryArrow({required bool up}) {
    if (_popovers.hasAnyPopover) return false;
    if (HardwareKeyboard.instance.isControlPressed ||
        HardwareKeyboard.instance.isMetaPressed ||
        HardwareKeyboard.instance.isAltPressed ||
        HardwareKeyboard.instance.isShiftPressed) {
      return false;
    }
    final result = _history.navigate(
      up: up,
      text: widget.controller.text,
      selection: widget.controller.selection,
      currentShellMode: _popovers.shellMode,
      currentWorkflowMode: _activeWorkflowMode,
      canRunShellCommand: widget.onRunShellCommand != null,
    );
    if (!result.handled) return false;
    if (result.recall != null) {
      _applyHistoryRecall(result.recall!);
    }
    return true;
  }

  void _applySlashCommand(SlashCommandEntry entry) => applyComposerSlashCommand(
    entry: entry,
    isBusy: widget.isBusy,
    controller: widget.controller,
    focusNode: widget.focusNode,
    popovers: _popovers,
    supportsWorkflowMode: _supportsWorkflowMode,
    mutateState: setState,
    onSyncPopoverOverlay: _syncPopoverOverlay,
    onSetWorkflowMode: (mode) => _activeWorkflowMode = mode,
    onShowModelMenu: _showModelMenu,
    onUniversalCommand: widget.onUniversalCommand,
  );

  void _applyMentionSession(SessionReferenceOption session) =>
      applyComposerMentionSession(
        session: session,
        controller: widget.controller,
        focusNode: widget.focusNode,
        popovers: _popovers,
        attachments: _attachments,
        mutateState: setState,
        onSyncPopoverOverlay: _syncPopoverOverlay,
      );

  void _applyMentionItem(WorkspaceContextItem item) => applyComposerMentionItem(
    item: item,
    controller: widget.controller,
    focusNode: widget.focusNode,
    popovers: _popovers,
    attachments: _attachments,
    mutateState: setState,
    onSyncPopoverOverlay: _syncPopoverOverlay,
  );

  void _openAttachmentPreview(ComposerAttachment att) =>
      openComposerAttachmentPreview(
        context: context,
        attachment: att,
        allAttachments: _attachments.attachments,
        workspacePath: widget.workspacePath,
      );

  Future<void> _openFocusMode() async {
    if (_focusDialogOpen || !mounted) return;

    _popovers.clearSlashState();
    _popovers.clearMentionState();
    if (_popoverPortalController.isShowing) {
      _popoverPortalController.hide();
    }
    setState(() => _focusDialogOpen = true);

    var submitted = false;
    try {
      submitted = await ComposerFocusDialog.show(
        context,
        controller: widget.controller,
        agentName: widget.agentName,
        providerKind: widget.providerKind,
        modelLabel: widget.modelLabel ?? widget.modelConfigOption?.currentLabel,
        workspacePath: widget.workspacePath,
        attachments: _attachments.attachments,
        onAddAttachments: (incoming) =>
            _attachments.addUniqueAttachments(incoming, uploadIfRemote: true),
        onRemoveAttachment: _attachments.removeAttachment,
        onTapAttachment: _openAttachmentPreview,
        activeWorkflowMode: _activeWorkflowMode,
        onClearWorkflowMode: () {
          if (mounted) {
            setState(() => _activeWorkflowMode = null);
          }
        },
        isBusy: widget.isBusy,
        isBusyListenable: _isBusyNotifier,
        busySubmitBehavior: widget.busySubmitBehavior,
        supportsNativeSteer: widget.supportsNativeSteer,
        queuedPromptCount: widget.queuedPrompts.length,
        initialPreviewActive: _markdownPreviewMode,
        onSubmit: () {
          _focusDialogOpen = false;
          _submitIfReady();
        },
        onQueuePrompt: widget.onQueuePrompt != null
            ? () {
                _focusDialogOpen = false;
                _queueCurrentDraft();
              }
            : null,
        onInstantSend: widget.onInstantSend != null
            ? () {
                _focusDialogOpen = false;
                _instantSendCurrentDraft();
              }
            : null,
        onStop: widget.onStop,
      );
    } finally {
      _focusDialogOpen = false;
    }

    if (!mounted) return;
    setState(() {});
    if (!submitted) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (_markdownPreviewMode) {
          _previewFocusNode.requestFocus();
        } else {
          widget.focusNode.requestFocus();
        }
      });
    }
  }

  bool get _hasDraft {
    final activeMode = _activeWorkflowMode;
    if (activeMode != null) {
      return !activeMode.requiresArgument ||
          widget.controller.text.trim().isNotEmpty;
    }
    return widget.controller.text.trim().isNotEmpty || _attachments.isNotEmpty;
  }

  ConsumedComposerDraft? _consumeCurrentDraft({
    required bool allowBarePlanToggle,
  }) => consumeComposerDraft(
    allowBarePlanToggle: allowBarePlanToggle,
    isBusy: widget.isBusy,
    activeWorkflowMode: _activeWorkflowMode,
    controller: widget.controller,
    focusNode: widget.focusNode,
    attachments: _attachments,
    history: _history,
    popovers: _popovers,
    supportsWorkflowMode: _supportsWorkflowMode,
    mutateState: setState,
    onSetWorkflowMode: (mode) => _activeWorkflowMode = mode,
    onClearMarkdownPreview: () => _markdownPreviewMode = false,
    onSyncPopoverOverlay: _syncPopoverOverlay,
    onShowModelMenu: _showModelMenu,
    onUniversalCommand: widget.onUniversalCommand,
    onSubmitBarePlanToggle: widget.onSubmit,
  );

  void _submitShellCommand() {
    final mode = _popovers.shellMode;
    final runner = widget.onRunShellCommand;
    if (mode == null || runner == null) return;
    final cmd = widget.controller.text.trim();
    if (cmd.isEmpty) {
      widget.focusNode.requestFocus();
      return;
    }
    _history.recordShellCommand(cmd, mode: mode);
    _history.reset();
    widget.controller.clear();
    setState(() {
      _popovers.exitShellMode(widget.controller);
      _popovers.clearSlashState();
      _popovers.clearMentionState();
    });
    _syncPopoverOverlay();
    runner(cmd, sharedWithAgent: mode == ComposerShellMode.agentAware);
    widget.focusNode.requestFocus();
  }

  void _submitIfReady() {
    if (_popovers.shellMode != null) {
      _submitShellCommand();
      return;
    }
    final forkAnchor = widget.pendingForkAnchor;
    if (forkAnchor != null &&
        widget.onForkSubmit != null &&
        _broadcastSlots.isNotEmpty) {
      unawaited(
        _submitBroadcastOrFork(forkAnchor: forkAnchor, isIdleFork: false),
      );
      return;
    }
    if (_broadcastMode &&
        widget.onBroadcast != null &&
        _broadcastSlots.isNotEmpty) {
      unawaited(_submitBroadcastOrFork(forkAnchor: null, isIdleFork: false));
      return;
    }
    if (widget.isBusy) {
      _queueCurrentDraft();
      return;
    }
    final consumed = _consumeCurrentDraft(allowBarePlanToggle: true);
    if (consumed == null) return;
    widget.onSubmit(consumed.wireText, consumed.attachments);
  }

  Future<void> _submitBroadcastOrFork({
    required ComposerForkAnchor? forkAnchor,
    required bool isIdleFork,
  }) async {
    if (_broadcastSlots.isEmpty) return;
    if (!isIdleFork) {
      if (_attachments.hasBlockingUpload) return;
      final hasContent =
          widget.controller.text.trim().isNotEmpty || _attachments.isNotEmpty;
      if (!hasContent) return;
    }

    final consented = await BranchBypassConsentDialog.confirmIfNeeded(
      context,
      isDismissed: !widget.requireBranchBypassConsent,
      onDismissPermanently: widget.onDismissBranchBypassConsent,
    );
    if (!consented || !mounted) return;

    final policy = _broadcastReturnPolicy.normalizedUiMode;
    final slots = _broadcastSlots
        .take(kMaxBroadcastTargets)
        .toList(growable: false);
    if (slots.isEmpty) return;

    if (forkAnchor != null && widget.onForkSubmit != null) {
      String? promptText;
      var attachments = const <ComposerAttachment>[];
      if (!isIdleFork) {
        final consumed = _consumeCurrentDraft(allowBarePlanToggle: false);
        if (consumed == null) return;
        final text = consumed.rawText.trim().isNotEmpty
            ? consumed.rawText.trim()
            : consumed.wireText.trim();
        if (text.isEmpty && consumed.attachments.isEmpty) return;
        promptText = text.isNotEmpty ? text : null;
        attachments = consumed.attachments;
      }
      widget.onForkSubmit!(
        forkAnchor,
        promptText,
        slots,
        autoLand: policy.isDirectMode,
        returnPolicy: policy,
        attachments: attachments,
      );
      widget.onCancelFork?.call();
      return;
    }

    if (widget.onBroadcast == null) return;
    final consumed = _consumeCurrentDraft(allowBarePlanToggle: false);
    if (consumed == null) return;
    final promptText = consumed.rawText.trim().isNotEmpty
        ? consumed.rawText.trim()
        : consumed.wireText.trim();
    if (promptText.isEmpty && consumed.attachments.isEmpty) return;
    setState(() => _broadcastMode = false);
    widget.onBroadcast!(
      promptText,
      slots,
      autoLand: policy.isDirectMode,
      returnPolicy: policy,
      singleRound: true,
      attachments: consumed.attachments,
    );
  }

  void _queueCurrentDraft() {
    final onQueue = widget.onQueuePrompt;
    if (onQueue == null) return;
    final consumed = _consumeCurrentDraft(allowBarePlanToggle: false);
    if (consumed == null) return;
    onQueue(
      consumed.rawText.isNotEmpty ? consumed.rawText : consumed.wireText,
      consumed.attachments,
      consumed.workflowMode?.slashName,
    );
    widget.focusNode.requestFocus();
  }

  void _instantSendCurrentDraft() {
    final onInstant = widget.onInstantSend;
    if (onInstant == null) {
      if (!widget.isBusy) _submitIfReady();
      return;
    }
    final consumed = _consumeCurrentDraft(allowBarePlanToggle: false);
    if (consumed == null) {
      if (widget.steerPhase == SteerPhase.awaitingToolBoundary) {
        widget.onForceInterruptSteer?.call();
      }
      return;
    }
    onInstant(consumed.wireText, consumed.attachments);
  }

  void _editQueuedItem(QueuedPromptItem item) {
    if (_hasDraft && widget.onQueuePrompt != null) {
      _queueCurrentDraft();
    }
    widget.onRemoveQueuedPrompt?.call(item.id);
    final restoredMode = item.workflowModeName != null
        ? ComposerWorkflowMode.fromCommandName(item.workflowModeName!)
        : null;
    _attachments.replaceAttachments(item.attachments);
    setState(() {
      _activeWorkflowMode =
          restoredMode != null && _supportsWorkflowMode(restoredMode)
          ? restoredMode
          : null;
      _markdownPreviewMode = false;
      _popovers.clearSlashState();
      _popovers.clearMentionState();
    });
    widget.controller.value = TextEditingValue(
      text: item.text,
      selection: TextSelection.collapsed(offset: item.text.length),
    );
    _syncPopoverOverlay();
    widget.focusNode.requestFocus();
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) =>
      handleComposerEditorKeyEvent(
        event: event,
        controller: widget.controller,
        focusNode: widget.focusNode,
        popovers: _popovers,
        attachments: _attachments,
        history: _history,
        activeWorkflowMode: _activeWorkflowMode,
        heroMode: widget.heroMode,
        hasActiveRemoteNode: _activeRemoteNode != null,
        hasSelectRemoteTarget: widget.onSelectRemoteTarget != null,
        isBusy: widget.isBusy,
        hasPendingPermission: widget.hasPendingPermission,
        busySubmitBehavior: widget.busySubmitBehavior,
        hasQueuePrompt: widget.onQueuePrompt != null,
        hasInstantSend: widget.onInstantSend != null,
        shellAssistant: widget.shellAssistant,
        workspacePath: widget.workspacePath,
        mutateState: setState,
        onSyncPopoverOverlay: _syncPopoverOverlay,
        onApplySlashCommand: _applySlashCommand,
        onApplyMentionSession: _applyMentionSession,
        onApplyMentionItem: _applyMentionItem,
        onHandleHistoryArrow: _handleHistoryArrow,
        onOpenFocusMode: _openFocusMode,
        onClearWorkflowMode: () => setState(() => _activeWorkflowMode = null),
        onClearRemoteTarget: () => widget.onSelectRemoteTarget!(null),
        onSubmitShellCommand: _submitShellCommand,
        onSubmitIfReady: _submitIfReady,
        onQueueCurrentDraft: _queueCurrentDraft,
        onInstantSendCurrentDraft: _instantSendCurrentDraft,
      );

  KeyEventResult _handlePreviewKeyEvent(FocusNode node, KeyEvent event) =>
      handleComposerPreviewKeyEvent(
        event: event,
        controller: widget.controller,
        hasAttachments: _attachments.isNotEmpty,
        isBusy: widget.isBusy,
        hasPendingPermission: widget.hasPendingPermission,
        busySubmitBehavior: widget.busySubmitBehavior,
        hasInstantSend: widget.onInstantSend != null,
        onOpenFocusMode: _openFocusMode,
        onExitPreview: () {
          setState(() => _markdownPreviewMode = false);
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) widget.focusNode.requestFocus();
          });
        },
        onSubmitIfReady: _submitIfReady,
        onQueueCurrentDraft: _queueCurrentDraft,
        onInstantSendCurrentDraft: _instantSendCurrentDraft,
      );

  HubNodeInfo? get _activeRemoteNode {
    final targetId = widget.selectedRemoteNodeId;
    if (targetId == null || targetId.isEmpty) return null;
    for (final node in widget.remoteNodes) {
      if (node.nodeId == targetId) return node;
    }
    return null;
  }

  Future<void> _showAttachMenu() => showComposerAttachMenu(
    context: context,
    triggerKey: _attachKey,
    heroMode: widget.heroMode,
    workspacePath: widget.workspacePath,
    nextAttachmentId: _attachments.nextAttachmentId,
    onAddAttachments: _attachments.addUniqueAttachments,
    onAddFolder: _attachments.addFolderAttachment,
    onInsertMentionTrigger: () {
      final text = widget.controller.text;
      final needsSpace = text.isNotEmpty && !text.endsWith(' ');
      final next = '$text${needsSpace ? ' ' : ''}@';
      widget.controller.value = TextEditingValue(
        text: next,
        selection: TextSelection.collapsed(offset: next.length),
      );
      widget.focusNode.requestFocus();
    },
  );

  Future<void> _showWorkspaceMenu() => showComposerWorkspaceMenu(
    context: context,
    triggerKey: _workspaceKey,
    heroMode: widget.heroMode,
    remoteNodes: widget.remoteNodes,
    selectedRemoteNodeId: widget.selectedRemoteNodeId,
    workspacePath: widget.workspacePath,
    recentWorkspaces: widget.recentWorkspaces,
    onSelectWorkspace: widget.onSelectWorkspace,
    onSelectRemoteTarget: widget.onSelectRemoteTarget,
  );

  Future<void> _showModelMenu() => showComposerModelMenu(
    context: context,
    triggerKey: _modelKey,
    heroMode: widget.heroMode,
    isBusy: widget.isBusy,
    agentId: widget.agentId,
    agentName: widget.agentName,
    agentRegistry: widget.agentRegistry,
    remoteAgents: widget.remoteAgents,
    modelConfigOption: widget.modelConfigOption,
    legacyModels: widget.legacyModels,
    onSelectModel: widget.onSelectModel,
    onSwitchProviderModel: widget.onSwitchProviderModel,
    onAddCustomAgent: widget.onAddCustomAgent,
  );

  Future<void> _showThoughtLevelMenu() => showComposerThoughtLevelMenu(
    context: context,
    triggerKey: _thoughtKey,
    heroMode: widget.heroMode,
    isBusy: widget.isBusy,
    agentName: widget.agentName,
    thoughtLevelConfigOption: widget.thoughtLevelConfigOption,
    onSelectThoughtLevel: widget.onSelectThoughtLevel,
    speedConfigOption: widget.speedConfigOption,
    isFastModeEnabled: widget.isFastModeEnabled,
    onToggleFastMode: widget.onToggleFastMode,
  );

  Future<void> _showModeMenu() => showComposerModeMenu(
    context: context,
    triggerKey: _modeKey,
    heroMode: widget.heroMode,
    currentModeId: widget.currentModeId,
    availableModes: widget.availableModes,
    onSelectMode: widget.onSelectMode,
    collaborationModeConfigOption: widget.collaborationModeConfigOption,
    isCollaborationPlanEnabled: widget.isCollaborationPlanEnabled,
    onToggleCollaborationPlan: widget.onToggleCollaborationPlan,
  );

  List<BroadcastProviderCandidate> _availableBroadcastProviders() =>
      resolveAvailableBroadcastProviders(
        agentRegistry: widget.agentRegistry,
        remoteAgents: widget.remoteAgents,
        activeAgentId: widget.agentId,
        activeModelConfigOption: widget.modelConfigOption,
        activeLegacyModels: widget.legacyModels,
        activeThoughtLevelConfigOption: widget.thoughtLevelConfigOption,
      );

  void _hydrateBroadcastSlots() {
    final providers = _availableBroadcastProviders();
    final validAgentIds = <String>{for (final p in providers) p.agentId};
    final currentValid = _broadcastSlots
        .where((s) => validAgentIds.contains(s.agentId))
        .toList(growable: false);
    if (currentValid.isNotEmpty) {
      _broadcastSlots = currentValid;
      return;
    }
    final activeModels = resolveVerifiedActiveComposerModelChoices(
      agentId: widget.agentId,
      modelConfigOption: widget.modelConfigOption,
      legacyModels: widget.legacyModels,
      agentRegistry: widget.agentRegistry,
      remoteAgents: widget.remoteAgents,
    );
    final activeModelId = activeModels
        .where((m) => m.$4)
        .map((m) => m.$1)
        .firstOrNull;
    final activeThoughtLevel = widget.thoughtLevelConfigOption?.currentValue;
    _broadcastSlots = resolveInitialBroadcastSlots(
      providers: providers,
      savedSlots: widget.savedBroadcastTargets,
      activeAgentId: widget.agentId,
      activeModelId: activeModelId,
      activeThoughtLevel: activeThoughtLevel,
    );
  }

  void _toggleBroadcastMode() {
    setState(() {
      _broadcastMode = !_broadcastMode;
      if (_broadcastMode) {
        _broadcastReturnPolicy =
            widget.defaultBranchReturnPolicy.normalizedUiMode;
        _hydrateBroadcastSlots();
      }
    });
    widget.focusNode.requestFocus();
  }

  void _toggleMarkdownPreview() {
    setState(() => _markdownPreviewMode = !_markdownPreviewMode);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (_markdownPreviewMode) {
        _previewFocusNode.requestFocus();
      } else {
        widget.focusNode.requestFocus();
      }
    });
  }

  Widget _buildBroadcastStrip() {
    final providers = _availableBroadcastProviders();
    final forkAnchor = widget.pendingForkAnchor;
    final validAgentIds = <String>{for (final p in providers) p.agentId};
    final visibleSlots = _broadcastSlots
        .where((s) => validAgentIds.contains(s.agentId))
        .toList(growable: false);
    if (visibleSlots.isEmpty && providers.isNotEmpty) {
      _hydrateBroadcastSlots();
    }
    return BroadcastConfigTray(
      providers: providers,
      slots: _broadcastSlots
          .where((s) => validAgentIds.contains(s.agentId))
          .toList(growable: false),
      returnPolicy: _broadcastReturnPolicy.normalizedUiMode,
      forkAnchor: forkAnchor,
      preferPopoverAbove: !widget.heroMode,
      onSlotsChanged: (nextSlots) {
        setState(() => _broadcastSlots = nextSlots);
        widget.onSavedBroadcastTargetsChanged?.call(nextSlots);
      },
      onReturnPolicyChanged: (policy) => setState(
        () => _broadcastReturnPolicy = policy.normalizedUiMode,
      ),
      onCreateIdleBranch: (forkAnchor != null && widget.onForkSubmit != null)
          ? () => unawaited(
              _submitBroadcastOrFork(forkAnchor: forkAnchor, isIdleFork: true),
            )
          : null,
      onClose: forkAnchor != null
          ? () => widget.onCancelFork?.call()
          : _toggleBroadcastMode,
    );
  }

  @override
  Widget build(BuildContext context) {
    final activeMode = _activeWorkflowMode;
    final shellMode = _popovers.shellMode;
    final inBranchDispatch =
        (widget.pendingForkAnchor != null && widget.onForkSubmit != null) ||
        (_broadcastMode && widget.onBroadcast != null);
    final canSend = shellMode != null
        ? widget.controller.text.trim().isNotEmpty
        : ((activeMode != null
                  ? (!activeMode.requiresArgument ||
                        widget.controller.text.trim().isNotEmpty)
                  : (widget.controller.text.trim().isNotEmpty ||
                        _attachments.isNotEmpty)) &&
              (!inBranchDispatch || _broadcastSlots.isNotEmpty) &&
              !widget.isBusy &&
              !_attachments.hasBlockingUpload);
    final isForkSend =
        widget.pendingForkAnchor != null &&
        widget.onForkSubmit != null &&
        _broadcastSlots.isNotEmpty;
    final isBroadcastSend =
        !isForkSend &&
        _broadcastMode &&
        widget.onBroadcast != null &&
        _broadcastSlots.isNotEmpty;

    final actionButton = ComposerActionButton(
      canSend: canSend,
      shellMode: shellMode,
      isBusy: widget.isBusy,
      hasDraft: _hasDraft,
      busySubmitBehavior: widget.busySubmitBehavior,
      supportsNativeSteer: widget.supportsNativeSteer,
      isRemoteUplink: widget.heroMode && _activeRemoteNode != null,
      isForkSend: isForkSend,
      isBroadcastSend: isBroadcastSend,
      broadcastSlotCount: _broadcastSlots.length,
      onSubmitShell: _submitShellCommand,
      onSubmitIfReady: _submitIfReady,
      onStop: widget.onStop,
      onQueueDraft: widget.onQueuePrompt != null ? _queueCurrentDraft : null,
      onInstantSendDraft: widget.onInstantSend != null
          ? _instantSendCurrentDraft
          : null,
    );

    final toolbar = ComposerResponsiveToolbar(
      attachKey: _attachKey,
      modelKey: _modelKey,
      thoughtKey: _thoughtKey,
      modeKey: _modeKey,
      workspaceKey: _workspaceKey,
      heroMode: widget.heroMode,
      isBusy: widget.isBusy,
      agentId: widget.agentId,
      agentName: widget.agentName,
      providerKind: widget.providerKind,
      agentRegistry: widget.agentRegistry,
      remoteAgents: widget.remoteAgents,
      modelLabel: widget.modelLabel,
      modelConfigOption: widget.modelConfigOption,
      legacyModels: widget.legacyModels,
      hasSelectModel: widget.onSelectModel != null,
      hasSwitchProviderModel: widget.onSwitchProviderModel != null,
      thoughtLevelConfigOption: widget.thoughtLevelConfigOption,
      hasSelectThoughtLevel: widget.onSelectThoughtLevel != null,
      isFastModeEnabled: widget.isFastModeEnabled,
      modeLabel: widget.modeLabel,
      currentModeId: widget.currentModeId,
      availableModes: widget.availableModes,
      hasSelectMode: widget.onSelectMode != null,
      isCollaborationPlanEnabled: widget.isCollaborationPlanEnabled,
      markdownPreviewMode: _markdownPreviewMode,
      draftText: widget.controller.text,
      focusDialogOpen: _focusDialogOpen,
      showBroadcastToggle:
          widget.onBroadcast != null &&
          _availableBroadcastProviders().isNotEmpty,
      broadcastMode: _broadcastMode,
      hasPendingFork: widget.pendingForkAnchor != null,
      broadcastSlotCount: _broadcastSlots.length,
      includeWorkspace: widget.heroMode,
      workspacePath: widget.workspacePath,
      activeRemoteNode: _activeRemoteNode,
      canSelectWorkspaceOrRemote:
          widget.onSelectWorkspace != null ||
          widget.onSelectRemoteTarget != null,
      includeContextMeter:
          !widget.heroMode &&
          widget.showContextMeter &&
          ((widget.contextEffectiveLimit ?? 0) > 0 || widget.contextSize > 0),
      contextUsed: widget.contextUsed,
      contextSize: widget.contextSize,
      contextEffectiveLimit: widget.contextEffectiveLimit,
      contextUsagePendingRefresh: widget.contextUsagePendingRefresh,
      onShowAttachMenu: _showAttachMenu,
      onShowModelMenu: _showModelMenu,
      onShowThoughtLevelMenu: _showThoughtLevelMenu,
      onShowModeMenu: _showModeMenu,
      onToggleMarkdownPreview: _toggleMarkdownPreview,
      onOpenFocusMode: _openFocusMode,
      onToggleBroadcastMode: _toggleBroadcastMode,
      onShowWorkspaceMenu: _showWorkspaceMenu,
      onOpenUsage: widget.onOpenUsage,
    );

    final composerBox = ComposerInputSurface(
      heroMode: widget.heroMode,
      focused: _focused,
      markdownPreviewMode: _markdownPreviewMode,
      isBusy: widget.isBusy,
      hasPendingPermission: widget.hasPendingPermission,
      supportsNativeSteer: widget.supportsNativeSteer,
      busySubmitBehavior: widget.busySubmitBehavior,
      hasQueueOrInstantSend:
          widget.onQueuePrompt != null || widget.onInstantSend != null,
      agentName: widget.agentName,
      workspacePath: widget.workspacePath,
      controller: widget.controller,
      focusNode: widget.focusNode,
      previewFocusNode: _previewFocusNode,
      shellMode: shellMode,
      remoteShellTargetLabel: widget.remoteShellTargetLabel,
      activeRemoteNode: _activeRemoteNode,
      activeWorkflowMode: activeMode,
      nonQuoteAttachments: _attachments.nonQuoteAttachments,
      quoteAttachments: _attachments.quoteAttachments,
      latestAddedQuoteId: _attachments.latestAddedQuoteId,
      existingSessionIds: widget.existingSessionIds,
      actionButton: actionButton,
      toolbar: toolbar,
      onEditorKeyEvent: _handleKeyEvent,
      onPreviewKeyEvent: _handlePreviewKeyEvent,
      onToggleShellMode: () {
        if (shellMode == null) return;
        setState(() {
          _popovers.setShellMode(
            shellMode == ComposerShellMode.localOnly
                ? ComposerShellMode.agentAware
                : ComposerShellMode.localOnly,
          );
        });
        widget.focusNode.requestFocus();
      },
      onExitShellMode: () {
        setState(() {
          _history.reset();
          _popovers.exitShellMode(widget.controller);
        });
        _syncPopoverOverlay();
        widget.focusNode.requestFocus();
      },
      onOpenWorkspaceMenu: _showWorkspaceMenu,
      onExitRemoteUplink: () {
        widget.onSelectRemoteTarget?.call(null);
        widget.focusNode.requestFocus();
      },
      onClearWorkflowMode: () {
        setState(() => _activeWorkflowMode = null);
        widget.focusNode.requestFocus();
      },
      onTapAttachment: _openAttachmentPreview,
      onRetryUpload: _attachments.retryUpload,
      onRemoveAttachment: _attachments.removeAttachment,
      onQuoteCommentChanged: _attachments.updateQuoteComment,
      onSubmitFromQuote: _submitIfReady,
    );

    final trimmedInput = widget.controller.text.trimLeft();
    final hasWhitespaceAfterSlashCmd = RegExp(
      r'^/[a-zA-Z0-9_-]+\s',
    ).hasMatch(trimmedInput);
    final unsupportedNotice = _popovers.unsupportedNotice;
    final showUnsupportedBanner =
        unsupportedNotice != null &&
        widget.onSwitchProviderModel != null &&
        !_popovers.hasSlashPopover &&
        (hasWhitespaceAfterSlashCmd || _popovers.slashCatalog.isEmpty);

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ComposerStatusTrays(
          heroMode: widget.heroMode,
          activeGoal: widget.activeGoal,
          onControlGoal: widget.onControlGoal,
          unsupportedNotice: unsupportedNotice,
          showUnsupportedBanner: showUnsupportedBanner,
          onSwitchUnsupportedProvider: () {
            final targetAgentId = unsupportedNotice!.suggestedAgentId;
            setState(_popovers.clearUnsupportedNotice);
            widget.onSwitchProviderModel?.call(targetAgentId, null);
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (!mounted) return;
              if (widget.agentId == targetAgentId) {
                setState(
                  () => _popovers.updateInlinePopovers(_popoverContext()),
                );
                _syncPopoverOverlay();
              }
            });
            widget.focusNode.requestFocus();
          },
          backgroundTasks: widget.backgroundTasks,
          onCancelBackgroundTask: widget.onCancelBackgroundTask,
          steerPhase: widget.steerPhase,
          steerBuffer: widget.steerBuffer,
          onForceInterruptSteer: widget.onForceInterruptSteer,
          queuedPrompts: widget.queuedPrompts,
          isQueuePaused: widget.isQueuePaused,
          queuePauseReason: widget.queuePauseReason,
          isQueueBlockedByPendingPrompt:
              widget.hasPendingPermission || widget.hasPendingQuestion,
          onEditQueuedItem: _editQueuedItem,
          onRemoveQueuedPrompt: widget.onRemoveQueuedPrompt,
          onClearQueuedPrompts: widget.onClearQueuedPrompts,
          onPauseQueue: widget.onPauseQueue,
          onResumeQueue: widget.onResumeQueue,
          showBroadcastTray:
              (widget.pendingForkAnchor != null &&
                  widget.onForkSubmit != null) ||
              (_broadcastMode && widget.onBroadcast != null),
          broadcastTrayBuilder: _buildBroadcastStrip,
        ),
        OverlayPortal(
          controller: _popoverPortalController,
          overlayChildBuilder: _buildPopoverOverlay,
          child: CompositedTransformTarget(
            key: _composerBoxKey,
            link: _composerLayerLink,
            child: SizedBox(width: double.infinity, child: composerBox),
          ),
        ),
      ],
    );
  }

  Widget _buildPopoverOverlay(BuildContext overlayContext) =>
      buildComposerPopoverOverlay(
        overlayContext: overlayContext,
        composerBoxKey: _composerBoxKey,
        composerLayerLink: _composerLayerLink,
        heroMode: widget.heroMode,
        providerKind: widget.providerKind,
        agentName: widget.agentName,
        popovers: _popovers,
        controller: widget.controller,
        focusNode: widget.focusNode,
        lastOverlayScreenSize: _lastOverlayScreenSize,
        onOverlayScreenSizeChanged: (size) => _lastOverlayScreenSize = size,
        onScheduleOverlayReposition: _scheduleOverlayReposition,
        onApplySlashCommand: _applySlashCommand,
        onApplyMentionSession: _applyMentionSession,
        onApplyMentionItem: _applyMentionItem,
      );
}
