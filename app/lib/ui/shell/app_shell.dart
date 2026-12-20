import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:acp/acp.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:window_manager/window_manager.dart';

import '../../agents/agent_adapter.dart';
import '../../agents/agent_profile.dart';
import '../../agents/agent_registry.dart';
import '../../agents/composer_attachment.dart';
import '../../infra/app_paths.dart';
import '../../infra/desktop_notifier.dart';
import '../../infra/desktop_window.dart';
import '../../infra/diagnostics_bundle.dart';
import '../../infra/file_preview_loader.dart';
import '../../infra/hub_protocol.dart';
import '../../infra/log_buffer.dart';
import '../../infra/quick_prompt_bridge.dart';
import '../../infra/quick_prompt_hotkey.dart';
import '../../infra/quick_prompt_ipc.dart';
import '../../infra/window_drop_bridge.dart';
import '../../l10n/l10n.dart';
import '../../services/app_settings.dart';
import '../../services/built_in_browser_service.dart';
import '../../services/command_registry.dart';
import '../../services/composer_history_service.dart';
import '../../services/computer_use_service.dart';
import '../../services/hub_relay_service.dart';
import '../../services/local_api_service.dart';
import '../../services/pet_runtime_service.dart';
import '../../services/shell_assistant_service.dart';
import '../../services/skills_registry.dart';
import '../../services/web_chip_live_service.dart';
import '../../services/web_chip_yaml_plugin.dart';
import '../../services/workspace_service.dart';
import '../../session/agent_state_event.dart';
import '../../session/session_controller.dart';
import '../../session/transcript_exporter.dart';
import '../../session/transcript_models.dart';
import '../design/atmosphere_backdrop.dart';
import '../design/glow_layer.dart';
import '../design/polyglot_theme.dart';
import '../design/shortcut_key_bridge.dart';
import '../features/approval/cross_session_approval_bar.dart';
import '../features/composer/broadcast_config_tray.dart';
import '../features/composer/composer_overlays.dart';
import '../features/composer/markdown_text_controller.dart';
import '../features/empty/empty_state_view.dart';
import '../features/palette/command_palette.dart';
import '../features/preview/image_lightbox_dialog.dart';
import '../features/preview/plugins/image_media_preview_plugin.dart';
import '../features/preview/preview_plugin.dart';
import '../features/quick_prompt/quick_prompt_window.dart';
import '../features/review/fork_review_dialog.dart';
import '../features/settings/agent_auth_dialog.dart';
import '../features/settings/custom_agent_dialog.dart';
import '../features/settings/settings_dialog.dart';
import '../features/settings/shortcuts_settings_tab.dart';
import '../features/transcript/transcript_export_dialog.dart';
import '../features/transcript/transcript_view.dart';
import '../features/transcript/web_chip_interactive_card.dart';
import 'context_panel.dart';
import 'project_folder_dialog.dart';
import 'remote_shell_coordinator.dart';
import 'sidebar_panel.dart';
import 'telemetry_status_bar.dart';
import 'title_bar.dart';

/// Root desktop shell combining integrated title bar, collapsible Sessions
/// sidebar, Empty State / multi-agent Transcript, collapsible Context panel,
/// 1-click Fork & Review, and ⌘K command palette.
final class AppShell extends StatefulWidget {
  const AppShell({
    super.key,
    required this.settingsService,
    required this.workspaceService,
    required this.sessionManager,
    required this.commandRegistry,
    required this.agentRegistry,
    required this.logBuffer,
    this.skillsRegistry,
    this.shellAssistant,
    this.inputHistory,
    this.browserService,
    this.webChipLiveService,
    this.webChipYamlPluginManager,
    this.computerUseService,
    this.petRuntimeService,
    this.hubRelayService,
    this.localApiService,
    this.autoDetectOnInit = true,
    this.globalHotkeyBackend,
  });

  final SettingsService settingsService;
  final WorkspaceService workspaceService;
  final SessionManager sessionManager;
  final CommandRegistry commandRegistry;
  final AgentRegistry agentRegistry;
  final LogBuffer logBuffer;
  final SkillsRegistry? skillsRegistry;
  final ShellAssistantService? shellAssistant;
  final ComposerHistoryService? inputHistory;
  final BuiltInBrowserService? browserService;
  final WebChipLiveService? webChipLiveService;
  final WebChipYamlPluginManager? webChipYamlPluginManager;
  final ComputerUseService? computerUseService;
  final PetRuntimeService? petRuntimeService;
  final HubRelayService? hubRelayService;
  final PolyglotLocalApiService? localApiService;
  final bool autoDetectOnInit;
  final GlobalHotkeyBackend? globalHotkeyBackend;

  @override
  State<AppShell> createState() => _AppShellState();
}

final class _AppShellState extends State<AppShell> {
  static const double _dockSinglePanelMinWidth = 920;
  static const double _dockBothPanelsMinWidth = 1080;

  final TextEditingController _composerController =
      MarkdownTextEditingController();
  late final RemoteShellCoordinator _remoteCoordinator;
  final FocusNode _emptyComposerFocusNode = FocusNode(
    debugLabel: 'composer-empty',
  );
  final Map<String, FocusNode> _sessionComposerFocusNodes =
      <String, FocusNode>{};
  final List<FocusNode> _retiredComposerFocusNodes = <FocusNode>[];
  String? _lastActiveSessionId;
  late final SkillsRegistry _skillsRegistry;
  late final bool _ownsSkillsRegistry;
  String? _lastSkillsWorkspace;
  List<String> _lastDisabledSkillSources = const [];
  bool _lastSyncHubSkillsToProviders = false;

  ListenerId? _windowListenerId;
  bool _isMaximized = false;
  bool _isWindowFocused = true;
  double _lastShellWidth = 1200;

  bool _sidebarOpen = false;
  bool _contextPanelOpen = false;
  _PanelSide _lastOpenedPanel = _PanelSide.context;
  double? _draggingSidebarWidth;
  double? _draggingContextPanelWidth;
  ContextPanelTab _contextPanelTab = ContextPanelTab.plan;
  String? _focusedReviewToolCallId;
  int _reviewFocusRevision = 0;
  String? _focusedBranchId;
  int _branchFocusRevision = 0;
  String? _directJumpEntryId;
  int _directJumpRevision = 0;
  ComposerForkAnchor? _pendingForkAnchor;
  int _pendingForkRevision = 0;
  FilePreviewRequest? _activePreviewRequest;
  int _previewRequestRevision = 0;
  bool _paletteOpen = false;
  bool _transcriptSearchOpen = false;
  String? _transcriptSearchQuery;
  String? _transcriptJumpEntryId;
  int _transcriptSearchEpoch = 0;
  bool _quickPromptMode = false;
  String? _quickPromptInitialSessionId;
  List<String> _quickPromptInitialAttachments = const <String>[];
  double _quickPromptInitialHeight = QuickPromptWindow.compactHeight;
  QuickPromptWindowSnapshot? _quickPromptWindowSnapshot;
  late final QuickPromptHostBridge _quickPromptHostBridge;
  late final QuickPromptProcessHost _quickPromptProcessHost;
  bool _nativeQuickPromptSupported = false;
  bool _floatingQuickPromptVisible = false;
  String? _floatingQuickPromptTargetSessionId;
  String _floatingQuickPromptAgentId = 'antigravity';
  SessionController? _floatingQuickPromptTrackedSession;
  Timer? _floatingQuickPromptSyncTimer;
  StreamSubscription<PetActionEvent>? _petActionSub;
  late final WindowDropBridge _dropBridge;
  late final QuickPromptHotkeyController _quickPromptHotkey;
  String? _registeredCommandsLocaleCode;
  int _lastNotifiedCrossSessionDispatchCount = 0;

  void _onPendingCrossSessionDispatchesChanged() {
    final dispatches =
        widget.localApiService?.pendingDispatches.value ?? const [];
    final count = dispatches.length;
    if (count > _lastNotifiedCrossSessionDispatchCount && !_isWindowFocused) {
      final latest = dispatches.last;
      final l10n = mounted ? context.l10n : resolvePolyglotL10n(null);
      unawaited(
        DesktopNotifier.notify(
          title: l10n.approvalNotificationTitle,
          body: latest.willCreateSession
              ? l10n.crossSessionApprovalCreateTitle(latest.targetSessionTitle)
              : l10n.crossSessionApprovalTitle(latest.targetSessionTitle),
        ),
      );
    }
    _lastNotifiedCrossSessionDispatchCount = count;
  }

  FocusNode _focusNodeForSession(String sessionId) =>
      _sessionComposerFocusNodes.putIfAbsent(
        sessionId,
        () => FocusNode(debugLabel: 'composer-$sessionId'),
      );

  FocusNode get _activeComposerFocusNode {
    final activeId = widget.sessionManager.activeSessionId;
    if (activeId == null) return _emptyComposerFocusNode;
    return _focusNodeForSession(activeId);
  }

  bool _isFloatingAt(double width) =>
      width < _dockSinglePanelMinWidth ||
      (_sidebarOpen && _contextPanelOpen && width < _dockBothPanelsMinWidth);

  bool _effectiveSidebarOpenAt(double width) {
    final floatPanels = _isFloatingAt(width);
    return _sidebarOpen &&
        (!floatPanels ||
            !(_sidebarOpen && _contextPanelOpen) ||
            _lastOpenedPanel == _PanelSide.sidebar);
  }

  bool _effectiveContextOpenAt(double width) {
    final floatPanels = _isFloatingAt(width);
    return _contextPanelOpen &&
        (!floatPanels ||
            !(_sidebarOpen && _contextPanelOpen) ||
            _lastOpenedPanel == _PanelSide.context);
  }

  // Draft selections for the Empty State hero composer
  String? _draftAgentId;
  String? _draftModelId;
  String? _draftThoughtLevel;
  String? _draftModeId;
  final ComposerAttachmentInbox _composerAttachmentInbox =
      ComposerAttachmentInbox();
  final ValueNotifier<({String? entryId, bool atBottom})>
  _mainlineReadingPosition =
      ValueNotifier<({String? entryId, bool atBottom})>(
        (entryId: null, atBottom: true),
      );
  int _sessionRefCounter = 0;
  late Listenable _shellListenable;

  List<SessionReferenceOption> _buildAvailableSessionReferences({
    String? excludeSessionId,
    String? excludeRemoteNodeId,
  }) {
    final result = <SessionReferenceOption>[];
    for (final c in widget.sessionManager.sessions) {
      final st = c.state;
      if (excludeRemoteNodeId == null &&
          excludeSessionId != null &&
          st.id == excludeSessionId) {
        continue;
      }
      final owner = st.hasWorkspace
          ? widget.workspaceService.resolveProjectForWorkspace(st.workspacePath)
          : null;
      final wsInfo = st.hasWorkspace
          ? widget.workspaceService.resolveWorkspaceInfo(st.workspacePath)
          : null;
      result.add(
        SessionReferenceOption(
          id: st.id,
          title: st.displayTitle,
          projectName: owner?.displayName,
          workspacePath: st.hasWorkspace ? st.workspacePath : null,
          worktreeBranch: wsInfo?.branch,
          agentId: st.agentProfileId,
        ),
      );
    }
    for (final node in _remoteCoordinator.remoteNodes) {
      final projectById = <String, String>{
        for (final p in node.projects) p.id: p.displayName,
      };
      for (final s in node.sessions) {
        if (excludeRemoteNodeId == node.nodeId &&
            excludeSessionId != null &&
            s.id == excludeSessionId) {
          continue;
        }
        result.add(
          SessionReferenceOption(
            id: s.id,
            title: s.title,
            projectName: s.projectId != null ? projectById[s.projectId!] : null,
            workspacePath: s.workspacePath,
            worktreeBranch: s.worktreeBranch,
            agentId: s.agentId,
            remoteNodeId: node.nodeId,
            remoteNodeName: node.name,
          ),
        );
      }
    }
    return List<SessionReferenceOption>.unmodifiable(result);
  }

  Set<String> _buildExistingSessionIds() => <String>{
    for (final s in widget.sessionManager.sessions) s.state.id,
    for (final node in _remoteCoordinator.remoteNodes)
      for (final s in node.sessions) s.id,
  };

  void _referenceSessionInActiveComposer(String sessionId) {
    final target = widget.sessionManager.sessionById(sessionId);
    if (target == null) return;
    final st = target.state;
    final owner = st.hasWorkspace
        ? widget.workspaceService.resolveProjectForWorkspace(st.workspacePath)
        : null;
    _composerAttachmentInbox.enqueue(
      ComposerAttachment.session(
        id: 'sessref-${DateTime.now().microsecondsSinceEpoch}-${++_sessionRefCounter}',
        sessionId: st.id,
        title: st.displayTitle,
        projectName: owner?.displayName,
        workspacePath: st.hasWorkspace ? st.workspacePath : null,
      ),
    );
  }

  void _referenceRemoteSessionInActiveComposer(
    String nodeId,
    String sessionId,
  ) {
    final hit = _remoteCoordinator.findRemoteSession(nodeId, sessionId);
    if (hit == null) return;
    _composerAttachmentInbox.enqueue(
      ComposerAttachment.session(
        id: 'sessref-${DateTime.now().microsecondsSinceEpoch}-${++_sessionRefCounter}',
        sessionId: hit.session.id,
        title: hit.session.title,
        projectName: hit.project?.displayName,
        workspacePath: hit.session.workspacePath,
        sourceNodeId: hit.node.nodeId,
        sourceNodeName: hit.node.name,
      ),
    );
  }

  void _rebuildShellListenable() {
    _shellListenable = Listenable.merge([
      widget.sessionManager,
      widget.workspaceService,
      widget.settingsService,
      widget.agentRegistry,
      widget.commandRegistry,
      _skillsRegistry,
      _remoteCoordinator,
    ]);
  }

  String get _effectiveDraftAgentId {
    final chosen = _draftAgentId;
    if (chosen != null && widget.agentRegistry.adapterById(chosen) != null) {
      return chosen;
    }
    return widget.agentRegistry.defaultAgentId;
  }

  @override
  void initState() {
    super.initState();
    final s = widget.settingsService.settings;
    _skillsRegistry = widget.skillsRegistry ?? SkillsRegistry();
    _ownsSkillsRegistry = widget.skillsRegistry == null;
    _remoteCoordinator = RemoteShellCoordinator(
      relayService: widget.hubRelayService,
      logBuffer: widget.logBuffer,
    );
    _rebuildShellListenable();
    _applySettingsToDraft(s);

    // Instant 0% idle CPU cold restore of persisted SQLite session headers
    // (entries hydrate lazily on first open for < 1 s startup at scale).
    widget.sessionManager.restoreFromDatabase(
      executableOverrideFor: (agentId) =>
          widget.settingsService.settings.executableOverrideFor(agentId),
      onPermissionRequested: _handlePermissionNotification,
      lazyLoadEntries: true,
    );

    _dropBridge = WindowDropBridge();
    widget.localApiService?.pendingDispatches.addListener(
      _onPendingCrossSessionDispatchesChanged,
    );
    _floatingQuickPromptAgentId = s.defaultAgentId;
    _quickPromptHostBridge = QuickPromptHostBridge(
      onSubmit: (req) => unawaited(_handleFloatingQuickPromptSubmit(req)),
      onExpandToMain: _handleFloatingQuickPromptExpand,
      onDismissed: _handleFloatingQuickPromptDismissed,
      onSelectTarget: _handleFloatingQuickPromptSelectTarget,
      onSelectAgent: _handleFloatingQuickPromptSelectAgent,
      onRespondPermission: _handleQuickPromptPermissionDecision,
    );
    _quickPromptProcessHost = QuickPromptProcessHost(
      getMainWindowHandle: _quickPromptHostBridge.getMainWindowHandle,
      onSubmit: (req) => unawaited(_handleFloatingQuickPromptSubmit(req)),
      onExpandToMain: _handleFloatingQuickPromptExpand,
      onDismissed: _handleFloatingQuickPromptDismissed,
      onSelectTarget: _handleFloatingQuickPromptSelectTarget,
      onSelectAgent: _handleFloatingQuickPromptSelectAgent,
      onRespondPermission: _handleQuickPromptPermissionDecision,
    );
    _quickPromptHotkey = QuickPromptHotkeyController(
      onTriggered: _toggleQuickPromptMode,
      backend: widget.globalHotkeyBackend,
    );
    if (widget.autoDetectOnInit) {
      unawaited(_initNativeQuickPromptHost());
    }
    widget.commandRegistry.setCustomShortcuts(s.customShortcuts);
    _registerCommands(resolvePolyglotL10n(null));
    _isMaximized = DesktopWindow.current?.isMaximized ?? false;
    if (DesktopWindow.isSupported) {
      try {
        _windowListenerId = WindowManager.instance.addListener(_onWindowEvent);
      } catch (_) {
        // Ignore in headless/test environments.
      }
    }
    if (widget.autoDetectOnInit) {
      _dropBridge.attach();
    }
    if (widget.autoDetectOnInit || widget.globalHotkeyBackend != null) {
      _syncGlobalQuickPromptHotkey();
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (widget.autoDetectOnInit) {
        unawaited(widget.agentRegistry.detectAll());
        unawaited(_refreshSkillsHub());
      }
      if (mounted) _activeComposerFocusNode.requestFocus();
    });
    _lastActiveSessionId = widget.sessionManager.activeSessionId;
    widget.sessionManager.addListener(_onSessionManagerChanged);
    widget.workspaceService.addListener(_onSkillsTriggerChanged);
    widget.settingsService.addListener(_onSettingsChanged);
    widget.browserService?.registerDockedHost(_handleDockedBrowserRequest);
    _petActionSub = widget.petRuntimeService?.actions.listen(_handlePetAction);
  }

  void _handlePetAction(PetActionEvent event) {
    if (!mounted) return;
    switch (event.action) {
      case 'open_chat':
        unawaited(
          _openQuickPromptForSession(
            event.sessionId,
            anchorRect: event.windowRect,
          ),
        );
      case 'drop_files':
        final paths = event.droppedPaths;
        if (paths.isNotEmpty) {
          unawaited(
            _openQuickPromptForSession(
              event.sessionId,
              anchorRect: event.windowRect,
              initialAttachmentPaths: paths,
            ),
          );
        }
      case 'permission_decision':
        final sid = event.sessionId;
        if (sid != null && sid.isNotEmpty) {
          _resolveSessionPermissionDecision(
            sessionId: sid,
            decision: event.permissionDecision ?? 'reject',
            optionId: event.permissionOptionId,
          );
        }
      case 'open_main':
        _handleFloatingQuickPromptExpand(event.sessionId);
    }
  }

  void _handleQuickPromptPermissionDecision(
    QuickPromptPermissionDecision decision,
  ) {
    if (!mounted) return;
    _resolveSessionPermissionDecision(
      sessionId: decision.sessionId,
      decision: decision.decision,
      optionId: decision.optionId,
    );
    if (_floatingQuickPromptVisible) {
      _pushFloatingQuickPromptStateNow();
    }
  }

  void _resolveSessionPermissionDecision({
    required String sessionId,
    required String decision,
    String? optionId,
  }) {
    final session = _findSessionById(sessionId);
    final pending = session?.state.pendingPermission;
    if (session == null || pending == null) return;
    if (optionId != null && optionId.isNotEmpty) {
      session.respondToPermission(PermissionSelected(optionId));
      return;
    }
    switch (decision) {
      case 'allow':
        final opt = pending.request.primaryAllowOption;
        if (opt != null) {
          session.respondToPermission(PermissionSelected(opt.optionId));
        }
      case 'allow_always':
        final opt =
            pending.request.primaryAllowAlwaysOption ??
            pending.request.primaryAllowOption;
        if (opt != null) {
          session.respondToPermission(PermissionSelected(opt.optionId));
        }
      default:
        final rej = pending.request.primaryRejectOption;
        if (rej != null) {
          session.respondToPermission(PermissionSelected(rej.optionId));
        } else {
          session.respondToPermission(const PermissionCancelled());
        }
    }
  }

  void _handleDockedBrowserRequest(String? url) {
    if (!mounted) return;
    _openContextTab(ContextPanelTab.browser);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final locale = Localizations.maybeLocaleOf(context);
    final code = locale?.languageCode ?? 'en';
    if (_registeredCommandsLocaleCode != code) {
      _registeredCommandsLocaleCode = code;
      _registerCommands(context.l10n);
    }
  }

  @override
  void didUpdateWidget(covariant AppShell oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.sessionManager != widget.sessionManager) {
      oldWidget.sessionManager.removeListener(_onSessionManagerChanged);
      _lastActiveSessionId = widget.sessionManager.activeSessionId;
      widget.sessionManager.addListener(_onSessionManagerChanged);
    }
    if (oldWidget.workspaceService != widget.workspaceService) {
      oldWidget.workspaceService.removeListener(_onSkillsTriggerChanged);
      widget.workspaceService.addListener(_onSkillsTriggerChanged);
    }
    if (oldWidget.settingsService != widget.settingsService) {
      oldWidget.settingsService.removeListener(_onSettingsChanged);
      widget.settingsService.addListener(_onSettingsChanged);
      _onSettingsChanged();
    }
    if (oldWidget.hubRelayService != widget.hubRelayService) {
      _remoteCoordinator.updateRelayService(widget.hubRelayService);
    }
    if (oldWidget.sessionManager != widget.sessionManager ||
        oldWidget.workspaceService != widget.workspaceService ||
        oldWidget.settingsService != widget.settingsService ||
        oldWidget.agentRegistry != widget.agentRegistry ||
        oldWidget.commandRegistry != widget.commandRegistry) {
      _rebuildShellListenable();
    }
  }

  void _applySettingsToDraft(AppSettings s) {
    final agentId = s.defaultAgentId;
    _draftAgentId = agentId;
    _draftModelId = s.preferredModelForAgent(agentId);
    _draftThoughtLevel = s.preferredThoughtLevelForAgent(agentId);
    _draftModeId = s.preferredModeForAgent(agentId);
  }

  void _onSettingsChanged() {
    final s = widget.settingsService.settings;
    final nextAgent = s.defaultAgentId;
    final nextModel = s.preferredModelForAgent(nextAgent);
    final nextThought = s.preferredThoughtLevelForAgent(nextAgent);
    final nextMode = s.preferredModeForAgent(nextAgent);
    final draftChanged =
        _draftAgentId != nextAgent ||
        _draftModelId != nextModel ||
        _draftThoughtLevel != nextThought ||
        _draftModeId != nextMode;
    if (draftChanged && mounted) {
      setState(() {
        _draftAgentId = nextAgent;
        _draftModelId = nextModel;
        _draftThoughtLevel = nextThought;
        _draftModeId = nextMode;
      });
    } else if (draftChanged) {
      _draftAgentId = nextAgent;
      _draftModelId = nextModel;
      _draftThoughtLevel = nextThought;
      _draftModeId = nextMode;
    }
    widget.commandRegistry.setCustomShortcuts(s.customShortcuts);
    if (widget.autoDetectOnInit || widget.globalHotkeyBackend != null) {
      _syncGlobalQuickPromptHotkey();
    }
    _scheduleFloatingQuickPromptSync();
    _onSkillsTriggerChanged();
  }

  void _syncGlobalQuickPromptHotkey() {
    final s = widget.settingsService.settings;
    _quickPromptHotkey.sync(
      enabled: s.quickPromptEnabled,
      accelerator: s.quickPromptHotkey.toNativeAccelerator(),
    );
  }

  QuickPromptHotkeyHealth get _quickPromptHealth =>
      switch (_quickPromptHotkey.status.value) {
        QuickPromptHotkeyState.active => QuickPromptHotkeyHealth.active,
        QuickPromptHotkeyState.disabled => QuickPromptHotkeyHealth.disabled,
        QuickPromptHotkeyState.unsupported =>
          QuickPromptHotkeyHealth.unsupported,
        QuickPromptHotkeyState.conflict => QuickPromptHotkeyHealth.conflict,
      };

  void _pruneRetiredFocusNodes() {
    _retiredComposerFocusNodes.removeWhere((node) {
      if (node.context == null) {
        node.dispose();
        return true;
      }
      return false;
    });
  }

  void _onSessionManagerChanged() {
    _pruneRetiredFocusNodes();
    final activeIds = widget.sessionManager.sessions
        .map((s) => s.state.id)
        .toSet();
    final removedIds = _sessionComposerFocusNodes.keys
        .where((id) => !activeIds.contains(id))
        .toList(growable: false);
    for (final id in removedIds) {
      final node = _sessionComposerFocusNodes.remove(id);
      if (node == null) continue;
      if (node.context == null) {
        node.dispose();
      } else {
        _retiredComposerFocusNodes.add(node);
      }
    }

    final nextActiveId = widget.sessionManager.activeSessionId;
    if (nextActiveId != _lastActiveSessionId) {
      _lastActiveSessionId = nextActiveId;
      if (nextActiveId == null && _transcriptSearchOpen) {
        _transcriptSearchOpen = false;
        _transcriptJumpEntryId = null;
      }
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _paletteOpen || _transcriptSearchOpen) return;
        if (ModalRoute.of(context)?.isCurrent == false) return;
        _activeComposerFocusNode.requestFocus();
      });
    }
    if (_floatingQuickPromptVisible) {
      _scheduleFloatingQuickPromptSync();
    }
  }

  void _onSkillsTriggerChanged() {
    final ws = widget.workspaceService.activeWorkspacePath;
    final settings = widget.settingsService.settings;
    final disabled = settings.disabledSkillSources;
    final syncNative = settings.syncHubSkillsToProviders;
    if (ws != _lastSkillsWorkspace ||
        disabled.join(',') != _lastDisabledSkillSources.join(',') ||
        syncNative != _lastSyncHubSkillsToProviders) {
      unawaited(_refreshSkillsHub());
    }
  }

  Future<void> _refreshSkillsHub() async {
    final ws = widget.workspaceService.activeWorkspacePath;
    final settings = widget.settingsService.settings;
    final disabled = settings.disabledSkillSources;
    final syncNative = settings.syncHubSkillsToProviders;
    _lastSkillsWorkspace = ws;
    _lastDisabledSkillSources = List<String>.of(disabled);
    _lastSyncHubSkillsToProviders = syncNative;
    if (syncNative) {
      try {
        await _skillsRegistry.syncHubSkillsToNativeDirs(
          disabledSourceIds: disabled.toSet(),
          refreshAfter: false,
        );
      } catch (_) {}
    }
    await _skillsRegistry.refresh(
      workspacePath: ws,
      disabledSourceIds: disabled.toSet(),
      force: syncNative,
    );
  }

  void _onWindowEvent(WindowEvent event) {
    if (event is WindowMaximizedEvent || event is WindowRestoredEvent) {
      final maximized = DesktopWindow.current?.isMaximized ?? false;
      if (maximized != _isMaximized && mounted) {
        setState(() => _isMaximized = maximized);
      }
    } else if (event is WindowFocusedEvent) {
      if (!_isWindowFocused && mounted) {
        setState(() => _isWindowFocused = true);
      } else {
        _isWindowFocused = true;
      }
      widget.petRuntimeService?.setMainWindowFocused(true);
    } else if (event is WindowBlurredEvent) {
      if (_isWindowFocused && mounted) {
        setState(() => _isWindowFocused = false);
      } else {
        _isWindowFocused = false;
      }
      widget.petRuntimeService?.setMainWindowFocused(false);
    }
  }

  @override
  void dispose() {
    if (_windowListenerId != null) {
      try {
        WindowManager.instance.removeListener(_windowListenerId!);
      } catch (_) {
        // Ignore cleanup errors on exit.
      }
    }
    widget.sessionManager.removeListener(_onSessionManagerChanged);
    _mainlineReadingPosition.dispose();
    widget.localApiService?.pendingDispatches.removeListener(
      _onPendingCrossSessionDispatchesChanged,
    );
    _composerAttachmentInbox.dispose();
    widget.workspaceService.removeListener(_onSkillsTriggerChanged);
    widget.settingsService.removeListener(_onSettingsChanged);
    widget.browserService?.registerDockedHost(null);
    unawaited(_petActionSub?.cancel());
    _petActionSub = null;
    _floatingQuickPromptSyncTimer?.cancel();
    _detachFloatingQuickPromptSession();
    _quickPromptProcessHost.dispose();
    _quickPromptHostBridge.dispose();
    _quickPromptHotkey.dispose();
    _dropBridge.dispose();
    if (_ownsSkillsRegistry) {
      _skillsRegistry.dispose();
    }
    _remoteCoordinator.dispose();
    _composerController.dispose();
    _emptyComposerFocusNode.dispose();
    for (final node in _sessionComposerFocusNodes.values) {
      node.dispose();
    }
    _sessionComposerFocusNodes.clear();
    for (final node in _retiredComposerFocusNodes) {
      node.dispose();
    }
    _retiredComposerFocusNodes.clear();
    super.dispose();
  }

  void _registerCommands(AppLocalizations l10n) {
    widget.commandRegistry.registerAll([
      AppCommand(
        id: 'palette.toggle',
        title: l10n.cmdToggleCommandPalette,
        category: l10n.cmdCatApp,
        searchAliases: 'command palette search actions',
        shortcut: DefaultShortcuts.commandPalette,
        execute: _togglePalette,
      ),
      AppCommand(
        id: 'session.new',
        title: l10n.cmdNewSession,
        category: l10n.cmdCatSession,
        searchAliases: 'new session thread chat',
        shortcut: DefaultShortcuts.newSession,
        execute: _startNewSessionView,
      ),
      AppCommand(
        id: 'session.fork_review',
        title: l10n.cmdForkReview,
        category: l10n.cmdCatSession,
        searchAliases: 'fork review another agent model',
        opensModal: true,
        isEnabled: () => widget.sessionManager.activeSession != null,
        execute: () {
          final active = widget.sessionManager.activeSession;
          if (active != null) unawaited(_openForkReview(active));
        },
      ),
      AppCommand(
        id: 'transcript.find',
        title: l10n.cmdFindInThread,
        category: l10n.cmdCatSession,
        searchAliases: 'find search thread transcript ctrl+f',
        shortcut: DefaultShortcuts.findInThread,
        isEnabled: () => widget.sessionManager.activeSession != null,
        execute: _toggleInThreadSearch,
      ),
      AppCommand(
        id: 'session.export',
        title: l10n.cmdExportMarkdown,
        category: l10n.cmdCatSession,
        searchAliases: 'export markdown transcript save md',
        opensModal: true,
        isEnabled: () => widget.sessionManager.activeSession != null,
        execute: () => unawaited(_openExportDialog()),
      ),
      AppCommand(
        id: 'session.copy_markdown',
        title: l10n.cmdCopyMarkdown,
        category: l10n.cmdCatSession,
        searchAliases: 'copy markdown transcript',
        isEnabled: () => widget.sessionManager.activeSession != null,
        execute: () => unawaited(_copyTranscriptMarkdown()),
      ),
      AppCommand(
        id: 'diagnostics.copy',
        title: l10n.cmdCopyDiagnostics,
        category: l10n.cmdCatApp,
        searchAliases: 'copy redacted diagnostics logs bug report',
        execute: () => unawaited(_copyRedactedDiagnostics()),
      ),
      AppCommand(
        id: 'view.toggle_sidebar',
        title: l10n.cmdToggleSidebar,
        category: l10n.cmdCatView,
        searchAliases: 'toggle sidebar sessions',
        shortcut: DefaultShortcuts.toggleSidebar,
        execute: _toggleSidebar,
      ),
      AppCommand(
        id: 'view.toggle_context_panel',
        title: l10n.cmdToggleContextPanel,
        category: l10n.cmdCatView,
        searchAliases: 'toggle context panel right pane',
        shortcut: DefaultShortcuts.toggleContextPanel,
        execute: _toggleContextPanel,
      ),
      AppCommand(
        id: 'view.open_review',
        title: l10n.cmdOpenReview,
        category: l10n.cmdCatView,
        searchAliases: 'open review preview diff',
        shortcut: DefaultShortcuts.openReview,
        execute: () => _openContextTab(ContextPanelTab.review),
      ),
      AppCommand(
        id: 'view.open_plan',
        title: l10n.cmdOpenPlan,
        category: l10n.cmdCatView,
        searchAliases: 'open plan tab trajectory',
        shortcut: DefaultShortcuts.openPlan,
        execute: () => _openContextTab(ContextPanelTab.plan),
      ),
      AppCommand(
        id: 'view.open_turn_graph',
        title: l10n.turnGraphOpenTooltip,
        category: l10n.cmdCatView,
        searchAliases: 'open turn graph branch broadcast fork reset',
        shortcut: DefaultShortcuts.openTurnGraph,
        execute: () => _openTurnGraph(),
      ),
      AppCommand(
        id: 'view.open_changes',
        title: l10n.cmdOpenChanges,
        category: l10n.cmdCatView,
        searchAliases: 'open changes tab files',
        shortcut: DefaultShortcuts.openChanges,
        execute: () => _openContextTab(ContextPanelTab.changes),
      ),
      AppCommand(
        id: 'view.open_usage',
        title: l10n.cmdOpenUsage,
        category: l10n.cmdCatView,
        searchAliases: 'open usage quota limits',
        shortcut: DefaultShortcuts.openUsage,
        execute: () => _openContextTab(ContextPanelTab.usage),
      ),
      if (widget.browserService != null)
        AppCommand(
          id: 'view.open_browser',
          title: l10n.cmdOpenBrowser,
          category: l10n.cmdCatView,
          searchAliases: 'open browser web webview docked pane',
          execute: () => _openContextTab(ContextPanelTab.browser),
        ),
      AppCommand(
        id: 'view.open_log',
        title: l10n.cmdOpenLog,
        category: l10n.cmdCatView,
        searchAliases: 'open acp log diagnostics stderr',
        shortcut: DefaultShortcuts.openLog,
        isEnabled: () =>
            widget.settingsService.settings.developerDiagnosticsEnabled,
        execute: () => _openContextTab(ContextPanelTab.log),
      ),
      AppCommand(
        id: 'agent.approve_permission',
        title: l10n.cmdApproveOnce,
        category: l10n.cmdCatAgent,
        searchAliases: 'approve permission allow once',
        shortcut: DefaultShortcuts.approvePermission,
        rebindable: false,
        isEnabled: () =>
            widget.sessionManager.activeSession?.state.pendingPermission !=
            null,
        execute: _approvePendingPermission,
      ),
      AppCommand(
        id: 'agent.approve_permission_always',
        title: l10n.cmdApproveAlways,
        category: l10n.cmdCatAgent,
        searchAliases: 'approve permission always workspace',
        shortcut: DefaultShortcuts.approvePermissionAlways,
        rebindable: false,
        isEnabled: () =>
            widget.sessionManager.activeSession?.state.pendingPermission !=
            null,
        execute: _approvePendingPermissionAlways,
      ),
      AppCommand(
        id: 'agent.reject_permission',
        title: l10n.cmdRejectPermission,
        category: l10n.cmdCatAgent,
        searchAliases: 'reject deny permission',
        shortcut: DefaultShortcuts.rejectPermission,
        rebindable: false,
        isEnabled: () =>
            widget.sessionManager.activeSession?.state.pendingPermission !=
            null,
        execute: _rejectPendingPermission,
      ),
      AppCommand(
        id: 'agent.add_custom',
        title: l10n.cmdAddCustomAgent,
        category: l10n.cmdCatAgent,
        searchAliases: 'add custom acp agent provider',
        opensModal: true,
        execute: () => unawaited(_openAddCustomAgent()),
      ),
      AppCommand(
        id: 'agent.recheck',
        title: l10n.cmdRecheckAgents,
        category: l10n.cmdCatAgent,
        searchAliases: 'detect refresh local agents',
        execute: () => widget.agentRegistry.detectAll(),
      ),
      AppCommand(
        id: 'agent.stop',
        title: l10n.cmdStopAgent,
        category: l10n.cmdCatAgent,
        searchAliases: 'stop cancel active turn',
        shortcut: DefaultShortcuts.stopAgent,
        isEnabled: () =>
            widget.sessionManager.activeSession?.state.isBusy ?? false,
        execute: _stopActiveTurn,
      ),
      AppCommand(
        id: 'appearance.toggle_glow',
        title: l10n.cmdToggleGlow,
        category: l10n.cmdCatAppearance,
        searchAliases: 'toggle glow layer bloom',
        execute: () => widget.settingsService.setGlowEffectsEnabled(
          !widget.settingsService.settings.glowEffectsEnabled,
        ),
      ),
      AppCommand(
        id: 'composer.focus',
        title: l10n.cmdFocusComposer,
        category: l10n.cmdCatSession,
        searchAliases: 'focus composer input prompt',
        shortcut: DefaultShortcuts.focusComposer,
        execute: _focusComposer,
      ),
      AppCommand(
        id: 'workspace.open',
        title: l10n.cmdOpenWorkspace,
        category: l10n.cmdCatWorkspace,
        searchAliases: 'open workspace folder directory',
        opensModal: true,
        execute: _pickWorkspaceFolder,
      ),
      AppCommand(
        id: 'app.quick_prompt',
        title: l10n.cmdToggleQuickPrompt,
        category: l10n.cmdCatApp,
        searchAliases: 'quick prompt floating window mini spotlight',
        execute: _toggleQuickPromptMode,
      ),
      if (widget.petRuntimeService != null) ...[
        AppCommand(
          id: 'pet.toggle',
          title: 'Toggle 3D Desktop Pet',
          category: l10n.cmdCatApp,
          searchAliases: 'pet desktop companion godot fox toggle',
          execute: () => unawaited(widget.petRuntimeService!.toggle()),
        ),
        AppCommand(
          id: 'pet.settings',
          title: l10n.settingsTabDesktopPet,
          category: l10n.cmdCatApp,
          searchAliases: 'pet desktop companion settings pack hud sleep godot',
          opensModal: true,
          execute: () => _openSettings(initialTab: SettingsTab.desktopPet),
        ),
      ],
      AppCommand(
        id: 'app.settings',
        title: l10n.cmdOpenSettings,
        category: l10n.cmdCatApp,
        searchAliases: 'open settings preferences',
        opensModal: true,
        shortcut: DefaultShortcuts.openSettings,
        execute: _openSettings,
      ),
      AppCommand(
        id: 'app.settings_shortcuts',
        title: l10n.cmdOpenShortcutsSettings,
        category: l10n.cmdCatApp,
        searchAliases: 'shortcuts keybindings hotkey rebind',
        opensModal: true,
        execute: () => _openSettings(initialTab: SettingsTab.shortcuts),
      ),
      AppCommand(
        id: 'app.settings_agents',
        title: l10n.cmdManageAgents,
        category: l10n.cmdCatApp,
        searchAliases: 'manage acp agents providers',
        opensModal: true,
        execute: () => _openSettings(initialTab: SettingsTab.agents),
      ),
      AppCommand(
        id: 'app.settings_usage',
        title: l10n.cmdOpenUsageSettings,
        category: l10n.cmdCatApp,
        searchAliases: 'account usage limits quota',
        opensModal: true,
        execute: () => _openSettings(initialTab: SettingsTab.usage),
      ),
      AppCommand(
        id: 'settings.skills',
        title: l10n.cmdOpenSkillsSettings,
        category: l10n.cmdCatSkills,
        searchAliases: 'skills hub manage cross provider',
        opensModal: true,
        execute: () => _openSettings(initialTab: SettingsTab.skills),
      ),
      AppCommand(
        id: 'theme.system',
        title: l10n.cmdThemeSystem,
        category: l10n.cmdCatAppearance,
        searchAliases: 'theme follow system',
        execute: () =>
            widget.settingsService.setThemePreference(ThemePreference.system),
      ),
      AppCommand(
        id: 'theme.dark',
        title: l10n.cmdThemeDark,
        category: l10n.cmdCatAppearance,
        searchAliases: 'theme dark deep field',
        execute: () =>
            widget.settingsService.setThemePreference(ThemePreference.dark),
      ),
      AppCommand(
        id: 'settings.web_chips',
        title: l10n.cmdOpenWebChipsSettings,
        category: l10n.cmdCatPlugins,
        opensModal: true,
        execute: () => _openSettings(initialTab: SettingsTab.webChips),
      ),
      if (widget.browserService != null) ...[
        AppCommand(
          id: 'settings.browser',
          title: l10n.cmdOpenBrowserSettings,
          category: l10n.cmdCatPlugins,
          opensModal: true,
          execute: () => _openSettings(initialTab: SettingsTab.browser),
        ),
        AppCommand(
          id: 'browser.open',
          title: l10n.cmdOpenBuiltInBrowser,
          category: l10n.cmdCatPlugins,
          execute: () => unawaited(
            widget.browserService!.openUrl(
              'https://github.com',
              brightness: Theme.of(context).brightness,
            ),
          ),
        ),
      ],
      if (widget.computerUseService != null) ...[
        AppCommand(
          id: 'settings.computer_use',
          title: l10n.cmdOpenComputerUseSettings,
          category: l10n.cmdCatPlugins,
          opensModal: true,
          execute: () => _openSettings(initialTab: SettingsTab.computerUse),
        ),
        AppCommand(
          id: 'computer_use.emergency_stop',
          title: l10n.cmdComputerUseEmergencyStop,
          category: l10n.cmdCatSafety,
          execute: () => widget.computerUseService!.emergencyStop(),
        ),
      ],
      AppCommand(
        id: 'queue.resume',
        title: l10n.cmdResumePromptQueue,
        category: l10n.cmdCatSession,
        isEnabled: () {
          final active =
              _remoteCoordinator.activeMirrorController ??
              widget.sessionManager.activeSession;
          final s = active?.state;
          return s != null && s.hasQueuedPrompts && s.isQueuePaused;
        },
        execute: () {
          final active =
              _remoteCoordinator.activeMirrorController ??
              widget.sessionManager.activeSession;
          if (active != null) {
            unawaited(active.resumeQueue(skillsRegistry: _skillsRegistry));
          }
        },
      ),
      AppCommand(
        id: 'queue.clear',
        title: l10n.cmdClearPromptQueue,
        category: l10n.cmdCatSession,
        isEnabled: () {
          final active =
              _remoteCoordinator.activeMirrorController ??
              widget.sessionManager.activeSession;
          return active?.state.hasQueuedPrompts ?? false;
        },
        execute: () {
          final active =
              _remoteCoordinator.activeMirrorController ??
              widget.sessionManager.activeSession;
          active?.clearQueuedPrompts();
        },
      ),
      AppCommand(
        id: 'theme.light',
        title: l10n.cmdThemeLight,
        category: l10n.cmdCatAppearance,
        searchAliases: 'theme light flight manual',
        execute: () =>
            widget.settingsService.setThemePreference(ThemePreference.light),
      ),
      AppCommand(
        id: 'language.system',
        title: l10n.cmdLanguageSystem,
        category: l10n.cmdCatAppearance,
        searchAliases: 'language locale system',
        execute: () => widget.settingsService.setLocalePreference(
          LocalePreference.system,
        ),
      ),
      AppCommand(
        id: 'language.en',
        title: l10n.cmdLanguageEnglish,
        category: l10n.cmdCatAppearance,
        searchAliases: 'language english en',
        execute: () =>
            widget.settingsService.setLocalePreference(LocalePreference.en),
      ),
      AppCommand(
        id: 'language.zh_hans',
        title: l10n.cmdLanguageZhHans,
        category: l10n.cmdCatAppearance,
        searchAliases: 'language chinese zh-hans 简体中文 中文',
        execute: () =>
            widget.settingsService.setLocalePreference(LocalePreference.zhHans),
      ),
    ]);
  }

  bool get _usesChildProcessQuickPrompt =>
      widget.autoDetectOnInit && _quickPromptProcessHost.isSupported;

  bool get _hasDedicatedFloatingQuickPrompt =>
      _usesChildProcessQuickPrompt || _nativeQuickPromptSupported;

  Future<void> _initNativeQuickPromptHost() async {
    // Strictly lazy: check capability only (never prewarm a second Flutter
    // engine at startup so launch stays < 1 s with ~0% idle RAM/CPU).
    if (_usesChildProcessQuickPrompt) {
      _nativeQuickPromptSupported = false;
      return;
    }
    final supported = await _quickPromptHostBridge.isSupported();
    if (!mounted) return;
    _nativeQuickPromptSupported = supported;
  }

  SessionController? _findSessionById(String? id) {
    if (id == null || id.isEmpty) return null;
    for (final s in widget.sessionManager.sessions) {
      if (s.state.id == id) return s;
    }
    return null;
  }

  void _attachFloatingQuickPromptSession(SessionController? controller) {
    if (identical(_floatingQuickPromptTrackedSession, controller)) return;
    _floatingQuickPromptTrackedSession?.removeListener(
      _scheduleFloatingQuickPromptSync,
    );
    _floatingQuickPromptTrackedSession = controller;
    if (controller != null) {
      controller.ensureEntriesLoaded();
      controller.addListener(_scheduleFloatingQuickPromptSync);
    }
  }

  void _detachFloatingQuickPromptSession() {
    _floatingQuickPromptTrackedSession?.removeListener(
      _scheduleFloatingQuickPromptSync,
    );
    _floatingQuickPromptTrackedSession = null;
  }

  QuickPromptStatePayload _buildFloatingQuickPromptState() {
    final settings = widget.settingsService.settings;
    final target = _findSessionById(_floatingQuickPromptTargetSessionId);
    final state = target?.state;
    final turnView = state != null ? extractQuickPromptTurnView(state) : null;

    final brightness = mounted
        ? Theme.of(context).brightness
        : (settings.themePreference == ThemePreference.light
              ? Brightness.light
              : Brightness.dark);
    final localeCode = switch (settings.localePreference) {
      LocalePreference.en => 'en',
      LocalePreference.zhHans => 'zh',
      LocalePreference.system =>
        mounted
            ? (Localizations.maybeLocaleOf(context)?.languageCode ?? 'en')
            : 'en',
    };

    QuickPromptPermissionDto? pendingPermissionDto;
    final pendingPerm = state?.pendingPermission;
    if (target != null && pendingPerm != null) {
      final req = pendingPerm.request;
      final allow = req.primaryAllowOption;
      final allowAlways = req.primaryAllowAlwaysOption;
      final reject = req.primaryRejectOption;
      pendingPermissionDto = QuickPromptPermissionDto(
        sessionId: target.state.id,
        toolTitle: (req.title ?? req.toolName ?? '').trim(),
        commandPreview: req.commandPreview,
        allowOptionId: allow?.optionId,
        allowLabel: allow?.name,
        allowAlwaysOptionId: allowAlways?.optionId,
        allowAlwaysLabel: allowAlways?.name,
        rejectOptionId: reject?.optionId,
        rejectLabel: reject?.name,
      );
    }

    return QuickPromptStatePayload(
      isDark: brightness == Brightness.dark,
      accentId: settings.accentColorId,
      localeCode: localeCode,
      fileIconThemeId: settings.fileIconThemeId,
      glowEnabled: settings.glowEffectsEnabled,
      targetSessionId: target?.state.id,
      selectedAgentId: target?.profile.id ?? _floatingQuickPromptAgentId,
      sessions: widget.sessionManager.sessions
          .take(12)
          .map(
            (s) => QuickPromptSessionItem(
              id: s.state.id,
              title: s.state.displayTitle,
              agentId: s.profile.id,
              workspacePath: s.state.workspacePath,
              isBusy: s.state.isBusy,
            ),
          )
          .toList(growable: false),
      agents: widget.agentRegistry.adapters
          .map((a) => QuickPromptAgentItem(id: a.id, name: a.name))
          .toList(growable: false),
      latestAssistantMarkdown: turnView?.latestAssistantMarkdown,
      isBusy: state?.isBusy ?? false,
      liveState: turnView?.liveState,
      liveStatus: turnView?.liveStatus,
      liveSteps: turnView?.liveSteps ?? const <QuickPromptActivityStep>[],
      hasPendingPermission: pendingPerm != null,
      hasPendingQuestion: state?.pendingQuestion != null,
      pendingPermission: pendingPermissionDto,
      errorMessage: state?.error?.message,
    );
  }

  void _pushFloatingQuickPromptStateNow() {
    final payload = _buildFloatingQuickPromptState();
    if (_usesChildProcessQuickPrompt) {
      unawaited(_quickPromptProcessHost.pushState(payload));
    } else if (_nativeQuickPromptSupported) {
      unawaited(_quickPromptHostBridge.pushState(payload));
    }
  }

  void _scheduleFloatingQuickPromptSync() {
    if (!mounted ||
        !_hasDedicatedFloatingQuickPrompt ||
        !_floatingQuickPromptVisible) {
      return;
    }
    if (_floatingQuickPromptSyncTimer?.isActive ?? false) return;
    _floatingQuickPromptSyncTimer = Timer(
      const Duration(milliseconds: 32),
      () {
        _floatingQuickPromptSyncTimer = null;
        if (!mounted || !_floatingQuickPromptVisible) return;
        _pushFloatingQuickPromptStateNow();
      },
    );
  }

  Future<void> _toggleFloatingQuickPrompt() async {
    if (!mounted) return;
    if (_floatingQuickPromptVisible) {
      _floatingQuickPromptVisible = false;
      _floatingQuickPromptSyncTimer?.cancel();
      _detachFloatingQuickPromptSession();
      if (_usesChildProcessQuickPrompt) {
        await _quickPromptProcessHost.hide();
      } else {
        await _quickPromptHostBridge.hide();
      }
      return;
    }

    final settings = widget.settingsService.settings;
    final initialTarget =
        settings.quickPromptTargetMode == QuickPromptTargetMode.newGeneral
        ? null
        : (widget.sessionManager.activeSessionId ??
              widget.sessionManager.sessions.firstOrNull?.state.id);
    _floatingQuickPromptTargetSessionId = initialTarget;
    _floatingQuickPromptAgentId = settings.defaultAgentId;
    final targetController = _findSessionById(initialTarget);
    _attachFloatingQuickPromptSession(targetController);
    final payload = _buildFloatingQuickPromptState();
    _floatingQuickPromptVisible = true;
    final shown = _usesChildProcessQuickPrompt
        ? await _quickPromptProcessHost.show(
            state: payload,
            height: payload.preferredHeight,
          )
        : await _quickPromptHostBridge.show(
            state: payload,
            height: payload.preferredHeight,
          );
    if (!shown && mounted) {
      _floatingQuickPromptVisible = false;
      _detachFloatingQuickPromptSession();
      // Graceful fallback to single-engine Quick-Prompt mode if the floating
      // process/panel failed to launch on this host.
      _enterFallbackQuickPromptMode();
    }
  }

  Future<void> _openQuickPromptForSession(
    String? sessionId, {
    List<int>? anchorRect,
    List<String>? initialAttachmentPaths,
  }) async {
    if (!mounted) return;
    final targetId = (sessionId != null && sessionId.isNotEmpty)
        ? sessionId
        : (widget.sessionManager.activeSessionId ??
              widget.sessionManager.sessions.firstOrNull?.state.id);
    final hasAttachments =
        initialAttachmentPaths != null && initialAttachmentPaths.isNotEmpty;
    if (!_hasDedicatedFloatingQuickPrompt) {
      _enterFallbackQuickPromptMode(
        initialTargetOverride: targetId,
        initialAttachmentPaths: initialAttachmentPaths,
      );
      return;
    }
    _floatingQuickPromptTargetSessionId = targetId;
    _floatingQuickPromptAgentId = widget.settingsService.settings.defaultAgentId;
    _attachFloatingQuickPromptSession(_findSessionById(targetId));
    final payload = _buildFloatingQuickPromptState();
    final desiredHeight = (!payload.hasResponsePane && hasAttachments)
        ? QuickPromptStatePayload.compactWithAttachmentsHeight
        : payload.preferredHeight;
    _floatingQuickPromptVisible = true;
    final shown = _usesChildProcessQuickPrompt
        ? await _quickPromptProcessHost.show(
            state: payload,
            height: desiredHeight,
            anchorRect: anchorRect,
            initialPaths: initialAttachmentPaths,
          )
        : await _quickPromptHostBridge.show(
            state: payload,
            height: desiredHeight,
            anchorRect: anchorRect,
            initialPaths: initialAttachmentPaths,
          );
    if (!shown && mounted) {
      _floatingQuickPromptVisible = false;
      _detachFloatingQuickPromptSession();
      _enterFallbackQuickPromptMode(
        initialTargetOverride: targetId,
        initialAttachmentPaths: initialAttachmentPaths,
      );
    }
  }

  Future<void> _handleFloatingQuickPromptSubmit(
    QuickPromptSubmitRequest req,
  ) async {
    if (!mounted) return;
    final attachments = <ComposerAttachment>[];
    for (final dto in req.attachments) {
      final kind = switch (dto.kind) {
        'folder' => ComposerAttachmentKind.folder,
        'image' => ComposerAttachmentKind.image,
        _ => ComposerAttachmentKind.file,
      };
      final bytes = dto.bytesBase64 != null
          ? base64Decode(dto.bytesBase64!)
          : null;
      attachments.add(
        ComposerAttachment(
          id: dto.id,
          kind: kind,
          displayName: dto.displayName,
          path: dto.path,
          relativePath: dto.relativePath,
          mimeType: dto.mimeType,
          bytes: bytes,
          byteSize: dto.byteSize ?? bytes?.length,
        ),
      );
    }

    final controller = await _submitFromQuickPrompt(
      text: req.text,
      attachments: attachments,
      targetSessionId: req.targetSessionId,
      agentId: req.agentId,
    );
    if (!mounted) return;
    if (controller != null) {
      _floatingQuickPromptTargetSessionId = controller.state.id;
      _attachFloatingQuickPromptSession(controller);
    }
    if (_floatingQuickPromptVisible) {
      _pushFloatingQuickPromptStateNow();
    }
  }

  void _handleFloatingQuickPromptExpand(String? sessionId) {
    if (!mounted) return;
    _floatingQuickPromptVisible = false;
    _floatingQuickPromptSyncTimer?.cancel();
    _detachFloatingQuickPromptSession();
    if (_usesChildProcessQuickPrompt) {
      unawaited(_quickPromptHostBridge.focusMainWindow());
    }
    if (sessionId != null && sessionId.isNotEmpty) {
      widget.sessionManager.selectSession(sessionId);
    }
    if (_paletteOpen) {
      setState(() => _paletteOpen = false);
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !_paletteOpen && !_quickPromptMode) {
        _activeComposerFocusNode.requestFocus();
      }
    });
  }

  void _handleFloatingQuickPromptDismissed() {
    _floatingQuickPromptVisible = false;
    _floatingQuickPromptSyncTimer?.cancel();
    _detachFloatingQuickPromptSession();
  }

  void _handleFloatingQuickPromptSelectTarget(String? sessionId) {
    if (!mounted) return;
    _floatingQuickPromptTargetSessionId = sessionId;
    _attachFloatingQuickPromptSession(_findSessionById(sessionId));
    if (_floatingQuickPromptVisible) {
      _pushFloatingQuickPromptStateNow();
    }
  }

  void _handleFloatingQuickPromptSelectAgent(String agentId) {
    if (!mounted) return;
    _floatingQuickPromptAgentId = agentId;
    if (_floatingQuickPromptVisible) {
      _pushFloatingQuickPromptStateNow();
    }
  }

  void _enterFallbackQuickPromptMode({
    String? initialTargetOverride,
    List<String>? initialAttachmentPaths,
  }) {
    if (!mounted) return;
    final settings = widget.settingsService.settings;
    final initialTarget =
        initialTargetOverride ??
        (settings.quickPromptTargetMode == QuickPromptTargetMode.newGeneral
            ? null
            : (widget.sessionManager.activeSessionId ??
                  widget.sessionManager.sessions.firstOrNull?.state.id));
    final initialSession = _findSessionById(initialTarget);
    initialSession?.ensureEntriesLoaded();
    final attachments = initialAttachmentPaths ?? const <String>[];
    final baseHeight = QuickPromptWindow.preferredHeightFor(
      initialSession?.state,
    );
    final initialHeight =
        attachments.isNotEmpty &&
            baseHeight < QuickPromptStatePayload.compactWithAttachmentsHeight
        ? QuickPromptStatePayload.compactWithAttachmentsHeight
        : baseHeight;
    final snapshot = widget.autoDetectOnInit
        ? DesktopWindow.captureQuickPromptSnapshot()
        : null;
    setState(() {
      _paletteOpen = false;
      _quickPromptWindowSnapshot = snapshot;
      _quickPromptInitialSessionId = initialTarget;
      _quickPromptInitialAttachments = List<String>.unmodifiable(attachments);
      _quickPromptInitialHeight = initialHeight;
      _quickPromptMode = true;
    });
    if (widget.autoDetectOnInit) {
      DesktopWindow.enterQuickPromptMode(
        snapshot: snapshot,
        height: initialHeight,
      );
    }
  }

  void _toggleQuickPromptMode() {
    if (!mounted) return;
    // Prefer the dedicated floating window (isolated child process on Windows,
    // lazy borderless NSPanel on macOS) so the main workbench stays untouched.
    if (_hasDedicatedFloatingQuickPrompt) {
      unawaited(_toggleFloatingQuickPrompt());
      return;
    }
    if (_quickPromptMode) {
      _exitQuickPromptMode(expandToMain: false);
      return;
    }
    _enterFallbackQuickPromptMode();
  }

  void _exitQuickPromptMode({
    required bool expandToMain,
    String? selectSessionId,
  }) {
    if (!mounted || !_quickPromptMode) return;
    final snapshot = _quickPromptWindowSnapshot;
    if (expandToMain && selectSessionId != null) {
      widget.sessionManager.selectSession(selectSessionId);
    }
    setState(() {
      _quickPromptMode = false;
      _quickPromptWindowSnapshot = null;
      _quickPromptInitialAttachments = const <String>[];
    });
    if (widget.autoDetectOnInit) {
      DesktopWindow.exitQuickPromptMode(snapshot, expandToMain: expandToMain);
    }
    if (expandToMain) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !_paletteOpen && !_quickPromptMode) {
          _activeComposerFocusNode.requestFocus();
        }
      });
    }
  }

  Future<SessionController?> _submitFromQuickPrompt({
    required String text,
    required List<ComposerAttachment> attachments,
    required String? targetSessionId,
    required String agentId,
  }) async {
    SessionController? controller;
    if (targetSessionId != null) {
      for (final s in widget.sessionManager.sessions) {
        if (s.state.id == targetSessionId) {
          controller = s;
          break;
        }
      }
    }
    if (controller == null) {
      final adapter =
          widget.agentRegistry.adapterById(agentId) ??
          widget.agentRegistry.defaultAdapter;
      final settings = widget.settingsService.settings;
      controller = widget.sessionManager.createSession(
        profile: adapter.profile,
        workspacePath: '',
        executableOverride: settings.executableOverrideFor(adapter.id),
        autoCancelPermissions: false,
        preferredModelId: settings.preferredModelForAgent(adapter.id),
        preferredThoughtLevel: settings.preferredThoughtLevelForAgent(
          adapter.id,
        ),
        preferredModeId: settings.preferredModeForAgent(adapter.id),
        onPermissionRequested: _handlePermissionNotification,
      );
    } else {
      widget.sessionManager.selectSession(controller.state.id);
    }
    unawaited(
      controller.sendPrompt(
        text,
        attachments: attachments,
        skillsRegistry: _skillsRegistry,
      ),
    );
    return controller;
  }

  void _toggleSidebar() {
    final currentlyVisible = _effectiveSidebarOpenAt(_lastShellWidth);
    setState(() {
      _sidebarOpen = !currentlyVisible;
      if (_sidebarOpen) {
        _lastOpenedPanel = _PanelSide.sidebar;
        if (_lastShellWidth < _dockBothPanelsMinWidth) {
          _contextPanelOpen = false;
        }
      } else if (_lastShellWidth < _dockBothPanelsMinWidth) {
        _contextPanelOpen = false;
      }
    });
  }

  void _toggleContextPanel() {
    final currentlyVisible = _effectiveContextOpenAt(_lastShellWidth);
    setState(() {
      _contextPanelOpen = !currentlyVisible;
      if (_contextPanelOpen) {
        _lastOpenedPanel = _PanelSide.context;
        if (_lastShellWidth < _dockBothPanelsMinWidth) {
          _sidebarOpen = false;
        }
      } else if (_lastShellWidth < _dockBothPanelsMinWidth) {
        _sidebarOpen = false;
      }
    });
  }

  void _togglePalette() {
    if (_paletteOpen) {
      _dismissPalette(restoreComposerFocus: true);
    } else {
      setState(() => _paletteOpen = true);
    }
  }

  void _dismissPalette({required bool restoreComposerFocus}) {
    if (!_paletteOpen) return;
    setState(() => _paletteOpen = false);
    if (restoreComposerFocus) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !_paletteOpen && !_transcriptSearchOpen) {
          _activeComposerFocusNode.requestFocus();
        }
      });
    }
  }

  void _openContextTab(
    ContextPanelTab tab, {
    String? focusReviewToolCallId,
  }) {
    if (tab == ContextPanelTab.log &&
        !widget.settingsService.settings.developerDiagnosticsEnabled) {
      return;
    }
    setState(() {
      _contextPanelTab = tab;
      _contextPanelOpen = true;
      _lastOpenedPanel = _PanelSide.context;
      if (focusReviewToolCallId != null) {
        _focusedReviewToolCallId = focusReviewToolCallId;
        _reviewFocusRevision++;
      }
      if (_lastShellWidth < _dockBothPanelsMinWidth) {
        _sidebarOpen = false;
      }
    });
  }

  void _openLogPanel() => _openContextTab(ContextPanelTab.log);

  void _openPlanPanel() => _openContextTab(ContextPanelTab.plan);

  void _openTurnGraph([String? targetSessionId, String? targetBranchId]) {
    final cleanSessionId = targetSessionId?.trim();
    if (cleanSessionId != null && cleanSessionId.isNotEmpty) {
      final currentSessionId =
          _remoteCoordinator.activeSession?.sessionId ??
          widget.sessionManager.activeSessionId;
      if (currentSessionId != cleanSessionId) {
        if (widget.sessionManager.sessionById(cleanSessionId) != null) {
          _clearActiveRemoteSession();
          widget.sessionManager.selectSession(cleanSessionId);
        } else {
          final remoteHit = _remoteCoordinator.findRemoteSessionById(
            cleanSessionId,
          );
          if (remoteHit != null) {
            _selectRemoteSession(remoteHit.nodeId, remoteHit.sessionId);
          }
        }
      }
    }
    setState(() {
      _contextPanelTab = ContextPanelTab.graph;
      _contextPanelOpen = true;
      final cleanBranch = targetBranchId?.trim();
      if (cleanBranch != null && cleanBranch.isNotEmpty) {
        _focusedBranchId = cleanBranch;
        _branchFocusRevision++;
      } else if (cleanSessionId != null && cleanSessionId.isNotEmpty) {
        _focusedBranchId = null;
        _branchFocusRevision++;
      }
    });
  }

  void _requestInlineFork(ComposerForkAnchor anchor) {
    setState(() {
      _pendingForkAnchor = anchor;
      _pendingForkRevision++;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _activeComposerFocusNode.requestFocus();
    });
  }

  void _prefillComposer(String text) {
    _composerController.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _activeComposerFocusNode.requestFocus();
    });
  }

  void _jumpToTranscriptEntry(String entryId) {
    if (entryId.isEmpty) return;
    setState(() {
      _directJumpEntryId = entryId;
      _directJumpRevision++;
    });
  }

  void _openDiffInReview(String toolCallId) => _openContextTab(
    ContextPanelTab.review,
    focusReviewToolCallId: toolCallId,
  );

  static String _normalizeImageSource(String raw) {
    final trimmed = raw.trim();
    final lower = trimmed.toLowerCase();
    if (lower.startsWith('data:') ||
        lower.startsWith('http://') ||
        lower.startsWith('https://')) {
      return trimmed;
    }
    final dataIdx = lower.indexOf('data:image');
    if (dataIdx > 0) {
      return trimmed.substring(dataIdx).replaceAll('\\', '/');
    }
    return trimmed;
  }

  void _openInReviewPreview(FilePreviewRequest request) {
    setState(() {
      _activePreviewRequest = request;
      _previewRequestRevision++;
      _contextPanelTab = ContextPanelTab.review;
      _contextPanelOpen = true;
      _lastOpenedPanel = _PanelSide.context;
      if (_lastShellWidth < _dockBothPanelsMinWidth) {
        _sidebarOpen = false;
      }
    });
  }

  void _openFileLink(FileLinkTarget target) {
    final settings = widget.settingsService.settings;
    final remoteCtx = _remoteCoordinator.resolvePreviewContext(
      _activePreviewRequest,
    );
    final isRemoteTarget = remoteCtx.isRemote;
    final ws = isRemoteTarget
        ? remoteCtx.workspacePath
        : (widget.sessionManager.activeSession?.state.workspacePath ??
              widget.workspaceService.activeWorkspacePath);
    final normalized = _normalizeImageSource(target.path);
    final lower = normalized.toLowerCase();
    final isRemoteOrData =
        lower.startsWith('http://') ||
        lower.startsWith('https://') ||
        lower.startsWith('data:');
    final desc = FilePreviewDescriptor.fromPath(normalized);
    final isImageTarget =
        desc.isImage ||
        desc.isSvg ||
        lower.startsWith('data:image/') ||
        PolyglotImageCodec.isSvgSource(normalized);

    if (!isRemoteOrData && !isRemoteTarget) {
      final resolvedLocal = DesktopWindow.resolveLocalPath(
        normalized,
        workspacePath: ws,
      );
      if (FileSystemEntity.isDirectorySync(resolvedLocal)) {
        unawaited(DesktopWindow.openInDefaultApp(resolvedLocal));
        return;
      }
    }

    if (!isRemoteTarget &&
        !settings.openFileLinksInPreview &&
        !isRemoteOrData &&
        !isImageTarget) {
      unawaited(
        DesktopWindow.openInExternalEditor(
          target.path,
          workspacePath: ws,
          line: target.startLine,
          editorCommandTemplate: settings.effectiveExternalEditorCommand,
        ),
      );
      return;
    }

    _openInReviewPreview(
      FilePreviewRequest(
        path: normalized,
        workspacePath: ws,
        startLine: target.startLine,
        endLine: target.endLine,
        remoteNodeId: isRemoteOrData ? null : remoteCtx.nodeId,
        remoteNodeName: isRemoteOrData ? null : remoteCtx.nodeName,
        displayNameOverride: PolyglotImageCodec.isDataUri(normalized)
            ? PolyglotImageCodec.displayNameForDataUri(normalized)
            : null,
      ),
    );
  }

  void _openImageLightboxItems(
    List<LightboxImageItem> items, {
    int initialIndex = 0,
  }) {
    if (items.isEmpty) return;
    final remoteCtx = _remoteCoordinator.resolvePreviewContext(
      _activePreviewRequest,
    );
    final isRemoteTarget = remoteCtx.isRemote;
    final ws = isRemoteTarget
        ? remoteCtx.workspacePath
        : (widget.sessionManager.activeSession?.state.workspacePath ??
              widget.workspaceService.activeWorkspacePath);
    final safeIndex = initialIndex.clamp(0, items.length - 1);
    final item = items[safeIndex];
    final rawSource = (item.url != null && item.url!.trim().isNotEmpty)
        ? _normalizeImageSource(item.url!)
        : (item.path != null && item.path!.trim().isNotEmpty)
        ? _normalizeImageSource(item.path!)
        : item.effectiveDisplayName;
    final isRemoteUrlOrData =
        PolyglotImageCodec.isRemoteUrl(rawSource) ||
        PolyglotImageCodec.isDataUri(rawSource);

    _openInReviewPreview(
      FilePreviewRequest(
        path: rawSource,
        workspacePath: ws,
        inlineBytes: item.bytes,
        remoteNodeId: isRemoteUrlOrData ? null : remoteCtx.nodeId,
        remoteNodeName: isRemoteUrlOrData ? null : remoteCtx.nodeName,
        displayNameOverride: item.effectiveDisplayName,
      ),
    );
  }

  void _openSingleImageLightbox(
    String pathOrUrl, {
    Uint8List? bytes,
    String? displayName,
  }) {
    final normalized = _normalizeImageSource(pathOrUrl);
    final isRemoteOrData =
        PolyglotImageCodec.isRemoteUrl(normalized) ||
        PolyglotImageCodec.isDataUri(normalized);
    final remoteCtx = _remoteCoordinator.resolvePreviewContext(
      _activePreviewRequest,
    );
    if (bytes == null &&
        !isRemoteOrData &&
        remoteCtx.isRemote &&
        _remoteCoordinator.isConnected) {
      unawaited(() async {
        final item = await _remoteCoordinator.loadRemoteLightboxItem(
          normalizedPath: normalized,
          previewContext: remoteCtx,
          displayName: displayName,
        );
        if (!mounted || item == null) return;
        await ImageLightboxDialog.show(
          context,
          items: [item],
          initialIndex: 0,
          workspacePath: remoteCtx.workspacePath,
          settings: widget.settingsService.settings,
        );
      }());
      return;
    }
    final ws =
        widget.sessionManager.activeSession?.state.workspacePath ??
        widget.workspaceService.activeWorkspacePath;
    unawaited(
      ImageLightboxDialog.show(
        context,
        items: [
          LightboxImageItem(
            displayName:
                displayName ??
                (PolyglotImageCodec.isDataUri(normalized)
                    ? PolyglotImageCodec.displayNameForDataUri(normalized)
                    : normalized.split(RegExp(r'[/\\]')).last),
            path: (isRemoteOrData || remoteCtx.isRemote)
                ? null
                : DesktopWindow.resolveLocalPath(
                    normalized,
                    workspacePath: ws,
                  ),
            url: isRemoteOrData ? normalized : null,
            bytes: bytes,
          ),
        ],
        initialIndex: 0,
        workspacePath: ws,
        settings: widget.settingsService.settings,
      ),
    );
  }

  void _handlePermissionNotification(PermissionRequest request) {
    if (_isWindowFocused) return;
    final l10n = mounted ? context.l10n : resolvePolyglotL10n(null);
    final detail =
        request.title ??
        request.commandPreview ??
        l10n.approvalNotificationFallback;
    unawaited(
      DesktopNotifier.notify(
        title: l10n.approvalNotificationTitle,
        body: detail,
      ),
    );
  }

  void _approvePendingPermission() {
    final session = widget.sessionManager.activeSession;
    final pending = session?.state.pendingPermission;
    if (session == null || pending == null) return;
    final allow = pending.request.primaryAllowOption;
    if (allow != null) {
      session.respondToPermission(PermissionSelected(allow.optionId));
    }
  }

  void _approvePendingPermissionAlways() {
    final session = widget.sessionManager.activeSession;
    final pending = session?.state.pendingPermission;
    if (session == null || pending == null) return;
    final allow =
        pending.request.primaryAllowAlwaysOption ??
        pending.request.primaryAllowOption;
    if (allow != null) {
      session.respondToPermission(PermissionSelected(allow.optionId));
    }
  }

  void _rejectPendingPermission() {
    final session = widget.sessionManager.activeSession;
    final pending = session?.state.pendingPermission;
    if (session == null || pending == null) return;
    final reject = pending.request.primaryRejectOption;
    if (reject != null) {
      session.respondToPermission(PermissionSelected(reject.optionId));
    } else {
      session.respondToPermission(const PermissionCancelled());
    }
  }

  void _selectDraftProviderModel(String agentId, String? modelId) {
    final settings = widget.settingsService.settings;
    final sameAgent = agentId == _effectiveDraftAgentId;
    final cached = widget.agentRegistry.capabilitiesFor(agentId);
    final rawModelOpt = cached?.optionForSlot(AgentConfigSlot.model);
    final savedModelForAgent = settings.preferredModelForAgent(agentId);
    final effectiveModelId =
        modelId ??
        (savedModelForAgent != null &&
                (rawModelOpt == null ||
                    rawModelOpt.options.any(
                      (o) => o.value == savedModelForAgent,
                    ))
            ? savedModelForAgent
            : rawModelOpt?.currentValue);

    final thoughtOpt = cached?.thoughtLevelForModel(effectiveModelId);
    final desiredThought = sameAgent
        ? (_draftThoughtLevel ?? settings.preferredThoughtLevelForAgent(agentId))
        : settings.preferredThoughtLevelForAgent(agentId);
    final nextThoughtLevel = thoughtOpt == null
        ? desiredThought
        : AgentAdapter.resolvePreferredThoughtLevel(thoughtOpt, desiredThought);

    final modeOpt = cached?.optionForSlot(AgentConfigSlot.mode);
    final desiredMode = sameAgent
        ? (_draftModeId ?? settings.preferredModeForAgent(agentId))
        : settings.preferredModeForAgent(agentId);
    final nextModeId = desiredMode == SessionSnapshot.bypassPermissionsModeId
        ? SessionSnapshot.bypassPermissionsModeId
        : (AgentAdapter.resolvePreferredModeId(modeOpt, desiredMode) ??
              desiredMode);

    setState(() {
      _draftAgentId = agentId;
      _draftModelId = effectiveModelId;
      _draftThoughtLevel = nextThoughtLevel;
      _draftModeId = nextModeId;
    });
    unawaited(widget.settingsService.setDefaultAgentId(agentId));
    if (modelId != null) {
      unawaited(
        widget.settingsService.setPreferredModelId(modelId, agentId: agentId),
      );
    }
    if (cached == null ||
        !cached.hasThoughtLevelMetadataForModel(effectiveModelId)) {
      unawaited(
        widget.agentRegistry.probeModelThoughtLevels(
          agentId,
          workingDirectory: widget.workspaceService.activeWorkspacePath,
        ),
      );
    }
    _remoteCoordinator.onDraftAgentChanged(agentId);
  }

  void _selectSessionModel(SessionController session, String modelId) {
    final cached = widget.agentRegistry.capabilitiesFor(session.profile.id);
    unawaited(
      widget.settingsService.setPreferredModelId(
        modelId,
        agentId: session.profile.id,
      ),
    );
    unawaited(session.selectModel(modelId, cachedCapabilities: cached));
    if (!session.state.isConnected &&
        (cached == null || !cached.hasThoughtLevelMetadataForModel(modelId))) {
      unawaited(
        widget.agentRegistry.probeModelThoughtLevels(
          session.profile.id,
          workingDirectory: session.state.workspacePath,
        ),
      );
    }
  }

  void _switchSessionProviderModel(
    SessionController session,
    String agentId,
    String? modelId,
  ) {
    final adapter = widget.agentRegistry.adapterById(agentId);
    if (adapter == null) return;
    if (agentId == session.profile.id) {
      if (modelId != null) {
        _selectSessionModel(session, modelId);
      }
      return;
    }
    final settings = widget.settingsService.settings;
    final override = settings.executableOverrideFor(agentId);
    final cached = widget.agentRegistry.capabilitiesFor(agentId);
    final effectiveModel = modelId ?? settings.preferredModelForAgent(agentId);
    final targetThought = settings.preferredThoughtLevelForAgent(agentId);
    final targetMode = session.state.bypassPermissions
        ? SessionSnapshot.bypassPermissionsModeId
        : settings.preferredModeForAgent(agentId);
    unawaited(widget.settingsService.setDefaultAgentId(agentId));
    if (modelId != null) {
      unawaited(
        widget.settingsService.setPreferredModelId(modelId, agentId: agentId),
      );
    }
    unawaited(
      session.switchProvider(
        targetProfile: adapter.profile,
        targetModelId: effectiveModel,
        targetThoughtLevel: targetThought,
        targetModeId: targetMode,
        executableOverride: override,
        cachedCapabilities: cached,
      ),
    );
  }

  void _switchRemoteSessionProviderModel(
    SessionController session,
    String agentId,
    String? modelId,
  ) {
    if (agentId == session.profile.id) {
      if (modelId != null && modelId.isNotEmpty) {
        unawaited(session.selectModel(modelId));
      }
      return;
    }
    final remoteAgents =
        _remoteCoordinator.activeNode?.agents ?? const <HubRemoteAgent>[];
    HubRemoteAgent? matched;
    for (final agent in remoteAgents) {
      if (agent.id == agentId) {
        matched = agent;
        break;
      }
    }
    final kind = AgentProviderKind.fromWire(
      (matched != null && matched.providerKind.isNotEmpty)
          ? matched.providerKind
          : agentId,
    );
    final targetProfile = AgentProfile(
      id: agentId,
      name: (matched != null && matched.name.isNotEmpty)
          ? matched.name
          : agentId,
      command: '',
      isBuiltIn: kind != AgentProviderKind.custom,
      providerKind: kind,
    );
    unawaited(
      session.switchProvider(
        targetProfile: targetProfile,
        targetModelId: modelId,
      ),
    );
  }

  void _selectSessionThoughtLevel(SessionController session, String level) {
    unawaited(
      widget.settingsService.setPreferredThoughtLevel(
        level,
        agentId: session.profile.id,
      ),
    );
    unawaited(session.selectThoughtLevel(level));
  }

  void _selectSessionMode(SessionController session, String modeId) {
    unawaited(
      widget.settingsService.setPreferredModeId(
        modeId,
        agentId: session.profile.id,
      ),
    );
    unawaited(session.selectMode(modeId));
  }

  void _focusComposer() {
    if (_paletteOpen) {
      setState(() => _paletteOpen = false);
    }
    _activeComposerFocusNode.requestFocus();
  }

  void _selectRemoteSession(
    String nodeId,
    String sessionId, {
    bool closeFloatingSidebar = false,
  }) {
    _remoteCoordinator.selectSession(nodeId, sessionId);
    if (closeFloatingSidebar && _sidebarOpen) {
      setState(() => _sidebarOpen = false);
    }
  }

  void _clearActiveRemoteSession() => _remoteCoordinator.clearActiveSession();

  Future<void> _createAndSelectRemoteSession(
    String nodeId, {
    String? projectId,
    String? workspacePath,
    bool closeFloatingSidebar = false,
  }) async {
    final created = await _remoteCoordinator.createAndSelectSession(
      nodeId,
      projectId: projectId,
      workspacePath: workspacePath,
    );
    if (created && closeFloatingSidebar && mounted && _sidebarOpen) {
      setState(() => _sidebarOpen = false);
    }
  }

  void _startNewSessionView() {
    _clearActiveRemoteSession();
    final s = widget.settingsService.settings;
    setState(() {
      if (_transcriptSearchOpen) {
        _transcriptSearchOpen = false;
        _transcriptJumpEntryId = null;
      }
      _applySettingsToDraft(s);
    });
    widget.sessionManager.selectSession(null);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !_paletteOpen) {
        _activeComposerFocusNode.requestFocus();
      }
    });
  }

  String _buildRedactedDiagnostics() {
    final active = widget.sessionManager.activeSession?.state;
    return DiagnosticsBundleBuilder.build(
      logBuffer: widget.logBuffer,
      agentRegistry: widget.agentRegistry,
      activeSession: active == null
          ? null
          : DiagnosticsSessionSummary(
              id: active.id,
              agentProfileId: active.agentProfileId,
              modelLabel: active.currentModelLabel ?? active.currentModelId,
              statusName: active.status.name,
              hasWorkspace: active.hasWorkspace,
              workspacePath: active.workspacePath,
              entryCount: active.entries.length,
              diffCount: active.consolidatedDiffs.length,
              planStepCount: active.plan.length,
              activeGoal: active.activeGoal,
              lastErrorMessage: active.error?.message,
            ),
    );
  }

  Future<void> _copyRedactedDiagnostics() async {
    await Clipboard.setData(ClipboardData(text: _buildRedactedDiagnostics()));
  }

  void _openLogsFolder() {
    final logsDir =
        widget.logBuffer.fileSink?.logsDirPath ?? AppPaths.resolve().logsDirPath;
    try {
      Directory(logsDir).createSync(recursive: true);
    } catch (_) {
      // Best-effort directory creation.
    }
    try {
      if (Platform.isWindows) {
        unawaited(Process.start('explorer', [logsDir]));
      } else if (Platform.isMacOS) {
        unawaited(Process.start('open', [logsDir]));
      } else {
        unawaited(Process.start('xdg-open', [logsDir]));
      }
    } catch (_) {
      // Ignore in headless/test environments.
    }
  }

  void _openInThreadSearch({String? query, String? jumpToEntryId}) {
    if (widget.sessionManager.activeSession == null) return;
    setState(() {
      _transcriptSearchOpen = true;
      if (query != null) {
        _transcriptSearchQuery = query;
      }
      _transcriptJumpEntryId = jumpToEntryId;
      _transcriptSearchEpoch++;
    });
  }

  void _toggleInThreadSearch() {
    if (widget.sessionManager.activeSession == null) return;
    if (_transcriptSearchOpen) {
      _closeInThreadSearch();
    } else {
      _openInThreadSearch();
    }
  }

  void _closeInThreadSearch() {
    if (!_transcriptSearchOpen) return;
    setState(() {
      _transcriptSearchOpen = false;
      _transcriptJumpEntryId = null;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !_paletteOpen) {
        _activeComposerFocusNode.requestFocus();
      }
    });
  }

  void _selectSearchHit(
    TranscriptSearchHit hit,
    String query, {
    bool closeFloatingSidebar = false,
  }) {
    setState(() {
      _transcriptSearchOpen = true;
      _transcriptSearchQuery = query;
      _transcriptJumpEntryId = hit.entryId;
      _transcriptSearchEpoch++;
      if (closeFloatingSidebar) {
        _sidebarOpen = false;
      }
    });
    widget.sessionManager.selectSession(hit.sessionId);
  }

  String _resolveAgentDisplayName(String agentId) =>
      widget.agentRegistry.adapterById(agentId)?.name ?? agentId;

  Future<void> _openExportDialog() async {
    final active = widget.sessionManager.activeSession;
    if (active == null) return;
    active.ensureEntriesLoaded();
    if (_paletteOpen) {
      setState(() => _paletteOpen = false);
    }
    active.ensureAllEntriesLoaded();
    await TranscriptExportDialog.show(
      context,
      snapshot: active.state,
      resolveAgentName: _resolveAgentDisplayName,
    );
  }

  Future<void> _copyTranscriptMarkdown() async {
    final active = widget.sessionManager.activeSession;
    if (active == null) return;
    active.ensureEntriesLoaded();
    final md = TranscriptExporter.toMarkdown(
      active.state,
      resolveAgentName: _resolveAgentDisplayName,
    );
    await Clipboard.setData(ClipboardData(text: md));
  }

  void _stopActiveTurn() {
    widget.sessionManager.activeSession?.cancelTurn();
  }

  Future<void> _pickWorkspaceFolder({SessionController? targetSession}) async {
    final initialDir =
        (targetSession != null &&
            targetSession.state.workspacePath.trim().isNotEmpty)
        ? targetSession.state.workspacePath
        : widget.workspaceService.activeWorkspacePath;
    final chosen = await getDirectoryPath(
      initialDirectory: initialDir,
      confirmButtonText: context.l10n.commonSelectWorkspace,
    );
    if (chosen != null && chosen.trim().isNotEmpty) {
      await _selectWorkspace(chosen);
      if (targetSession != null && !targetSession.isRemoteMirror) {
        widget.sessionManager.moveSessionToWorkspace(
          targetSession.state.id,
          chosen,
        );
      }
    }
  }

  Future<void> _selectWorkspace(String path) async {
    if (path.trim().isEmpty) {
      widget.workspaceService.clearActiveWorkspace();
    } else {
      await widget.workspaceService.selectWorkspace(path);
    }
  }

  Future<void> _startNewSessionInFolder(
    String folderPath, {
    required bool closeFloatingSidebar,
  }) async {
    await widget.workspaceService.selectWorkspace(folderPath);
    if (!mounted) return;
    _startNewSessionView();
    if (closeFloatingSidebar) {
      setState(() => _sidebarOpen = false);
    }
  }

  Future<void> _openAddProjectFolderDialog() async {
    if (_paletteOpen) {
      setState(() => _paletteOpen = false);
    }
    await ProjectFolderDialog.showAdd(
      context,
      workspaceService: widget.workspaceService,
    );
  }

  Future<void> _openRenameProjectFolderDialog(ProjectFolder folder) async {
    if (_paletteOpen) {
      setState(() => _paletteOpen = false);
    }
    await ProjectFolderDialog.showRename(
      context,
      workspaceService: widget.workspaceService,
      folder: folder,
    );
  }

  void _handleUniversalSlashCommand(
    String actionId,
    String args,
    SessionController? activeSession,
  ) {
    switch (actionId) {
      case 'fork':
        if (activeSession != null) {
          unawaited(_openForkReview(activeSession));
        }
      case 'usage':
        _openContextTab(ContextPanelTab.usage);
      case 'changes':
        _openContextTab(ContextPanelTab.changes);
      case 'new':
        _startNewSessionView();
      case 'export':
        if (activeSession != null) {
          unawaited(_openExportDialog());
        }
      case 'switch':
        if (!_switchByQuery(args, activeSession)) {
          _openSettings(initialTab: SettingsTab.agents);
        }
    }
  }

  bool _switchByQuery(String rawQuery, SessionController? activeSession) {
    final q = rawQuery.trim().toLowerCase();
    if (q.isEmpty) return false;
    // Match either a provider name/id (e.g. `codex`, `antigravity`) or a model
    // ID/name across all registered providers.
    for (final adapter in widget.agentRegistry.adapters) {
      if (adapter.id.toLowerCase() == q ||
          adapter.name.toLowerCase().contains(q)) {
        if (activeSession != null) {
          _switchSessionProviderModel(activeSession, adapter.id, null);
        } else {
          _selectDraftProviderModel(adapter.id, null);
        }
        return true;
      }
      final modelOpt = widget.agentRegistry
          .capabilitiesFor(adapter.id)
          ?.optionForSlot(AgentConfigSlot.model);
      if (modelOpt != null) {
        for (final choice in modelOpt.options) {
          if (choice.value.toLowerCase().contains(q) ||
              choice.name.toLowerCase().contains(q)) {
            if (activeSession != null) {
              _switchSessionProviderModel(
                activeSession,
                adapter.id,
                choice.value,
              );
            } else {
              _selectDraftProviderModel(adapter.id, choice.value);
            }
            return true;
          }
        }
      }
    }
    return false;
  }

  Future<void> _submitFromEmptyState(
    String text,
    List<ComposerAttachment> attachments,
  ) async {
    if (await _remoteCoordinator.submitFromEmptyState(
      text: text,
      agentId: _effectiveDraftAgentId,
      attachments: attachments,
    )) {
      return;
    }

    // Allow folderless general-chat sessions cleanly without forcing a folder picker.
    final ws = widget.workspaceService.activeWorkspacePath ?? '';

    final adapter =
        widget.agentRegistry.adapterById(_effectiveDraftAgentId) ??
        widget.agentRegistry.defaultAdapter;
    final settings = widget.settingsService.settings;
    final override = settings.executableOverrideFor(adapter.id);
    final controller = widget.sessionManager.createSession(
      profile: adapter.profile,
      workspacePath: ws,
      executableOverride: override,
      autoCancelPermissions: false,
      preferredModelId:
          _draftModelId ?? settings.preferredModelForAgent(adapter.id),
      preferredThoughtLevel:
          _draftThoughtLevel ??
          settings.preferredThoughtLevelForAgent(adapter.id),
      preferredModeId:
          _draftModeId ?? settings.preferredModeForAgent(adapter.id),
      onPermissionRequested: _handlePermissionNotification,
    );
    await controller.sendPrompt(
      text,
      attachments: attachments,
      skillsRegistry: _skillsRegistry,
    );
  }

  Future<void> _broadcastFromEmptyState(
    String text,
    List<BroadcastTargetSlot> targets, {
    required bool autoLand,
    required BranchReturnPolicy returnPolicy,
    required bool singleRound,
    List<ComposerAttachment> attachments = const <ComposerAttachment>[],
  }) async {
    if (await _remoteCoordinator.broadcastFromEmptyState(
      text: text,
      agentId: _effectiveDraftAgentId,
      targets: targets,
      autoLand: autoLand,
      returnPolicy: returnPolicy,
      singleRound: singleRound,
      attachments: attachments,
    )) {
      return;
    }

    final ws = widget.workspaceService.activeWorkspacePath ?? '';
    final primaryId = targets.isNotEmpty
        ? targets.first.agentId
        : _effectiveDraftAgentId;
    final adapter =
        widget.agentRegistry.adapterById(primaryId) ??
        widget.agentRegistry.adapterById(_effectiveDraftAgentId) ??
        widget.agentRegistry.defaultAdapter;
    final settings = widget.settingsService.settings;
    final override = settings.executableOverrideFor(adapter.id);
    final controller = widget.sessionManager.createSession(
      profile: adapter.profile,
      workspacePath: ws,
      executableOverride: override,
      autoCancelPermissions: false,
      preferredModelId:
          _draftModelId ?? settings.preferredModelForAgent(adapter.id),
      preferredThoughtLevel:
          _draftThoughtLevel ??
          settings.preferredThoughtLevelForAgent(adapter.id),
      preferredModeId:
          _draftModeId ?? settings.preferredModeForAgent(adapter.id),
      onPermissionRequested: _handlePermissionNotification,
    );
    await controller.broadcastPrompt(
      prompt: text,
      targets: targets
          .take(kMaxBroadcastTargets)
          .map((s) => s.toBranchTargetSpec())
          .toList(growable: false),
      autoLand: autoLand,
      returnPolicy: returnPolicy,
      maxRounds: returnPolicy.isDirectMode ? 1 : null,
      attachments: attachments,
    );
  }

  Future<void> _runShellFromEmptyState(
    String command, {
    required bool sharedWithAgent,
  }) async {
    if (await _remoteCoordinator.runShellFromEmptyState(
      command: command,
      sharedWithAgent: sharedWithAgent,
      agentId: _effectiveDraftAgentId,
    )) {
      return;
    }
    final ws = widget.workspaceService.activeWorkspacePath ?? '';
    final adapter =
        widget.agentRegistry.adapterById(_effectiveDraftAgentId) ??
        widget.agentRegistry.defaultAdapter;
    final settings = widget.settingsService.settings;
    final override = settings.executableOverrideFor(adapter.id);
    final controller = widget.sessionManager.createSession(
      profile: adapter.profile,
      workspacePath: ws,
      executableOverride: override,
      autoCancelPermissions: false,
      preferredModelId:
          _draftModelId ?? settings.preferredModelForAgent(adapter.id),
      preferredThoughtLevel:
          _draftThoughtLevel ??
          settings.preferredThoughtLevelForAgent(adapter.id),
      preferredModeId:
          _draftModeId ?? settings.preferredModeForAgent(adapter.id),
      onPermissionRequested: _handlePermissionNotification,
    );
    await controller.runLocalShellCommand(
      command,
      sharedWithAgent: sharedWithAgent,
    );
  }

  Future<void> _openForkReview(SessionController session) async {
    if (_paletteOpen) {
      setState(() => _paletteOpen = false);
    }
    final request = await ForkReviewDialog.show(
      context,
      agentRegistry: widget.agentRegistry,
      settingsService: widget.settingsService,
      sourceAgentId: session.profile.id,
      sourceTitle: session.state.title ?? context.l10n.cmdCatSession,
      diffCount: session.state.allDiffs.length,
    );
    if (request == null || !mounted) return;
    final adapter = widget.agentRegistry.adapterById(request.agentId);
    if (adapter == null) return;
    final override = widget.settingsService.settings.executableOverrideFor(
      adapter.id,
    );

    if (request.switchInThread) {
      await session.switchProvider(
        targetProfile: adapter.profile,
        targetModelId: request.modelId,
        targetThoughtLevel: request.thoughtLevel,
        executableOverride: override,
        cachedCapabilities: widget.agentRegistry.capabilitiesFor(adapter.id),
      );
      if (request.prompt.isNotEmpty) {
        _composerController.text = request.prompt;
        _activeComposerFocusNode.requestFocus();
      }
      return;
    }

    await widget.sessionManager.forkForReview(
      source: session,
      reviewerProfile: adapter.profile,
      executableOverride: override,
      modelId: request.modelId,
      thoughtLevel: request.thoughtLevel,
      modeId: request.modeId,
      customPrompt: request.prompt,
      includeSummary: request.includeSummary,
      includeDiffs: request.includeDiffs,
      includeTerminalOutput: request.includeTerminal,
      onPermissionRequested: _handlePermissionNotification,
    );
  }

  Future<void> _openAddCustomAgent() async {
    if (_paletteOpen) {
      setState(() => _paletteOpen = false);
    }
    await CustomAgentDialog.show(
      context,
      agentRegistry: widget.agentRegistry,
      workingDirectory: widget.workspaceService.activeWorkspacePath,
    );
  }

  Future<void> _openAuthenticateForSession(SessionController session) async {
    final adapter =
        widget.agentRegistry.adapterById(session.profile.id) ??
        AgentAdapterFactory.forProfile(session.profile);
    final signedIn = await AgentAuthDialog.show(
      context,
      adapter: adapter,
      agentRegistry: widget.agentRegistry,
      workingDirectory: session.state.hasWorkspace
          ? session.state.workspacePath
          : null,
    );
    if (signedIn == true && mounted) {
      unawaited(session.connect());
    }
  }

  void _draftAgentPrompt(String prompt) {
    final trimmed = prompt.trim();
    if (trimmed.isEmpty) return;
    final cur = _composerController.text;
    final next = cur.trim().isEmpty ? trimmed : '$cur\n\n$trimmed';
    _composerController.value = TextEditingValue(
      text: next,
      selection: TextSelection.collapsed(offset: next.length),
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !_paletteOpen && !_quickPromptMode) {
        _activeComposerFocusNode.requestFocus();
      }
    });
  }

  void _openSettings({SettingsTab initialTab = SettingsTab.appearance}) {
    if (_paletteOpen) {
      setState(() => _paletteOpen = false);
    }
    unawaited(
      SettingsDialog.show(
        context,
        settingsService: widget.settingsService,
        agentRegistry: widget.agentRegistry,
        skillsRegistry: _skillsRegistry,
        commandRegistry: widget.commandRegistry,
        browserService: widget.browserService,
        computerUseService: widget.computerUseService,
        petRuntimeService: widget.petRuntimeService,
        hubRelayService: widget.hubRelayService,
        droppedFilesStream: _dropBridge.droppedPaths,
        webChipYamlPluginManager: widget.webChipYamlPluginManager,
        quickPromptHealth: _quickPromptHealth,
        onOpenQuickPrompt: _toggleQuickPromptMode,
        onPreviewSkill: (skill) => _openFileLink(
          FileLinkTarget(path: skill.skillFilePath),
        ),
        onCopyDiagnostics: _copyRedactedDiagnostics,
        onOpenLogsFolder: _openLogsFolder,
        onDraftAgentPrompt: _draftAgentPrompt,
        onOpenRemoteSession: (nodeId, sessionId) =>
            _selectRemoteSession(nodeId, sessionId),
        onCreateRemoteSession: (nodeId, {projectId, workspacePath}) =>
            _createAndSelectRemoteSession(
              nodeId,
              projectId: projectId,
              workspacePath: workspacePath,
            ),
        nativeAutoCompactEnvVarFor: (agentId) => widget
            .sessionManager
            .acpdEngineBridge
            ?.observedNativeAutoCompactEnvVarFor(agentId),
        onCompactionPoliciesChanged: () =>
            widget.sessionManager.syncCompactionPoliciesForAllSessions(),
        workingDirectory: widget.workspaceService.activeWorkspacePath,
        initialTab: initialTab,
      ),
    );
  }

  Map<ShortcutActivator, VoidCallback> _buildShortcuts() {
    final isMac = Platform.isMacOS;
    final bindings = <ShortcutActivator, VoidCallback>{};
    final claimedSignatures = <String>{};

    for (final command in widget.commandRegistry.commands) {
      if (!command.rebindable) continue;
      final effective = widget.commandRegistry.effectiveShortcutFor(command);
      if (effective == null) continue;
      final activator = ShortcutKeyBridge.toSingleActivator(
        effective,
        isMac: isMac,
      );
      if (activator == null) continue;
      claimedSignatures.add(effective.chordSignature(isMac: isMac));
      bindings[activator] = () {
        if (command.enabled) {
          unawaited(Future<void>.sync(command.execute));
        }
      };
    }

    // Preserve secondary `Ctrl+\` / `⌘\` sidebar alias when not overridden by
    // another custom binding.
    final backslashAlias = ShortcutDescriptor.fromChord(
      keyId: r'\',
      primaryModifier: true,
    );
    if (!claimedSignatures.contains(
      backslashAlias.chordSignature(isMac: isMac),
    )) {
      bindings[SingleActivator(
        LogicalKeyboardKey.backslash,
        meta: isMac,
        control: !isMac,
      )] = _toggleSidebar;
    }

    return bindings;
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;

    final shellContent = ListenableBuilder(
      listenable: _shellListenable,
      builder: (context, _) {
        final activeSession = widget.sessionManager.activeSession;
        final settings = widget.settingsService.settings;
        final showLogTab = settings.developerDiagnosticsEnabled;
        final effectiveContextTab =
            !showLogTab && _contextPanelTab == ContextPanelTab.log
            ? ContextPanelTab.plan
            : _contextPanelTab;

        if (_quickPromptMode) {
          return PolyglotWindowScope(
            isWindowFocused: _isWindowFocused,
            glowEnabled: settings.glowEffectsEnabled,
            fileIconThemeId: settings.fileIconThemeId,
            accentId: settings.accentColorId,
            child: Stack(
              fit: StackFit.expand,
              children: [
                QuickPromptWindow(
                  sessionManager: widget.sessionManager,
                  agentRegistry: widget.agentRegistry,
                  settingsService: widget.settingsService,
                  initialTargetSessionId: _quickPromptInitialSessionId,
                  initialWindowHeight: _quickPromptInitialHeight,
                  initialAttachmentPaths: _quickPromptInitialAttachments,
                  droppedFilesStream: _dropBridge.droppedPaths,
                  onSubmitPrompt: _submitFromQuickPrompt,
                  onExpandToMain: (sessionId) => _exitQuickPromptMode(
                    expandToMain: true,
                    selectSessionId: sessionId,
                  ),
                  onDismiss: () => _exitQuickPromptMode(expandToMain: false),
                  onPreferredHeightChanged: (height) {
                    if (widget.autoDetectOnInit) {
                      DesktopWindow.resizeQuickPromptWindow(height: height);
                    }
                  },
                ),
                _WindowDropOverlay(isDragging: _dropBridge.isDraggingOver),
              ],
            ),
          );
        }

        return CallbackShortcuts(
          bindings: _buildShortcuts(),
          child: FocusScope(
            autofocus: true,
            child: Focus(
              autofocus: true,
              child: Scaffold(
              backgroundColor: colors.bgCanvas,
              body: PolyglotWindowScope(
                isWindowFocused: _isWindowFocused,
                glowEnabled: settings.glowEffectsEnabled,
                fileIconThemeId: settings.fileIconThemeId,
                accentId: settings.accentColorId,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    LayoutBuilder(
                      builder: (context, constraints) {
                        _lastShellWidth = constraints.maxWidth;
                        final width = constraints.maxWidth;
                        final floatPanels = _isFloatingAt(width);
                        final effectiveSidebarOpen = _effectiveSidebarOpenAt(
                          width,
                        );
                        final effectiveContextOpen = _effectiveContextOpenAt(
                          width,
                        );
                        const minCenterWidth = 360.0;
                        final desiredSidebar =
                            _draggingSidebarWidth ?? settings.sidebarWidth;
                        final desiredContext =
                            _draggingContextPanelWidth ??
                            settings.contextPanelWidth;

                        final double sidebarMax = floatPanels
                            ? (width - 48).clamp(
                                SidebarPanel.minWidth,
                                SidebarPanel.maxWidth,
                              )
                            : (width -
                                      minCenterWidth -
                                      (effectiveContextOpen
                                          ? ContextPanel.minWidth
                                          : 0))
                                  .clamp(
                                    SidebarPanel.minWidth,
                                    SidebarPanel.maxWidth,
                                  );
                        final sidebarWidth = desiredSidebar.clamp(
                          SidebarPanel.minWidth,
                          sidebarMax,
                        );

                        final double contextMax = floatPanels
                            ? (width - 48).clamp(
                                ContextPanel.minWidth,
                                ContextPanel.maxWidth,
                              )
                            : (width -
                                      minCenterWidth -
                                      (effectiveSidebarOpen
                                          ? sidebarWidth
                                          : 0))
                                  .clamp(
                                    ContextPanel.minWidth,
                                    ContextPanel.maxWidth,
                                  );
                        final contextPanelWidth = desiredContext.clamp(
                          ContextPanel.minWidth,
                          contextMax,
                        );

                        final remoteController =
                            _remoteCoordinator.activeMirrorController;
                        final effectiveSession =
                            remoteController ?? activeSession;
                        final effectiveKey =
                            _remoteCoordinator.activeSessionKey ??
                            effectiveSession?.state.id;
                        final centerContent = AnimatedSwitcher(
                          duration: PolyglotMotion.normal(context),
                          switchInCurve: PolyglotMotion.easeOut,
                          switchOutCurve: Curves.easeInCubic,
                          layoutBuilder: (currentChild, previousChildren) =>
                              Stack(
                                fit: StackFit.expand,
                                children: [...previousChildren, ?currentChild],
                              ),
                          child: effectiveSession == null
                                ? EmptyStateView(
                                    key: const ValueKey<String>('__empty__'),
                                    hoistedAtmosphere: true,
                                    composerController: _composerController,
                                  composerFocusNode: _emptyComposerFocusNode,
                                  agentRegistry: widget.agentRegistry,
                                  selectedAgentId:
                                      _remoteCoordinator.draftNodeId != null
                                      ? (_remoteCoordinator
                                                .effectiveDraftAgent
                                                ?.id ??
                                            _effectiveDraftAgentId)
                                      : _effectiveDraftAgentId,
                                  selectedModelId:
                                      _remoteCoordinator.draftNodeId != null
                                      ? _remoteCoordinator.draftModelId
                                      : _draftModelId,
                                  selectedThoughtLevel:
                                      _remoteCoordinator.draftNodeId != null
                                      ? _remoteCoordinator.draftThoughtLevel
                                      : _draftThoughtLevel,
                                  selectedModeId:
                                      _remoteCoordinator.draftNodeId != null
                                      ? _remoteCoordinator.draftModeId
                                      : _draftModeId,
                                  workspacePath: widget
                                      .workspaceService
                                      .activeWorkspacePath,
                                  recentWorkspaces: widget.workspaceService
                                      .recentWorkspaces(limit: 20),
                                  remoteNodes: _remoteCoordinator.remoteNodes,
                                  selectedRemoteNodeId:
                                      _remoteCoordinator.draftNodeId,
                                  remoteWorkspacePath:
                                      _remoteCoordinator.draftWorkspacePath,
                                  onSelectRemoteTarget: (
                                    nodeId, {
                                    workspacePath,
                                  }) {
                                    _remoteCoordinator.selectDraftTarget(
                                      nodeId,
                                      workspacePath: workspacePath,
                                      agentId: _effectiveDraftAgentId,
                                    );
                                    if (nodeId == null &&
                                        workspacePath != null) {
                                      unawaited(
                                        _selectWorkspace(workspacePath),
                                      );
                                    }
                                  },
                                  remoteShellAssistant:
                                      _remoteCoordinator.draftShellAssistant,
                                  remoteShellTargetLabel:
                                      _remoteCoordinator.draftShellTargetLabel,
                                  remoteSkills: _remoteCoordinator
                                      .cachedSkillsForDraft(
                                        agentId:
                                            _remoteCoordinator
                                                .effectiveDraftAgent
                                                ?.id ??
                                            _effectiveDraftAgentId,
                                      ),
                                  remoteCommands: _remoteCoordinator
                                      .cachedCommandsForDraft(
                                        agentId:
                                            _remoteCoordinator
                                                .effectiveDraftAgent
                                                ?.id ??
                                            _effectiveDraftAgentId,
                                      ),
                                  onUploadRemoteFile:
                                      _remoteCoordinator.draftFileUploader,
                                  onAbortRemoteFileTransfer: _remoteCoordinator
                                      .draftFileTransferAborter,
                                  onSelectWorkspace: (path) =>
                                      unawaited(_selectWorkspace(path)),
                                  onSelectModel: (id) {
                                    if (_remoteCoordinator.draftNodeId !=
                                        null) {
                                      _remoteCoordinator.selectDraftAgentModel(
                                        _remoteCoordinator
                                                .effectiveDraftAgent
                                                ?.id ??
                                            _effectiveDraftAgentId,
                                        id,
                                      );
                                      return;
                                    }
                                    _selectDraftProviderModel(
                                      _effectiveDraftAgentId,
                                      id,
                                    );
                                  },
                                  onSwitchProviderModel: (agentId, modelId) {
                                    if (_remoteCoordinator.draftNodeId !=
                                        null) {
                                      _remoteCoordinator.selectDraftAgentModel(
                                        agentId,
                                        modelId,
                                      );
                                      return;
                                    }
                                    _selectDraftProviderModel(agentId, modelId);
                                  },
                                  onSelectThoughtLevel: (lvl) {
                                    if (_remoteCoordinator.draftNodeId !=
                                        null) {
                                      _remoteCoordinator
                                          .selectDraftThoughtLevel(lvl);
                                      return;
                                    }
                                    setState(() => _draftThoughtLevel = lvl);
                                    unawaited(
                                      widget.settingsService
                                          .setPreferredThoughtLevel(
                                            lvl,
                                            agentId: _effectiveDraftAgentId,
                                          ),
                                    );
                                  },
                                  onSelectMode: (mode) {
                                    if (_remoteCoordinator.draftNodeId !=
                                        null) {
                                      _remoteCoordinator.selectDraftMode(mode);
                                      return;
                                    }
                                    setState(() => _draftModeId = mode);
                                    unawaited(
                                      widget.settingsService.setPreferredModeId(
                                        mode,
                                        agentId: _effectiveDraftAgentId,
                                      ),
                                    );
                                  },
                                  onSubmitPrompt: (text, attachments) =>
                                      unawaited(
                                        _submitFromEmptyState(
                                          text,
                                          attachments,
                                        ),
                                      ),
                                  onBroadcastPrompt:
                                      (
                                        text,
                                        targets, {
                                        required autoLand,
                                        required returnPolicy,
                                        required singleRound,
                                        attachments =
                                            const <ComposerAttachment>[],
                                      }) => unawaited(
                                        _broadcastFromEmptyState(
                                          text,
                                          targets,
                                          autoLand: autoLand,
                                          returnPolicy: returnPolicy,
                                          singleRound: singleRound,
                                          attachments: attachments,
                                        ),
                                      ),
                                  defaultBroadcastSingleRound:
                                      settings.broadcastSingleRoundDefault,
                                  defaultBranchReturnPolicy:
                                      settings.effectiveUiBranchReturnPolicy,
                                  savedBroadcastTargets:
                                      settings.savedBroadcastTargets,
                                  onSavedBroadcastTargetsChanged: (slots) =>
                                      unawaited(
                                        widget.settingsService
                                            .setSavedBroadcastTargets(slots),
                                      ),
                                  requireBranchBypassConsent:
                                      !settings.branchBypassConsentDismissed,
                                  onDismissBranchBypassConsent: () => unawaited(
                                    widget.settingsService
                                        .setBranchBypassConsentDismissed(true),
                                  ),
                                  onRunShellCommand:
                                      (cmd, {required sharedWithAgent}) =>
                                          unawaited(
                                            _runShellFromEmptyState(
                                              cmd,
                                              sharedWithAgent: sharedWithAgent,
                                            ),
                                          ),
                                  onOpenSettings: _openSettings,
                                  onOpenAgentsSettings: () => _openSettings(
                                    initialTab: SettingsTab.agents,
                                  ),
                                  onAddCustomAgent: () =>
                                      unawaited(_openAddCustomAgent()),
                                  hubSkills: _skillsRegistry.skills,
                                  availableSessions:
                                      _buildAvailableSessionReferences(),
                                  existingSessionIds: _buildExistingSessionIds(),
                                  attachmentInbox: _composerAttachmentInbox,
                                  shellAssistant: widget.shellAssistant,
                                  inputHistory: widget.inputHistory,
                                  droppedFilesStream: _dropBridge.droppedPaths,
                                  onUniversalCommand: (actionId, args) =>
                                      _handleUniversalSlashCommand(
                                        actionId,
                                        args,
                                        null,
                                      ),
                                )
                              : TranscriptView(
                                  key: ValueKey<String>(effectiveKey!),
                                  controller: effectiveSession,
                                  composerController: _composerController,
                                  composerFocusNode: _focusNodeForSession(
                                    effectiveKey,
                                  ),
                                  recentWorkspaces: widget.workspaceService
                                      .recentWorkspaces(limit: 3),
                                  agentRegistry: widget.agentRegistry,
                                  showLogButton: showLogTab,
                                  onOpenLog: _openLogPanel,
                                  onOpenNetworkSettings: () => _openSettings(
                                    initialTab: SettingsTab.network,
                                  ),
                                  onOpenDiffInReview: _openDiffInReview,
                                  onRetryConnect: () => unawaited(
                                    effectiveSession.connect(manualRetry: true),
                                  ),
                                  onCopyDiagnostics: _copyRedactedDiagnostics,
                                  isSearchOpen: _transcriptSearchOpen,
                                  initialSearchQuery: _transcriptSearchQuery,
                                  jumpToEntryId: _transcriptJumpEntryId,
                                  searchRequestEpoch: _transcriptSearchEpoch,
                                  onCloseSearch: _closeInThreadSearch,
                                  onReadingPositionChanged:
                                      (entryId, atBottom) {
                                        final next = (
                                          entryId: entryId,
                                          atBottom: atBottom,
                                        );
                                        if (_mainlineReadingPosition.value !=
                                            next) {
                                          _mainlineReadingPosition.value = next;
                                        }
                                      },
                                  onSelectModel: (id) =>
                                      effectiveSession.isRemoteMirror
                                      ? unawaited(
                                          effectiveSession.selectModel(id),
                                        )
                                      : _selectSessionModel(
                                          effectiveSession,
                                          id,
                                        ),
                                  onSwitchProviderModel: (agentId, modelId) =>
                                      effectiveSession.isRemoteMirror
                                      ? _switchRemoteSessionProviderModel(
                                          effectiveSession,
                                          agentId,
                                          modelId,
                                        )
                                      : _switchSessionProviderModel(
                                          effectiveSession,
                                          agentId,
                                          modelId,
                                        ),
                                  onAddCustomAgent: () =>
                                      unawaited(_openAddCustomAgent()),
                                  onSelectThoughtLevel: (level) =>
                                      effectiveSession.isRemoteMirror
                                      ? unawaited(
                                          effectiveSession.selectThoughtLevel(
                                            level,
                                          ),
                                        )
                                      : _selectSessionThoughtLevel(
                                          effectiveSession,
                                          level,
                                        ),
                                  onToggleFastMode:
                                      effectiveSession.isRemoteMirror
                                      ? null
                                      : (enabled) => unawaited(
                                          effectiveSession.setFastMode(enabled),
                                        ),
                                  onSelectMode: (modeId) =>
                                      effectiveSession.isRemoteMirror
                                      ? unawaited(
                                          effectiveSession.selectMode(modeId),
                                        )
                                      : _selectSessionMode(
                                          effectiveSession,
                                          modeId,
                                        ),
                                  onToggleCollaborationPlan:
                                      effectiveSession.isRemoteMirror
                                      ? null
                                      : (enabled) => unawaited(
                                          effectiveSession
                                              .setCollaborationPlanMode(
                                                enabled,
                                              ),
                                        ),
                                  onAuthenticateAgent:
                                      effectiveSession.isRemoteMirror
                                      ? null
                                      : () => unawaited(
                                          _openAuthenticateForSession(
                                            effectiveSession,
                                          ),
                                        ),
                                  onOpenUsage: () =>
                                      _openContextTab(ContextPanelTab.usage),
                                  onOpenFileLink: _openFileLink,
                                  onOpenImageLightbox: _openImageLightboxItems,
                                  showImageThumbnails:
                                      settings.showImageThumbnails,
                                  showTelemetryStatusBar:
                                      settings.showTelemetryStatusBar,
                                  busySubmitBehavior:
                                      settings.busySubmitBehavior,
                                  defaultBroadcastSingleRound:
                                      settings.broadcastSingleRoundDefault,
                                  defaultBranchReturnPolicy:
                                      settings.effectiveUiBranchReturnPolicy,
                                  savedBroadcastTargets:
                                      settings.savedBroadcastTargets,
                                  onSavedBroadcastTargetsChanged: (slots) =>
                                      unawaited(
                                        widget.settingsService
                                            .setSavedBroadcastTargets(slots),
                                      ),
                                  requireBranchBypassConsent:
                                      !settings.branchBypassConsentDismissed,
                                  onDismissBranchBypassConsent: () => unawaited(
                                    widget.settingsService
                                        .setBranchBypassConsentDismissed(true),
                                  ),
                                  externalForkAnchor: _pendingForkAnchor,
                                  externalForkRevision: _pendingForkRevision,
                                  onOpenTurnGraph: _openTurnGraph,
                                  directJumpEntryId: _directJumpEntryId,
                                  directJumpRevision: _directJumpRevision,
                                  skillsRegistry: _skillsRegistry,
                                  shellAssistant: _remoteCoordinator
                                      .shellAssistantForSession(
                                        effectiveSession,
                                        localFallback: widget.shellAssistant,
                                      ),
                                  remoteShellTargetLabel: _remoteCoordinator
                                      .shellTargetLabelForSession(
                                        effectiveSession,
                                      ),
                                  remoteAgents: effectiveSession.isRemoteMirror
                                      ? _remoteCoordinator.activeNode?.agents
                                      : null,
                                  remoteSkills: _remoteCoordinator
                                      .cachedSkillsForSession(effectiveSession),
                                  remoteCommands: _remoteCoordinator
                                      .cachedCommandsForSession(
                                        effectiveSession,
                                      ),
                                  remoteFileLoader: _remoteCoordinator
                                      .assetLoaderForSession(effectiveSession),
                                  onUploadRemoteFile: _remoteCoordinator
                                      .fileUploaderForSession(effectiveSession),
                                  onAbortRemoteFileTransfer: _remoteCoordinator
                                      .fileTransferAborterForSession(
                                        effectiveSession,
                                      ),
                                  inputHistory: widget.inputHistory,
                                  availableSessions:
                                      _buildAvailableSessionReferences(
                                        excludeSessionId:
                                            effectiveSession.state.id,
                                        excludeRemoteNodeId:
                                            effectiveSession.isRemoteMirror
                                            ? _remoteCoordinator.activeNodeId
                                            : null,
                                      ),
                                  existingSessionIds: _buildExistingSessionIds(),
                                  attachmentInbox: _composerAttachmentInbox,
                                  onOpenSession: (id) {
                                    if (widget.sessionManager.sessionById(id) !=
                                        null) {
                                      _clearActiveRemoteSession();
                                      widget.sessionManager.selectSession(id);
                                      return;
                                    }
                                    final remoteHit = _remoteCoordinator
                                        .findRemoteSessionById(id);
                                    if (remoteHit != null) {
                                      _selectRemoteSession(
                                        remoteHit.nodeId,
                                        remoteHit.sessionId,
                                      );
                                    }
                                  },
                                  hostDeviceName: _remoteCoordinator
                                      .hostDeviceNameFor(effectiveSession),
                                  droppedFilesStream: _dropBridge.droppedPaths,
                                  onUniversalCommand:
                                      effectiveSession.isRemoteMirror
                                        ? null
                                        : (actionId, args) =>
                                              _handleUniversalSlashCommand(
                                                actionId,
                                                args,
                                                effectiveSession,
                                              ),
                                  ),
                        );

                        final sidebar = SidebarPanel(
                          isOpen: effectiveSidebarOpen,
                          sessionManager: widget.sessionManager,
                          workspaceService: widget.workspaceService,
                          hubRelayService: widget.hubRelayService,
                          selectedRemoteSession:
                              _remoteCoordinator.activeSession,
                          onSelectRemoteSession: (nodeId, sessionId) =>
                              _selectRemoteSession(
                                nodeId,
                                sessionId,
                                closeFloatingSidebar: floatPanels,
                              ),
                          onNewRemoteSession:
                              (nodeId, {projectId, workspacePath}) =>
                                  _createAndSelectRemoteSession(
                                    nodeId,
                                    projectId: projectId,
                                    workspacePath: workspacePath,
                                    closeFloatingSidebar: floatPanels,
                                  ),
                          onOpenRelaySettings: () =>
                              _openSettings(initialTab: SettingsTab.relay),
                          agentRegistry: widget.agentRegistry,
                          newSessionShortcutLabel: widget.commandRegistry
                              .effectiveShortcut('session.new')
                              ?.platformLabel,
                          width: sidebarWidth,
                          isResizing: _draggingSidebarWidth != null,
                          elevatedOverlay: floatPanels,
                          onAddProjectFolder: () =>
                              unawaited(_openAddProjectFolderDialog()),
                          onReferenceSession: _referenceSessionInActiveComposer,
                          onReferenceRemoteSession:
                              _referenceRemoteSessionInActiveComposer,
                          onNewSessionInFolder: (folderPath) => unawaited(
                            _startNewSessionInFolder(
                              folderPath,
                              closeFloatingSidebar: floatPanels,
                            ),
                          ),
                          onRenameProjectFolder: (folder) => unawaited(
                            _openRenameProjectFolderDialog(folder),
                          ),
                          onTogglePinProjectFolder: (folder) => unawaited(
                            widget.workspaceService.updateProjectFolder(
                              folder.id,
                              pinned: !folder.pinned,
                            ),
                          ),
                          onRemoveProjectFolder: (folder) => unawaited(
                            widget.workspaceService.removeProjectFolder(
                              folder.id,
                            ),
                          ),
                          onNewSession: () {
                            _startNewSessionView();
                            if (floatPanels) {
                              setState(() => _sidebarOpen = false);
                            }
                          },
                          onSelectSession: (id) {
                            _clearActiveRemoteSession();
                            final changed =
                                widget.sessionManager.activeSessionId != id;
                            if (changed && _transcriptSearchOpen) {
                              setState(() {
                                _transcriptSearchOpen = false;
                                _transcriptJumpEntryId = null;
                              });
                            }
                            widget.sessionManager.selectSession(id);
                            if (floatPanels) {
                              setState(() => _sidebarOpen = false);
                            }
                            if (!changed) {
                              WidgetsBinding.instance.addPostFrameCallback((_) {
                                if (mounted && !_paletteOpen) {
                                  _activeComposerFocusNode.requestFocus();
                                }
                              });
                            }
                          },
                          onSelectSearchHit: (hit, query) => _selectSearchHit(
                            hit,
                            query,
                            closeFloatingSidebar: floatPanels,
                          ),
                          onTogglePinSession:
                              widget.sessionManager.togglePinSession,
                          onCloseSession: (id) => unawaited(
                            widget.sessionManager.closeSession(id),
                          ),
                          onOpenSettings: _openSettings,
                        );

                        final contextPanel = ContextPanel(
                          isOpen: effectiveContextOpen,
                          activeTab: effectiveContextTab,
                          showLogTab: showLogTab,
                          onSelectTab: (tab) =>
                              setState(() => _contextPanelTab = tab),
                          logBuffer: widget.logBuffer,
                          buildDiagnosticsBundle: _buildRedactedDiagnostics,
                          agentRegistry: widget.agentRegistry,
                          activeSession: effectiveSession,
                          focusedReviewToolCallId: _focusedReviewToolCallId,
                          reviewFocusRevision: _reviewFocusRevision,
                          focusedBranchId: _focusedBranchId,
                          branchFocusRevision: _branchFocusRevision,
                          mainlineReadingPosition: _mainlineReadingPosition,
                          onSelectEntry: _jumpToTranscriptEntry,
                          onRequestFork: _requestInlineFork,
                          onPrefillComposer: _prefillComposer,
                          onOpenTurnGraph: _openTurnGraph,
                          remoteAgents:
                              effectiveSession != null &&
                                  effectiveSession.isRemoteMirror
                              ? (_remoteCoordinator.activeNode?.agents ??
                                    const <HubRemoteAgent>[])
                              : const <HubRemoteAgent>[],
                          onInspectDiff: _openDiffInReview,
                          previewRequest: _activePreviewRequest,
                          previewRequestRevision: _previewRequestRevision,
                          onOpenFileLink: _openFileLink,
                          onOpenImageLightbox: _openSingleImageLightbox,
                          settings: settings,
                          settingsService: widget.settingsService,
                          browserService: widget.browserService,
                          remoteFileReader: _remoteCoordinator.fileReader,
                          remoteFileWriter: _remoteCoordinator.fileWriter,
                          remoteNodeId: _remoteCoordinator.activeNodeId,
                          remoteNodeName: _remoteCoordinator.activeNodeName,
                          commandRegistry: widget.commandRegistry,
                          nativeAutoCompactEnvVarFor: (agentId) => widget
                              .sessionManager
                              .acpdEngineBridge
                              ?.observedNativeAutoCompactEnvVarFor(agentId),
                          onOpenAllUsage: () =>
                              _openSettings(initialTab: SettingsTab.usage),
                          onOpenBrowserSettings: () =>
                              _openSettings(initialTab: SettingsTab.browser),
                          width: contextPanelWidth,
                          isResizing: _draggingContextPanelWidth != null,
                          elevatedOverlay: floatPanels,
                        );

                        final sidebarHandle = _PanelResizeHandle(
                          tooltip: context.l10n.dragResizeSidebarTooltip,
                          onDragStart: () => setState(
                            () => _draggingSidebarWidth = sidebarWidth,
                          ),
                          onDragUpdate: (dx) => setState(() {
                            final base = _draggingSidebarWidth ?? sidebarWidth;
                            _draggingSidebarWidth = (base + dx).clamp(
                              SidebarPanel.minWidth,
                              sidebarMax,
                            );
                          }),
                          onDragEnd: () {
                            final finalWidth = _draggingSidebarWidth;
                            setState(() => _draggingSidebarWidth = null);
                            if (finalWidth != null) {
                              unawaited(
                                widget.settingsService.setSidebarWidth(
                                  finalWidth,
                                ),
                              );
                            }
                          },
                          onReset: () {
                            setState(() => _draggingSidebarWidth = null);
                            unawaited(
                              widget.settingsService.setSidebarWidth(
                                AppSettings.defaultSidebarWidth,
                              ),
                            );
                          },
                        );

                        final contextHandle = _PanelResizeHandle(
                          tooltip: context.l10n.dragResizePanelTooltip,
                          onDragStart: () => setState(
                            () =>
                                _draggingContextPanelWidth = contextPanelWidth,
                          ),
                          onDragUpdate: (dx) => setState(() {
                            final base =
                                _draggingContextPanelWidth ?? contextPanelWidth;
                            _draggingContextPanelWidth = (base - dx).clamp(
                              ContextPanel.minWidth,
                              contextMax,
                            );
                          }),
                          onDragEnd: () {
                            final finalWidth = _draggingContextPanelWidth;
                            setState(() => _draggingContextPanelWidth = null);
                            if (finalWidth != null) {
                              unawaited(
                                widget.settingsService.setContextPanelWidth(
                                  finalWidth,
                                ),
                              );
                            }
                          },
                          onReset: () {
                            setState(() => _draggingContextPanelWidth = null);
                            unawaited(
                              widget.settingsService.setContextPanelWidth(
                                AppSettings.defaultContextPanelWidth,
                              ),
                            );
                          },
                        );

                        final anyFloatingOverlayOpen =
                            floatPanels &&
                            (effectiveSidebarOpen || effectiveContextOpen);

                        return AstrodynamicsBackdropStage(
                          active: effectiveSession == null,
                          remoteMode: _remoteCoordinator.draftNodeId != null,
                          pluginId: settings.atmospherePluginId,
                          pluginOptions: settings.atmospherePluginOptions,
                          enableAmbientIdle:
                              effectiveSession == null &&
                              _composerController.text.isEmpty,
                          dimChild: false,
                          child: Column(
                            children: [
                              RepaintBoundary(
                                child: _buildTitleBar(
                                  activeSession,
                                  colors,
                                  isSidebarOpen: effectiveSidebarOpen,
                                  isContextPanelOpen: effectiveContextOpen,
                                ),
                              ),
                              Expanded(
                                child: Stack(
                                  fit: StackFit.expand,
                                  children: [
                                    Positioned.fill(
                                      key: const ValueKey<String>(
                                        'shell-center',
                                      ),
                                      child: AnimatedPadding(
                                        duration:
                                            (_draggingSidebarWidth != null ||
                                                _draggingContextPanelWidth !=
                                                    null)
                                            ? Duration.zero
                                            : PolyglotMotion.normal(context),
                                        curve: PolyglotMotion.easeOut,
                                        padding: EdgeInsets.only(
                                          left:
                                              (!floatPanels &&
                                                  effectiveSidebarOpen)
                                              ? sidebarWidth
                                              : 0,
                                          right:
                                              (!floatPanels &&
                                                  effectiveContextOpen)
                                              ? contextPanelWidth
                                              : 0,
                                        ),
                                        child: RepaintBoundary(
                                          child: centerContent,
                                        ),
                                      ),
                                    ),
                                    if (anyFloatingOverlayOpen)
                                      Positioned.fill(
                                        key: const ValueKey<String>(
                                          'shell-backdrop',
                                        ),
                                        child: GestureDetector(
                                          behavior: HitTestBehavior.opaque,
                                          onTap: () => setState(() {
                                            _sidebarOpen = false;
                                            _contextPanelOpen = false;
                                          }),
                                          child: ColoredBox(
                                            color: Colors.black.withValues(
                                              alpha: context.isDark
                                                  ? 0.34
                                                  : 0.14,
                                            ),
                                          ),
                                        ),
                                      ),
                                    Positioned(
                                      key: const ValueKey<String>(
                                        'shell-sidebar',
                                      ),
                                      top: 0,
                                      bottom: 0,
                                      left: 0,
                                      child: RepaintBoundary(child: sidebar),
                                    ),
                                    if (effectiveSidebarOpen)
                                      Positioned(
                                        key: const ValueKey<String>(
                                          'shell-sidebar-handle',
                                        ),
                                        top: 0,
                                        bottom: 0,
                                        left: sidebarWidth - 4,
                                        child: sidebarHandle,
                                      ),
                                    Positioned(
                                      key: const ValueKey<String>(
                                        'shell-context',
                                      ),
                                      top: 0,
                                      bottom: 0,
                                      right: 0,
                                      child: RepaintBoundary(
                                        child: contextPanel,
                                      ),
                                    ),
                                    if (effectiveContextOpen)
                                      Positioned(
                                        key: const ValueKey<String>(
                                          'shell-context-handle',
                                        ),
                                        top: 0,
                                        bottom: 0,
                                        right: contextPanelWidth - 4,
                                        child: contextHandle,
                                      ),
                                  ],
                                ),
                              ),
                              if (settings.showTelemetryStatusBar)
                                RepaintBoundary(
                                  child: effectiveSession != null
                                      ? ListenableBuilder(
                                          listenable: Listenable.merge([
                                            effectiveSession,
                                            widget.workspaceService,
                                          ]),
                                          builder: (context, _) {
                                            final snap = effectiveSession.state;
                                            final branch =
                                                effectiveSession.isRemoteMirror
                                                ? null
                                                : widget.workspaceService
                                                      .resolveWorkspaceInfo(
                                                        snap.workspacePath,
                                                      )
                                                      ?.branch;
                                            return TelemetryStatusBar(
                                              session: snap,
                                              gitBranch: branch,
                                              remoteNodeLabel:
                                                  effectiveSession
                                                      .isRemoteMirror
                                                  ? _remoteCoordinator
                                                        .activeNodeName
                                                  : null,
                                              onOpenUsage: () =>
                                                  _openContextTab(
                                                    ContextPanelTab.usage,
                                                  ),
                                              onCompact: ({instructions}) =>
                                                  unawaited(
                                                    effectiveSession
                                                        .compactSession(
                                                          instructions:
                                                              instructions,
                                                        ),
                                                  ),
                                              onSelectWorkspace:
                                                  effectiveSession
                                                      .isRemoteMirror
                                                  ? null
                                                  : () => unawaited(
                                                      _pickWorkspaceFolder(
                                                        targetSession:
                                                            effectiveSession,
                                                      ),
                                                    ),
                                            );
                                          },
                                        )
                                      : ListenableBuilder(
                                          listenable: widget.workspaceService,
                                          builder: (context, _) {
                                            final wsPath = widget
                                                .workspaceService
                                                .activeWorkspacePath;
                                            final branch = wsPath != null
                                                ? widget.workspaceService
                                                      .resolveWorkspaceInfo(
                                                        wsPath,
                                                      )
                                                      ?.branch
                                                : null;
                                            return TelemetryStatusBar(
                                              session: null,
                                              fallbackWorkspacePath: wsPath,
                                              gitBranch: branch,
                                              onSelectWorkspace: () =>
                                                  unawaited(
                                                    _pickWorkspaceFolder(),
                                                  ),
                                            );
                                          },
                                        ),
                                ),
                            ],
                          ),
                        );
                      },
                    ),
                    if (widget.localApiService != null)
                      ValueListenableBuilder<List<PendingCrossSessionDispatch>>(
                        valueListenable:
                            widget.localApiService!.pendingDispatches,
                        builder: (context, dispatches, _) {
                          if (dispatches.isEmpty) {
                            return const SizedBox.shrink();
                          }
                          final current = dispatches.first;
                          return Positioned(
                            left: 24,
                            right: 24,
                            bottom: 20,
                            child: Center(
                              child: ConstrainedBox(
                                constraints: const BoxConstraints(maxWidth: 680),
                                child: CrossSessionApprovalBar(
                                  request: current,
                                  additionalPendingCount:
                                      dispatches.length - 1,
                                  onJumpToSession: (id) {
                                    widget.sessionManager.selectSession(id);
                                  },
                                  onDecide: (decision) => widget
                                      .localApiService!
                                      .resolveDispatch(current.id, decision),
                                ),
                              ),
                            ),
                          );
                        },
                      ),
                    CommandPaletteOverlay(
                      isOpen: _paletteOpen,
                      registry: widget.commandRegistry,
                      onDismiss: ({required bool restoreFocus}) =>
                          _dismissPalette(restoreComposerFocus: restoreFocus),
                      onSearchSessions: widget.sessionManager.searchSessions,
                      onSelectSearchHit: (hit, query) =>
                          _selectSearchHit(hit, query),
                    ),
                    _WindowDropOverlay(isDragging: _dropBridge.isDraggingOver),
                  ],
                ),
              ),
            ),
            ),
          ),
        );
      },
    );

    final wrappedShell =
        (widget.browserService != null && widget.webChipLiveService != null)
        ? WebChipLiveScope(
            liveService: widget.webChipLiveService!,
            browserService: widget.browserService!,
            settingsService: widget.settingsService,
            onInsertIntoComposer: (snippet) {
              final cur = _composerController.text;
              final next = cur.isEmpty ? snippet : '$cur\n$snippet';
              _composerController.value = TextEditingValue(
                text: next,
                selection: TextSelection.collapsed(offset: next.length),
              );
              _activeComposerFocusNode.requestFocus();
            },
            child: shellContent,
          )
        : shellContent;

    if (!DesktopWindow.isSupported) return wrappedShell;
    return DragToResizeArea(
      resizeEdgeSize: 4,
      enableResizeEdges: _isMaximized ? const [] : null,
      child: wrappedShell,
    );
  }

  Widget _buildTitleBar(
    SessionController? activeSession,
    PolyglotColors colors, {
    required bool isSidebarOpen,
    required bool isContextPanelOpen,
  }) {
    final sidebarShortcut = widget.commandRegistry
        .effectiveShortcut('view.toggle_sidebar')
        ?.platformLabel;
    final contextShortcut = widget.commandRegistry
        .effectiveShortcut('view.toggle_context_panel')
        ?.platformLabel;
    final paletteShortcut = widget.commandRegistry
        .effectiveShortcut('palette.toggle')
        ?.platformLabel;
    final quickPromptShortcut = widget
        .settingsService
        .settings
        .quickPromptHotkey
        .platformLabel;
    final showQuickPromptButton =
        widget.settingsService.settings.quickPromptEnabled;

    final activeRemote = _remoteCoordinator.activeSession;
    if (activeRemote != null && _remoteCoordinator.isConnected) {
      final node = _remoteCoordinator.activeNode;
      final mirror = _remoteCoordinator.activeMirror;
      final header = mirror?.header;
      final wsPath = header?.workspacePath ?? '';
      final wsLabel = wsPath.isNotEmpty
          ? DesktopWindow.crossOsBasename(wsPath)
          : null;
      final isBusy =
          mirror?.status == 'running' || mirror?.status == 'connecting';
      final statusColor = switch (mirror?.status) {
        'running' || 'connecting' => colors.accentPrimary,
        'needsPermission' || 'needs_permission' => colors.accentSecondary,
        'error' => colors.statusDanger,
        _ => colors.statusOk,
      };
      return PolyglotTitleBar(
        isSidebarOpen: isSidebarOpen,
        isContextPanelOpen: isContextPanelOpen,
        isPaletteOpen: _paletteOpen,
        isMaximized: _isMaximized,
        onToggleSidebar: _toggleSidebar,
        onToggleContextPanel: _toggleContextPanel,
        onOpenPalette: _togglePalette,
        onOpenQuickPrompt: showQuickPromptButton
            ? _toggleQuickPromptMode
            : null,
        quickPromptShortcutLabel: quickPromptShortcut,
        sidebarShortcutLabel: sidebarShortcut,
        contextPanelShortcutLabel: contextShortcut,
        paletteShortcutLabel: paletteShortcut,
        remoteNodeLabel: node?.name ?? activeRemote.nodeId,
        workspaceLabel: wsLabel,
        sessionTitle: header?.title ?? activeRemote.sessionId,
        statusColor: statusColor,
        isBusy: isBusy,
      );
    }

    if (activeSession == null) {
      return PolyglotTitleBar(
        isSidebarOpen: isSidebarOpen,
        isContextPanelOpen: isContextPanelOpen,
        isPaletteOpen: _paletteOpen,
        isMaximized: _isMaximized,
        onToggleSidebar: _toggleSidebar,
        onToggleContextPanel: _toggleContextPanel,
        onOpenPalette: _togglePalette,
        onOpenQuickPrompt: showQuickPromptButton ? _toggleQuickPromptMode : null,
        quickPromptShortcutLabel: quickPromptShortcut,
        sidebarShortcutLabel: sidebarShortcut,
        contextPanelShortcutLabel: contextShortcut,
        paletteShortcutLabel: paletteShortcut,
      );
    }

    return _SessionTitleBarBridge(
      session: activeSession,
      builder: (context, state) {
        final statusColor = switch (state.activityState) {
          AgentActivityState.thinking ||
          AgentActivityState.talking ||
          AgentActivityState.working => colors.accentPrimary,
          AgentActivityState.needsPermission => colors.accentSecondary,
          AgentActivityState.error => colors.statusDanger,
          AgentActivityState.done => colors.statusOk,
          AgentActivityState.idle => colors.statusOk,
        };
        final wsLabel = state.hasWorkspace
            ? (p.basename(p.normalize(state.workspacePath)).isNotEmpty
                  ? p.basename(p.normalize(state.workspacePath))
                  : state.workspacePath)
            : null;
        return PolyglotTitleBar(
          isSidebarOpen: isSidebarOpen,
          isContextPanelOpen: isContextPanelOpen,
          isPaletteOpen: _paletteOpen,
          isMaximized: _isMaximized,
          onToggleSidebar: _toggleSidebar,
          onToggleContextPanel: _toggleContextPanel,
          onOpenPalette: _togglePalette,
          onOpenQuickPrompt: showQuickPromptButton
              ? _toggleQuickPromptMode
              : null,
          quickPromptShortcutLabel: quickPromptShortcut,
          sidebarShortcutLabel: sidebarShortcut,
          contextPanelShortcutLabel: contextShortcut,
          paletteShortcutLabel: paletteShortcut,
          workspaceLabel: wsLabel,
          sessionTitle: state.title ?? context.l10n.newSession,
          activeProviderKind: activeSession.profile.providerKind,
          statusColor: statusColor,
          isBusy: state.isBusy,
          planProgress: state.planProgress,
          onOpenPlan: _openPlanPanel,
          onForkReview: () => unawaited(_openForkReview(activeSession)),
        );
      },
    );
  }
}

/// Selective listener bridge for [PolyglotTitleBar] that ignores streaming
/// text/tool chunks and only triggers a titlebar rebuild when header-visible
/// fields (title, activity state, busy flag, workspace, provider, plan counts)
/// actually change.
final class _SessionTitleBarBridge extends StatefulWidget {
  const _SessionTitleBarBridge({required this.session, required this.builder});

  final SessionController session;
  final Widget Function(BuildContext context, SessionSnapshot state) builder;

  @override
  State<_SessionTitleBarBridge> createState() => _SessionTitleBarBridgeState();
}

final class _SessionTitleBarBridgeState extends State<_SessionTitleBarBridge> {
  late Object _lastSignature;

  static Object _signatureFor(SessionController controller) {
    final s = controller.state;
    final p = s.planProgress;
    return Object.hash(
      s.id,
      s.title,
      s.workspacePath,
      s.activityState,
      s.isBusy,
      controller.profile.providerKind,
      p.completed,
      p.inProgress,
      p.total,
    );
  }

  @override
  void initState() {
    super.initState();
    _lastSignature = _signatureFor(widget.session);
    widget.session.addListener(_onChanged);
  }

  @override
  void didUpdateWidget(covariant _SessionTitleBarBridge oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.session != widget.session) {
      oldWidget.session.removeListener(_onChanged);
      _lastSignature = _signatureFor(widget.session);
      widget.session.addListener(_onChanged);
    }
  }

  void _onChanged() {
    if (!mounted) return;
    final next = _signatureFor(widget.session);
    if (next == _lastSignature) return;
    _lastSignature = next;
    setState(() {});
  }

  @override
  void dispose() {
    widget.session.removeListener(_onChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      widget.builder(context, widget.session.state);
}

/// Non-blocking Aerospace overlay displayed while dragging files or images
/// from Explorer / Finder over the Polyglot window (M4-F).
final class _WindowDropOverlay extends StatelessWidget {
  const _WindowDropOverlay({required this.isDragging});

  final ValueNotifier<bool> isDragging;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: isDragging,
      builder: (context, active, _) {
        if (!active) return const SizedBox.shrink();
        final colors = context.colors;
        final l10n = context.l10n;
        return IgnorePointer(
          child: Container(
            color: colors.bgCanvas.withValues(
              alpha: context.isDark ? 0.78 : 0.82,
            ),
            padding: const EdgeInsets.all(24),
            child: Center(
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 28,
                  vertical: 22,
                ),
                decoration: BoxDecoration(
                  color: colors.bgElevated,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                    color: colors.accentPrimary.withValues(alpha: 0.75),
                    width: 1.5,
                  ),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.file_upload_outlined,
                      size: 28,
                      color: colors.accentPrimary,
                    ),
                    const SizedBox(height: 10),
                    Text(
                      l10n.composerDropOverlayTitle,
                      style: PolyglotTypography.uiLabel(
                        colors.textPrimary,
                        size: 14,
                        weight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      l10n.composerDropOverlaySubtitle,
                      style: PolyglotTypography.uiLabel(
                        colors.textMuted,
                        size: 12,
                        weight: FontWeight.w400,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

enum _PanelSide { sidebar, context }

/// Invisible 8px-wide drag handle straddling a panel seam that reveals a subtle
/// 2px aerospace accent hairline on hover/drag and resets width on double-click.
final class _PanelResizeHandle extends StatefulWidget {
  const _PanelResizeHandle({
    required this.tooltip,
    required this.onDragStart,
    required this.onDragUpdate,
    required this.onDragEnd,
    required this.onReset,
  });

  final String tooltip;
  final VoidCallback onDragStart;
  final ValueChanged<double> onDragUpdate;
  final VoidCallback onDragEnd;
  final VoidCallback onReset;

  @override
  State<_PanelResizeHandle> createState() => _PanelResizeHandleState();
}

final class _PanelResizeHandleState extends State<_PanelResizeHandle> {
  bool _hovered = false;
  bool _dragging = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final active = _hovered || _dragging;
    return Tooltip(
      message: widget.tooltip,
      waitDuration: const Duration(milliseconds: 900),
      child: MouseRegion(
        cursor: SystemMouseCursors.resizeColumn,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          behavior: HitTestBehavior.translucent,
          onDoubleTap: widget.onReset,
          onHorizontalDragStart: (_) {
            setState(() => _dragging = true);
            widget.onDragStart();
          },
          onHorizontalDragUpdate: (details) =>
              widget.onDragUpdate(details.delta.dx),
          onHorizontalDragEnd: (_) {
            setState(() => _dragging = false);
            widget.onDragEnd();
          },
          onHorizontalDragCancel: () {
            setState(() => _dragging = false);
            widget.onDragEnd();
          },
          child: SizedBox(
            width: 8,
            child: Center(
              child: AnimatedContainer(
                duration: PolyglotMotion.fast(context),
                width: active ? 2 : 0,
                color: active
                    ? colors.accentPrimary.withValues(
                        alpha: _dragging ? 0.85 : 0.45,
                      )
                    : colors.accentPrimary.withValues(alpha: 0.0),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Extracted current-turn view for the floating Quick-Prompt window.
@immutable
final class QuickPromptTurnView {
  const QuickPromptTurnView({
    this.latestAssistantMarkdown,
    this.liveState,
    this.liveStatus,
    this.liveSteps = const <QuickPromptActivityStep>[],
  });

  final String? latestAssistantMarkdown;
  final String? liveState;
  final String? liveStatus;
  final List<QuickPromptActivityStep> liveSteps;
}

/// Derives Quick-Prompt's display snapshot from [state]:
/// - While [state.isBusy], focuses strictly on the current turn (after the
///   latest [UserPromptEntry]) so live thinking/tool progress and streaming
///   output appear immediately rather than showing stale previous-turn text.
/// - When idle, displays the latest assistant markdown response as before.
QuickPromptTurnView extractQuickPromptTurnView(SessionSnapshot state) {
  String cleanLine(String raw, {int maxChars = 110}) {
    final lines = raw
        .replaceAll('\r', '\n')
        .split('\n')
        .map((l) => l.trim())
        .where((l) => l.isNotEmpty)
        .toList(growable: false);
    if (lines.isEmpty) return '';
    final picked = lines.last;
    if (picked.length <= maxChars) return picked;
    return '${picked.substring(0, maxChars - 1)}…';
  }

  final entries = state.activeMainlineEntries;
  var lastUserIdx = -1;
  for (var i = entries.length - 1; i >= 0; i--) {
    if (entries[i] is UserPromptEntry) {
      lastUserIdx = i;
      break;
    }
  }

  String? currentTurnMarkdown;
  final turnSteps = <QuickPromptActivityStep>[];
  QuickPromptActivityStep? lastRunningTool;
  QuickPromptActivityStep? lastRunningThought;

  for (var i = lastUserIdx + 1; i < entries.length; i++) {
    final entry = entries[i];
    if (entry is AssistantMessageEntry && entry.text.trim().isNotEmpty) {
      currentTurnMarkdown = entry.text;
    } else if (entry is ToolCallEntry) {
      final rawTitle = entry.title.trim().isNotEmpty
          ? entry.title.trim()
          : ((entry.commandPreview ?? '').trim().isNotEmpty
                ? entry.commandPreview!.trim()
                : (entry.kind ?? 'Tool'));
      final title = cleanLine(rawTitle);
      if (title.isEmpty) continue;
      final status = switch (entry.status) {
        ToolCallStatus.pending || ToolCallStatus.inProgress => 'running',
        ToolCallStatus.failed => 'failed',
        ToolCallStatus.completed => 'completed',
      };
      final step = QuickPromptActivityStep(
        kind: 'tool',
        title: title,
        status: status,
      );
      turnSteps.add(step);
      if (status == 'running') {
        lastRunningTool = step;
      }
    } else if (entry is ThoughtEntry) {
      final snippet = cleanLine(entry.text);
      if (snippet.isNotEmpty) {
        final status = entry.isCompleted ? 'completed' : 'running';
        final step = QuickPromptActivityStep(
          kind: 'thought',
          title: snippet,
          status: status,
        );
        turnSteps.add(step);
        if (!entry.isCompleted) {
          lastRunningThought = step;
        }
      }
    }
  }

  if (state.isBusy) {
    final clippedSteps = turnSteps.length > 6
        ? turnSteps.sublist(turnSteps.length - 6)
        : turnSteps;
    String liveState;
    String? liveStatus;
    if (state.pendingPermission != null) {
      liveState = 'needs_permission';
      final req = state.pendingPermission!.request;
      final t = (req.title ?? req.toolName ?? '').trim();
      liveStatus = t.isNotEmpty ? cleanLine(t) : null;
    } else if (lastRunningTool != null) {
      liveState = 'working';
      liveStatus = lastRunningTool.title;
    } else if (currentTurnMarkdown != null) {
      liveState = 'talking';
      liveStatus = null;
    } else if (lastRunningThought != null) {
      liveState = 'thinking';
      liveStatus = lastRunningThought.title;
    } else {
      liveState = 'working';
      liveStatus = clippedSteps.isNotEmpty ? clippedSteps.last.title : null;
    }
    return QuickPromptTurnView(
      latestAssistantMarkdown: currentTurnMarkdown,
      liveState: liveState,
      liveStatus: liveStatus,
      liveSteps: List<QuickPromptActivityStep>.unmodifiable(clippedSteps),
    );
  }

  var latestMarkdown = currentTurnMarkdown;
  if (latestMarkdown == null) {
    for (var i = entries.length - 1; i >= 0; i--) {
      final entry = entries[i];
      if (entry is AssistantMessageEntry && entry.text.trim().isNotEmpty) {
        latestMarkdown = entry.text;
        break;
      }
    }
  }
  return QuickPromptTurnView(latestAssistantMarkdown: latestMarkdown);
}
