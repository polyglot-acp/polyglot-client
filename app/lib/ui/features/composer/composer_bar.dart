import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:acp/acp.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../../../agents/agent_adapter.dart';
import '../../../agents/agent_profile.dart';
import '../../../agents/agent_registry.dart';
import '../../../agents/composer_attachment.dart';
import '../../../infra/clipboard_image.dart';
import '../../../infra/desktop_window.dart';
import '../../../infra/hub_protocol.dart';
import '../../../l10n/l10n.dart';
import '../../../services/app_settings.dart';
import '../../../services/composer_history_service.dart';
import '../../../services/shell_assistant_service.dart';
import '../../../services/skills_registry.dart';
import '../../../services/workspace_file_indexer.dart';
import '../../../services/workspace_service.dart';
import '../../../session/goal_format.dart';
import '../../../session/slash_command_catalog.dart';
import '../../../session/transcript_models.dart';
import '../../design/aerospace_icons.dart';
import '../../design/polyglot_icons.dart';
import '../../design/polyglot_theme.dart';
import '../../design/provider_icon.dart';
import '../../shell/remote_nodes_dialog.dart';
import '../graph/branch_dialogs.dart';
import '../preview/image_lightbox_dialog.dart';
import '../transcript/markdown_view.dart';
import 'broadcast_config_tray.dart';
import 'composer_focus_dialog.dart';
import 'composer_overlays.dart';
import 'markdown_text_controller.dart';
import 'prompt_queue_tray.dart';

/// Inline shell execution mode triggered by typing `!` (agent-aware) or `!!`
/// (local-only private) at the start of the composer textarea.
enum ComposerShellMode {
  /// `!cmd`: executes locally and buffers command + output for the next agent prompt.
  agentAware,

  /// `!!cmd`: executes locally only; hidden from the agent and cross-session readers.
  localOnly,
}

/// Aerospace Composer supporting Hero (empty state) and Docked (active
/// transcript) presentations with:
/// - Uniform 28px single-line attachment strip + `+N more ⌄` overflow
/// - Live `/` slash commands & `@` workspace file/folder picker (Catppuccin SVGs)
/// - Unified `[ProviderIcon Model ⌄]` picker across all registered ACP agents
/// - N-level lunar effort + tucked-in `Fast mode` toggle (`FastBoltGlyph`)
/// - Semantically grouped Mode + folded Codex `Plan` (`collaboration_mode`)
/// - Safe CJK IME submission and unified stroke chevrons everywhere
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
  /// Works on both Hero & Docked composers as well as Local & Remote sessions
  /// whenever at least one installed target provider is available.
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

  final List<ComposerAttachment> _attachments = <ComposerAttachment>[];
  final Map<String, ({String transferId, HubRelayCancellationToken token})>
  _activeUploads =
      <String, ({String transferId, HubRelayCancellationToken token})>{};
  String? _latestAddedQuoteId;
  int _attCounter = 0;
  bool _focused = false;
  StreamSubscription<List<String>>? _droppedFilesSub;

  // Floating grouped `/` slash-command state
  SlashCommandCatalogResult _slashCatalog = const SlashCommandCatalogResult(
    entries: [],
    sections: [],
  );
  int _slashSelectedIndex = 0;
  String? _dismissedSlashToken;
  UnsupportedCommandNotice? _unsupportedNotice;

  // Active workflow mode pill (`/goal`, `/plan`, `/browser`, `/schedule`, etc.).
  ComposerWorkflowMode? _activeWorkflowMode;
  ComposerShellMode? _shellMode;
  ShellCompletionResult? _shellCompletion;
  int _shellCompletionSelectedIndex = 0;
  int _shellCompletionEpoch = 0;
  int _shellHighlightEpoch = 0;
  bool _shellHighlightInFlight = false;
  ({String text, String? cwd})? _pendingShellHighlight;
  String? _lastShellHighlightQueryText;
  String? _lastShellHighlightQueryCwd;
  String _lastObservedShellText = '';
  bool _suppressNextShellCompletionClear = false;

  // Terminal-style `↑` / `↓` input history navigation state across the entire
  // composer (normal prompts + `!` / `!!` commands).
  ComposerHistoryService? _fallbackInputHistory;
  int _historyIndex = -1;
  String _historyDraftText = '';
  ComposerShellMode? _historyDraftShellMode;
  ComposerWorkflowMode? _historyDraftWorkflowMode;
  List<ComposerHistoryEntry> _historySnapshot = const <ComposerHistoryEntry>[];
  String? _historyLastRecalledText;
  bool _suppressHistoryResetOnTextChange = false;

  ComposerHistoryService get _effectiveInputHistory =>
      widget.inputHistory ??
      (_fallbackInputHistory ??= ComposerHistoryService(
        loadOsShellHistory: false,
      ));

  // Compact `Write | Preview` Markdown preview toggle for formatted drafts.
  bool _markdownPreviewMode = false;
  bool _focusDialogOpen = false;
  late final ValueNotifier<bool> _isBusyNotifier = ValueNotifier<bool>(
    widget.isBusy,
  );

  // Floating `@` workspace context picker state
  String? _activeMentionQuery;
  int _mentionStartOffset = -1;
  int? _dismissedMentionOffset;
  String? _dismissedMentionToken;
  List<WorkspaceContextItem> _mentionMatches = const [];
  List<SessionReferenceOption> _mentionSessionMatches = const [];
  int _mentionSelectedIndex = 0;

  int get _mentionTotalCount =>
      _mentionSessionMatches.length + _mentionMatches.length;
  bool _mentionScanning = false;
  int _mentionSearchEpoch = 0;

  Size? _lastOverlayScreenSize;
  bool _overlayRepositionScheduled = false;
  bool _pendingPostFramePopoverUpdate = false;
  bool _broadcastMode = false;
  late BranchReturnPolicy _broadcastReturnPolicy;
  List<BroadcastTargetSlot> _broadcastSlots = <BroadcastTargetSlot>[];

  bool get _hasSlashPopover => !_slashCatalog.isEmpty;
  bool get _hasMentionPopover => _activeMentionQuery != null;
  bool get _hasShellCompletionPopover =>
      _shellMode != null &&
      _shellCompletion != null &&
      !_shellCompletion!.isEmpty;
  bool get _hasAnyPopover =>
      _hasSlashPopover || _hasMentionPopover || _hasShellCompletionPopover;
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

  @override
  void initState() {
    super.initState();
    _broadcastReturnPolicy = widget.defaultBranchReturnPolicy.normalizedUiMode;
    if (widget.pendingForkAnchor != null) {
      _hydrateBroadcastSlots();
    }
    _attachments.addAll(widget.initialAttachments);
    widget.focusNode.addListener(_onFocusChange);
    _previewFocusNode.addListener(_onFocusChange);
    widget.controller.addListener(_onTextChange);
    _subscribeDroppedFiles();
    widget.attachmentInbox?.addListener(_drainAttachmentInbox);
    widget.shellAssistant?.addListener(_onShellAssistantChanged);
    _drainAttachmentInbox(focusComposer: false);
  }

  void _drainAttachmentInbox({bool focusComposer = true}) {
    final inbox = widget.attachmentInbox;
    if (inbox == null || !inbox.hasPending) return;
    final incoming = inbox.takePending();
    if (incoming.isEmpty || !mounted) return;
    String? addedQuoteId;
    for (final att in incoming) {
      if (att.kind == ComposerAttachmentKind.quote) {
        addedQuoteId = att.id;
      }
    }
    _addUniqueAttachments(incoming);
    if (addedQuoteId != null) {
      setState(() => _latestAddedQuoteId = addedQuoteId);
    } else if (focusComposer) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) widget.focusNode.requestFocus();
      });
    }
  }

  void _subscribeDroppedFiles() {
    unawaited(_droppedFilesSub?.cancel());
    _droppedFilesSub = widget.droppedFilesStream?.listen((paths) {
      if (!mounted || paths.isEmpty) return;
      unawaited(_attachDroppedPaths(paths));
    });
  }

  Future<void> _attachDroppedPaths(List<String> paths) async {
    final added = await ComposerAttachment.fromLocalPaths(
      paths,
      nextId: () => 'att-${++_attCounter}',
      workspacePath: widget.workspacePath,
    );
    if (!mounted || added.isEmpty) return;
    _addUniqueAttachments(added, uploadIfRemote: true);
  }

  Future<void> _pasteClipboardAttachments() async {
    final payload = await ClipboardImageReader.readNonTextAttachments();
    if (!mounted || payload == null || payload.isEmpty) return;
    final added = await ComposerAttachment.fromClipboardPayload(
      payload,
      nextId: () => 'att-${++_attCounter}',
      workspacePath: widget.workspacePath,
    );
    if (!mounted || added.isEmpty) return;
    _addUniqueAttachments(added, uploadIfRemote: true);
  }

  bool get _hasBlockingUpload =>
      _attachments.any((a) => a.isUploading || a.hasUploadError);

  void _addUniqueAttachments(
    List<ComposerAttachment> incoming, {
    bool uploadIfRemote = false,
  }) {
    final toUpload = <ComposerAttachment>[];
    setState(() {
      for (final att in incoming) {
        final attLocalPath = att.localSourcePath ?? att.path;
        final dup =
            (attLocalPath != null &&
                _attachments.any(
                  (existing) =>
                      (existing.localSourcePath ?? existing.path) != null &&
                      (existing.localSourcePath ?? existing.path) ==
                          attLocalPath &&
                      existing.kind == att.kind,
                )) ||
            (att.kind == ComposerAttachmentKind.session &&
                att.sourceSessionId != null &&
                _attachments.any(
                  (existing) =>
                      existing.kind == ComposerAttachmentKind.session &&
                      existing.sourceSessionId == att.sourceSessionId &&
                      existing.sourceNodeId == att.sourceNodeId,
                ));
        if (!dup) {
          final shouldUpload =
              uploadIfRemote &&
              widget.onUploadRemoteFile != null &&
              (att.kind == ComposerAttachmentKind.file ||
                  att.kind == ComposerAttachmentKind.image);
          if (shouldUpload) {
            final transferId = att.transferId ?? generateHubTransferId();
            final pending = att.copyWithUploadState(
              transferId: transferId,
              uploadStatus: ComposerAttachmentUploadStatus.uploading,
              uploadProgress: 0,
              clearUploadError: true,
              localSourcePath: attLocalPath,
            );
            _attachments.add(pending);
            toUpload.add(pending);
          } else {
            _attachments.add(att);
          }
        }
      }
    });
    for (final att in toUpload) {
      unawaited(_runRemoteUpload(att));
    }
  }

  Future<void> _runRemoteUpload(ComposerAttachment initial) async {
    final uploader = widget.onUploadRemoteFile;
    if (uploader == null || !mounted) return;
    final transferId = initial.transferId ?? generateHubTransferId();
    final token = HubRelayCancellationToken();
    _activeUploads[initial.id]?.token.cancel();
    _activeUploads[initial.id] = (transferId: transferId, token: token);

    try {
      List<int>? rawBytes = initial.bytes;
      if (rawBytes == null) {
        final sourcePath = initial.localSourcePath ?? initial.path;
        if (sourcePath != null && sourcePath.isNotEmpty) {
          final file = File(sourcePath);
          if (await file.exists()) {
            rawBytes = await file.readAsBytes();
          }
        }
      }
      if (rawBytes == null) {
        throw const HubRelayException(
          'Local file could not be read for remote upload.',
        );
      }
      if (token.isCancelled || !mounted) return;

      final staged = await uploader(
        filename: initial.displayName,
        bytes: rawBytes,
        mimeType: initial.mimeType,
        transferId: transferId,
        cancelToken: token,
        onProgress: (pct) {
          if (!mounted || token.isCancelled) return;
          final idx = _attachments.indexWhere(
            (a) => a.id == initial.id && a.transferId == transferId,
          );
          if (idx < 0) return;
          if (_attachments[idx].uploadProgress == pct) return;
          setState(() {
            _attachments[idx] = _attachments[idx].copyWithUploadState(
              uploadStatus: ComposerAttachmentUploadStatus.uploading,
              uploadProgress: pct,
            );
          });
        },
      );
      if (!mounted || token.isCancelled) return;
      final idx = _attachments.indexWhere(
        (a) => a.id == initial.id && a.transferId == transferId,
      );
      if (idx < 0) return;
      setState(() {
        _attachments[idx] = _attachments[idx].copyWithUploadState(
          kind: staged.isImage
              ? ComposerAttachmentKind.image
              : _attachments[idx].kind,
          displayName: staged.displayName.isNotEmpty
              ? staged.displayName
              : _attachments[idx].displayName,
          path: staged.resolvedPath,
          clearRelativePath: true,
          mimeType: staged.mimeType ?? _attachments[idx].mimeType,
          byteSize: staged.byteSize > 0 ? staged.byteSize : rawBytes!.length,
          uploadStatus: ComposerAttachmentUploadStatus.ready,
          uploadProgress: 100,
          clearUploadError: true,
        );
      });
    } on HubRelayCancelledException {
      // Cancelled by removal, target switch, or dispose.
    } catch (err) {
      if (!mounted || token.isCancelled) return;
      final idx = _attachments.indexWhere(
        (a) => a.id == initial.id && a.transferId == transferId,
      );
      if (idx < 0) return;
      final message = err is HubRelayException ? err.message : err.toString();
      setState(() {
        _attachments[idx] = _attachments[idx].copyWithUploadState(
          uploadStatus: ComposerAttachmentUploadStatus.error,
          uploadError: message,
        );
      });
    } finally {
      final active = _activeUploads[initial.id];
      if (active != null && identical(active.token, token)) {
        _activeUploads.remove(initial.id);
      }
    }
  }

  void _retryAttachmentUpload(String id) {
    final idx = _attachments.indexWhere((a) => a.id == id);
    if (idx < 0 || widget.onUploadRemoteFile == null) return;
    final current = _attachments[idx];
    final transferId = current.transferId ?? generateHubTransferId();
    final retrying = current.copyWithUploadState(
      transferId: transferId,
      uploadStatus: ComposerAttachmentUploadStatus.uploading,
      uploadProgress: 0,
      clearUploadError: true,
    );
    setState(() {
      _attachments[idx] = retrying;
    });
    unawaited(_runRemoteUpload(retrying));
  }

  void _cancelAllActiveUploads({
    required bool notifyAbort,
    RemoteFileTransferAborter? aborterOverride,
  }) {
    final entries = _activeUploads.values.toList(growable: false);
    _activeUploads.clear();
    final aborter = aborterOverride ?? widget.onAbortRemoteFileTransfer;
    for (final entry in entries) {
      entry.token.cancel();
      if (notifyAbort && aborter != null) {
        unawaited(aborter(entry.transferId, reason: 'cancelled'));
      }
    }
  }

  @override
  void didUpdateWidget(covariant ComposerBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.focusNode != widget.focusNode) {
      oldWidget.focusNode.removeListener(_onFocusChange);
      widget.focusNode.addListener(_onFocusChange);
    }
    if (oldWidget.controller != widget.controller) {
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
    if (oldWidget.shellAssistant != widget.shellAssistant) {
      oldWidget.shellAssistant?.removeListener(_onShellAssistantChanged);
      widget.shellAssistant?.addListener(_onShellAssistantChanged);
      if (_shellMode != null) {
        _syncShellHighlight(immediate: true);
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
      _cancelAllActiveUploads(
        notifyAbort: true,
        aborterOverride: oldWidget.onAbortRemoteFileTransfer,
      );
      final stale = _attachments
          .where(
            (a) =>
                a.transferId != null &&
                (a.isUploading || a.hasUploadError || a.isRemoteStaged),
          )
          .toList(growable: false);
      if (stale.isNotEmpty) {
        final aborter = oldWidget.onAbortRemoteFileTransfer;
        for (final att in stale) {
          if (aborter != null &&
              att.transferId != null &&
              (att.isUploading || att.hasUploadError)) {
            unawaited(aborter(att.transferId!, reason: 'target_changed'));
          }
        }
        _attachments.removeWhere(
          (a) =>
              a.transferId != null &&
              (a.isUploading || a.hasUploadError || a.isRemoteStaged),
        );
      }
    }
    if (oldWidget.agentId != widget.agentId ||
        oldWidget.providerKind != widget.providerKind ||
        oldWidget.agentName != widget.agentName ||
        oldWidget.availableCommands != widget.availableCommands ||
        oldWidget.hubSkills != widget.hubSkills ||
        oldWidget.workspacePath != widget.workspacePath) {
      _updateInlinePopovers(allowControllerMutation: false);
      if (_shellMode != null &&
          oldWidget.workspacePath != widget.workspacePath) {
        _syncShellHighlight(immediate: true);
      }
      _syncPopoverOverlay();
    }
  }

  @override
  void dispose() {
    _cancelAllActiveUploads(notifyAbort: true);
    _pendingShellHighlight = null;
    _fallbackInputHistory?.dispose();
    _fallbackInputHistory = null;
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
    if (!_suppressHistoryResetOnTextChange &&
        _historyIndex >= 0 &&
        widget.controller.text != _historyLastRecalledText) {
      _resetHistoryBrowsing();
    }
    _updateInlinePopovers();
    if (mounted) setState(() {});
    _syncPopoverOverlay();
  }

  void _syncPopoverOverlay() {
    if (!mounted) return;
    final shouldShow = _hasAnyPopover && !_focusDialogOpen;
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
      final wantShow = _hasAnyPopover && !_focusDialogOpen;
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
      setState(_updateInlinePopovers);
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

  static String? _leadingSlashToken(String text) {
    if (!text.startsWith('/')) return null;
    final m = RegExp(r'^/[^\s]*').firstMatch(text);
    return m?.group(0);
  }

  static String? _mentionTokenAt(String text, int atIndex) {
    if (atIndex < 0 || atIndex >= text.length || text[atIndex] != '@') {
      return null;
    }
    final m = RegExp(r'^@[^\s@]*').firstMatch(text.substring(atIndex));
    return m?.group(0);
  }

  void _clearSlashState() {
    _slashCatalog = const SlashCommandCatalogResult(entries: [], sections: []);
    _slashSelectedIndex = 0;
  }

  void _clearShellCompletionState() {
    _shellCompletion = null;
    _shellCompletionSelectedIndex = 0;
    _shellCompletionEpoch++;
  }

  void _resetHistoryBrowsing() {
    _historyIndex = -1;
    _historyDraftText = '';
    _historyDraftShellMode = null;
    _historyDraftWorkflowMode = null;
    _historySnapshot = const <ComposerHistoryEntry>[];
    _historyLastRecalledText = null;
  }

  void _applyComposerHistoryValue({
    required String text,
    required ComposerShellMode? shellMode,
    required ComposerWorkflowMode? workflowMode,
    required bool isHistoryRecall,
  }) {
    final safeWorkflow =
        (shellMode == null &&
            workflowMode != null &&
            _supportsWorkflowMode(workflowMode))
        ? workflowMode
        : null;
    _suppressHistoryResetOnTextChange = true;
    try {
      _clearSlashState();
      _clearMentionState();
      _clearShellCompletionState();
      _unsupportedNotice = null;
      if (shellMode == null) {
        _exitShellMode();
        _activeWorkflowMode = safeWorkflow;
      } else {
        _activeWorkflowMode = null;
        _markdownPreviewMode = false;
        _shellMode = shellMode;
      }
      if (isHistoryRecall) {
        // Prevent leading `/command` or trailing `@mention` popovers from
        // opening mid-skim and intercepting subsequent `↑`/`↓` keypresses.
        _dismissedSlashToken = _leadingSlashToken(text);
        final lastAt = text.lastIndexOf('@');
        if (lastAt >= 0) {
          _dismissedMentionOffset = lastAt;
          _dismissedMentionToken = _mentionTokenAt(text, lastAt);
        } else {
          _dismissedMentionOffset = null;
          _dismissedMentionToken = null;
        }
        _historyLastRecalledText = text;
      } else {
        _dismissedSlashToken = null;
        _dismissedMentionOffset = null;
        _dismissedMentionToken = null;
      }
      widget.controller.value = TextEditingValue(
        text: text,
        selection: TextSelection.collapsed(offset: text.length),
      );
      if (shellMode != null) {
        _syncShellHighlight(immediate: true);
      }
      setState(() {});
      _syncPopoverOverlay();
    } finally {
      _suppressHistoryResetOnTextChange = false;
    }
  }

  bool _handleHistoryArrow({required bool up}) {
    if (_hasAnyPopover) return false;
    if (HardwareKeyboard.instance.isControlPressed ||
        HardwareKeyboard.instance.isMetaPressed ||
        HardwareKeyboard.instance.isAltPressed ||
        HardwareKeyboard.instance.isShiftPressed) {
      return false;
    }

    final text = widget.controller.text;
    final sel = widget.controller.selection;
    if (sel.isValid && !sel.isCollapsed) return false;
    final cursor = sel.isValid && sel.baseOffset >= 0
        ? sel.baseOffset.clamp(0, text.length)
        : text.length;
    final beforeCursor = text.substring(0, cursor);
    final afterCursor = text.substring(cursor);
    final atRecallBoundary =
        _historyIndex >= 0 &&
        text == _historyLastRecalledText &&
        cursor == text.length;

    if (up) {
      final onFirstLine = !beforeCursor.contains('\n');
      if (!onFirstLine && !atRecallBoundary) return false;

      if (_historyIndex == -1) {
        final shellOnly = _shellMode != null;
        final snapshot = _effectiveInputHistory.entriesForNavigation(
          shellOnly: shellOnly,
          defaultShellKind: _shellMode == ComposerShellMode.localOnly
              ? ComposerHistoryKind.shellLocalOnly
              : ComposerHistoryKind.shellAgentAware,
        );
        if (snapshot.isEmpty) return false;
        _historyDraftText = text;
        _historyDraftShellMode = _shellMode;
        _historyDraftWorkflowMode = _activeWorkflowMode;
        _historySnapshot = snapshot;
        _historyIndex = 0;
      } else {
        if (_historyIndex + 1 >= _historySnapshot.length) {
          return true;
        }
        _historyIndex++;
      }

      final entry = _historySnapshot[_historyIndex];
      final nextShellMode = switch (entry.kind) {
        ComposerHistoryKind.shellAgentAware =>
          widget.onRunShellCommand != null
              ? ComposerShellMode.agentAware
              : null,
        ComposerHistoryKind.shellLocalOnly =>
          widget.onRunShellCommand != null ? ComposerShellMode.localOnly : null,
        ComposerHistoryKind.prompt => null,
      };
      final nextWorkflow = entry.workflowModeName != null
          ? ComposerWorkflowMode.fromCommandName(entry.workflowModeName!)
          : null;
      _applyComposerHistoryValue(
        text: entry.text,
        shellMode: nextShellMode,
        workflowMode: nextWorkflow,
        isHistoryRecall: true,
      );
      return true;
    }

    // ArrowDown: only active while browsing history.
    if (_historyIndex < 0) return false;
    final onLastLine = !afterCursor.contains('\n');
    if (!onLastLine && !atRecallBoundary) return false;

    if (_historyIndex == 0) {
      final draftText = _historyDraftText;
      final draftShell = _historyDraftShellMode;
      final draftWorkflow = _historyDraftWorkflowMode;
      _resetHistoryBrowsing();
      _applyComposerHistoryValue(
        text: draftText,
        shellMode: draftShell,
        workflowMode: draftWorkflow,
        isHistoryRecall: false,
      );
      return true;
    }

    _historyIndex--;
    final entry = _historySnapshot[_historyIndex];
    final nextShellMode = switch (entry.kind) {
      ComposerHistoryKind.shellAgentAware =>
        widget.onRunShellCommand != null ? ComposerShellMode.agentAware : null,
      ComposerHistoryKind.shellLocalOnly =>
        widget.onRunShellCommand != null ? ComposerShellMode.localOnly : null,
      ComposerHistoryKind.prompt => null,
    };
    final nextWorkflow = entry.workflowModeName != null
        ? ComposerWorkflowMode.fromCommandName(entry.workflowModeName!)
        : null;
    _applyComposerHistoryValue(
      text: entry.text,
      shellMode: nextShellMode,
      workflowMode: nextWorkflow,
      isHistoryRecall: true,
    );
    return true;
  }

  void _onShellAssistantChanged() {
    if (!mounted || _shellMode == null) return;
    _syncShellHighlight(immediate: true, force: true);
  }

  void _exitShellMode() {
    _pendingShellHighlight = null;
    _shellHighlightInFlight = false;
    _shellHighlightEpoch++;
    _shellMode = null;
    _lastShellHighlightQueryText = null;
    _lastShellHighlightQueryCwd = null;
    _lastObservedShellText = '';
    _clearShellCompletionState();
    final ctrl = widget.controller;
    if (ctrl is MarkdownTextEditingController) {
      ctrl.setShellHighlight(active: false);
    }
  }

  void _syncShellHighlight({bool immediate = false, bool force = false}) {
    final ctrl = widget.controller;
    if (_shellMode == null) {
      _pendingShellHighlight = null;
      _shellHighlightInFlight = false;
      _shellHighlightEpoch++;
      _lastShellHighlightQueryText = null;
      _lastShellHighlightQueryCwd = null;
      if (ctrl is MarkdownTextEditingController) {
        ctrl.setShellHighlight(active: false);
      }
      return;
    }

    final text = ctrl.text;
    final cwd = widget.workspacePath;

    // Ensure Markdown styling is disabled while in shell mode without
    // wiping projected spans for the current command.
    if (ctrl is MarkdownTextEditingController && !ctrl.isShellModeActive) {
      ctrl.setShellHighlight(active: true);
    }

    final assistant = widget.shellAssistant;
    if (assistant == null) return;
    if (text.isEmpty) {
      _pendingShellHighlight = null;
      _shellHighlightEpoch++;
      _lastShellHighlightQueryText = '';
      _lastShellHighlightQueryCwd = cwd;
      if (ctrl is MarkdownTextEditingController) {
        ctrl.setShellHighlight(active: true, text: '', spans: const []);
      }
      unawaited(assistant.ensureReady());
      return;
    }

    if (!force &&
        _lastShellHighlightQueryText == text &&
        _lastShellHighlightQueryCwd == cwd) {
      return;
    }
    _lastShellHighlightQueryText = text;
    _lastShellHighlightQueryCwd = cwd;

    // Zero-delay in-flight coalescing: dispatch immediately if idle (~1-3ms
    // local IPC), or coalesce bursts into a single latest-wins follow-up
    // without artificial debounce frames.
    if (_shellHighlightInFlight && !force) {
      _pendingShellHighlight = (text: text, cwd: cwd);
      return;
    }

    unawaited(_dispatchShellHighlight(text: text, cwd: cwd));
  }

  Future<void> _dispatchShellHighlight({
    required String text,
    required String? cwd,
  }) async {
    final assistant = widget.shellAssistant;
    if (assistant == null || !mounted || _shellMode == null) return;

    final epoch = ++_shellHighlightEpoch;
    _shellHighlightInFlight = true;
    _pendingShellHighlight = null;

    try {
      final spans = await assistant.highlight(text, cwd: cwd);
      if (!mounted || _shellMode == null || epoch != _shellHighlightEpoch) {
        return;
      }
      final ctrl = widget.controller;
      if (ctrl is MarkdownTextEditingController) {
        // Apply even if the user already typed another character: controller's
        // prefix/suffix projection carries these fresh spans smoothly onto the
        // newest text while the coalesced follow-up query completes.
        ctrl.setShellHighlight(active: true, text: text, spans: spans);
      }
    } finally {
      if (epoch == _shellHighlightEpoch) {
        _shellHighlightInFlight = false;
        final next = _pendingShellHighlight;
        _pendingShellHighlight = null;
        if (next != null && mounted && _shellMode != null) {
          unawaited(_dispatchShellHighlight(text: next.text, cwd: next.cwd));
        }
      }
    }
  }

  Future<void> _triggerShellTabCompletion() async {
    final assistant = widget.shellAssistant;
    if (assistant == null || _shellMode == null) return;
    final text = widget.controller.text;
    final sel = widget.controller.selection;
    final cursor = sel.isValid && sel.baseOffset >= 0
        ? sel.baseOffset.clamp(0, text.length)
        : text.length;
    final epoch = ++_shellCompletionEpoch;

    final result = await assistant.complete(
      text,
      cursorOffset: cursor,
      cwd: widget.workspacePath,
    );
    if (!mounted ||
        epoch != _shellCompletionEpoch ||
        _shellMode == null ||
        widget.controller.text != text) {
      return;
    }

    if (result.isEmpty) {
      if (_shellCompletion != null) {
        setState(_clearShellCompletionState);
        _syncPopoverOverlay();
      }
      return;
    }

    if (result.items.length == 1) {
      _applyShellCompletionItem(result.items.first, result);
      return;
    }

    var effectiveResult = result;
    if (result.commonPrefix.length > result.prefix.length &&
        result.replaceStart >= 0 &&
        result.replaceEnd <= text.length &&
        result.replaceStart <= result.replaceEnd) {
      final expanded =
          '${text.substring(0, result.replaceStart)}${result.commonPrefix}${text.substring(result.replaceEnd)}';
      final nextCursor = result.replaceStart + result.commonPrefix.length;
      _suppressNextShellCompletionClear = true;
      widget.controller.value = TextEditingValue(
        text: expanded,
        selection: TextSelection.collapsed(offset: nextCursor),
      );
      _suppressNextShellCompletionClear = false;
      effectiveResult = ShellCompletionResult(
        replaceStart: result.replaceStart,
        replaceEnd: nextCursor,
        prefix: result.commonPrefix,
        commonPrefix: result.commonPrefix,
        items: result.items,
      );
    }

    setState(() {
      _shellCompletion = effectiveResult;
      _shellCompletionSelectedIndex = 0;
    });
    _syncPopoverOverlay();
  }

  void _applyShellCompletionItem(
    ShellCompletionItem item, [
    ShellCompletionResult? explicitResult,
  ]) {
    final result = explicitResult ?? _shellCompletion;
    if (result == null) return;
    final text = widget.controller.text;
    final start = result.replaceStart.clamp(0, text.length);
    final end = result.replaceEnd.clamp(start, text.length);
    final after = text.substring(end);
    final needsSpace =
        item.appendSpaceOnComplete &&
        (after.isEmpty || (!after.startsWith(' ') && !after.startsWith('\t')));
    final insertion = needsSpace ? '${item.value} ' : item.value;
    final nextText = '${text.substring(0, start)}$insertion$after';
    final nextCursor = start + insertion.length;

    _clearShellCompletionState();
    widget.controller.value = TextEditingValue(
      text: nextText,
      selection: TextSelection.collapsed(offset: nextCursor),
    );
    setState(() {});
    _syncPopoverOverlay();
    widget.focusNode.requestFocus();
  }

  void _updateInlinePopovers({bool allowControllerMutation = true}) {
    if (_focusDialogOpen) return;
    final text = widget.controller.text;

    // Detect leading `!` (agent-aware shell) or `!!` (local-only private shell)
    // and transition smoothly into Aerospace terminal command mode.
    if (widget.onRunShellCommand != null && _activeWorkflowMode == null) {
      if (_shellMode == null && text.startsWith('!')) {
        if (!allowControllerMutation) {
          _schedulePostFramePopoverUpdate();
          return;
        }
        final isDouble = text.startsWith('!!');
        final remainder = text.substring(isDouble ? 2 : 1);
        _shellMode = isDouble
            ? ComposerShellMode.localOnly
            : ComposerShellMode.agentAware;
        _markdownPreviewMode = false;
        _dismissedSlashToken = null;
        _clearSlashState();
        _unsupportedNotice = null;
        _clearMentionState();
        _clearShellCompletionState();
        widget.controller.value = TextEditingValue(
          text: remainder,
          selection: TextSelection.collapsed(offset: remainder.length),
        );
        _syncShellHighlight(immediate: true);
        return;
      }
      if (_shellMode == ComposerShellMode.agentAware && text.startsWith('!')) {
        if (!allowControllerMutation) {
          _schedulePostFramePopoverUpdate();
          return;
        }
        final remainder = text.substring(1);
        _shellMode = ComposerShellMode.localOnly;
        _clearShellCompletionState();
        widget.controller.value = TextEditingValue(
          text: remainder,
          selection: TextSelection.collapsed(offset: remainder.length),
        );
        _syncShellHighlight(immediate: true);
        return;
      }
    }

    if (_shellMode != null) {
      _clearSlashState();
      _clearMentionState();
      _unsupportedNotice = null;
      final textChanged = text != _lastObservedShellText;
      _lastObservedShellText = text;
      if (textChanged && !_suppressNextShellCompletionClear) {
        _clearShellCompletionState();
      }
      _syncShellHighlight();
      return;
    }

    // Automatically promote `/<workflow> <...>` into a crisp WorkflowModePill
    // when the active provider supports that workflow mode (or cross-provider
    // `/goal` & `/plan`).
    if (_activeWorkflowMode == null && text.startsWith('/')) {
      final wfMatch = RegExp(r'^/([a-zA-Z0-9_-]+)\s+([\s\S]*)$')
          .firstMatch(text);
      if (wfMatch != null) {
        final mode = ComposerWorkflowMode.fromCommandName(wfMatch.group(1)!);
        if (mode != null && _supportsWorkflowMode(mode)) {
          if (!allowControllerMutation) {
            _schedulePostFramePopoverUpdate();
          } else {
            final remainder = wfMatch.group(2) ?? '';
            _activeWorkflowMode = mode;
            _dismissedSlashToken = null;
            _clearSlashState();
            _unsupportedNotice = null;
            _clearMentionState();
            widget.controller.value = TextEditingValue(
              text: remainder,
              selection: TextSelection.collapsed(offset: remainder.length),
            );
            return;
          }
        }
      }
    }

    // Detect unsupported provider-specific commands (e.g. `/browser` on Codex)
    // to show a calm 1-click Switch Provider fallback banner (Figma 06A).
    _unsupportedNotice = _activeWorkflowMode == null
        ? SlashCommandCatalog.detectUnsupportedCommand(
            rawInput: text,
            providerKind: widget.providerKind,
            currentProviderName: widget.agentName,
            advertisedCommands: widget.availableCommands,
            availableProfiles: widget.agentRegistry?.profiles ?? const [],
            hubSkills: widget.hubSkills,
          )
        : null;

    final currentSlashToken = _leadingSlashToken(text);
    if (_dismissedSlashToken != null &&
        currentSlashToken != _dismissedSlashToken) {
      _dismissedSlashToken = null;
    }
    if (_dismissedMentionOffset != null) {
      final currentDismissedMention = _mentionTokenAt(
        text,
        _dismissedMentionOffset!,
      );
      if (currentDismissedMention != _dismissedMentionToken) {
        _dismissedMentionOffset = null;
        _dismissedMentionToken = null;
      }
    }

    final sel = widget.controller.selection;
    final cursor = sel.isValid && sel.baseOffset >= 0
        ? sel.baseOffset.clamp(0, text.length)
        : text.length;
    final beforeCursor = text.substring(0, cursor);

    // 1. Check leading `/` slash command trigger (always active via Polyglot
    // Universal Commands & Skills Hub even before provider advertises commands!)
    if (_activeWorkflowMode == null &&
        beforeCursor.startsWith('/') &&
        !beforeCursor.contains(' ') &&
        !beforeCursor.contains('\n')) {
      if (_dismissedSlashToken != null &&
          currentSlashToken == _dismissedSlashToken) {
        _clearSlashState();
        _clearMentionState();
        return;
      }
      final q = beforeCursor.substring(1);
      final nextCatalog = SlashCommandCatalog.build(
        query: q,
        providerKind: widget.providerKind,
        providerName: widget.agentName,
        advertisedCommands: widget.availableCommands,
        hubSkills: widget.hubSkills,
        hasActiveSession: !widget.heroMode,
      );
      _slashCatalog = nextCatalog;
      if (_slashSelectedIndex >= nextCatalog.entries.length) {
        _slashSelectedIndex = 0;
      }
      _clearMentionState();
      return;
    }
    _clearSlashState();

    // 2. Check `@` context mention trigger (sessions + workspace files/folders)
    final ws = widget.workspacePath;
    final hasWs = ws != null && ws.isNotEmpty;
    final hasSessions = widget.availableSessions.isNotEmpty;
    if (hasWs || hasSessions) {
      final atMatch = RegExp(r'(?:^|\s)@([^\s@]*)$').firstMatch(beforeCursor);
      if (atMatch != null) {
        final query = atMatch.group(1) ?? '';
        final atIndex = beforeCursor.lastIndexOf('@');
        if (_dismissedMentionOffset == atIndex &&
            _mentionTokenAt(text, atIndex) == _dismissedMentionToken) {
          _clearMentionState();
          return;
        }
        final sessionMatches = _filterSessionMentions(query);
        if (_activeMentionQuery != query ||
            _mentionStartOffset != atIndex ||
            sessionMatches.length != _mentionSessionMatches.length) {
          _activeMentionQuery = query;
          _mentionStartOffset = atIndex;
          _mentionSessionMatches = sessionMatches;
          _mentionSelectedIndex = 0;
          if (hasWs) {
            unawaited(_runWorkspaceSearch(ws, query));
          } else {
            _mentionMatches = const [];
            _mentionScanning = false;
          }
        }
        return;
      }
    }
    _clearMentionState();
  }

  List<SessionReferenceOption> _filterSessionMentions(String query) {
    final all = widget.availableSessions;
    if (all.isEmpty) return const <SessionReferenceOption>[];
    final trimmed = query.trim().toLowerCase();
    if (trimmed.isEmpty) {
      final locals = all.where((s) => !s.isRemote).toList(growable: false);
      final remotes = all.where((s) => s.isRemote).toList(growable: false);
      if (locals.isNotEmpty && remotes.isNotEmpty) {
        return <SessionReferenceOption>[...locals.take(4), ...remotes.take(3)];
      }
      return all.take(6).toList(growable: false);
    }
    final tokens = trimmed
        .split(RegExp(r'\s+'))
        .where((t) => t.isNotEmpty)
        .toList(growable: false);
    return all
        .where((s) {
          final hay =
              '${s.title} ${s.projectName ?? ''} ${s.worktreeBranch ?? ''} ${s.remoteNodeName ?? ''} ${s.remoteNodeId ?? ''} ${s.id}'
                  .toLowerCase();
          return tokens.every(hay.contains);
        })
        .take(8)
        .toList(growable: false);
  }

  void _clearMentionState() {
    _activeMentionQuery = null;
    _mentionStartOffset = -1;
    _mentionMatches = const [];
    _mentionSessionMatches = const [];
    _mentionSelectedIndex = 0;
    _mentionScanning = false;
  }

  Future<void> _runWorkspaceSearch(String workspacePath, String query) async {
    final epoch = ++_mentionSearchEpoch;
    _mentionScanning = true;
    if (mounted) setState(() {});
    final matches = await WorkspaceFileIndexer.search(
      workspacePath: workspacePath,
      query: query,
      limit: 8,
    );
    if (!mounted || epoch != _mentionSearchEpoch) return;
    setState(() {
      _mentionMatches = matches;
      _mentionScanning = false;
      if (_mentionSelectedIndex >= _mentionTotalCount) {
        _mentionSelectedIndex = 0;
      }
    });
  }

  void _applySlashCommand(SlashCommandEntry entry) {
    // 1. Polyglot Universal client actions execute directly (except `/switch`
    // which opens the unified model/provider picker right away).
    final universalId = entry.universalActionId;
    if (universalId != null) {
      if (universalId == 'switch' && widget.isBusy) {
        widget.focusNode.requestFocus();
        return;
      }
      _dismissedSlashToken = null;
      widget.controller.clear();
      setState(_clearSlashState);
      _syncPopoverOverlay();
      if (universalId == 'switch') {
        unawaited(_showModelMenu());
      } else {
        widget.onUniversalCommand?.call(universalId, '');
      }
      widget.focusNode.requestFocus();
      return;
    }

    // 2. First-class workflow mode pills (`/goal`, `/plan`, `/browser`, ...).
    final wfMode = entry.workflowMode;
    if (wfMode != null && _supportsWorkflowMode(wfMode)) {
      _dismissedSlashToken = null;
      setState(() {
        _activeWorkflowMode = wfMode;
        _clearSlashState();
        _unsupportedNotice = null;
      });
      _syncPopoverOverlay();
      widget.controller.clear();
      widget.focusNode.requestFocus();
      return;
    }

    // 3. Standard provider command or Skills Hub command: preserve native
    // advertised names (such as Codex's `$skill` prefix) when present.
    _dismissedSlashToken = null;
    final commandToken = entry.advertisedCommand != null
        ? entry.advertisedCommand!.name.trim()
        : entry.name;
    final inserted = '/$commandToken ';
    widget.controller.value = TextEditingValue(
      text: inserted,
      selection: TextSelection.collapsed(offset: inserted.length),
    );
    setState(_clearSlashState);
    _syncPopoverOverlay();
    widget.focusNode.requestFocus();
  }

  void _applyMentionSession(SessionReferenceOption session) {
    final text = widget.controller.text;
    final sel = widget.controller.selection;
    final cursor = sel.isValid && sel.baseOffset >= 0
        ? sel.baseOffset.clamp(0, text.length)
        : text.length;
    if (_mentionStartOffset >= 0 && _mentionStartOffset <= cursor) {
      final nextText =
          '${text.substring(0, _mentionStartOffset)}${text.substring(cursor)}';
      widget.controller.value = TextEditingValue(
        text: nextText,
        selection: TextSelection.collapsed(offset: _mentionStartOffset),
      );
    }

    final alreadyAttached = _attachments.any(
      (a) =>
          a.kind == ComposerAttachmentKind.session &&
          a.sourceSessionId == session.id &&
          a.sourceNodeId == session.remoteNodeId,
    );
    if (!alreadyAttached) {
      _attachments.add(
        ComposerAttachment.session(
          id: 'att-${++_attCounter}',
          sessionId: session.id,
          title: session.title,
          projectName: session.projectName,
          workspacePath: session.workspacePath,
          sourceNodeId: session.remoteNodeId,
          sourceNodeName: session.remoteNodeName,
        ),
      );
    }
    _dismissedMentionOffset = null;
    _dismissedMentionToken = null;
    _clearMentionState();
    setState(() {});
    _syncPopoverOverlay();
    widget.focusNode.requestFocus();
  }

  void _applyMentionItem(WorkspaceContextItem item) {
    final text = widget.controller.text;
    final sel = widget.controller.selection;
    final cursor = sel.isValid && sel.baseOffset >= 0
        ? sel.baseOffset.clamp(0, text.length)
        : text.length;
    if (_mentionStartOffset >= 0 && _mentionStartOffset <= cursor) {
      final nextText =
          '${text.substring(0, _mentionStartOffset)}${text.substring(cursor)}';
      widget.controller.value = TextEditingValue(
        text: nextText,
        selection: TextSelection.collapsed(offset: _mentionStartOffset),
      );
    }

    final alreadyAttached = _attachments.any(
      (a) => a.path == item.absolutePath,
    );
    if (!alreadyAttached) {
      final id = 'att-${++_attCounter}';
      _attachments.add(
        item.isDirectory
            ? ComposerAttachment.folder(
                id: id,
                absolutePath: item.absolutePath,
                relativePath: item.relativePath,
              )
            : ComposerAttachment.file(
                id: id,
                absolutePath: item.absolutePath,
                relativePath: item.relativePath,
                byteSize: item.byteSize,
              ),
      );
    }
    _dismissedMentionOffset = null;
    _dismissedMentionToken = null;
    _clearMentionState();
    setState(() {});
    _syncPopoverOverlay();
    widget.focusNode.requestFocus();
  }

  void _openAttachmentPreview(ComposerAttachment att) {
    if (att.kind == ComposerAttachmentKind.image) {
      final images = _attachments
          .where((a) => a.kind == ComposerAttachmentKind.image)
          .toList(growable: false);
      final initial = images.indexWhere((a) => a.id == att.id);
      unawaited(
        ImageLightboxDialog.show(
          context,
          items: [
            for (final img in images)
              LightboxImageItem(
                displayName: img.displayName,
                path: img.localSourcePath ?? img.path,
                bytes: img.bytes,
              ),
          ],
          initialIndex: initial < 0 ? 0 : initial,
          workspacePath: widget.workspacePath,
        ),
      );
    }
  }

  void _removeAttachment(String id) {
    final active = _activeUploads.remove(id);
    active?.token.cancel();
    String? transferToAbort = active?.transferId;
    final idx = _attachments.indexWhere((a) => a.id == id);
    if (idx >= 0) {
      final removed = _attachments[idx];
      if (transferToAbort == null &&
          removed.transferId != null &&
          (removed.isUploading || removed.hasUploadError)) {
        transferToAbort = removed.transferId;
      }
    }
    if (transferToAbort != null) {
      final aborter = widget.onAbortRemoteFileTransfer;
      if (aborter != null) {
        unawaited(aborter(transferToAbort, reason: 'removed_by_user'));
      }
    }
    setState(() {
      _attachments.removeWhere((a) => a.id == id);
      if (_latestAddedQuoteId == id) {
        _latestAddedQuoteId = null;
      }
    });
  }

  void _updateQuoteComment(String quoteId, String comment) {
    final idx = _attachments.indexWhere((a) => a.id == quoteId);
    if (idx < 0) return;
    _attachments[idx] = _attachments[idx].copyWithComment(comment);
  }

  Future<void> _openFocusMode() async {
    if (_focusDialogOpen || !mounted) return;

    // Hide any open `/` or `@` OverlayPortal popover before opening Focused
    // Mode so popovers never float over the modal dialog.
    _clearSlashState();
    _clearMentionState();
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
        attachments: _attachments,
        onAddAttachments: (incoming) =>
            _addUniqueAttachments(incoming, uploadIfRemote: true),
        onRemoveAttachment: _removeAttachment,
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

  /// Extracts and clears the current draft (or returns `null` if empty or
  /// intercepted as a local universal slash command).
  ({
    String rawText,
    String wireText,
    List<ComposerAttachment> attachments,
    ComposerWorkflowMode? workflowMode,
  })?
  _consumeCurrentDraft({required bool allowBarePlanToggle}) {
    if (_hasBlockingUpload) {
      return null;
    }
    final rawText = widget.controller.text.trim();
    if (rawText.isEmpty && _attachments.isEmpty) {
      if (allowBarePlanToggle &&
          !widget.isBusy &&
          _activeWorkflowMode == ComposerWorkflowMode.plan) {
        setState(() => _activeWorkflowMode = null);
        widget.onSubmit('/plan', const []);
      }
      return null;
    }

    // Intercept Polyglot Universal slash commands typed manually (`/fork`,
    // `/usage`, `/changes`, `/switch`, `/new`).
    if (_activeWorkflowMode == null && rawText.startsWith('/')) {
      final parsed = SlashCommandCatalog.parseLeadingSlash(rawText);
      if (parsed != null) {
        final lower = parsed.command.toLowerCase();
        if (lower == 'fork' ||
            lower == 'usage' ||
            lower == 'changes' ||
            lower == 'switch' ||
            lower == 'new') {
          if (lower == 'switch' && widget.isBusy) {
            widget.focusNode.requestFocus();
            return null;
          }
          widget.controller.clear();
          setState(() {
            _clearSlashState();
            _unsupportedNotice = null;
          });
          if (lower == 'switch' && parsed.args.isEmpty) {
            unawaited(_showModelMenu());
          } else {
            widget.onUniversalCommand?.call(lower, parsed.args);
          }
          widget.focusNode.requestFocus();
          return null;
        }
        // Promote bare workflow commands like `/goal` or `/browser` into their
        // mode pill so the user can type a task cleanly without error turns.
        if (parsed.args.isEmpty && _attachments.isEmpty) {
          final mode = ComposerWorkflowMode.fromCommandName(lower);
          if (mode != null &&
              mode.requiresArgument &&
              _supportsWorkflowMode(mode)) {
            setState(() {
              _activeWorkflowMode = mode;
              _clearSlashState();
              _unsupportedNotice = null;
            });
            widget.controller.clear();
            widget.focusNode.requestFocus();
            return null;
          }
          if (GoalPromptFormat.commandRequiresArgument(lower)) {
            final next = '/$lower ';
            widget.controller.value = TextEditingValue(
              text: next,
              selection: TextSelection.collapsed(offset: next.length),
            );
            setState(_clearSlashState);
            widget.focusNode.requestFocus();
            return null;
          }
        }
      }
    }

    final activeMode = _activeWorkflowMode;
    if (activeMode != null && activeMode.requiresArgument && rawText.isEmpty) {
      widget.focusNode.requestFocus();
      return null;
    }

    final wireText = activeMode != null
        ? (rawText.toLowerCase().startsWith('/${activeMode.slashName} ')
              ? rawText
              : (rawText.isEmpty
                    ? '/${activeMode.slashName}'
                    : '/${activeMode.slashName} $rawText'))
        : rawText;

    final snapshot = List<ComposerAttachment>.unmodifiable(_attachments);
    if (rawText.isNotEmpty) {
      _effectiveInputHistory.record(
        rawText,
        kind: ComposerHistoryKind.prompt,
        workflowModeName: activeMode?.slashName,
      );
    }
    _resetHistoryBrowsing();
    _dismissedSlashToken = null;
    _dismissedMentionOffset = null;
    _dismissedMentionToken = null;
    widget.controller.clear();
    setState(() {
      _activeWorkflowMode = null;
      _markdownPreviewMode = false;
      _unsupportedNotice = null;
      _attachments.clear();
      _latestAddedQuoteId = null;
      _clearSlashState();
      _clearMentionState();
    });
    _syncPopoverOverlay();
    return (
      rawText: rawText,
      wireText: wireText,
      attachments: snapshot,
      workflowMode: activeMode,
    );
  }

  void _submitShellCommand() {
    final mode = _shellMode;
    final runner = widget.onRunShellCommand;
    if (mode == null || runner == null) return;
    final cmd = widget.controller.text.trim();
    if (cmd.isEmpty) {
      widget.focusNode.requestFocus();
      return;
    }
    _effectiveInputHistory.record(
      cmd,
      kind: mode == ComposerShellMode.localOnly
          ? ComposerHistoryKind.shellLocalOnly
          : ComposerHistoryKind.shellAgentAware,
    );
    _resetHistoryBrowsing();
    widget.controller.clear();
    setState(() {
      _exitShellMode();
      _clearSlashState();
      _clearMentionState();
    });
    _syncPopoverOverlay();
    runner(cmd, sharedWithAgent: mode == ComposerShellMode.agentAware);
    widget.focusNode.requestFocus();
  }

  void _submitIfReady() {
    if (_shellMode != null) {
      _submitShellCommand();
      return;
    }
    final forkAnchor = widget.pendingForkAnchor;
    if (forkAnchor != null &&
        widget.onForkSubmit != null &&
        _broadcastSlots.isNotEmpty) {
      unawaited(_submitBroadcastOrFork(forkAnchor: forkAnchor, isIdleFork: false));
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
      if (_hasBlockingUpload) return;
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
      // Pressing Steer a second time while awaiting a tool boundary escalates
      // immediately into a manual hard interrupt even with an empty composer.
      if (widget.steerPhase == SteerPhase.awaitingToolBoundary) {
        widget.onForceInterruptSteer?.call();
      }
      return;
    }
    onInstant(consumed.wireText, consumed.attachments);
  }

  void _editQueuedItem(QueuedPromptItem item) {
    // Preserve any existing draft by queueing it before loading the edited item
    // so the user never loses typed text.
    if (_hasDraft && widget.onQueuePrompt != null) {
      _queueCurrentDraft();
    }
    widget.onRemoveQueuedPrompt?.call(item.id);
    final restoredMode = item.workflowModeName != null
        ? ComposerWorkflowMode.fromCommandName(item.workflowModeName!)
        : null;
    setState(() {
      _activeWorkflowMode =
          restoredMode != null && _supportsWorkflowMode(restoredMode)
          ? restoredMode
          : null;
      _attachments
        ..clear()
        ..addAll(item.attachments);
      _markdownPreviewMode = false;
      _clearSlashState();
      _clearMentionState();
    });
    widget.controller.value = TextEditingValue(
      text: item.text,
      selection: TextSelection.collapsed(offset: item.text.length),
    );
    _syncPopoverOverlay();
    widget.focusNode.requestFocus();
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    final isKeyDown = event is KeyDownEvent;
    final isKeyRepeat = event is KeyRepeatEvent;
    if (!isKeyDown && !isKeyRepeat) return KeyEventResult.ignored;

    // CJK IME safety (M4-E): while an OS input method is actively composing
    // (e.g. Windows Microsoft Pinyin / macOS Pinyin), let Enter, Esc, Arrows,
    // Tab, and Backspace operate exclusively on the IME candidate popup so
    // popovers, workflow pills, and submission never misfire.
    final composing = widget.controller.value.composing;
    if (composing.isValid && !composing.isCollapsed) {
      return KeyEventResult.ignored;
    }

    // Popover keyboard navigation (↑ / ↓ / Enter / Tab / Esc).
    // Arrow keys accept KeyRepeatEvent so holding ↑/↓ scrolls continuously.
    if (_hasSlashPopover) {
      final count = _slashCatalog.entries.length;
      if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
        setState(() => _slashSelectedIndex = (_slashSelectedIndex + 1) % count);
        return KeyEventResult.handled;
      }
      if (event.logicalKey == LogicalKeyboardKey.arrowUp) {
        setState(
          () => _slashSelectedIndex = (_slashSelectedIndex - 1 + count) % count,
        );
        return KeyEventResult.handled;
      }
      if (isKeyDown && event.logicalKey == LogicalKeyboardKey.escape) {
        final dismissedToken = _leadingSlashToken(widget.controller.text);
        setState(() {
          _dismissedSlashToken = dismissedToken;
          _clearSlashState();
        });
        _syncPopoverOverlay();
        return KeyEventResult.handled;
      }
      if (isKeyDown &&
          (event.logicalKey == LogicalKeyboardKey.tab ||
              event.logicalKey == LogicalKeyboardKey.enter ||
              event.logicalKey == LogicalKeyboardKey.numpadEnter)) {
        _applySlashCommand(_slashCatalog.entries[_slashSelectedIndex]);
        return KeyEventResult.handled;
      }
    }

    if (_hasMentionPopover) {
      if (isKeyDown && event.logicalKey == LogicalKeyboardKey.escape) {
        final dismissedOffset = _mentionStartOffset;
        final dismissedToken = _mentionTokenAt(
          widget.controller.text,
          dismissedOffset,
        );
        setState(() {
          _dismissedMentionOffset = dismissedOffset >= 0
              ? dismissedOffset
              : null;
          _dismissedMentionToken = dismissedToken;
          _clearMentionState();
        });
        _syncPopoverOverlay();
        return KeyEventResult.handled;
      }
      if (_mentionTotalCount > 0) {
        if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
          setState(
            () => _mentionSelectedIndex =
                (_mentionSelectedIndex + 1) % _mentionTotalCount,
          );
          return KeyEventResult.handled;
        }
        if (event.logicalKey == LogicalKeyboardKey.arrowUp) {
          setState(
            () => _mentionSelectedIndex =
                (_mentionSelectedIndex - 1 + _mentionTotalCount) %
                _mentionTotalCount,
          );
          return KeyEventResult.handled;
        }
        if (isKeyDown &&
            (event.logicalKey == LogicalKeyboardKey.tab ||
                event.logicalKey == LogicalKeyboardKey.enter ||
                event.logicalKey == LogicalKeyboardKey.numpadEnter)) {
          if (_mentionSelectedIndex < _mentionSessionMatches.length) {
            _applyMentionSession(_mentionSessionMatches[_mentionSelectedIndex]);
          } else {
            _applyMentionItem(
              _mentionMatches[_mentionSelectedIndex -
                  _mentionSessionMatches.length],
            );
          }
          return KeyEventResult.handled;
        }
      }
    }

    if (_hasShellCompletionPopover) {
      final items = _shellCompletion!.items;
      final count = items.length;
      if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
        setState(
          () => _shellCompletionSelectedIndex =
              (_shellCompletionSelectedIndex + 1) % count,
        );
        return KeyEventResult.handled;
      }
      if (event.logicalKey == LogicalKeyboardKey.arrowUp) {
        setState(
          () => _shellCompletionSelectedIndex =
              (_shellCompletionSelectedIndex - 1 + count) % count,
        );
        return KeyEventResult.handled;
      }
      if (isKeyDown && event.logicalKey == LogicalKeyboardKey.escape) {
        setState(_clearShellCompletionState);
        _syncPopoverOverlay();
        return KeyEventResult.handled;
      }
      if (isKeyDown &&
          (event.logicalKey == LogicalKeyboardKey.tab ||
              event.logicalKey == LogicalKeyboardKey.enter ||
              event.logicalKey == LogicalKeyboardKey.numpadEnter)) {
        _applyShellCompletionItem(
          items[_shellCompletionSelectedIndex.clamp(0, count - 1)],
        );
        return KeyEventResult.handled;
      }
    }

    if (!_hasAnyPopover) {
      if (event.logicalKey == LogicalKeyboardKey.arrowUp &&
          _handleHistoryArrow(up: true)) {
        return KeyEventResult.handled;
      }
      if (event.logicalKey == LogicalKeyboardKey.arrowDown &&
          _handleHistoryArrow(up: false)) {
        return KeyEventResult.handled;
      }
    }

    if (!isKeyDown) return KeyEventResult.ignored;

    // Desktop Markdown formatting shortcuts (Ctrl/Cmd+B/I/E, Ctrl/Cmd+Shift+K)
    // and clipboard screenshot / file-path paste (Ctrl/Cmd+V).
    final primaryDown = Platform.isMacOS
        ? HardwareKeyboard.instance.isMetaPressed
        : HardwareKeyboard.instance.isControlPressed;
    if (primaryDown && !HardwareKeyboard.instance.isAltPressed) {
      final shift = HardwareKeyboard.instance.isShiftPressed;
      if (!shift && event.logicalKey == LogicalKeyboardKey.keyV) {
        if (ClipboardImageReader.hasNonTextAttachmentSync()) {
          unawaited(_pasteClipboardAttachments());
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      }
      if (!shift && event.logicalKey == LogicalKeyboardKey.keyB) {
        if (widget.controller.text.isEmpty) {
          return KeyEventResult.ignored;
        }
        MarkdownInputActions.wrapSelection(widget.controller, '**', '**');
        return KeyEventResult.handled;
      }
      if (!shift && event.logicalKey == LogicalKeyboardKey.keyI) {
        MarkdownInputActions.wrapSelection(widget.controller, '*', '*');
        return KeyEventResult.handled;
      }
      if (!shift && event.logicalKey == LogicalKeyboardKey.keyE) {
        MarkdownInputActions.wrapSelection(widget.controller, '`', '`');
        return KeyEventResult.handled;
      }
      if (shift && event.logicalKey == LogicalKeyboardKey.keyE) {
        unawaited(_openFocusMode());
        return KeyEventResult.handled;
      }
      if (shift && event.logicalKey == LogicalKeyboardKey.keyK) {
        unawaited(MarkdownInputActions.insertLink(widget.controller));
        return KeyEventResult.handled;
      }
    }

    // Graceful exit/step-down and Tab completion for inline `!` / `!!` shell mode.
    if (_shellMode != null) {
      if (event.logicalKey == LogicalKeyboardKey.tab &&
          !HardwareKeyboard.instance.isControlPressed &&
          !HardwareKeyboard.instance.isMetaPressed &&
          !HardwareKeyboard.instance.isAltPressed) {
        unawaited(_triggerShellTabCompletion());
        return KeyEventResult.handled;
      }
      if (event.logicalKey == LogicalKeyboardKey.escape) {
        setState(() {
          _resetHistoryBrowsing();
          _exitShellMode();
        });
        _syncPopoverOverlay();
        return KeyEventResult.handled;
      }
      if (event.logicalKey == LogicalKeyboardKey.backspace &&
          widget.controller.text.isEmpty) {
        setState(() {
          if (_shellMode == ComposerShellMode.localOnly) {
            _shellMode = ComposerShellMode.agentAware;
          } else {
            _exitShellMode();
          }
        });
        _syncPopoverOverlay();
        return KeyEventResult.handled;
      }
    }

    // Exit active Workflow mode cleanly on Backspace or Esc when input is empty.
    if (_activeWorkflowMode != null &&
        widget.controller.text.isEmpty &&
        (event.logicalKey == LogicalKeyboardKey.backspace ||
            event.logicalKey == LogicalKeyboardKey.escape)) {
      setState(() => _activeWorkflowMode = null);
      return KeyEventResult.handled;
    }

    // Exit Hero remote target mode cleanly on Backspace or Esc when input is empty.
    if (widget.heroMode &&
        _activeRemoteNode != null &&
        widget.onSelectRemoteTarget != null &&
        widget.controller.text.isEmpty &&
        (event.logicalKey == LogicalKeyboardKey.backspace ||
            event.logicalKey == LogicalKeyboardKey.escape)) {
      widget.onSelectRemoteTarget!(null);
      return KeyEventResult.handled;
    }

    final isEnter =
        event.logicalKey == LogicalKeyboardKey.enter ||
        event.logicalKey == LogicalKeyboardKey.numpadEnter;
    if (!isEnter) return KeyEventResult.ignored;

    if (_shellMode != null) {
      if (HardwareKeyboard.instance.isShiftPressed) {
        return KeyEventResult.ignored;
      }
      _submitShellCommand();
      return KeyEventResult.handled;
    }

    if (HardwareKeyboard.instance.isControlPressed ||
        HardwareKeyboard.instance.isMetaPressed) {
      if (widget.isBusy) {
        if (widget.busySubmitBehavior ==
            BusySubmitBehavior.enterQueuesCtrlEnterSteers) {
          if (widget.onInstantSend != null) {
            _instantSendCurrentDraft();
            return KeyEventResult.handled;
          }
        } else if (widget.onQueuePrompt != null) {
          _queueCurrentDraft();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      }
      _submitIfReady();
      return KeyEventResult.handled;
    }

    if (HardwareKeyboard.instance.isShiftPressed) {
      if (MarkdownInputActions.handleSmartNewline(widget.controller)) {
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }

    if (widget.hasPendingPermission &&
        widget.controller.text.trim().isEmpty &&
        _attachments.isEmpty) {
      return KeyEventResult.ignored;
    }

    if (widget.isBusy) {
      if (widget.busySubmitBehavior ==
          BusySubmitBehavior.enterSteersCtrlEnterQueues) {
        if (widget.onInstantSend != null) {
          _instantSendCurrentDraft();
        } else {
          _queueCurrentDraft();
        }
      } else {
        _queueCurrentDraft();
      }
      return KeyEventResult.handled;
    }

    _submitIfReady();
    return KeyEventResult.handled;
  }

  KeyEventResult _handlePreviewKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final primaryDown = Platform.isMacOS
        ? HardwareKeyboard.instance.isMetaPressed
        : HardwareKeyboard.instance.isControlPressed;
    if (primaryDown &&
        !HardwareKeyboard.instance.isAltPressed &&
        HardwareKeyboard.instance.isShiftPressed &&
        event.logicalKey == LogicalKeyboardKey.keyE) {
      unawaited(_openFocusMode());
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.escape) {
      setState(() => _markdownPreviewMode = false);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) widget.focusNode.requestFocus();
      });
      return KeyEventResult.handled;
    }
    final isEnter =
        event.logicalKey == LogicalKeyboardKey.enter ||
        event.logicalKey == LogicalKeyboardKey.numpadEnter;
    if (isEnter && !HardwareKeyboard.instance.isShiftPressed) {
      final hasCtrlOrMeta =
          HardwareKeyboard.instance.isControlPressed ||
          HardwareKeyboard.instance.isMetaPressed;
      if (!hasCtrlOrMeta &&
          widget.hasPendingPermission &&
          widget.controller.text.trim().isEmpty &&
          _attachments.isEmpty) {
        return KeyEventResult.ignored;
      }
      if (widget.isBusy) {
        final steerOnEnter =
            widget.busySubmitBehavior ==
            BusySubmitBehavior.enterSteersCtrlEnterQueues;
        final wantSteer = hasCtrlOrMeta ? !steerOnEnter : steerOnEnter;
        if (wantSteer && widget.onInstantSend != null) {
          _instantSendCurrentDraft();
        } else {
          _queueCurrentDraft();
        }
        return KeyEventResult.handled;
      }
      _submitIfReady();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  Future<void> _showAttachMenu() async {
    final renderBox =
        _attachKey.currentContext?.findRenderObject() as RenderBox?;
    if (renderBox == null) return;
    final colors = context.colors;
    final l10n = context.l10n;

    final action = await _showAnchoredMenu<String>(
      context: context,
      triggerBox: renderBox,
      preferAbove: !widget.heroMode,
      minWidth: 224,
      maxWidth: 260,
      children: [
        _MenuSectionHeader(label: l10n.composerAddContextHeading),
        _AnchoredMenuItem(
          onTap: () => Navigator.of(context).pop('image'),
          child: Row(
            children: [
              Icon(Icons.image_outlined, size: 15, color: colors.textSecondary),
              const SizedBox(width: 9),
              Text(
                l10n.composerAttachImage,
                style: PolyglotTypography.uiLabel(
                  colors.textPrimary,
                  size: 12.5,
                ),
              ),
            ],
          ),
        ),
        if (widget.workspacePath != null && widget.workspacePath!.isNotEmpty)
          _AnchoredMenuItem(
            onTap: () => Navigator.of(context).pop('mention'),
            child: Row(
              children: [
                Icon(
                  Icons.alternate_email_rounded,
                  size: 15,
                  color: colors.textSecondary,
                ),
                const SizedBox(width: 9),
                Expanded(
                  child: Text(
                    l10n.composerRefFileOrFolder,
                    style: PolyglotTypography.uiLabel(
                      colors.textPrimary,
                      size: 12.5,
                    ),
                  ),
                ),
                Text(
                  '@',
                  style: PolyglotTypography.mono(colors.textMuted, size: 11),
                ),
              ],
            ),
          ),
        _AnchoredMenuItem(
          onTap: () => Navigator.of(context).pop('file'),
          child: Row(
            children: [
              Icon(
                PolyglotIcons.changes,
                size: 15,
                color: colors.textSecondary,
              ),
              const SizedBox(width: 9),
              Text(
                l10n.composerAttachFile,
                style: PolyglotTypography.uiLabel(
                  colors.textPrimary,
                  size: 12.5,
                ),
              ),
            ],
          ),
        ),
        _AnchoredMenuItem(
          onTap: () => Navigator.of(context).pop('folder'),
          child: Row(
            children: [
              Icon(PolyglotIcons.folder, size: 15, color: colors.textSecondary),
              const SizedBox(width: 9),
              Text(
                l10n.composerAttachFolder,
                style: PolyglotTypography.uiLabel(
                  colors.textPrimary,
                  size: 12.5,
                ),
              ),
            ],
          ),
        ),
      ],
    );

    if (action == null || !mounted) return;
    switch (action) {
      case 'image':
        final files = await openFiles(
          acceptedTypeGroups: [
            XTypeGroup(
              label: l10n.composerImagesPickerLabel,
              extensions: const ['png', 'jpg', 'jpeg', 'webp', 'gif'],
            ),
          ],
          confirmButtonText: l10n.composerAttachImageConfirm,
        );
        for (final xf in files) {
          final bytes = await xf.readAsBytes();
          final ext = p.extension(xf.name).toLowerCase();
          final mime = switch (ext) {
            '.jpg' || '.jpeg' => 'image/jpeg',
            '.webp' => 'image/webp',
            '.gif' => 'image/gif',
            _ => 'image/png',
          };
          if (!mounted) return;
          _addUniqueAttachments(<ComposerAttachment>[
            ComposerAttachment.image(
              id: 'att-${++_attCounter}',
              displayName: xf.name,
              mimeType: mime,
              bytes: bytes,
              path: xf.path,
            ),
          ], uploadIfRemote: true);
        }
      case 'mention':
        final text = widget.controller.text;
        final needsSpace = text.isNotEmpty && !text.endsWith(' ');
        final next = '$text${needsSpace ? ' ' : ''}@';
        widget.controller.value = TextEditingValue(
          text: next,
          selection: TextSelection.collapsed(offset: next.length),
        );
        widget.focusNode.requestFocus();
      case 'file':
        final initialDir =
            (widget.workspacePath != null && widget.workspacePath!.isNotEmpty)
            ? widget.workspacePath
            : null;
        final files = await openFiles(
          initialDirectory: initialDir,
          confirmButtonText: l10n.composerAttachFileConfirm,
        );
        for (final xf in files) {
          final len = await xf.length();
          if (!mounted) return;
          _addUniqueAttachments(<ComposerAttachment>[
            ComposerAttachment.file(
              id: 'att-${++_attCounter}',
              absolutePath: xf.path,
              byteSize: len,
            ),
          ], uploadIfRemote: true);
        }
      case 'folder':
        final initialDir =
            (widget.workspacePath != null && widget.workspacePath!.isNotEmpty)
            ? widget.workspacePath
            : null;
        final dir = await getDirectoryPath(
          initialDirectory: initialDir,
          confirmButtonText: l10n.composerAttachFolderConfirm,
        );
        if (dir != null && dir.trim().isNotEmpty && mounted) {
          setState(() {
            _attachments.add(
              ComposerAttachment.folder(
                id: 'att-${++_attCounter}',
                absolutePath: dir,
              ),
            );
          });
        }
    }
  }

  HubNodeInfo? get _activeRemoteNode {
    final targetId = widget.selectedRemoteNodeId;
    if (targetId == null || targetId.isEmpty) return null;
    for (final node in widget.remoteNodes) {
      if (node.nodeId == targetId) return node;
    }
    return null;
  }

  Color _deepSpaceAccent(BuildContext context) =>
      context.isDark ? const Color(0xFF38BDF8) : const Color(0xFF0284C7);

  Future<void> _showWorkspaceMenu() async {
    final onSelectLocal = widget.onSelectWorkspace;
    final onSelectRemote = widget.onSelectRemoteTarget;
    if (onSelectLocal == null && onSelectRemote == null) return;
    final renderBox =
        _workspaceKey.currentContext?.findRenderObject() as RenderBox?;
    if (renderBox == null) return;

    final l10n = context.l10n;
    final selected =
        await _showAnchoredMenu<({String? nodeId, String path, bool browse})>(
          context: context,
          triggerBox: renderBox,
          preferAbove: !widget.heroMode,
          minWidth: 312,
          maxWidth: 380,
          children: [
            _SearchableWorkspaceMenuBody(
              remoteNodes: widget.remoteNodes,
              initialNodeId: widget.selectedRemoteNodeId,
              currentWorkspacePath: widget.workspacePath,
              recentWorkspaces: widget.recentWorkspaces,
              canSwitchDevice: onSelectRemote != null,
              onSelect: (result) => Navigator.of(context).pop(result),
            ),
          ],
        );

    if (selected == null || !mounted) return;
    if (selected.browse) {
      final initialDir =
          (widget.selectedRemoteNodeId == null &&
              widget.workspacePath != null &&
              widget.workspacePath!.isNotEmpty)
          ? widget.workspacePath
          : null;
      final chosen = await getDirectoryPath(
        initialDirectory: initialDir,
        confirmButtonText: l10n.commonSelectWorkspace,
      );
      if (chosen != null && chosen.trim().isNotEmpty) {
        if (onSelectRemote != null && widget.selectedRemoteNodeId != null) {
          onSelectRemote(null, workspacePath: chosen);
        } else {
          onSelectLocal?.call(chosen);
        }
      }
      return;
    }
    if (onSelectRemote != null) {
      onSelectRemote(selected.nodeId, workspacePath: selected.path);
    } else if (selected.nodeId == null) {
      onSelectLocal?.call(selected.path);
    }
  }

  /// Unified Provider + Model Picker grouped cleanly by provider
  /// (`Antigravity`, `Codex`, Custom ACP) with official provider SVGs!
  Future<void> _showModelMenu() async {
    final renderBox =
        _modelKey.currentContext?.findRenderObject() as RenderBox?;
    if (renderBox == null) return;
    final colors = context.colors;
    final l10n = context.l10n;

    final registry = widget.agentRegistry;
    final rows = <Widget>[];

    if (widget.remoteAgents.isNotEmpty &&
        widget.onSwitchProviderModel != null) {
      final agents = widget.isBusy
          ? widget.remoteAgents
                .where((a) => a.id == widget.agentId)
                .toList(growable: false)
          : widget.remoteAgents;
      for (var i = 0; i < agents.length; i++) {
        final agent = agents[i];
        final isActiveProvider = agent.id == widget.agentId;
        final kind = AgentProviderKind.fromWire(
          agent.providerKind.isNotEmpty ? agent.providerKind : agent.id,
        );
        final available = agent.installed || isActiveProvider;

        final List<(String id, String name, String? desc, bool selected)>
        models;
        final verifiedLiveModels = (isActiveProvider && agent.installed)
            ? _verifiedActiveModelChoices()
            : const <(String, String, String?, bool)>[];
        if (verifiedLiveModels.isNotEmpty) {
          models = verifiedLiveModels;
        } else {
          HubRemoteConfigOption? modelOpt;
          for (final opt in agent.configOptions) {
            final cat = opt.category?.toLowerCase().trim() ?? '';
            final oid = opt.id.toLowerCase().trim();
            if (cat == 'model' || oid == 'model') {
              modelOpt = opt;
              break;
            }
          }
          models = modelOpt != null && modelOpt.options.isNotEmpty
              ? [
                  for (final c in modelOpt.options)
                    (c.value, c.name, c.description, false),
                ]
              : [
                  (
                    '',
                    agent.name,
                    available
                        ? (agent.version ?? l10n.composerDefaultModelDesc)
                        : 'Not installed on remote node',
                    isActiveProvider,
                  ),
                ];
        }

        if (i > 0) {
          rows.add(
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 10),
              child: Divider(
                height: 1,
                thickness: 1,
                color: colors.borderSubtle.withValues(alpha: 0.4),
              ),
            ),
          );
        }

        rows.add(
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
            child: Row(
              children: [
                ProviderIcon(kind: kind, size: 12, branded: available),
                const SizedBox(width: 6),
                Text(
                  agent.name.toUpperCase(),
                  style: PolyglotTypography.mono(
                    colors.textMuted,
                    size: 10,
                    weight: FontWeight.w500,
                  ),
                ),
                if (!available) ...[
                  const Spacer(),
                  Text(
                    'UNAVAILABLE',
                    style: PolyglotTypography.mono(
                      colors.textMuted.withValues(alpha: 0.7),
                      size: 9.5,
                    ),
                  ),
                ] else if (widget.isBusy) ...[
                  const Spacer(),
                  Text(
                    l10n.composerNextPromptTag,
                    style: PolyglotTypography.mono(
                      colors.accentPrimary.withValues(alpha: 0.9),
                      size: 9.5,
                    ),
                  ),
                ] else if (agent.tierLabel != null &&
                    agent.tierLabel!.isNotEmpty) ...[
                  const Spacer(),
                  Text(
                    agent.tierLabel!,
                    style: PolyglotTypography.mono(
                      colors.statusOk.withValues(alpha: 0.85),
                      size: 9.5,
                    ),
                  ),
                ] else if (agent.version != null &&
                    agent.version!.isNotEmpty) ...[
                  const Spacer(),
                  Text(
                    agent.version!,
                    style: PolyglotTypography.mono(colors.textMuted, size: 9.5),
                  ),
                ],
              ],
            ),
          ),
        );

        for (final (id, name, desc, isCurrent) in models) {
          rows.add(
            Opacity(
              opacity: available ? 1.0 : 0.45,
              child: _AnchoredMenuItem(
                selected: isActiveProvider && isCurrent,
                onTap: available
                    ? () => Navigator.of(context).pop<(String, String?)>((
                        agent.id,
                        id.isEmpty ? null : id,
                      ))
                    : null,
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: PolyglotTypography.uiLabel(
                              colors.textPrimary,
                              size: 12.5,
                              weight: (isActiveProvider && isCurrent)
                                  ? FontWeight.w600
                                  : FontWeight.w400,
                            ),
                          ),
                          if (desc != null && desc.isNotEmpty)
                            Text(
                              desc,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: PolyglotTypography.monoBadge(
                                colors.textMuted,
                                size: 10,
                                weight: FontWeight.w400,
                              ),
                            ),
                        ],
                      ),
                    ),
                    if (isActiveProvider && isCurrent)
                      Padding(
                        padding: const EdgeInsets.only(left: 8),
                        child: Icon(
                          PolyglotIcons.check,
                          size: 14,
                          color: colors.accentPrimary,
                        ),
                      ),
                  ],
                ),
              ),
            ),
          );
        }
      }
    } else if (registry != null && widget.onSwitchProviderModel != null) {
      // While a turn is running, keep switching within the active provider so
      // the new model takes effect cleanly on the next prompt without tearing
      // down the active child process.
      final adapters = widget.isBusy
          ? registry.adapters
                .where((a) => a.id == widget.agentId)
                .toList(growable: false)
          : registry.adapters;
      for (var i = 0; i < adapters.length; i++) {
        final adapter = adapters[i];
        final isActiveProvider = adapter.id == widget.agentId;
        final rawCached = registry.capabilitiesFor(adapter.id);
        final cached =
            (rawCached != null && rawCached.agentId == adapter.id)
            ? rawCached
            : null;
        final detection = registry.detectionFor(adapter.id);
        final isInstalled = detection?.installed ?? true;
        final tier = registry.tierLabelFor(adapter.id);

        final List<(String id, String name, String? desc, bool selected)>
        models;
        final verifiedLiveModels = (isActiveProvider && isInstalled)
            ? _verifiedActiveModelChoices()
            : const <(String, String, String?, bool)>[];
        if (verifiedLiveModels.isNotEmpty) {
          models = verifiedLiveModels;
        } else {
          final opt = cached?.optionForSlot(AgentConfigSlot.model);
          models = opt != null && opt.options.isNotEmpty
              ? [
                  for (final c in opt.options)
                    (c.value, c.name, c.description, false),
                ]
              : [
                  (
                    adapter.id,
                    adapter.name,
                    l10n.composerDefaultModelDesc,
                    isActiveProvider,
                  ),
                ];
        }

        if (i > 0) {
          rows.add(
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 10),
              child: Divider(
                height: 1,
                thickness: 1,
                color: colors.borderSubtle.withValues(alpha: 0.4),
              ),
            ),
          );
        }

        rows.add(
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
            child: Row(
              children: [
                ProviderIcon(
                  kind: adapter.providerKind,
                  size: 12,
                  branded: true,
                ),
                const SizedBox(width: 6),
                Text(
                  adapter.name.toUpperCase(),
                  style: PolyglotTypography.mono(
                    colors.textMuted,
                    size: 10,
                    weight: FontWeight.w500,
                  ),
                ),
                if (widget.isBusy) ...[
                  const Spacer(),
                  Text(
                    l10n.composerNextPromptTag,
                    style: PolyglotTypography.mono(
                      colors.accentPrimary.withValues(alpha: 0.9),
                      size: 9.5,
                    ),
                  ),
                ] else if (tier != null && tier.isNotEmpty) ...[
                  const Spacer(),
                  Text(
                    tier,
                    style: PolyglotTypography.mono(
                      colors.statusOk.withValues(alpha: 0.85),
                      size: 9.5,
                    ),
                  ),
                ],
              ],
            ),
          ),
        );

        for (final (id, name, desc, isCurrent) in models) {
          rows.add(
            _AnchoredMenuItem(
              selected: isActiveProvider && isCurrent,
              onTap: () =>
                  Navigator.of(context)
                      .pop<(String, String?)>((adapter.id, id)),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: PolyglotTypography.uiLabel(
                            colors.textPrimary,
                            size: 12.5,
                            weight: (isActiveProvider && isCurrent)
                                ? FontWeight.w600
                                : FontWeight.w400,
                          ),
                        ),
                        if (desc != null && desc.isNotEmpty)
                          Text(
                            desc,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: PolyglotTypography.monoBadge(
                              colors.textMuted,
                              size: 10,
                              weight: FontWeight.w400,
                            ),
                          ),
                      ],
                    ),
                  ),
                  if (isActiveProvider && isCurrent)
                    Padding(
                      padding: const EdgeInsets.only(left: 8),
                      child: Icon(
                        PolyglotIcons.check,
                        size: 14,
                        color: colors.accentPrimary,
                      ),
                    ),
                ],
              ),
            ),
          );
        }
      }

      if (!widget.isBusy && widget.onAddCustomAgent != null) {
        rows.add(
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 10),
            child: Divider(
              height: 1,
              thickness: 1,
              color: colors.borderSubtle.withValues(alpha: 0.4),
            ),
          ),
        );
        rows.add(
          _AnchoredMenuItem(
            onTap: () =>
                Navigator.of(context).pop<(String, String?)>(('__add__', null)),
            child: Row(
              children: [
                Icon(
                  PolyglotIcons.newSession,
                  size: 14,
                  color: colors.accentPrimary,
                ),
                const SizedBox(width: 8),
                Text(
                  l10n.cmdAddCustomAgent,
                  style: PolyglotTypography.uiLabel(
                    colors.accentPrimary,
                    size: 12,
                    weight: FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),
        );
      }
    }

    if (rows.isNotEmpty) {
      final picked = await _showAnchoredMenu<(String, String?)>(
        context: context,
        triggerBox: renderBox,
        preferAbove: !widget.heroMode,
        minWidth: 276,
        maxWidth: 340,
        children: rows,
      );
      if (picked == null || !mounted) return;
      final (pickedAgentId, pickedModelId) = picked;
      if (pickedAgentId == '__add__') {
        widget.onAddCustomAgent?.call();
        return;
      }
      if (pickedAgentId == widget.agentId &&
          pickedModelId != null &&
          widget.onSelectModel != null) {
        widget.onSelectModel!.call(pickedModelId);
      } else {
        widget.onSwitchProviderModel?.call(pickedAgentId, pickedModelId);
      }
      return;
    }

    // Fallback single-provider model menu when registry isn't passed (e.g., isolated tests).
    final onSelect = widget.onSelectModel;
    final options = _verifiedActiveModelChoices();
    if (onSelect == null || options.isEmpty) return;

    final selected = await _showAnchoredMenu<String>(
      context: context,
      triggerBox: renderBox,
      preferAbove: !widget.heroMode,
      minWidth: 260,
      maxWidth: 330,
      children: [
        _MenuSectionHeader(
          label: l10n.composerModelMenuHeading(widget.agentName.toUpperCase()),
          trailing: l10n.composerModelsAvailable(options.length),
        ),
        for (final (id, name, desc, isCurrent) in options)
          _AnchoredMenuItem(
            selected: isCurrent,
            onTap: () => Navigator.of(context).pop<String>(id),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: PolyglotTypography.uiLabel(
                          colors.textPrimary,
                          size: 12.5,
                          weight: isCurrent ? FontWeight.w600 : FontWeight.w400,
                        ),
                      ),
                      if (desc != null && desc.isNotEmpty)
                        Text(
                          desc,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: PolyglotTypography.monoBadge(
                            colors.textMuted,
                            size: 10,
                            weight: FontWeight.w400,
                          ),
                        ),
                    ],
                  ),
                ),
                if (isCurrent)
                  Padding(
                    padding: const EdgeInsets.only(left: 8),
                    child: Icon(
                      PolyglotIcons.check,
                      size: 14,
                      color: colors.accentPrimary,
                    ),
                  ),
              ],
            ),
          ),
      ],
    );

    if (selected != null) {
      onSelect(selected);
    }
  }

  /// Dynamic N-level Reasoning Effort popover with programmatic true silver
  /// moon phases + tucked-in Codex `Fast mode` toggle (no extra footer button!).
  Future<void> _showThoughtLevelMenu() async {
    final opt = widget.thoughtLevelConfigOption;
    final onSelect = widget.onSelectThoughtLevel;
    if (opt == null || opt.options.isEmpty || onSelect == null) return;

    final renderBox =
        _thoughtKey.currentContext?.findRenderObject() as RenderBox?;
    if (renderBox == null) return;
    final colors = context.colors;
    final l10n = context.l10n;
    final hasSpeed =
        widget.speedConfigOption != null && widget.onToggleFastMode != null;

    final selected = await _showAnchoredMenu<String>(
      context: context,
      triggerBox: renderBox,
      preferAbove: !widget.heroMode,
      minWidth: 248,
      maxWidth: 296,
      children: [
        _MenuSectionHeader(
          label: l10n.composerEffortMenuHeading(widget.agentName.toUpperCase()),
          trailing: widget.isBusy
              ? l10n.composerNextPromptTag
              : l10n.composerEffortLevelsCount(opt.options.length),
        ),
        for (final choice in opt.options)
          _AnchoredMenuItem(
            selected: choice.value == opt.currentValue,
            onTap: () => Navigator.of(context).pop<String>(choice.value),
            child: Row(
              children: [
                LunarPhaseIcon(
                  phase: lunarPhaseForOption(opt.options, choice.value),
                  size: 15,
                  glowActive: choice.value == opt.currentValue,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        choice.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: PolyglotTypography.uiLabel(
                          colors.textPrimary,
                          size: 12.5,
                          weight: choice.value == opt.currentValue
                              ? FontWeight.w600
                              : FontWeight.w400,
                        ),
                      ),
                      if (choice.description != null &&
                          choice.description!.isNotEmpty)
                        Text(
                          choice.description!,
                          maxLines: 2,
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
                if (choice.value == opt.currentValue)
                  Padding(
                    padding: const EdgeInsets.only(left: 8),
                    child: Icon(
                      PolyglotIcons.check,
                      size: 14,
                      color: colors.statusOk,
                    ),
                  ),
              ],
            ),
          ),
        if (hasSpeed) ...[
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 5, horizontal: 10),
            child: Divider(
              height: 1,
              thickness: 1,
              color: colors.borderSubtle.withValues(alpha: 0.45),
            ),
          ),
          _AnchoredMenuItem(
            onTap: () => Navigator.of(context).pop<String>('__toggle_fast__'),
            child: Row(
              children: [
                Container(
                  width: 22,
                  height: 22,
                  decoration: BoxDecoration(
                    color: colors.accentSecondary.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Center(
                    child: FastBoltGlyph(
                      color: colors.accentSecondary,
                      size: 12,
                    ),
                  ),
                ),
                const SizedBox(width: 9),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        l10n.composerFastModeTitle,
                        style: PolyglotTypography.uiLabel(
                          colors.textPrimary,
                          size: 12,
                          weight: FontWeight.w600,
                        ),
                      ),
                      Text(
                        l10n.composerFastModeSubtitle,
                        style: PolyglotTypography.uiLabel(
                          colors.textMuted,
                          size: 10.5,
                          weight: FontWeight.w400,
                        ),
                      ),
                    ],
                  ),
                ),
                _MiniToggleSwitch(
                  value: widget.isFastModeEnabled,
                  activeColor: colors.accentSecondary,
                ),
              ],
            ),
          ),
        ],
      ],
    );

    if (selected == null) return;
    if (selected == '__toggle_fast__') {
      widget.onToggleFastMode?.call(!widget.isFastModeEnabled);
    } else {
      onSelect(selected);
    }
  }

  /// Semantically split Approval Level vs. Workflow (`Plan`) popover, also
  /// cleanly folding Codex's separate `collaboration_mode` (`Plan`) inside!
  Future<void> _showModeMenu() async {
    final onSelect = widget.onSelectMode;
    final modes = widget.availableModes;
    if (onSelect == null) return;

    final renderBox = _modeKey.currentContext?.findRenderObject() as RenderBox?;
    if (renderBox == null) return;
    final colors = context.colors;
    final l10n = context.l10n;
    final bypassColor = context.isDark
        ? const Color(0xFFF59E0B)
        : const Color(0xFFD97706);

    final approvalModes = <ModeInfo>[];
    final workflowModes = <ModeInfo>[];
    var hasBypassMode = false;
    for (final mode in modes) {
      if (mode.id == SessionSnapshot.bypassPermissionsModeId) {
        hasBypassMode = true;
      }
      if (approvalModeKindForId(mode.id) == ApprovalModeKind.plan) {
        workflowModes.add(mode);
      } else {
        approvalModes.add(mode);
      }
    }
    if (!hasBypassMode) {
      approvalModes.add(
        ModeInfo(
          id: SessionSnapshot.bypassPermissionsModeId,
          name: l10n.settingsModeBypassPermissions,
          description: l10n.composerBypassPermissionsDesc,
        ),
      );
    }
    final hasSeparateCollabPlan =
        widget.collaborationModeConfigOption != null &&
        widget.onToggleCollaborationPlan != null;

    Widget buildModeRow(ModeInfo mode) {
      final isSelected = mode.id == widget.currentModeId;
      final kind = approvalModeKindForId(mode.id);
      final isBypass = kind == ApprovalModeKind.bypass;
      final displayName =
          mode.id == SessionSnapshot.bypassPermissionsModeId ||
              mode.name == SessionSnapshot.bypassPermissionsModeLabel
          ? l10n.settingsModeBypassPermissions
          : mode.name;
      final iconColor = isBypass
          ? bypassColor
          : (isSelected
                ? colors.accentPrimary
                : (kind == ApprovalModeKind.plan
                      ? colors.accentSecondary
                      : colors.textSecondary));
      return _AnchoredMenuItem(
        selected: isSelected,
        onTap: () => Navigator.of(context).pop<String>(mode.id),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 1.5),
              child: AnimatedApprovalModeIcon(
                kind: kind,
                color: iconColor,
                size: 15,
                glowActive: isSelected || isBypass,
                glowIntensity: isSelected ? 0.9 : 0.6,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    displayName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: PolyglotTypography.uiLabel(
                      isBypass && isSelected ? bypassColor : colors.textPrimary,
                      size: 12.5,
                      weight: isSelected ? FontWeight.w600 : FontWeight.w500,
                    ),
                  ),
                  if (mode.description != null && mode.description!.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 1),
                      child: Text(
                        mode.description!,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: PolyglotTypography.uiLabel(
                          colors.textMuted,
                          size: 10.5,
                          weight: FontWeight.w400,
                        ),
                      ),
                    ),
                ],
              ),
            ),
            if (isSelected)
              Padding(
                padding: const EdgeInsets.only(left: 8, top: 2),
                child: Icon(
                  PolyglotIcons.check,
                  size: 14,
                  color: colors.accentPrimary,
                ),
              ),
          ],
        ),
      );
    }

    final selected = await _showAnchoredMenu<String>(
      context: context,
      triggerBox: renderBox,
      preferAbove: !widget.heroMode,
      minWidth: 278,
      maxWidth: 340,
      children: [
        if (approvalModes.isNotEmpty) ...[
          _MenuSectionHeader(label: l10n.composerApprovalLevelHeading),
          for (final mode in approvalModes) buildModeRow(mode),
        ],
        if (approvalModes.isNotEmpty &&
            (workflowModes.isNotEmpty || hasSeparateCollabPlan))
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 10),
            child: Divider(
              height: 1,
              thickness: 1,
              color: colors.borderSubtle.withValues(alpha: 0.45),
            ),
          ),
        if (workflowModes.isNotEmpty) ...[
          _MenuSectionHeader(label: l10n.composerWorkflowHeading),
          for (final mode in workflowModes) buildModeRow(mode),
        ],
        if (hasSeparateCollabPlan) ...[
          if (workflowModes.isEmpty)
            _MenuSectionHeader(label: l10n.composerWorkflowHeading),
          _AnchoredMenuItem(
            selected: widget.isCollaborationPlanEnabled,
            onTap: () => Navigator.of(context).pop<String>('__toggle_plan__'),
            child: Row(
              children: [
                PlanRouteIcon(
                  color: widget.isCollaborationPlanEnabled
                      ? colors.accentPrimary
                      : colors.accentSecondary,
                  size: 15,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        l10n.composerPlanWorkflowTitle,
                        style: PolyglotTypography.uiLabel(
                          colors.textPrimary,
                          size: 12.5,
                          weight: FontWeight.w500,
                        ),
                      ),
                      Text(
                        l10n.composerPlanWorkflowSubtitle,
                        style: PolyglotTypography.uiLabel(
                          colors.textMuted,
                          size: 10.5,
                          weight: FontWeight.w400,
                        ),
                      ),
                    ],
                  ),
                ),
                _MiniToggleSwitch(
                  value: widget.isCollaborationPlanEnabled,
                  activeColor: colors.accentPrimary,
                ),
              ],
            ),
          ),
        ],
      ],
    );

    if (selected == null) return;
    if (selected == '__toggle_plan__') {
      widget.onToggleCollaborationPlan?.call(
        !widget.isCollaborationPlanEnabled,
      );
    } else {
      onSelect(selected);
    }
  }

  List<(String id, String name, String? description, bool current)>
  _verifiedActiveModelChoices() {
    final choices = _availableModelChoices();
    if (choices.isEmpty) return const [];
    final owned = liveModelChoicesBelongToProvider(
      agentId: widget.agentId,
      liveModelIds: choices.map((c) => c.$1),
      agentRegistry: widget.agentRegistry,
      remoteAgents: widget.remoteAgents,
    );
    return owned ? choices : const [];
  }

  List<(String id, String name, String? description, bool current)>
  _availableModelChoices() {
    final opt = widget.modelConfigOption;
    if (opt != null && opt.options.isNotEmpty) {
      return [
        for (final choice in opt.options)
          (
            choice.value,
            choice.name,
            choice.description,
            choice.value == opt.currentValue,
          ),
      ];
    }
    final legacy = widget.legacyModels;
    if (legacy != null && legacy.availableModels.isNotEmpty) {
      return [
        for (final model in legacy.availableModels)
          (
            model.modelId,
            model.name,
            model.description,
            model.modelId == legacy.currentModelId,
          ),
      ];
    }
    return const [];
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final isDark = context.isDark;
    final activeMode = _activeWorkflowMode;
    final shellMode = _shellMode;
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
              !_hasBlockingUpload);
    final activeRemoteNode = widget.heroMode && shellMode == null
        ? _activeRemoteNode
        : null;
    final isRemoteUplink = activeRemoteNode != null;
    final uplinkAccent = _deepSpaceAccent(context);
    final shellAccent = shellMode == ComposerShellMode.localOnly
        ? colors.accentSecondary
        : colors.accentPrimary;
    final surfaceColor = shellMode != null
        ? Color.alphaBlend(
            shellAccent.withValues(alpha: isDark ? 0.08 : 0.045),
            colors.bgElevated,
          )
        : isRemoteUplink
        ? Color.alphaBlend(
            uplinkAccent.withValues(alpha: isDark ? 0.095 : 0.048),
            colors.bgElevated,
          )
        : colors.bgElevated;
    final restingBorderColor = shellMode != null
        ? shellAccent.withValues(alpha: isDark ? 0.52 : 0.48)
        : isRemoteUplink
        ? uplinkAccent.withValues(alpha: isDark ? 0.56 : 0.48)
        : (widget.heroMode
              ? colors.borderStrong.withValues(alpha: 0.85)
              : colors.borderSubtle.withValues(alpha: 0.7));
    final focusBorderColor = shellMode != null
        ? shellAccent.withValues(alpha: isDark ? 0.75 : 0.72)
        : isRemoteUplink
        ? uplinkAccent.withValues(alpha: isDark ? 0.84 : 0.76)
        : colors.accentPrimary.withValues(alpha: isDark ? 0.48 : 0.45);
    final radius = BorderRadius.circular(widget.heroMode ? 16 : 14);

    final heroGlowAccent = isRemoteUplink ? uplinkAccent : colors.accentPrimary;
    final heroShadows = widget.heroMode
        ? (isDark
              ? [
                  BoxShadow(
                    color: heroGlowAccent.withValues(
                      alpha: isRemoteUplink ? 0.16 : 0.11,
                    ),
                    blurRadius: isRemoteUplink ? 38 : 34,
                  ),
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.42),
                    offset: const Offset(0, 14),
                    blurRadius: 32,
                    spreadRadius: -8,
                  ),
                ]
              : [
                  BoxShadow(
                    color: const Color(0xFF403324).withValues(alpha: 0.09),
                    offset: const Offset(0, 12),
                    blurRadius: 30,
                    spreadRadius: -6,
                  ),
                  BoxShadow(
                    color: heroGlowAccent.withValues(
                      alpha: isRemoteUplink ? 0.10 : 0.05,
                    ),
                    offset: const Offset(0, 2),
                    blurRadius: isRemoteUplink ? 16 : 10,
                  ),
                ])
        : const <BoxShadow>[];

    final hasThoughtLevel =
        widget.thoughtLevelConfigOption != null &&
        widget.thoughtLevelConfigOption!.options.isNotEmpty;
    final hasModes = widget.availableModes.isNotEmpty;

    final composerBox = Stack(
      fit: StackFit.passthrough,
      children: [
        Positioned.fill(
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: surfaceColor,
              borderRadius: radius,
              border: Border.all(
                color: restingBorderColor,
                width: widget.heroMode || shellMode != null ? 1.15 : 1.0,
              ),
              boxShadow: heroShadows,
            ),
          ),
        ),
        Positioned.fill(
          child: IgnorePointer(
            child: AnimatedOpacity(
              opacity: _focused ? 1.0 : 0.0,
              duration: PolyglotMotion.fast(context),
              curve: PolyglotMotion.easeOut,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius: radius,
                  border: Border.all(
                    color: focusBorderColor,
                    width: widget.heroMode || shellMode != null ? 1.3 : 1.1,
                  ),
                ),
              ),
            ),
          ),
        ),
        if (widget.heroMode)
          Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (shellMode != null ||
                  isRemoteUplink ||
                  _activeWorkflowMode != null ||
                  _attachments.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 15, 16, 0),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (shellMode != null)
                        _buildShellModePill(colors, shellMode),
                      if (shellMode == null && isRemoteUplink)
                        _buildRemoteUplinkPill(colors, activeRemoteNode),
                      if (_activeWorkflowMode != null)
                        _buildWorkflowModePill(colors, _activeWorkflowMode!),
                      if (_attachments.any(
                        (a) => a.kind != ComposerAttachmentKind.quote,
                      ))
                        ComposerAttachmentStrip(
                          attachments: _attachments
                              .where(
                                (a) => a.kind != ComposerAttachmentKind.quote,
                              )
                              .toList(growable: false),
                          onTapAttachment: _openAttachmentPreview,
                          onRetryUpload: _retryAttachmentUpload,
                          onRemove: _removeAttachment,
                          existingSessionIds: widget.existingSessionIds,
                        ),
                      if (_attachments.any(
                        (a) => a.kind == ComposerAttachmentKind.quote,
                      ))
                        ComposerQuoteCommentList(
                          quotes: _attachments
                              .where(
                                (a) => a.kind == ComposerAttachmentKind.quote,
                              )
                              .toList(growable: false),
                          autoFocusQuoteId: _latestAddedQuoteId,
                          onCommentChanged: _updateQuoteComment,
                          onTapQuote: _openAttachmentPreview,
                          onRemove: _removeAttachment,
                          onSubmit: _submitIfReady,
                          existingSessionIds: widget.existingSessionIds,
                        ),
                    ],
                  ),
                ),
              MouseRegion(
                cursor: _markdownPreviewMode
                    ? MouseCursor.defer
                    : SystemMouseCursors.text,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: _markdownPreviewMode
                      ? null
                      : () => widget.focusNode.requestFocus(),
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(
                      16,
                      (shellMode != null ||
                              isRemoteUplink ||
                              _activeWorkflowMode != null ||
                              _attachments.isNotEmpty)
                          ? 0
                          : 15,
                      16,
                      16,
                    ),
                    child: _markdownPreviewMode
                        ? _buildMarkdownDraftPreview(
                            colors,
                            minHeight: 54,
                            maxHeight: 180,
                          )
                        : _buildTextField(colors, minLines: 2, maxLines: 7),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                child: Row(
                  children: [
                    Expanded(
                      child: _buildResponsiveToolbar(
                        colors,
                        hasThoughtLevel: hasThoughtLevel,
                        hasModes: hasModes,
                        includeWorkspace: true,
                        includeContextMeter: false,
                      ),
                    ),
                    const SizedBox(width: 8),
                    _buildActionButton(colors, canSend: canSend),
                  ],
                ),
              ),
            ],
          )
        else
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 10, 10, 8),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (shellMode != null) _buildShellModePill(colors, shellMode),
                if (shellMode == null && isRemoteUplink)
                  _buildRemoteUplinkPill(colors, activeRemoteNode),
                if (_activeWorkflowMode != null)
                  _buildWorkflowModePill(colors, _activeWorkflowMode!),
                if (_attachments.any(
                  (a) => a.kind != ComposerAttachmentKind.quote,
                ))
                  ComposerAttachmentStrip(
                    attachments: _attachments
                        .where((a) => a.kind != ComposerAttachmentKind.quote)
                        .toList(growable: false),
                    onTapAttachment: _openAttachmentPreview,
                    onRetryUpload: _retryAttachmentUpload,
                    onRemove: _removeAttachment,
                    existingSessionIds: widget.existingSessionIds,
                  ),
                if (_attachments.any(
                  (a) => a.kind == ComposerAttachmentKind.quote,
                ))
                  ComposerQuoteCommentList(
                    quotes: _attachments
                        .where((a) => a.kind == ComposerAttachmentKind.quote)
                        .toList(growable: false),
                    autoFocusQuoteId: _latestAddedQuoteId,
                    onCommentChanged: _updateQuoteComment,
                    onTapQuote: _openAttachmentPreview,
                    onRemove: _removeAttachment,
                    onSubmit: _submitIfReady,
                    existingSessionIds: widget.existingSessionIds,
                  ),
                Row(
                  key: const ValueKey<String>('composer-docked-input-row'),
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Expanded(
                      child: MouseRegion(
                        cursor: _markdownPreviewMode
                            ? MouseCursor.defer
                            : SystemMouseCursors.text,
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: _markdownPreviewMode
                              ? null
                              : () => widget.focusNode.requestFocus(),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(vertical: 4),
                            child: _markdownPreviewMode
                                ? _buildMarkdownDraftPreview(
                                    colors,
                                    minHeight: 28,
                                    maxHeight: 160,
                                  )
                                : _buildTextField(
                                    colors,
                                    minLines: 1,
                                    maxLines: 6,
                                  ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    _buildActionButton(colors, canSend: canSend),
                  ],
                ),
                const SizedBox(height: 6),
                _buildResponsiveToolbar(
                  colors,
                  hasThoughtLevel: hasThoughtLevel,
                  hasModes: hasModes,
                  includeWorkspace: false,
                  includeContextMeter:
                      widget.showContextMeter &&
                      ((widget.contextEffectiveLimit ?? 0) > 0 ||
                          widget.contextSize > 0),
                ),
              ],
            ),
          ),
      ],
    );

    final trimmedInput = widget.controller.text.trimLeft();
    final hasWhitespaceAfterSlashCmd = RegExp(r'^/[a-zA-Z0-9_-]+\s')
        .hasMatch(trimmedInput);
    final showUnsupportedBanner =
        _unsupportedNotice != null &&
        widget.onSwitchProviderModel != null &&
        !_hasSlashPopover &&
        (hasWhitespaceAfterSlashCmd || _slashCatalog.isEmpty);

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (!widget.heroMode &&
            widget.activeGoal != null &&
            widget.activeGoal!.status != GoalStatus.idle &&
            widget.onControlGoal != null)
          ActiveGoalControlStrip(
            goal: widget.activeGoal!,
            onAction: widget.onControlGoal!,
          ),
        if (showUnsupportedBanner)
          UnsupportedCommandBanner(
            notice: _unsupportedNotice!,
            onSwitchProvider: () {
              final targetAgentId = _unsupportedNotice!.suggestedAgentId;
              setState(() => _unsupportedNotice = null);
              widget.onSwitchProviderModel?.call(targetAgentId, null);
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (!mounted) return;
                if (widget.agentId == targetAgentId) {
                  setState(_updateInlinePopovers);
                  _syncPopoverOverlay();
                }
              });
              widget.focusNode.requestFocus();
            },
          ),
        if (!widget.heroMode && widget.backgroundTasks.isNotEmpty)
          BackgroundTasksStrip(tasks: widget.backgroundTasks),
        if (!widget.heroMode &&
            (widget.steerPhase != SteerPhase.idle ||
                widget.steerBuffer.isNotEmpty))
          SteerBufferStrip(
            phase: widget.steerPhase,
            bufferedPrompts: widget.steerBuffer,
            onForceInterrupt: widget.onForceInterruptSteer,
          ),
        if (!widget.heroMode && widget.queuedPrompts.isNotEmpty)
          PromptQueueTray(
            items: widget.queuedPrompts,
            isPaused: widget.isQueuePaused,
            pauseReason: widget.queuePauseReason,
            isBlockedByPendingPrompt:
                widget.hasPendingPermission || widget.hasPendingQuestion,
            onEditItem: _editQueuedItem,
            onRemoveItem: (id) => widget.onRemoveQueuedPrompt?.call(id),
            onClearAll: () => widget.onClearQueuedPrompts?.call(),
            onPauseQueue: () => widget.onPauseQueue?.call(),
            onResumeQueue: () => widget.onResumeQueue?.call(),
          ),
        AnimatedSize(
          duration: PolyglotMotion.normal(context),
          curve: PolyglotMotion.easeOut,
          alignment: Alignment.bottomCenter,
          child: ((widget.pendingForkAnchor != null &&
                      widget.onForkSubmit != null) ||
                  (_broadcastMode && widget.onBroadcast != null))
              ? _buildBroadcastStrip(colors)
              : const SizedBox.shrink(),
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

  Widget _buildPopoverOverlay(BuildContext overlayContext) {
    if (!_hasAnyPopover) return const SizedBox.shrink();

    final mqSize = MediaQuery.sizeOf(overlayContext);
    final overlayBox =
        Overlay.maybeOf(overlayContext)?.context.findRenderObject()
            as RenderBox?;
    final screenSize = (overlayBox != null && overlayBox.hasSize)
        ? overlayBox.size
        : mqSize;

    if (_lastOverlayScreenSize != screenSize) {
      _lastOverlayScreenSize = screenSize;
      _scheduleOverlayReposition();
    }

    final composerRenderBox =
        _composerBoxKey.currentContext?.findRenderObject() as RenderBox?;
    if (composerRenderBox == null ||
        !composerRenderBox.hasSize ||
        !composerRenderBox.attached) {
      _scheduleOverlayReposition();
      return const SizedBox.shrink();
    }

    final targetTopLeft = composerRenderBox.localToGlobal(
      Offset.zero,
      ancestor: overlayBox,
    );
    final targetSize = composerRenderBox.size;

    const topMargin = 48.0;
    const bottomMargin = 12.0;
    const gap = 8.0;
    final spaceAbove = targetTopLeft.dy - topMargin - gap;
    final spaceBelow =
        screenSize.height -
        (targetTopLeft.dy + targetSize.height) -
        bottomMargin -
        gap;
    final openBelow =
        (widget.heroMode && spaceAbove < 180.0 && spaceBelow > spaceAbove) ||
        (spaceAbove < 140.0 && spaceBelow > spaceAbove);
    final availableHeight = openBelow ? spaceBelow : spaceAbove;
    final maxAllowedHeight = _hasSlashPopover ? 380.0 : 248.0;
    final maxHeight = availableHeight.clamp(140.0, maxAllowedHeight);

    final rightSpace = (screenSize.width - targetTopLeft.dx - 12.0).clamp(
      180.0,
      screenSize.width,
    );
    final maxAllowedWidth = _hasSlashPopover ? 560.0 : 540.0;
    final popoverWidth = math
        .min(targetSize.width, math.min(rightSpace, maxAllowedWidth))
        .clamp(180.0, maxAllowedWidth);

    final Widget popoverChild = _hasSlashPopover
        ? SlashCommandPopover(
            catalog: _slashCatalog,
            selectedIndex: _slashSelectedIndex,
            providerKind: widget.providerKind,
            providerName: widget.agentName,
            onSelect: _applySlashCommand,
            maxHeight: maxHeight,
            margin: EdgeInsets.zero,
            shadowBelow: openBelow,
          )
        : _hasShellCompletionPopover
        ? ShellCompletionPopover(
            items: _shellCompletion!.items,
            selectedIndex: _shellCompletionSelectedIndex,
            prefix: _shellCompletion!.prefix,
            onSelect: _applyShellCompletionItem,
            maxHeight: maxHeight,
            margin: EdgeInsets.zero,
            shadowBelow: openBelow,
          )
        : WorkspaceMentionPopover(
            query: _activeMentionQuery!,
            sessions: _mentionSessionMatches,
            items: _mentionMatches,
            selectedIndex: _mentionSelectedIndex,
            isLoading: _mentionScanning,
            onSelectSession: _applyMentionSession,
            onSelect: _applyMentionItem,
            maxHeight: maxHeight,
            margin: EdgeInsets.zero,
            shadowBelow: openBelow,
          );

    return Align(
      alignment: Alignment.topLeft,
      child: CompositedTransformFollower(
        link: _composerLayerLink,
        showWhenUnlinked: false,
        targetAnchor: openBelow ? Alignment.bottomLeft : Alignment.topLeft,
        followerAnchor: openBelow ? Alignment.topLeft : Alignment.bottomLeft,
        offset: Offset(0, openBelow ? gap : -gap),
        child: Material(
          color: Colors.transparent,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: popoverWidth,
              maxHeight: maxHeight,
            ),
            child: popoverChild,
          ),
        ),
      ),
    );
  }

  Widget _buildTextField(
    PolyglotColors colors, {
    required int minLines,
    required int maxLines,
  }) {
    final l10n = context.l10n;
    final shellMode = _shellMode;
    final isShell = shellMode != null;
    final shellAccent = shellMode == ComposerShellMode.localOnly
        ? colors.accentSecondary
        : colors.accentPrimary;
    final field = Focus(
      onKeyEvent: _handleKeyEvent,
      child: TextField(
        controller: widget.controller,
        focusNode: widget.focusNode,
        mouseCursor: SystemMouseCursors.text,
        minLines: minLines,
        maxLines: maxLines,
        keyboardType: TextInputType.multiline,
        textInputAction: TextInputAction.newline,
        style: isShell
            ? PolyglotTypography.mono(
                colors.textPrimary,
                size: widget.heroMode ? 13.5 : 12.5,
              )
            : PolyglotTypography.body(
                colors.textPrimary,
                size: widget.heroMode ? 15 : 13.5,
              ),
        decoration: InputDecoration(
          isDense: true,
          border: InputBorder.none,
          contentPadding: EdgeInsets.zero,
          hintText: isShell
              ? (shellMode == ComposerShellMode.localOnly
                    ? l10n.composerHintPrivateShell
                    : l10n.composerHintSharedShell)
              : (widget.hasPendingPermission
                    ? l10n.composerHintAwaitingPermission
                    : (widget.isBusy
                          ? _busyHintText(l10n)
                          : (_activeWorkflowMode != null
                                ? _activeWorkflowMode!.hintText
                                : (widget.heroMode
                                      ? (_activeRemoteNode != null
                                            ? l10n.composerHintRemoteHero(
                                                _activeRemoteNode!.name,
                                              )
                                            : l10n.composerHintHero)
                                      : l10n.composerHintDocked(
                                          widget.agentName,
                                        ))))),
          hintStyle: isShell
              ? PolyglotTypography.mono(
                  colors.textMuted,
                  size: widget.heroMode ? 13 : 12,
                )
              : PolyglotTypography.body(
                  widget.heroMode ? colors.textSecondary : colors.textMuted,
                  size: widget.heroMode ? 15 : 13.5,
                ),
        ),
      ),
    );
    return Row(
      key: const ValueKey<String>('composer-text-row'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (isShell)
          Padding(
            key: const ValueKey<String>('composer-shell-prompt-prefix'),
            padding: EdgeInsets.only(top: widget.heroMode ? 2 : 1.5, right: 8),
            child: Text(
              shellMode == ComposerShellMode.localOnly ? '!! \$' : '! \$',
              style: PolyglotTypography.mono(
                shellAccent,
                size: widget.heroMode ? 13.5 : 12.5,
                weight: FontWeight.w700,
              ),
            ),
          ),
        Expanded(
          key: const ValueKey<String>('composer-input-expanded'),
          child: field,
        ),
      ],
    );
  }

  Widget _buildFocusModeButton(PolyglotColors colors) {
    final l10n = context.l10n;
    final text = widget.controller.text;
    final isLongDraft = text.length >= 220 || '\n'.allMatches(text).length >= 3;
    final shortcut = Platform.isMacOS ? '⌘⇧E' : 'Ctrl+Shift+E';
    final tooltip = l10n.composerFocusModeExpandTooltip(shortcut);
    return Semantics(
      button: true,
      label: l10n.composerFocusModeLabel,
      child: _GhostInlineTrigger(
        onTap: _openFocusMode,
        tooltip: tooltip,
        restingBackground: _focusDialogOpen
            ? colors.bgAccentSubtle
            : (isLongDraft ? colors.bgHover.withValues(alpha: 0.72) : null),
        padding: const EdgeInsets.all(5),
        child: Icon(
          Icons.open_in_full_rounded,
          size: 13.5,
          color: _focusDialogOpen
              ? colors.accentPrimary
              : (isLongDraft ? colors.textPrimary : colors.textSecondary),
        ),
      ),
    );
  }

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
    final activeModels = _verifiedActiveModelChoices();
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

  Widget _buildBroadcastToggleButton(PolyglotColors colors) {
    final l10n = context.l10n;
    final isExpanded = _broadcastMode || widget.pendingForkAnchor != null;
    final activeCount = _broadcastSlots.length;
    return Semantics(
      button: true,
      label: l10n.composerBroadcastTitle,
      child: _GhostInlineTrigger(
        key: const ValueKey<String>('composer-broadcast-toggle'),
        onTap: _toggleBroadcastMode,
        tooltip: _broadcastMode
            ? l10n.composerBroadcastExitTooltip
            : l10n.composerBroadcastTooltip,
        restingBackground: isExpanded ? colors.bgAccentSubtle : null,
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 5),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            ForkBranchGlyph(
              size: 13,
              color: isExpanded ? colors.accentPrimary : colors.textSecondary,
            ),
            if (isExpanded && activeCount > 0) ...[
              const SizedBox(width: 4),
              Text(
                '$activeCount',
                style: PolyglotTypography.monoBadge(
                  colors.accentPrimary,
                  size: 10.5,
                  weight: FontWeight.w600,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildBroadcastStrip(PolyglotColors colors) {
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

  Widget _buildMarkdownPreviewToggle(PolyglotColors colors) {
    final l10n = context.l10n;
    return Tooltip(
      message: _markdownPreviewMode
          ? l10n.composerReturnToEditorTooltip
          : l10n.composerPreviewMarkdownTooltip,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () {
            setState(() => _markdownPreviewMode = !_markdownPreviewMode);
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (!mounted) return;
              if (_markdownPreviewMode) {
                _previewFocusNode.requestFocus();
              } else {
                widget.focusNode.requestFocus();
              }
            });
          },
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
            decoration: BoxDecoration(
              color: _markdownPreviewMode
                  ? colors.bgAccentSubtle
                  : colors.bgHover.withValues(alpha: 0.7),
              borderRadius: BorderRadius.circular(6),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  _markdownPreviewMode
                      ? PolyglotIcons.edit
                      : PolyglotIcons.read,
                  size: 12,
                  color: _markdownPreviewMode
                      ? colors.accentPrimary
                      : colors.textSecondary,
                ),
                const SizedBox(width: 4),
                Text(
                  _markdownPreviewMode
                      ? l10n.composerWriteTab
                      : l10n.composerPreviewTab,
                  style: PolyglotTypography.uiLabel(
                    _markdownPreviewMode
                        ? colors.accentPrimary
                        : colors.textSecondary,
                    size: 11,
                    weight: FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildMarkdownDraftPreview(
    PolyglotColors colors, {
    required double minHeight,
    required double maxHeight,
  }) => Focus(
    focusNode: _previewFocusNode,
    onKeyEvent: _handlePreviewKeyEvent,
    child: GestureDetector(
      behavior: HitTestBehavior.translucent,
      onTap: _previewFocusNode.requestFocus,
      child: ConstrainedBox(
        constraints: BoxConstraints(minHeight: minHeight, maxHeight: maxHeight),
        child: SingleChildScrollView(
          child: widget.controller.text.trim().isEmpty
              ? Text(
                  context.l10n.composerNothingToPreview,
                  style: PolyglotTypography.body(colors.textMuted, size: 13.5),
                )
              : PolyglotMarkdownView(
                  data: widget.controller.text,
                  workspacePath: widget.workspacePath,
                  selectable: false,
                ),
        ),
      ),
    ),
  );

  Widget _buildRemoteUplinkPill(PolyglotColors colors, HubNodeInfo node) {
    final l10n = context.l10n;
    final accent = _deepSpaceAccent(context);
    final badgeBg = accent.withValues(alpha: context.isDark ? 0.16 : 0.11);
    return Padding(
      padding: const EdgeInsets.only(bottom: 7),
      child: Row(
        children: [
          Flexible(
            child: Tooltip(
              message: l10n.composerTargetDeviceTooltip,
              child: MouseRegion(
                cursor: SystemMouseCursors.click,
                child: GestureDetector(
                  key: const ValueKey<String>('composer-remote-uplink-pill'),
                  behavior: HitTestBehavior.opaque,
                  onTap: _showWorkspaceMenu,
                  child: Container(
                    padding: const EdgeInsets.fromLTRB(8, 3.5, 8, 3.5),
                    decoration: BoxDecoration(
                      color: badgeBg,
                      borderRadius: BorderRadius.circular(7),
                      border: Border.all(color: accent.withValues(alpha: 0.36)),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.satellite_alt_rounded,
                          size: 12.5,
                          color: accent,
                        ),
                        const SizedBox(width: 5.5),
                        Text(
                          l10n.composerRemoteUplinkPill(node.name),
                          style: PolyglotTypography.mono(
                            accent,
                            size: 11,
                            weight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(width: 6),
                        Flexible(
                          child: Text(
                            l10n.composerRemoteUplinkSubtitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: PolyglotTypography.uiLabel(
                              colors.textSecondary,
                              size: 11,
                              weight: FontWeight.w400,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(width: 6),
          Tooltip(
            message: l10n.composerExitRemoteTooltip,
            child: MouseRegion(
              cursor: SystemMouseCursors.click,
              child: GestureDetector(
                key: const ValueKey<String>('composer-remote-uplink-exit'),
                behavior: HitTestBehavior.opaque,
                onTap: () {
                  widget.onSelectRemoteTarget?.call(null);
                  widget.focusNode.requestFocus();
                },
                child: Padding(
                  padding: const EdgeInsets.all(3),
                  child: Icon(
                    PolyglotIcons.close,
                    size: 12.5,
                    color: colors.textMuted,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildShellModePill(PolyglotColors colors, ComposerShellMode mode) {
    final l10n = context.l10n;
    final isLocalOnly = mode == ComposerShellMode.localOnly;
    final remoteLabel = widget.remoteShellTargetLabel?.trim();
    final isRemoteShell = remoteLabel != null && remoteLabel.isNotEmpty;
    final accent = isRemoteShell
        ? _deepSpaceAccent(context)
        : (isLocalOnly ? colors.accentSecondary : colors.accentPrimary);
    final badgeBg = accent.withValues(alpha: context.isDark ? 0.16 : 0.12);
    final label = isLocalOnly
        ? l10n.composerLocalShellPill
        : l10n.composerSharedShellPill;
    final subtitle = isRemoteShell
        ? '$remoteLabel · ${isLocalOnly ? l10n.composerLocalShellSubtitle : l10n.composerSharedShellSubtitle}'
        : (isLocalOnly
              ? l10n.composerLocalShellSubtitle
              : l10n.composerSharedShellSubtitle);
    return Padding(
      padding: const EdgeInsets.only(bottom: 7),
      child: Row(
        children: [
          Flexible(
            child: Tooltip(
              message: isLocalOnly
                  ? l10n.composerSwitchToSharedShellTooltip
                  : l10n.composerSwitchToLocalShellTooltip,
              child: MouseRegion(
                cursor: SystemMouseCursors.click,
                child: GestureDetector(
                  key: const ValueKey<String>('composer-shell-mode-pill'),
                  behavior: HitTestBehavior.opaque,
                  onTap: () {
                    setState(() {
                      _shellMode = isLocalOnly
                          ? ComposerShellMode.agentAware
                          : ComposerShellMode.localOnly;
                    });
                    widget.focusNode.requestFocus();
                  },
                  child: Container(
                    padding: const EdgeInsets.fromLTRB(8, 3.5, 8, 3.5),
                    decoration: BoxDecoration(
                      color: badgeBg,
                      borderRadius: BorderRadius.circular(7),
                      border: Border.all(color: accent.withValues(alpha: 0.35)),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          isRemoteShell
                              ? Icons.satellite_alt_rounded
                              : (isLocalOnly
                                    ? Icons.visibility_off_outlined
                                    : Icons.terminal_rounded),
                          size: 13,
                          color: accent,
                        ),
                        const SizedBox(width: 5),
                        Text(
                          label,
                          style: PolyglotTypography.mono(
                            accent,
                            size: 11,
                            weight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(width: 6),
                        Flexible(
                          child: Text(
                            subtitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: PolyglotTypography.uiLabel(
                              colors.textSecondary,
                              size: 11,
                              weight: FontWeight.w400,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(width: 6),
          Tooltip(
            message: l10n.composerExitShellTooltip,
            child: MouseRegion(
              cursor: SystemMouseCursors.click,
              child: GestureDetector(
                key: const ValueKey<String>('composer-shell-mode-exit'),
                behavior: HitTestBehavior.opaque,
                onTap: () {
                  setState(() {
                    _resetHistoryBrowsing();
                    _exitShellMode();
                  });
                  _syncPopoverOverlay();
                  widget.focusNode.requestFocus();
                },
                child: Padding(
                  padding: const EdgeInsets.all(3),
                  child: Icon(
                    PolyglotIcons.close,
                    size: 12.5,
                    color: colors.textMuted,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildWorkflowModePill(
    PolyglotColors colors,
    ComposerWorkflowMode mode,
  ) {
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
      child: Align(
        alignment: Alignment.centerLeft,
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
              const SizedBox(width: 6),
              Tooltip(
                message: context.l10n.composerExitModeTooltip(mode.label),
                child: MouseRegion(
                  cursor: SystemMouseCursors.click,
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () {
                      setState(() => _activeWorkflowMode = null);
                      widget.focusNode.requestFocus();
                    },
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
          ),
        ),
      ),
    );
  }

  String _busyHintText(AppLocalizations l10n) {
    if (widget.onQueuePrompt == null && widget.onInstantSend == null) {
      return l10n.composerHintResponding;
    }
    final modEnter = Platform.isMacOS ? '⌘Enter' : 'Ctrl+Enter';
    final steerWord = widget.supportsNativeSteer
        ? l10n.composerSteerActionWord
        : l10n.composerInterruptActionWord;
    if (widget.busySubmitBehavior ==
        BusySubmitBehavior.enterSteersCtrlEnterQueues) {
      return l10n.composerBusyHintSteer(steerWord, modEnter);
    }
    return l10n.composerBusyHintQueue(modEnter, steerWord);
  }

  /// Quiet borderless `+` attach button (images, `@` files, folders).
  /// Remains enabled while busy so queued prompts can carry full context.
  Widget _buildAttachPlusButton(PolyglotColors colors) => _GhostInlineTrigger(
    key: _attachKey,
    onTap: _showAttachMenu,
    tooltip: context.l10n.composerAttachTooltip,
    restingBackground: colors.bgHover.withValues(alpha: 0.65),
    padding: const EdgeInsets.all(5),
    child: Icon(
      PolyglotIcons.newSession,
      size: 14,
      color: colors.textSecondary,
    ),
  );

  /// Single-line responsive composer toolbar that smoothly truncates chip
  /// labels as horizontal space narrows, then collapses secondary controls to
  /// icon-only (preserving full tooltips and click menus) without wrapping.
  Widget _buildResponsiveToolbar(
    PolyglotColors colors, {
    required bool hasThoughtLevel,
    required bool hasModes,
    required bool includeWorkspace,
    required bool includeContextMeter,
  }) => LayoutBuilder(
    builder: (context, constraints) {
      final w = constraints.maxWidth;
      final showMdPreview =
          _markdownPreviewMode ||
          MarkdownInputActions.containsMarkdownSyntax(widget.controller.text);
      final mdBump = showMdPreview ? 28.0 : 0.0;

      final showDots = includeWorkspace ? w >= 540 + mdBump : w >= 440 + mdBump;
      final showEffortLabel = includeWorkspace
          ? w >= 540 + mdBump
          : w >= 440 + mdBump;
      final showModeLabel = includeWorkspace
          ? w >= 380 + mdBump
          : w >= 320 + mdBump;
      final showWorkspaceLabel = includeWorkspace && w >= 380 + mdBump;
      final showContextLabel = includeContextMeter && w >= 380 + mdBump;
      final showModelLabel = includeWorkspace
          ? w >= 260 + mdBump
          : w >= 240 + mdBump;
      final compactPadding = !showDots;

      final gap = compactPadding ? 3.0 : 4.0;
      final children = <Widget>[
        Padding(
          padding: EdgeInsets.only(right: compactPadding ? 4 : 6),
          child: _buildAttachPlusButton(colors),
        ),
        if (showModelLabel)
          Flexible(
            flex: 4,
            child: _buildUnifiedModelControl(
              colors,
              showLabel: true,
              compact: compactPadding,
            ),
          )
        else
          _buildUnifiedModelControl(colors, showLabel: false, compact: true),
        if (hasThoughtLevel) ...[
          SizedBox(width: gap),
          if (showDots) ...[
            _MicroDot(color: colors.textMuted),
            SizedBox(width: gap),
          ],
          if (showEffortLabel)
            Flexible(
              flex: 2,
              child: _buildInlineEffortControl(
                colors,
                showLabel: true,
                compact: compactPadding,
              ),
            )
          else
            _buildInlineEffortControl(colors, showLabel: false, compact: true),
        ],
        if (hasModes) ...[
          SizedBox(width: gap),
          if (showDots) ...[
            _MicroDot(color: colors.textMuted),
            SizedBox(width: gap),
          ],
          if (showModeLabel)
            Flexible(
              flex: 4,
              child: _buildInlineModeControl(
                colors,
                showLabel: true,
                compact: compactPadding,
              ),
            )
          else
            _buildInlineModeControl(colors, showLabel: false, compact: true),
        ],
        if (showMdPreview) ...[
          SizedBox(width: gap),
          _buildMarkdownPreviewToggle(colors),
        ],
        SizedBox(width: gap),
        _buildFocusModeButton(colors),
        if (widget.onBroadcast != null &&
            _availableBroadcastProviders().isNotEmpty) ...[
          SizedBox(width: gap),
          _buildBroadcastToggleButton(colors),
        ],
        if (includeWorkspace) ...[
          SizedBox(width: gap),
          if (showWorkspaceLabel)
            Flexible(
              flex: 4,
              child: _buildHeroWorkspaceChip(
                colors,
                showLabel: true,
                compact: compactPadding,
                maxTextWidth: w >= 620 ? 200 : 145,
              ),
            )
          else
            _buildHeroWorkspaceChip(colors, showLabel: false, compact: true),
        ],
        if (includeContextMeter) ...[
          SizedBox(width: gap),
          _buildContextRingMeter(colors, showLabel: showContextLabel),
        ],
      ];

      if (w < 210) {
        return SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.center,
            children: children,
          ),
        );
      }
      return Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: children,
      );
    },
  );

  /// Unified `[ProviderIcon 6px ModelName 4px ⌄]` control — provider icon lives
  /// INSIDE the button with symmetric padding so spacing & Gestalt grouping are exact.
  Widget _buildUnifiedModelControl(
    PolyglotColors colors, {
    bool showLabel = true,
    bool compact = false,
  }) {
    final verifiedModels = _verifiedActiveModelChoices();
    final canOpen =
        (widget.remoteAgents.isNotEmpty &&
            widget.onSwitchProviderModel != null) ||
        (widget.agentRegistry != null &&
            widget.onSwitchProviderModel != null) ||
        (widget.onSelectModel != null && verifiedModels.isNotEmpty);
    final rawChoices = _availableModelChoices();
    final liveRejectedAsStale = rawChoices.isNotEmpty && verifiedModels.isEmpty;
    final display = (!liveRejectedAsStale &&
            widget.modelLabel != null &&
            widget.modelLabel!.isNotEmpty)
        ? widget.modelLabel!
        : (!liveRejectedAsStale
              ? (widget.modelConfigOption?.currentLabel ?? widget.agentName)
              : widget.agentName);
    return _GhostInlineTrigger(
      key: _modelKey,
      onTap: canOpen ? _showModelMenu : null,
      tooltip: widget.isBusy
          ? context.l10n.composerModelBusyTooltip(widget.agentName, display)
          : '${widget.agentName} · $display',
      padding: showLabel
          ? EdgeInsets.symmetric(horizontal: compact ? 6 : 8, vertical: 4)
          : const EdgeInsets.all(5),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          ProviderIcon(kind: widget.providerKind, size: 13, branded: true),
          if (showLabel) ...[
            const SizedBox(width: 6),
            Flexible(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 185),
                child: Text(
                  display,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: PolyglotTypography.uiLabel(
                    colors.textPrimary,
                    size: 11.5,
                    weight: FontWeight.w500,
                  ),
                ),
              ),
            ),
            if (canOpen) ...[
              const SizedBox(width: 4),
              Icon(
                PolyglotIcons.chevronDown,
                size: 13.5,
                color: colors.textMuted,
              ),
            ],
          ],
        ],
      ),
    );
  }

  /// Borderless animated Moon-Phase reasoning effort trigger + bare vector
  /// `FastBoltGlyph` ONLY when Codex Fast mode is enabled (zero emoji!).
  Widget _buildInlineEffortControl(
    PolyglotColors colors, {
    bool showLabel = true,
    bool compact = false,
  }) {
    final opt = widget.thoughtLevelConfigOption!;
    final interactive = widget.onSelectThoughtLevel != null;
    final phase = lunarPhaseForOption(opt.options, opt.currentValue);
    return _GhostInlineTrigger(
      key: _thoughtKey,
      onTap: interactive ? _showThoughtLevelMenu : null,
      tooltip: widget.isFastModeEnabled
          ? context.l10n.composerEffortFastTooltip(opt.name, opt.currentLabel)
          : '${opt.name}: ${opt.currentLabel}',
      padding: showLabel
          ? EdgeInsets.symmetric(horizontal: compact ? 5 : 7, vertical: 4)
          : const EdgeInsets.all(5),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          LunarPhaseIcon(phase: phase, size: 13.5, glowActive: phase > 0.02),
          if (showLabel) ...[
            const SizedBox(width: 5.5),
            Flexible(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 120),
                child: Text(
                  opt.currentLabel,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: PolyglotTypography.uiLabel(
                    colors.textSecondary,
                    size: 11.5,
                  ),
                ),
              ),
            ),
          ],
          if (widget.isFastModeEnabled) ...[
            SizedBox(width: showLabel ? 4 : 2),
            FastBoltGlyph(color: colors.accentSecondary, size: 11.5),
          ],
          if (showLabel && interactive) ...[
            const SizedBox(width: 3),
            Icon(
              PolyglotIcons.chevronDown,
              size: 13.5,
              color: colors.textMuted,
            ),
          ],
        ],
      ),
    );
  }

  /// Borderless animated Approval Level / Plan Workflow trigger.
  Widget _buildInlineModeControl(
    PolyglotColors colors, {
    bool showLabel = true,
    bool compact = false,
  }) {
    final l10n = context.l10n;
    final interactive = widget.onSelectMode != null;
    String? matchedModeName;
    if (widget.currentModeId == SessionSnapshot.bypassPermissionsModeId) {
      matchedModeName = l10n.settingsModeBypassPermissions;
    } else {
      for (final m in widget.availableModes) {
        if (m.id == widget.currentModeId) {
          matchedModeName = m.name;
          break;
        }
      }
    }
    final rawLabel =
        widget.modeLabel ??
        matchedModeName ??
        widget.currentModeId ??
        l10n.commonDefault;
    final label =
        widget.currentModeId == SessionSnapshot.bypassPermissionsModeId ||
            rawLabel == SessionSnapshot.bypassPermissionsModeLabel
        ? l10n.settingsModeBypassPermissions
        : rawLabel;
    final kind = approvalModeKindForId(widget.currentModeId);
    final isPlan =
        kind == ApprovalModeKind.plan || widget.isCollaborationPlanEnabled;
    final isBypass = !isPlan && kind == ApprovalModeKind.bypass;
    final isElevated =
        !isPlan &&
        !isBypass &&
        (kind == ApprovalModeKind.auto || kind == ApprovalModeKind.acceptEdits);

    final bypassColor = context.isDark
        ? const Color(0xFFF59E0B)
        : const Color(0xFFD97706);
    final fg = isPlan
        ? colors.accentPrimary
        : (isBypass
              ? bypassColor
              : (isElevated ? colors.statusOk : colors.textSecondary));
    final iconColor = isPlan
        ? colors.accentPrimary
        : (isBypass
              ? bypassColor
              : (isElevated ? colors.statusOk : colors.textMuted));

    return _GhostInlineTrigger(
      key: _modeKey,
      onTap: interactive ? _showModeMenu : null,
      tooltip: isPlan
          ? l10n.composerWorkflowPlanTooltip(label)
          : l10n.composerApprovalLevelTooltip(label),
      padding: showLabel
          ? EdgeInsets.symmetric(horizontal: compact ? 5 : 7, vertical: 4)
          : const EdgeInsets.all(5),
      restingBackground: isPlan
          ? colors.bgAccentSubtle
          : (isBypass
                ? bypassColor.withValues(alpha: context.isDark ? 0.16 : 0.12)
                : (isElevated
                      ? colors.statusOkSubtle.withValues(alpha: 0.75)
                      : null)),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          AnimatedApprovalModeIcon(
            kind: isPlan ? ApprovalModeKind.plan : kind,
            color: iconColor,
            size: 13.5,
            glowActive: true,
            glowIntensity: isPlan || isBypass
                ? 1.0
                : (isElevated ? 0.92 : 0.65),
          ),
          if (showLabel) ...[
            const SizedBox(width: 5),
            Flexible(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 165),
                child: Text(
                  widget.isCollaborationPlanEnabled
                      ? l10n.composerModeWithPlan(label)
                      : label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: PolyglotTypography.uiLabel(
                    fg,
                    size: 11.5,
                    weight: isPlan || isBypass
                        ? FontWeight.w600
                        : FontWeight.w500,
                  ),
                ),
              ),
            ),
            if (interactive) ...[
              const SizedBox(width: 3),
              Icon(
                PolyglotIcons.chevronDown,
                size: 13.5,
                color: isPlan
                    ? colors.accentPrimary
                    : (isBypass ? bypassColor : colors.textMuted),
              ),
            ],
          ],
        ],
      ),
    );
  }

  Widget _buildContextRingMeter(
    PolyglotColors colors, {
    bool showLabel = true,
  }) {
    final denom =
        (widget.contextEffectiveLimit != null &&
            widget.contextEffectiveLimit! > 0)
        ? widget.contextEffectiveLimit!
        : widget.contextSize;
    final pendingRefresh = widget.contextUsagePendingRefresh;
    final fraction = (denom > 0 && !pendingRefresh)
        ? (widget.contextUsed / denom).clamp(0.0, 1.0)
        : 0.0;
    final pct = pendingRefresh
        ? '--'
        : (fraction * 100).toStringAsFixed(fraction < 0.1 ? 1 : 0);
    final usedText = pendingRefresh
        ? '--'
        : _formatTokenCount(widget.contextUsed);
    final totalText = _formatTokenCount(denom);
    final child = Padding(
      padding: showLabel
          ? const EdgeInsets.symmetric(horizontal: 5, vertical: 3)
          : const EdgeInsets.all(5),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          OrbitalContextRing(fraction: fraction, size: 13.5),
          if (showLabel) ...[
            const SizedBox(width: 6),
            Text(
              usedText,
              style: PolyglotTypography.monoBadge(
                colors.textMuted,
                size: 10.5,
                weight: FontWeight.w400,
              ),
            ),
          ],
        ],
      ),
    );
    final l10n = context.l10n;
    final hasBudget =
        widget.contextEffectiveLimit != null &&
        widget.contextEffectiveLimit! > 0 &&
        (widget.contextSize <= 0 ||
            widget.contextEffectiveLimit! < widget.contextSize);
    final tooltipLines = <String>[
      if (pendingRefresh) l10n.statusBarCompactedPendingRefresh,
      if (hasBudget)
        pendingRefresh
            ? l10n.statusBarTooltipBudgetPending(totalText)
            : l10n.statusBarTooltipBudget(usedText, totalText, pct)
      else if (pendingRefresh && widget.contextSize > 0)
        l10n.statusBarTooltipCapacityPending(
          _formatTokenCount(widget.contextSize),
        )
      else if (!pendingRefresh)
        widget.onOpenUsage != null
            ? l10n.composerContextTooltipClickable(usedText, totalText, pct)
            : l10n.composerContextTooltip(usedText, totalText, pct),
      if (hasBudget && widget.contextSize > 0)
        pendingRefresh
            ? l10n.statusBarTooltipCapacityPending(
                _formatTokenCount(widget.contextSize),
              )
            : l10n.statusBarTooltipCapacity(
                usedText,
                _formatTokenCount(widget.contextSize),
                ((widget.contextUsed / widget.contextSize).clamp(0.0, 1.0) *
                        100)
                    .toStringAsFixed(1),
              ),
      if ((hasBudget || pendingRefresh) && widget.onOpenUsage != null)
        l10n.statusBarTooltipOpenUsage,
    ];
    return _GhostInlineTrigger(
      onTap: widget.onOpenUsage,
      tooltip: tooltipLines.join('\n'),
      padding: EdgeInsets.zero,
      child: child,
    );
  }

  Widget _buildHeroWorkspaceChip(
    PolyglotColors colors, {
    bool showLabel = true,
    bool compact = false,
    double maxTextWidth = 145,
  }) {
    final l10n = context.l10n;
    final ws = widget.workspacePath;
    final hasFolder = ws != null && ws.isNotEmpty;
    final remoteNode = widget.heroMode ? _activeRemoteNode : null;
    final isRemote = remoteNode != null;
    final uplinkAccent = _deepSpaceAccent(context);
    final interactive =
        widget.onSelectWorkspace != null || widget.onSelectRemoteTarget != null;
    final label = hasFolder
        ? DesktopWindow.crossOsBasename(ws)
        : l10n.composerNoFolder;

    return _GhostInlineTrigger(
      key: _workspaceKey,
      onTap: interactive ? _showWorkspaceMenu : null,
      tooltip: isRemote
          ? (hasFolder
                ? '${remoteNode.name} · $ws'
                : '${remoteNode.name} · ${l10n.composerNoFolder}')
          : (hasFolder ? ws : l10n.composerNoFolderAttachedTooltip),
      padding: showLabel
          ? EdgeInsets.symmetric(horizontal: compact ? 6 : 8, vertical: 5)
          : const EdgeInsets.all(5),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            hasFolder ? PolyglotIcons.folder : PolyglotIcons.folderOff,
            size: 13.5,
            color: isRemote
                ? uplinkAccent
                : (hasFolder ? colors.textSecondary : colors.textMuted),
          ),
          if (showLabel) ...[
            const SizedBox(width: 5.5),
            Flexible(
              child: ConstrainedBox(
                constraints: BoxConstraints(maxWidth: maxTextWidth),
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: PolyglotTypography.uiLabel(
                    hasFolder ? colors.textSecondary : colors.textMuted,
                    size: 11.5,
                    weight: FontWeight.w500,
                  ),
                ),
              ),
            ),
            if (interactive) ...[
              const SizedBox(width: 3),
              Icon(
                PolyglotIcons.chevronDown,
                size: 13.5,
                color: colors.textMuted,
              ),
            ],
          ],
        ],
      ),
    );
  }

  Widget _buildActionButton(PolyglotColors colors, {required bool canSend}) {
    final l10n = context.l10n;
    final shellMode = _shellMode;
    if (shellMode != null) {
      final accent = shellMode == ComposerShellMode.localOnly
          ? colors.accentSecondary
          : colors.accentPrimary;
      final onAccent = shellMode == ComposerShellMode.localOnly
          ? (context.isDark ? colors.bgCanvas : Colors.white)
          : colors.accentOnPrimary;
      final tip = shellMode == ComposerShellMode.localOnly
          ? l10n.composerRunLocalShellTooltip
          : l10n.composerRunSharedShellTooltip;
      return Tooltip(
        message: tip,
        child: MouseRegion(
          cursor: canSend ? SystemMouseCursors.click : SystemMouseCursors.basic,
          child: GestureDetector(
            key: const ValueKey<String>('composer-shell-run-button'),
            behavior: HitTestBehavior.opaque,
            onTap: canSend ? _submitShellCommand : null,
            child: Container(
              width: 32,
              height: 32,
              decoration: BoxDecoration(
                color: canSend ? accent : colors.bgHover,
                borderRadius: BorderRadius.circular(9),
              ),
              child: Center(
                child: Icon(
                  Icons.play_arrow_rounded,
                  size: 18,
                  color: canSend ? onAccent : colors.textMuted,
                ),
              ),
            ),
          ),
        ),
      );
    }

    if (widget.isBusy) {
      final hasQueueOrSteer =
          _hasDraft &&
          (widget.onQueuePrompt != null || widget.onInstantSend != null);
      if (hasQueueOrSteer) {
        final modEnter = Platform.isMacOS ? '⌘Enter' : 'Ctrl+Enter';
        final steerOnEnter =
            widget.busySubmitBehavior ==
            BusySubmitBehavior.enterSteersCtrlEnterQueues;
        final steerShortcut = steerOnEnter ? 'Enter' : modEnter;
        final queueShortcut = steerOnEnter ? modEnter : 'Enter';
        final steerLabel = widget.supportsNativeSteer
            ? l10n.composerSteerButton
            : l10n.composerSendNowButton;
        final steerTooltip = widget.supportsNativeSteer
            ? l10n.composerSteerTooltip(steerShortcut)
            : l10n.composerInterruptSendTooltip(steerShortcut);
        final queueTooltip = l10n.composerQueueTooltip(queueShortcut);

        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (widget.onQueuePrompt != null)
              Tooltip(
                message: queueTooltip,
                child: MouseRegion(
                  cursor: SystemMouseCursors.click,
                  child: GestureDetector(
                    key: const ValueKey<String>('composer-queue-button'),
                    behavior: HitTestBehavior.opaque,
                    onTap: _queueCurrentDraft,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 9,
                        vertical: 6,
                      ),
                      decoration: BoxDecoration(
                        color: steerOnEnter
                            ? colors.bgHover
                            : colors.accentPrimary,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.queue_play_next_rounded,
                            size: 12.5,
                            color: steerOnEnter
                                ? colors.textPrimary
                                : colors.accentOnPrimary,
                          ),
                          const SizedBox(width: 4),
                          Text(
                            l10n.composerQueueButton,
                            style: PolyglotTypography.uiLabel(
                              steerOnEnter
                                  ? colors.textPrimary
                                  : colors.accentOnPrimary,
                              size: 11.5,
                              weight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            if (widget.onQueuePrompt != null && widget.onInstantSend != null)
              const SizedBox(width: 5),
            if (widget.onInstantSend != null)
              Tooltip(
                message: steerTooltip,
                child: MouseRegion(
                  cursor: SystemMouseCursors.click,
                  child: GestureDetector(
                    key: const ValueKey<String>('composer-instant-send-button'),
                    behavior: HitTestBehavior.opaque,
                    onTap: _instantSendCurrentDraft,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 6,
                      ),
                      decoration: BoxDecoration(
                        color: steerOnEnter
                            ? colors.accentPrimary
                            : colors.bgAccentSubtle,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.keyboard_return_rounded,
                            color: steerOnEnter
                                ? colors.accentOnPrimary
                                : colors.accentPrimary,
                            size: 13,
                          ),
                          const SizedBox(width: 4),
                          Text(
                            steerLabel,
                            style: PolyglotTypography.uiLabel(
                              steerOnEnter
                                  ? colors.accentOnPrimary
                                  : colors.accentPrimary,
                              size: 11.5,
                              weight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            const SizedBox(width: 5),
            Tooltip(
              message: l10n.composerStopTurnTooltip,
              child: MouseRegion(
                cursor: SystemMouseCursors.click,
                child: GestureDetector(
                  key: const ValueKey<String>('composer-stop-button'),
                  behavior: HitTestBehavior.opaque,
                  onTap: widget.onStop,
                  child: Container(
                    padding: const EdgeInsets.all(7),
                    decoration: BoxDecoration(
                      color: colors.bgHover,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Icon(
                      PolyglotIcons.stop,
                      size: 13,
                      color: colors.statusDanger,
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      }

      return MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          key: const ValueKey<String>('composer-stop-button'),
          onTap: widget.onStop,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: colors.bgHover,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(PolyglotIcons.stop, size: 13, color: colors.statusDanger),
                const SizedBox(width: 5),
                Text(
                  l10n.commonStop,
                  style: PolyglotTypography.uiLabel(
                    colors.textPrimary,
                    size: 12,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    final radius = BorderRadius.circular(9);
    final isRemoteUplink = widget.heroMode && _activeRemoteNode != null;
    final sendAccent = isRemoteUplink
        ? _deepSpaceAccent(context)
        : colors.accentPrimary;
    final onSendAccent = isRemoteUplink
        ? (context.isDark ? colors.bgCanvas : Colors.white)
        : colors.accentOnPrimary;
    final isForkSend =
        widget.pendingForkAnchor != null &&
        widget.onForkSubmit != null &&
        _broadcastSlots.isNotEmpty;
    final isBroadcastSend =
        !isForkSend &&
        _broadcastMode &&
        widget.onBroadcast != null &&
        _broadcastSlots.isNotEmpty;
    final isBranchDispatchSend = isForkSend || isBroadcastSend;
    final sendButton = MouseRegion(
      cursor: canSend ? SystemMouseCursors.click : SystemMouseCursors.basic,
      child: GestureDetector(
        key: const ValueKey<String>('composer-send-button'),
        onTap: canSend ? _submitIfReady : null,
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
                    color: sendAccent,
                    borderRadius: radius,
                  ),
                ),
              ),
            ),
            Padding(
              padding: isBranchDispatchSend
                  ? const EdgeInsets.symmetric(horizontal: 8.5, vertical: 7.5)
                  : const EdgeInsets.all(7.5),
              child: isBranchDispatchSend
                  ? Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        ForkBranchGlyph(
                          size: 13,
                          color: canSend ? onSendAccent : colors.textMuted,
                        ),
                        const SizedBox(width: 4),
                        Text(
                          '${_broadcastSlots.length}',
                          style: PolyglotTypography.monoBadge(
                            canSend ? onSendAccent : colors.textMuted,
                            size: 11,
                            weight: FontWeight.w600,
                          ),
                        ),
                      ],
                    )
                  : Icon(
                      PolyglotIcons.send,
                      size: 15,
                      color: canSend ? onSendAccent : colors.textMuted,
                    ),
            ),
          ],
        ),
      ),
    );
    if (!isBranchDispatchSend) return sendButton;
    return Tooltip(
      message: isForkSend
          ? l10n.composerForkSubmitCount(_broadcastSlots.length)
          : l10n.composerBroadcastSendToCount(_broadcastSlots.length),
      child: sendButton,
    );
  }

  static String _formatTokenCount(int count) {
    if (count >= 1000000) {
      final m = count / 1000000;
      return '${m == m.roundToDouble() ? m.toInt() : m.toStringAsFixed(1)}M';
    }
    if (count >= 1000) {
      return '${(count / 1000).toStringAsFixed(1)}K';
    }
    return '$count';
  }
}

final class _MiniToggleSwitch extends StatelessWidget {
  const _MiniToggleSwitch({required this.value, required this.activeColor});

  final bool value;
  final Color activeColor;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return AnimatedContainer(
      duration: PolyglotMotion.fast(context),
      width: 30,
      height: 17,
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(
        color: value ? activeColor : colors.bgHover,
        borderRadius: BorderRadius.circular(99),
      ),
      alignment: value ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        width: 13,
        height: 13,
        decoration: BoxDecoration(
          color: value ? colors.accentOnPrimary : colors.textMuted,
          shape: BoxShape.circle,
        ),
      ),
    );
  }
}

final class _MicroDot extends StatelessWidget {
  const _MicroDot({required this.color});
  final Color color;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 2),
    child: Container(
      width: 2.5,
      height: 2.5,
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.4),
        shape: BoxShape.circle,
      ),
    ),
  );
}

final class _GhostInlineTrigger extends StatefulWidget {
  const _GhostInlineTrigger({
    super.key,
    required this.child,
    this.onTap,
    this.tooltip,
    this.restingBackground,
    this.padding = const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
  });

  final Widget child;
  final VoidCallback? onTap;
  final String? tooltip;
  final Color? restingBackground;
  final EdgeInsetsGeometry padding;

  @override
  State<_GhostInlineTrigger> createState() => _GhostInlineTriggerState();
}

final class _GhostInlineTriggerState extends State<_GhostInlineTrigger> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final interactive = widget.onTap != null;
    final radius = BorderRadius.circular(6);
    final trigger = MouseRegion(
      cursor: interactive ? SystemMouseCursors.click : SystemMouseCursors.basic,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: Stack(
          fit: StackFit.passthrough,
          children: [
            Positioned.fill(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: widget.restingBackground ?? Colors.transparent,
                  borderRadius: radius,
                ),
              ),
            ),
            Positioned.fill(
              child: AnimatedOpacity(
                opacity: (_hovered && interactive) ? 1.0 : 0.0,
                duration: PolyglotMotion.fast(context),
                curve: PolyglotMotion.easeOut,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: colors.bgHover,
                    borderRadius: radius,
                  ),
                ),
              ),
            ),
            Padding(padding: widget.padding, child: widget.child),
          ],
        ),
      ),
    );
    if (widget.tooltip == null) return trigger;
    return Tooltip(message: widget.tooltip!, child: trigger);
  }
}

Future<T?> _showAnchoredMenu<T>({
  required BuildContext context,
  required RenderBox triggerBox,
  required bool preferAbove,
  required double minWidth,
  required double maxWidth,
  required List<Widget> children,
}) {
  final overlay = Overlay.of(context).context.findRenderObject()! as RenderBox;
  final triggerTopLeft = triggerBox.localToGlobal(
    Offset.zero,
    ancestor: overlay,
  );
  final triggerRect = triggerTopLeft & triggerBox.size;
  final screenSize = overlay.size;
  const edgeMargin = 12.0;
  const gap = 8.0;

  final openAbove =
      preferAbove || (screenSize.height - triggerRect.bottom < 220);
  final left = triggerRect.left.clamp(
    edgeMargin,
    (screenSize.width - maxWidth - edgeMargin).clamp(
      edgeMargin,
      double.infinity,
    ),
  );
  final availableHeight = openAbove
      ? (triggerRect.top - gap - edgeMargin).clamp(120.0, 420.0)
      : (screenSize.height - triggerRect.bottom - gap - edgeMargin).clamp(
          120.0,
          420.0,
        );

  final duration = PolyglotMotion.fast(context);
  return showGeneralDialog<T>(
    context: context,
    barrierDismissible: true,
    barrierLabel: 'Dismiss menu',
    barrierColor: Colors.transparent,
    transitionDuration: duration,
    pageBuilder: (dialogContext, _, _) {
      final colors = dialogContext.colors;
      final isDark = dialogContext.isDark;
      return Stack(
        children: [
          Positioned(
            left: left,
            top: openAbove ? null : triggerRect.bottom + gap,
            bottom: openAbove
                ? screenSize.height - triggerRect.top + gap
                : null,
            child: Material(
              color: Colors.transparent,
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  minWidth: minWidth,
                  maxWidth: maxWidth,
                  maxHeight: availableHeight,
                ),
                child: Container(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  decoration: BoxDecoration(
                    color: colors.bgElevated,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: colors.borderSubtle.withValues(alpha: 0.6),
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(
                          alpha: isDark ? 0.48 : 0.14,
                        ),
                        offset: Offset(0, openAbove ? -8 : 10),
                        blurRadius: 28,
                        spreadRadius: -4,
                      ),
                    ],
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: SingleChildScrollView(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: children,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      );
    },
    transitionBuilder: (dialogContext, animation, _, child) {
      final curved = CurvedAnimation(
        parent: animation,
        curve: PolyglotMotion.easeOut,
      );
      final slideStart = openAbove ? const Offset(0, 6) : const Offset(0, -6);
      return FadeTransition(
        opacity: curved,
        child: AnimatedBuilder(
          animation: curved,
          builder: (context, inner) {
            final dy = slideStart.dy * (1 - curved.value);
            return Transform.translate(offset: Offset(0, dy), child: inner);
          },
          child: child,
        ),
      );
    },
  );
}

final class _MenuSectionHeader extends StatelessWidget {
  const _MenuSectionHeader({required this.label, this.trailing});

  final String label;
  final String? trailing;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
    child: Row(
      children: [
        Expanded(
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: PolyglotTypography.mono(
              context.colors.textMuted,
              size: 10,
              weight: FontWeight.w500,
            ),
          ),
        ),
        if (trailing != null) ...[
          const SizedBox(width: 8),
          Text(
            trailing!,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: PolyglotTypography.mono(
              context.colors.textMuted.withValues(alpha: 0.8),
              size: 10,
            ),
          ),
        ],
      ],
    ),
  );
}

final class _AnchoredMenuItem extends StatefulWidget {
  const _AnchoredMenuItem({
    required this.child,
    required this.onTap,
    this.selected = false,
  });

  final Widget child;
  final VoidCallback? onTap;
  final bool selected;

  @override
  State<_AnchoredMenuItem> createState() => _AnchoredMenuItemState();
}

final class _AnchoredMenuItemState extends State<_AnchoredMenuItem> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final enabled = widget.onTap != null;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
      child: MouseRegion(
        cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
        onEnter: enabled ? (_) => setState(() => _hovered = true) : null,
        onExit: enabled ? (_) => setState(() => _hovered = false) : null,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 7),
            decoration: BoxDecoration(
              color: enabled && _hovered
                  ? colors.bgHover
                  : (widget.selected
                        ? colors.bgAccentSubtle.withValues(alpha: 0.65)
                        : Colors.transparent),
              borderRadius: BorderRadius.circular(8),
            ),
            child: widget.child,
          ),
        ),
      ),
    );
  }
}

/// Searchable, device-aware workspace & project picker rendered inside
/// `_showAnchoredMenu` so users can search folders and switch between this
/// device and online remote nodes in one gesture without bloating the toolbar.
final class _SearchableWorkspaceMenuBody extends StatefulWidget {
  const _SearchableWorkspaceMenuBody({
    required this.remoteNodes,
    required this.initialNodeId,
    required this.currentWorkspacePath,
    required this.recentWorkspaces,
    required this.canSwitchDevice,
    required this.onSelect,
  });

  final List<HubNodeInfo> remoteNodes;
  final String? initialNodeId;
  final String? currentWorkspacePath;
  final List<WorkspaceEntry> recentWorkspaces;
  final bool canSwitchDevice;
  final ValueChanged<({String? nodeId, String path, bool browse})> onSelect;

  @override
  State<_SearchableWorkspaceMenuBody> createState() =>
      _SearchableWorkspaceMenuBodyState();
}

final class _SearchableWorkspaceMenuBodyState
    extends State<_SearchableWorkspaceMenuBody> {
  static const int _kMaxInlineDeviceChips = 3;
  static const int _kMaxQuickSearchDevices = 6;
  static const double _kDeviceRowHeight = 42;

  final TextEditingController _searchController = TextEditingController();
  String? _activeNodeId;
  String _query = '';
  bool _browsingDevices = false;

  @override
  void initState() {
    super.initState();
    _activeNodeId = widget.initialNodeId;
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  HubNodeInfo? get _activeRemoteNode {
    final id = _activeNodeId;
    if (id == null || id.isEmpty) return null;
    for (final node in widget.remoteNodes) {
      if (node.nodeId == id) return node;
    }
    return null;
  }

  List<String> _queryTokens() => _query
      .trim()
      .toLowerCase()
      .split(RegExp(r'\s+'))
      .where((t) => t.isNotEmpty)
      .toList(growable: false);

  bool _matchesQuery(String name, String path) {
    final tokens = _queryTokens();
    if (tokens.isEmpty) return true;
    final haystack = '$name $path'.toLowerCase();
    return tokens.every(haystack.contains);
  }

  void _switchToDevice(String? nodeId) {
    _searchController.clear();
    setState(() {
      _activeNodeId = nodeId;
      _browsingDevices = false;
      _query = '';
    });
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final l10n = context.l10n;
    final isDark = context.isDark;
    final uplinkAccent = isDark
        ? const Color(0xFF38BDF8)
        : const Color(0xFF0284C7);
    final sortedNodes = sortRemoteNodesForDisplay(
      widget.remoteNodes,
      selectedNodeId: _activeNodeId,
    );
    final activeNode = _activeRemoteNode;
    final isRemoteTab = activeNode != null;
    final isSameDeviceAsSelected = _activeNodeId == widget.initialNodeId;
    final isFolderless =
        isSameDeviceAsSelected &&
        (widget.currentWorkspacePath == null ||
            widget.currentWorkspacePath!.trim().isEmpty);

    final tokens = _queryTokens();
    final hasQuery = tokens.isNotEmpty;
    final matchingNodes = widget.canSwitchDevice && sortedNodes.isNotEmpty
        ? (hasQuery
              ? sortedNodes
                    .where((n) => matchesRemoteNodeTokens(n, tokens))
                    .toList(growable: false)
              : sortedNodes)
        : const <HubNodeInfo>[];
    final filteredLocal = widget.recentWorkspaces
        .where((ws) => _matchesQuery(ws.displayName, ws.path))
        .toList(growable: false);
    final filteredRemoteProjects =
        (activeNode?.projects ?? const <HubRemoteProject>[])
            .where((proj) => _matchesQuery(proj.displayName, proj.rootPath))
            .toList(growable: false);
    final useCompactDeviceBar = sortedNodes.length > _kMaxInlineDeviceChips;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Live search input (searches devices, projects, and folders)
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 2, 8, 6),
          child: Container(
            height: 30,
            padding: const EdgeInsets.symmetric(horizontal: 8),
            decoration: BoxDecoration(
              color: colors.bgSubtle,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(
                color: colors.borderSubtle.withValues(alpha: 0.7),
              ),
            ),
            child: Row(
              children: [
                Icon(PolyglotIcons.search, size: 13.5, color: colors.textMuted),
                const SizedBox(width: 6),
                Expanded(
                  child: TextField(
                    key: const ValueKey<String>('workspace-menu-search'),
                    controller: _searchController,
                    autofocus: true,
                    onChanged: (v) => setState(() => _query = v),
                    style: PolyglotTypography.uiLabel(
                      colors.textPrimary,
                      size: 12,
                    ),
                    decoration: InputDecoration(
                      isDense: true,
                      border: InputBorder.none,
                      contentPadding: EdgeInsets.zero,
                      hintText: _browsingDevices
                          ? l10n.remoteNodesSearchHint
                          : l10n.composerSearchWorkspaceHint,
                      hintStyle: PolyglotTypography.uiLabel(
                        colors.textMuted,
                        size: 12,
                        weight: FontWeight.w400,
                      ),
                    ),
                  ),
                ),
                if (_query.isNotEmpty)
                  GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () {
                      _searchController.clear();
                      setState(() => _query = '');
                    },
                    child: Padding(
                      padding: const EdgeInsets.only(left: 4),
                      child: Icon(
                        PolyglotIcons.close,
                        size: 12,
                        color: colors.textMuted,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
        // Device selector strip when remote nodes are online
        if (widget.canSwitchDevice && sortedNodes.isNotEmpty) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 0, 8, 6),
            child: useCompactDeviceBar
                ? Wrap(
                    spacing: 5,
                    runSpacing: 5,
                    children: [
                      _buildDeviceTabChip(
                        colors: colors,
                        label: l10n.composerLocalDevice,
                        icon: Icons.laptop_mac_rounded,
                        selected: !_browsingDevices && _activeNodeId == null,
                        accent: colors.accentPrimary,
                        onTap: () => setState(() {
                          _activeNodeId = null;
                          _browsingDevices = false;
                        }),
                      ),
                      if (activeNode != null)
                        _buildDeviceTabChip(
                          colors: colors,
                          label: activeNode.name,
                          icon: Icons.satellite_alt_rounded,
                          selected: !_browsingDevices,
                          accent: uplinkAccent,
                          onTap: () => setState(() => _browsingDevices = false),
                        ),
                      _buildDeviceTabChip(
                        key: const ValueKey<String>(
                          'workspace-menu-all-devices',
                        ),
                        colors: colors,
                        label: l10n.composerAllDevicesButton(
                          sortedNodes.length,
                        ),
                        icon: _browsingDevices
                            ? Icons.keyboard_arrow_up_rounded
                            : Icons.keyboard_arrow_down_rounded,
                        selected: _browsingDevices,
                        accent: uplinkAccent,
                        onTap: () => setState(
                          () => _browsingDevices = !_browsingDevices,
                        ),
                      ),
                    ],
                  )
                : SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        _buildDeviceTabChip(
                          colors: colors,
                          label: l10n.composerLocalDevice,
                          icon: Icons.laptop_mac_rounded,
                          selected: _activeNodeId == null,
                          accent: colors.accentPrimary,
                          onTap: () => setState(() => _activeNodeId = null),
                        ),
                        for (final node in sortedNodes) ...[
                          const SizedBox(width: 5),
                          _buildDeviceTabChip(
                            colors: colors,
                            label: node.name,
                            icon: Icons.satellite_alt_rounded,
                            selected: _activeNodeId == node.nodeId,
                            accent: uplinkAccent,
                            onTap: () =>
                                setState(() => _activeNodeId = node.nodeId),
                          ),
                        ],
                      ],
                    ),
                  ),
          ),
          Divider(
            height: 1,
            thickness: 1,
            color: colors.borderSubtle.withValues(alpha: 0.45),
          ),
          const SizedBox(height: 4),
        ],
        // Virtualized inline device picker when browsing 100+ devices
        if (_browsingDevices && widget.canSwitchDevice) ...[
          if (matchingNodes.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
              child: Text(
                l10n.remoteNodesNoMatches,
                style: PolyglotTypography.uiLabel(colors.textMuted, size: 11.5),
              ),
            )
          else
            SizedBox(
              height: math.min(240.0, matchingNodes.length * _kDeviceRowHeight),
              child: ListView.builder(
                padding: EdgeInsets.zero,
                itemExtent: _kDeviceRowHeight,
                itemCount: matchingNodes.length,
                itemBuilder: (context, index) => _buildDeviceSearchRow(
                  colors: colors,
                  l10n: l10n,
                  node: matchingNodes[index],
                  selected: matchingNodes[index].nodeId == _activeNodeId,
                  accent: uplinkAccent,
                  onTap: () => _switchToDevice(matchingNodes[index].nodeId),
                ),
              ),
            ),
        ] else ...[
          // Unified search: matching devices surface right above folders
          if (hasQuery && matchingNodes.isNotEmpty) ...[
            _MenuSectionHeader(
              label: l10n.composerMatchingDevicesHeading,
              trailing: '${matchingNodes.length}',
            ),
            for (final node in matchingNodes.take(_kMaxQuickSearchDevices))
              _buildDeviceSearchRow(
                colors: colors,
                l10n: l10n,
                node: node,
                selected: node.nodeId == _activeNodeId,
                accent: uplinkAccent,
                onTap: () => _switchToDevice(node.nodeId),
              ),
            if (matchingNodes.length > _kMaxQuickSearchDevices)
              _AnchoredMenuItem(
                onTap: () => setState(() => _browsingDevices = true),
                child: Row(
                  children: [
                    Icon(
                      Icons.satellite_alt_rounded,
                      size: 13,
                      color: uplinkAccent,
                    ),
                    const SizedBox(width: 8),
                    Text(
                      l10n.composerAllDevicesButton(matchingNodes.length),
                      style: PolyglotTypography.uiLabel(
                        uplinkAccent,
                        size: 11.5,
                        weight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Divider(
                height: 1,
                thickness: 1,
                color: colors.borderSubtle.withValues(alpha: 0.45),
              ),
            ),
          ],
          // Folderless option
          if (!hasQuery) ...[
            _AnchoredMenuItem(
              selected: isFolderless,
              onTap: () => widget.onSelect((
                nodeId: _activeNodeId,
                path: '',
                browse: false,
              )),
              child: Row(
                children: [
                  Icon(
                    PolyglotIcons.folderOff,
                    size: 14,
                    color: isFolderless
                        ? (isRemoteTab ? uplinkAccent : colors.accentPrimary)
                        : colors.textMuted,
                  ),
                  const SizedBox(width: 9),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          l10n.composerNoFolder,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: PolyglotTypography.uiLabel(
                            colors.textPrimary,
                            size: 12.5,
                            weight: isFolderless
                                ? FontWeight.w600
                                : FontWeight.w400,
                          ),
                        ),
                        Text(
                          l10n.composerNoFolderSubtitle,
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
                  if (isFolderless)
                    Padding(
                      padding: const EdgeInsets.only(left: 8),
                      child: Icon(
                        PolyglotIcons.check,
                        size: 14,
                        color: isRemoteTab
                            ? uplinkAccent
                            : colors.accentPrimary,
                      ),
                    ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Divider(
                height: 1,
                thickness: 1,
                color: colors.borderSubtle.withValues(alpha: 0.45),
              ),
            ),
          ],
          // Local workspaces OR Remote projects
          if (!isRemoteTab) ...[
            if (filteredLocal.isNotEmpty) ...[
              _MenuSectionHeader(label: l10n.composerRecentWorkspaces),
              for (final ws in filteredLocal)
                _buildFolderRow(
                  colors: colors,
                  displayName: ws.displayName,
                  fullPath: ws.path,
                  isSelected:
                      isSameDeviceAsSelected &&
                      _samePath(ws.path, widget.currentWorkspacePath),
                  selectedAccent: colors.accentPrimary,
                  onTap: () => widget.onSelect((
                    nodeId: null,
                    path: ws.path,
                    browse: false,
                  )),
                ),
            ] else if (hasQuery && matchingNodes.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 10,
                ),
                child: Text(
                  l10n.composerNoMatchingWorkspaces,
                  style: PolyglotTypography.uiLabel(
                    colors.textMuted,
                    size: 11.5,
                  ),
                ),
              ),
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Divider(
                height: 1,
                thickness: 1,
                color: colors.borderSubtle.withValues(alpha: 0.45),
              ),
            ),
            _AnchoredMenuItem(
              onTap: () =>
                  widget.onSelect((nodeId: null, path: '', browse: true)),
              child: Row(
                children: [
                  Icon(
                    PolyglotIcons.newSession,
                    size: 14,
                    color: colors.textSecondary,
                  ),
                  const SizedBox(width: 9),
                  Text(
                    l10n.composerOpenAnotherFolder,
                    style: PolyglotTypography.uiLabel(
                      colors.textPrimary,
                      size: 12.5,
                    ),
                  ),
                ],
              ),
            ),
          ] else ...[
            _MenuSectionHeader(
              label: l10n.composerRemoteProjectsHeading,
              trailing: activeNode.name,
            ),
            if (filteredRemoteProjects.isNotEmpty)
              for (final proj in filteredRemoteProjects)
                _buildFolderRow(
                  colors: colors,
                  displayName: proj.displayName,
                  fullPath: proj.rootPath,
                  isSelected:
                      isSameDeviceAsSelected &&
                      _samePath(proj.rootPath, widget.currentWorkspacePath),
                  selectedAccent: uplinkAccent,
                  onTap: () => widget.onSelect((
                    nodeId: activeNode.nodeId,
                    path: proj.rootPath,
                    browse: false,
                  )),
                )
            else if (!hasQuery || matchingNodes.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 10,
                ),
                child: Text(
                  hasQuery
                      ? l10n.composerNoMatchingWorkspaces
                      : l10n.composerRemoteNoProjects,
                  style: PolyglotTypography.uiLabel(
                    colors.textMuted,
                    size: 11.5,
                  ),
                ),
              ),
          ],
        ],
      ],
    );
  }

  Widget _buildDeviceSearchRow({
    required PolyglotColors colors,
    required AppLocalizations l10n,
    required HubNodeInfo node,
    required bool selected,
    required Color accent,
    required VoidCallback onTap,
  }) {
    final meta = <String>[
      if (node.platform.isNotEmpty) node.platform,
      if (node.projects.isNotEmpty)
        l10n.remoteNodesProjectsCount(node.projects.length),
    ];
    return _AnchoredMenuItem(
      selected: selected,
      onTap: onTap,
      child: Row(
        children: [
          Container(
            width: 6,
            height: 6,
            decoration: BoxDecoration(
              color: node.online ? colors.statusOk : colors.textMuted,
              shape: BoxShape.circle,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  node.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: PolyglotTypography.uiLabel(
                    selected ? accent : colors.textPrimary,
                    size: 12,
                    weight: selected ? FontWeight.w600 : FontWeight.w500,
                  ),
                ),
                if (meta.isNotEmpty)
                  Text(
                    meta.join(' · '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: PolyglotTypography.monoBadge(
                      colors.textMuted,
                      size: 9.5,
                      weight: FontWeight.w400,
                    ),
                  ),
              ],
            ),
          ),
          if (selected)
            Padding(
              padding: const EdgeInsets.only(left: 6),
              child: Icon(PolyglotIcons.check, size: 13.5, color: accent),
            ),
        ],
      ),
    );
  }

  Widget _buildDeviceTabChip({
    Key? key,
    required PolyglotColors colors,
    required String label,
    required IconData icon,
    required bool selected,
    required Color accent,
    required VoidCallback onTap,
  }) => MouseRegion(
    key: key,
    cursor: SystemMouseCursors.click,
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          color: selected
              ? accent.withValues(alpha: context.isDark ? 0.18 : 0.12)
              : colors.bgSubtle,
          borderRadius: BorderRadius.circular(6),
          border: Border.all(
            color: selected
                ? accent.withValues(alpha: 0.42)
                : colors.borderSubtle.withValues(alpha: 0.5),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 11.5, color: selected ? accent : colors.textMuted),
            const SizedBox(width: 5),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 110),
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: PolyglotTypography.uiLabel(
                  selected ? accent : colors.textSecondary,
                  size: 11,
                  weight: selected ? FontWeight.w600 : FontWeight.w500,
                ),
              ),
            ),
          ],
        ),
      ),
    ),
  );

  Widget _buildFolderRow({
    required PolyglotColors colors,
    required String displayName,
    required String fullPath,
    required bool isSelected,
    required Color selectedAccent,
    required VoidCallback onTap,
  }) => _AnchoredMenuItem(
    selected: isSelected,
    onTap: onTap,
    child: Row(
      children: [
        Icon(
          PolyglotIcons.folder,
          size: 14,
          color: isSelected ? selectedAccent : colors.accentSecondary,
        ),
        const SizedBox(width: 9),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                displayName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: PolyglotTypography.uiLabel(
                  colors.textPrimary,
                  size: 12.5,
                  weight: isSelected ? FontWeight.w600 : FontWeight.w400,
                ),
              ),
              Text(
                fullPath,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: PolyglotTypography.mono(colors.textMuted, size: 10),
              ),
            ],
          ),
        ),
        if (isSelected)
          Padding(
            padding: const EdgeInsets.only(left: 8),
            child: Icon(PolyglotIcons.check, size: 14, color: selectedAccent),
          ),
      ],
    ),
  );

  static bool _samePath(String a, String? b) {
    if (b == null || b.isEmpty) return false;
    final ctx = DesktopWindow.pathContextFor(a, workspacePath: b);
    final na = ctx.normalize(a);
    final nb = ctx.normalize(b);
    return DesktopWindow.isWindowsStylePath(na)
        ? na.toLowerCase() == nb.toLowerCase()
        : na == nb;
  }
}
