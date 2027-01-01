import 'dart:async';

import 'package:acp/acp.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart' show WorkspacePathCatalog;
import 'package:window_manager/window_manager.dart';

import '../../agents/agent_registry.dart';
import '../../agents/composer_attachment.dart';
import '../../infra/desktop_notifier.dart';
import '../../infra/desktop_window.dart';
import '../../infra/log_buffer.dart';
import '../../infra/quick_prompt_hotkey.dart';
import '../../infra/window_drop_bridge.dart';
import '../../knowledge/knowledge_service.dart';
import '../../l10n/l10n.dart';
import '../../services/app_settings.dart';
import '../../services/built_in_browser_service.dart';
import '../../services/command_registry.dart';
import '../../services/composer_history_service.dart';
import '../../services/computer_use_service.dart';
import '../../services/external_mcp_service.dart';
import '../../services/hooks_config_service.dart';
import '../../services/hub_relay_service.dart';
import '../../services/local_api_service.dart';
import '../../services/pet_runtime_service.dart';
import '../../services/shell_assistant_service.dart';
import '../../services/skills_registry.dart';
import '../../services/web_chip_live_service.dart';
import '../../services/web_chip_yaml_plugin.dart';
import '../../services/workspace_service.dart';
import '../../session/session_controller.dart';
import '../../session/session_manager.dart';
import '../design/glow_layer.dart';
import '../design/polyglot_theme.dart';
import '../features/composer/broadcast_config_tray.dart';
import '../features/composer/composer_overlays.dart';
import '../features/composer/markdown_text_controller.dart';
import '../features/palette/command_palette.dart';
import '../features/preview/image_lightbox_dialog.dart';
import '../features/settings/custom_agent_dialog.dart';
import '../features/settings/settings_dialog.dart';
import '../features/transcript/web_chip_interactive_card.dart';
import '../knowledge/knowledge_jump_breadcrumb.dart';
import 'context_panel.dart';
import 'project_folder_dialog.dart';
import 'quick_prompt_coordinator.dart';
import 'remote_shell_coordinator.dart';
import 'shell_chrome_widgets.dart';
import 'shell_command_registry.dart';
import 'shell_layout_coordinator.dart';
import 'shell_session_actions.dart';
import 'shell_workspace_panes.dart';

export 'quick_prompt_coordinator.dart'
    show QuickPromptTurnView, extractQuickPromptTurnView;

/// Root desktop shell combining integrated title bar, collapsible Sessions
/// sidebar, Empty State / multi-agent Transcript, collapsible Context panel,
/// 1-click Fork & Review, and ⌘K command palette.
///
/// Origin: ADR 0010 (Wave 2d) — thin root coordinator delegating command
/// registration, Quick-Prompt IPC/fallback lifecycle, chrome widgets,
/// session/preview actions, and three-pane builders to sibling modules in
/// `ui/shell/`.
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
    this.hooksConfigService,
    this.shellAssistant,
    this.inputHistory,
    this.browserService,
    this.webChipLiveService,
    this.webChipYamlPluginManager,
    this.computerUseService,
    this.petRuntimeService,
    this.externalMcpService,
    this.hubRelayService,
    this.localApiService,
    this.knowledgeService,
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
  final HooksConfigService? hooksConfigService;
  final ShellAssistantService? shellAssistant;
  final ComposerHistoryService? inputHistory;
  final BuiltInBrowserService? browserService;
  final WebChipLiveService? webChipLiveService;
  final WebChipYamlPluginManager? webChipYamlPluginManager;
  final ComputerUseService? computerUseService;
  final PetRuntimeService? petRuntimeService;
  final ExternalMcpService? externalMcpService;
  final HubRelayService? hubRelayService;
  final PolyglotLocalApiService? localApiService;
  final KnowledgeService? knowledgeService;
  final bool autoDetectOnInit;
  final GlobalHotkeyBackend? globalHotkeyBackend;

  @override
  State<AppShell> createState() => _AppShellState();
}

final class _AppShellState extends State<AppShell> {
  final TextEditingController _composerController =
      MarkdownTextEditingController();
  late final RemoteShellCoordinator _remoteCoordinator;
  late final ShellQuickPromptCoordinator _quickPromptCoordinator;
  final ShellLayoutCoordinator _layout = ShellLayoutCoordinator();
  final ShellComposerFocusPool _focusPool = ShellComposerFocusPool();
  final KnowledgeJumpBreadcrumbController _kbJumpBreadcrumbs =
      KnowledgeJumpBreadcrumbController();
  String? _lastActiveSessionId;
  late final SkillsRegistry _skillsRegistry;
  late final bool _ownsSkillsRegistry;
  String? _lastSkillsWorkspace;
  List<String> _lastDisabledSkillSources = const [];
  bool _lastSyncHubSkillsToProviders = false;

  ListenerId? _windowListenerId;
  bool _isMaximized = false;
  bool _isWindowFocused = true;

  StreamSubscription<PetActionEvent>? _petActionSub;
  late final WindowDropBridge _dropBridge;
  String? _registeredCommandsLocaleCode;
  int _lastNotifiedCrossSessionDispatchCount = 0;

  // Draft selections for the Empty State hero composer
  String? _draftAgentId;
  String? _draftModelId;
  String? _draftThoughtLevel;
  String? _draftModeId;
  final ComposerAttachmentInbox _composerAttachmentInbox =
      ComposerAttachmentInbox();
  final ValueNotifier<({String? entryId, bool atBottom})>
  _mainlineReadingPosition = ValueNotifier<({String? entryId, bool atBottom})>((
    entryId: null,
    atBottom: true,
  ));
  int _sessionRefCounter = 0;
  late Listenable _shellListenable;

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

  FocusNode get _activeComposerFocusNode =>
      _focusPool.activeFocusNode(widget.sessionManager.activeSessionId);

  void _referenceSessionInActiveComposer(String sessionId) =>
      enqueueLocalSessionReference(
        sessionId: sessionId,
        refIndex: ++_sessionRefCounter,
        sessionManager: widget.sessionManager,
        workspaceService: widget.workspaceService,
        inbox: _composerAttachmentInbox,
      );

  void _referenceRemoteSessionInActiveComposer(
    String nodeId,
    String sessionId,
  ) => enqueueRemoteSessionReference(
    nodeId: nodeId,
    sessionId: sessionId,
    refIndex: ++_sessionRefCounter,
    remoteCoordinator: _remoteCoordinator,
    inbox: _composerAttachmentInbox,
  );

  void _rebuildShellListenable() {
    _shellListenable = Listenable.merge([
      widget.sessionManager,
      widget.workspaceService,
      widget.settingsService,
      widget.agentRegistry,
      widget.commandRegistry,
      _skillsRegistry,
      _remoteCoordinator,
      _quickPromptCoordinator,
      _layout,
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
    _quickPromptCoordinator = ShellQuickPromptCoordinator(
      autoDetectOnInit: widget.autoDetectOnInit,
      sessionManagerProvider: () => widget.sessionManager,
      settingsServiceProvider: () => widget.settingsService,
      agentRegistryProvider: () => widget.agentRegistry,
      brightnessProvider: () => mounted
          ? Theme.of(context).brightness
          : (widget.settingsService.settings.themePreference ==
                    ThemePreference.light
                ? Brightness.light
                : Brightness.dark),
      localeCodeProvider: () => mounted
          ? (Localizations.maybeLocaleOf(context)?.languageCode ?? 'en')
          : 'en',
      onSubmitPrompt: _submitFromQuickPrompt,
      onExpandToMain: _handleQuickPromptExpandToMain,
      onResolvePermissionDecision:
          ({required sessionId, required decision, optionId}) =>
              resolveSessionPermissionDecision(
                sessionManager: widget.sessionManager,
                sessionId: sessionId,
                decision: decision,
                optionId: optionId,
              ),
      onDismissPalette: () => _layout.setPaletteOpen(false, notify: false),
      onRestoreMainFocus: _scheduleMainComposerFocus,
      globalHotkeyBackend: widget.globalHotkeyBackend,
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
    if (widget.autoDetectOnInit) {
      unawaited(_quickPromptCoordinator.initNativeHost());
    }
    widget.commandRegistry.setCustomShortcuts(s.customShortcuts);
    _registerCommands(resolvePolyglotL10n(null));
    _isMaximized = DesktopWindow.current?.isMaximized ?? false;
    if (DesktopWindow.isSupported) {
      try {
        _windowListenerId = WindowManager.instance.addListener(_onWindowEvent);
      } catch (_) {}
    }
    if (widget.autoDetectOnInit) {
      _dropBridge.attach();
    }
    if (widget.autoDetectOnInit || widget.globalHotkeyBackend != null) {
      _quickPromptCoordinator.syncGlobalHotkey();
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

  void _scheduleMainComposerFocus() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted &&
          !_layout.paletteOpen &&
          !_quickPromptCoordinator.isFallbackMode) {
        _activeComposerFocusNode.requestFocus();
      }
    });
  }

  void _handleQuickPromptExpandToMain(String? sessionId) {
    if (!mounted) return;
    if (sessionId != null && sessionId.isNotEmpty) {
      widget.sessionManager.selectSession(sessionId);
    }
    _layout.setPaletteOpen(false);
    _scheduleMainComposerFocus();
  }

  void _handlePetAction(PetActionEvent event) {
    if (!mounted) return;
    handleShellPetAction(
      event: event,
      quickPromptCoordinator: _quickPromptCoordinator,
      sessionManager: widget.sessionManager,
    );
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
    if (oldWidget.commandRegistry != widget.commandRegistry) {
      widget.commandRegistry.setCustomShortcuts(
        widget.settingsService.settings.customShortcuts,
      );
      _registerCommands(mounted ? context.l10n : resolvePolyglotL10n(null));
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
      _quickPromptCoordinator.syncGlobalHotkey();
    }
    _quickPromptCoordinator.scheduleFloatingSync();
    _onSkillsTriggerChanged();
  }

  void _onSessionManagerChanged() {
    _focusPool.syncActiveSessions(
      widget.sessionManager.sessions.map((s) => s.state.id).toSet(),
    );

    final nextActiveId = widget.sessionManager.activeSessionId;
    if (nextActiveId != _lastActiveSessionId) {
      _lastActiveSessionId = nextActiveId;
      if (nextActiveId == null && _layout.transcriptSearchOpen) {
        _layout.closeInThreadSearch(notify: false);
      }
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _layout.paletteOpen || _layout.transcriptSearchOpen) {
          return;
        }
        if (ModalRoute.of(context)?.isCurrent == false) return;
        _activeComposerFocusNode.requestFocus();
      });
    }
    if (_quickPromptCoordinator.isFloatingVisible) {
      _quickPromptCoordinator.scheduleFloatingSync();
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
    await syncShellSkillsHub(
      skillsRegistry: _skillsRegistry,
      workspacePath: ws,
      disabledSkillSources: disabled,
      syncHubSkillsToProviders: syncNative,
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
      } catch (_) {}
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
    _quickPromptCoordinator.dispose();
    _kbJumpBreadcrumbs.dispose();
    _layout.dispose();
    _dropBridge.dispose();
    if (_ownsSkillsRegistry) {
      _skillsRegistry.dispose();
    }
    _remoteCoordinator.dispose();
    _composerController.dispose();
    _focusPool.dispose();
    super.dispose();
  }

  void _registerCommands(AppLocalizations l10n) => registerShellCommands(
    commandRegistry: widget.commandRegistry,
    l10n: l10n,
    sessionManagerProvider: () => widget.sessionManager,
    activeOrMirrorSessionProvider: () =>
        _remoteCoordinator.activeMirrorController ??
        widget.sessionManager.activeSession,
    settingsServiceProvider: () => widget.settingsService,
    agentRegistryProvider: () => widget.agentRegistry,
    skillsRegistryProvider: () => _skillsRegistry,
    browserServiceProvider: () => widget.browserService,
    computerUseServiceProvider: () => widget.computerUseService,
    petRuntimeServiceProvider: () => widget.petRuntimeService,
    brightnessProvider: () => Theme.of(context).brightness,
    onTogglePalette: _togglePalette,
    onStartNewSession: _startNewSessionView,
    onOpenForkReview: _openForkReview,
    onToggleInThreadSearch: _toggleInThreadSearch,
    onOpenExportDialog: _openExportDialog,
    onCopyTranscriptMarkdown: _copyTranscriptMarkdown,
    onCopyRedactedDiagnostics: _copyRedactedDiagnostics,
    onToggleSidebar: _layout.toggleSidebar,
    onToggleContextPanel: _layout.toggleContextPanel,
    onOpenContextTab: _openContextTab,
    onOpenTurnGraph: _openTurnGraph,
    onApprovePendingPermission: _approvePendingPermission,
    onApprovePendingPermissionAlways: _approvePendingPermissionAlways,
    onRejectPendingPermission: _rejectPendingPermission,
    onOpenAddCustomAgent: _openAddCustomAgent,
    onStopActiveTurn: _stopActiveTurn,
    onFocusComposer: _focusComposer,
    onPickWorkspaceFolder: _pickWorkspaceFolder,
    onToggleQuickPromptMode: _quickPromptCoordinator.toggleQuickPromptMode,
    onOpenSettings: _openSettings,
  );

  Future<SessionController?> _submitFromQuickPrompt({
    required String text,
    required List<ComposerAttachment> attachments,
    required String? targetSessionId,
    required String agentId,
  }) => submitShellFromQuickPrompt(
    text: text,
    attachments: attachments,
    targetSessionId: targetSessionId,
    agentId: agentId,
    sessionManager: widget.sessionManager,
    agentRegistry: widget.agentRegistry,
    settingsService: widget.settingsService,
    skillsRegistry: _skillsRegistry,
    onPermissionRequested: _handlePermissionNotification,
  );

  void _togglePalette() {
    if (_layout.paletteOpen) {
      _dismissPalette(restoreComposerFocus: true);
    } else {
      _layout.setPaletteOpen(true);
    }
  }

  void _dismissPalette({required bool restoreComposerFocus}) {
    if (!_layout.paletteOpen) return;
    _layout.setPaletteOpen(false);
    if (restoreComposerFocus) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !_layout.paletteOpen && !_layout.transcriptSearchOpen) {
          _activeComposerFocusNode.requestFocus();
        }
      });
    }
  }

  void _openContextTab(ContextPanelTab tab, {String? focusReviewToolCallId}) =>
      _layout.openContextTab(
        tab,
        developerDiagnosticsEnabled:
            widget.settingsService.settings.developerDiagnosticsEnabled,
        focusReviewToolCallId: focusReviewToolCallId,
      );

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
    _layout.openTurnGraphTab(
      cleanSessionId: cleanSessionId,
      cleanBranchId: targetBranchId?.trim(),
    );
  }

  void _requestInlineFork(ComposerForkAnchor anchor) {
    _layout.requestInlineFork(anchor);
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

  void _openDiffInReview(String toolCallId) => _openContextTab(
    ContextPanelTab.review,
    focusReviewToolCallId: toolCallId,
  );

  void _openFileLink(FileLinkTarget target) => openShellFileLink(
    target: target,
    settings: widget.settingsService.settings,
    sessionManager: widget.sessionManager,
    workspaceService: widget.workspaceService,
    remoteCoordinator: _remoteCoordinator,
    activePreviewRequest: _layout.activePreviewRequest,
    onOpenInReviewPreview: _layout.openInReviewPreview,
  );

  void _openImageLightboxItems(
    List<LightboxImageItem> items, {
    int initialIndex = 0,
  }) => openShellImageLightboxItems(
    items: items,
    initialIndex: initialIndex,
    sessionManager: widget.sessionManager,
    workspaceService: widget.workspaceService,
    remoteCoordinator: _remoteCoordinator,
    activePreviewRequest: _layout.activePreviewRequest,
    onOpenInReviewPreview: _layout.openInReviewPreview,
  );

  void _openSingleImageLightbox(
    String pathOrUrl, {
    Uint8List? bytes,
    String? displayName,
  }) => openShellSingleImageLightbox(
    context: context,
    isMounted: () => mounted,
    pathOrUrl: pathOrUrl,
    bytes: bytes,
    displayName: displayName,
    settings: widget.settingsService.settings,
    sessionManager: widget.sessionManager,
    workspaceService: widget.workspaceService,
    remoteCoordinator: _remoteCoordinator,
    activePreviewRequest: _layout.activePreviewRequest,
  );

  void _handlePermissionNotification(PermissionRequest request) =>
      notifyPermissionIfUnfocused(
        request: request,
        isWindowFocused: _isWindowFocused,
        l10n: mounted ? context.l10n : resolvePolyglotL10n(null),
      );

  void _approvePendingPermission() {
    final activeId = widget.sessionManager.activeSessionId;
    if (activeId == null) return;
    resolveSessionPermissionDecision(
      sessionManager: widget.sessionManager,
      sessionId: activeId,
      decision: 'allow',
    );
  }

  void _approvePendingPermissionAlways() {
    final activeId = widget.sessionManager.activeSessionId;
    if (activeId == null) return;
    resolveSessionPermissionDecision(
      sessionManager: widget.sessionManager,
      sessionId: activeId,
      decision: 'allow_always',
    );
  }

  void _rejectPendingPermission() {
    final activeId = widget.sessionManager.activeSessionId;
    if (activeId == null) return;
    resolveSessionPermissionDecision(
      sessionManager: widget.sessionManager,
      sessionId: activeId,
      decision: 'reject',
    );
  }

  void _selectDraftProviderModel(String agentId, String? modelId) {
    final resolved = resolveDraftProviderSelection(
      agentId: agentId,
      modelId: modelId,
      currentEffectiveAgentId: _effectiveDraftAgentId,
      currentDraftThoughtLevel: _draftThoughtLevel,
      currentDraftModeId: _draftModeId,
      settings: widget.settingsService.settings,
      agentRegistry: widget.agentRegistry,
    );
    setState(() {
      _draftAgentId = resolved.agentId;
      _draftModelId = resolved.modelId;
      _draftThoughtLevel = resolved.thoughtLevel;
      _draftModeId = resolved.modeId;
    });
    unawaited(widget.settingsService.setDefaultAgentId(agentId));
    if (modelId != null) {
      unawaited(
        widget.settingsService.setPreferredModelId(modelId, agentId: agentId),
      );
    }
    if (resolved.needsThoughtProbe) {
      unawaited(
        widget.agentRegistry.probeModelThoughtLevels(
          agentId,
          workingDirectory: widget.workspaceService.activeWorkspacePath,
        ),
      );
    }
    _remoteCoordinator.onDraftAgentChanged(agentId);
  }

  void _selectSessionModel(SessionController session, String modelId) =>
      selectSessionModel(
        session: session,
        modelId: modelId,
        agentRegistry: widget.agentRegistry,
        settingsService: widget.settingsService,
      );

  void _switchSessionProviderModel(
    SessionController session,
    String agentId,
    String? modelId,
  ) => switchSessionProviderModel(
    session: session,
    agentId: agentId,
    modelId: modelId,
    agentRegistry: widget.agentRegistry,
    settingsService: widget.settingsService,
  );

  void _switchRemoteSessionProviderModel(
    SessionController session,
    String agentId,
    String? modelId,
  ) => switchRemoteSessionProviderModel(
    session: session,
    agentId: agentId,
    modelId: modelId,
    remoteCoordinator: _remoteCoordinator,
  );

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
    _layout.setPaletteOpen(false);
    _activeComposerFocusNode.requestFocus();
  }

  void _selectRemoteSession(
    String nodeId,
    String sessionId, {
    bool closeFloatingSidebar = false,
  }) {
    _remoteCoordinator.selectSession(nodeId, sessionId);
    if (closeFloatingSidebar) {
      _layout.closeSidebar();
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
    if (created && closeFloatingSidebar && mounted) {
      _layout.closeSidebar();
    }
  }

  void _startNewSessionView() {
    _clearActiveRemoteSession();
    final s = widget.settingsService.settings;
    _layout.closeInThreadSearch(notify: false);
    setState(() => _applySettingsToDraft(s));
    widget.sessionManager.selectSession(null);
    _scheduleMainComposerFocus();
  }

  String _buildRedactedDiagnostics() => buildShellRedactedDiagnostics(
    logBuffer: widget.logBuffer,
    agentRegistry: widget.agentRegistry,
    activeSession: widget.sessionManager.activeSession,
  );

  Future<void> _copyRedactedDiagnostics() async {
    await Clipboard.setData(ClipboardData(text: _buildRedactedDiagnostics()));
  }

  void _openLogsFolder() => openShellLogsFolder(widget.logBuffer);

  void _toggleInThreadSearch() {
    if (widget.sessionManager.activeSession == null) return;
    if (_layout.transcriptSearchOpen) {
      _closeInThreadSearch();
    } else {
      _layout.openInThreadSearch();
    }
  }

  void _closeInThreadSearch() {
    if (!_layout.transcriptSearchOpen) return;
    _layout.closeInThreadSearch();
    _scheduleMainComposerFocus();
  }

  void _selectSearchHit(
    TranscriptSearchHit hit,
    String query, {
    bool closeFloatingSidebar = false,
  }) {
    _layout.openSearchHit(
      query: query,
      entryId: hit.entryId,
      closeFloatingSidebar: closeFloatingSidebar,
    );
    widget.sessionManager.selectSession(hit.sessionId);
  }

  String _resolveAgentDisplayName(String agentId) =>
      widget.agentRegistry.adapterById(agentId)?.name ?? agentId;

  Future<void> _openExportDialog() async {
    final active = widget.sessionManager.activeSession;
    if (active == null) return;
    _layout.setPaletteOpen(false);
    await openShellExportDialog(
      context: context,
      activeSession: active,
      resolveAgentName: _resolveAgentDisplayName,
    );
  }

  Future<void> _copyTranscriptMarkdown() => copyShellTranscriptMarkdown(
    activeSession: widget.sessionManager.activeSession,
    resolveAgentName: _resolveAgentDisplayName,
  );

  void _stopActiveTurn() {
    widget.sessionManager.activeSession?.cancelTurn();
  }

  Future<void> _pickWorkspaceFolder({SessionController? targetSession}) =>
      pickShellWorkspaceFolder(
        context: context,
        targetSession: targetSession,
        workspaceService: widget.workspaceService,
        sessionManager: widget.sessionManager,
        onSelectWorkspace: _selectWorkspace,
      );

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
      _layout.closeSidebar();
    }
  }

  Future<void> _openAddProjectFolderDialog() async {
    _layout.setPaletteOpen(false);
    await ProjectFolderDialog.showAdd(
      context,
      workspaceService: widget.workspaceService,
    );
  }

  Future<void> _openRenameProjectFolderDialog(ProjectFolder folder) async {
    _layout.setPaletteOpen(false);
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
  ) => handleShellUniversalSlashCommand(
    actionId: actionId,
    args: args,
    activeSession: activeSession,
    agentRegistry: widget.agentRegistry,
    onOpenForkReview: _openForkReview,
    onOpenContextTab: _openContextTab,
    onStartNewSession: _startNewSessionView,
    onOpenExportDialog: _openExportDialog,
    onSwitchSession: _switchSessionProviderModel,
    onSelectDraft: _selectDraftProviderModel,
    onOpenSettings: _openSettings,
  );

  Future<void> _submitFromEmptyState(
    String text,
    List<ComposerAttachment> attachments,
  ) => submitShellFromEmptyState(
    text: text,
    attachments: attachments,
    effectiveDraftAgentId: _effectiveDraftAgentId,
    draftModelId: _draftModelId,
    draftThoughtLevel: _draftThoughtLevel,
    draftModeId: _draftModeId,
    remoteCoordinator: _remoteCoordinator,
    workspaceService: widget.workspaceService,
    agentRegistry: widget.agentRegistry,
    settingsService: widget.settingsService,
    sessionManager: widget.sessionManager,
    skillsRegistry: _skillsRegistry,
    onPermissionRequested: _handlePermissionNotification,
  );

  Future<void> _broadcastFromEmptyState(
    String text,
    List<BroadcastTargetSlot> targets, {
    required bool autoLand,
    required BranchReturnPolicy returnPolicy,
    required bool singleRound,
    List<ComposerAttachment> attachments = const <ComposerAttachment>[],
  }) => broadcastShellFromEmptyState(
    text: text,
    targets: targets,
    autoLand: autoLand,
    returnPolicy: returnPolicy,
    singleRound: singleRound,
    attachments: attachments,
    effectiveDraftAgentId: _effectiveDraftAgentId,
    draftModelId: _draftModelId,
    draftThoughtLevel: _draftThoughtLevel,
    draftModeId: _draftModeId,
    remoteCoordinator: _remoteCoordinator,
    workspaceService: widget.workspaceService,
    agentRegistry: widget.agentRegistry,
    settingsService: widget.settingsService,
    sessionManager: widget.sessionManager,
    onPermissionRequested: _handlePermissionNotification,
  );

  Future<void> _runShellFromEmptyState(
    String command, {
    required bool sharedWithAgent,
  }) => runShellCommandFromEmptyState(
    command: command,
    sharedWithAgent: sharedWithAgent,
    effectiveDraftAgentId: _effectiveDraftAgentId,
    draftModelId: _draftModelId,
    draftThoughtLevel: _draftThoughtLevel,
    draftModeId: _draftModeId,
    remoteCoordinator: _remoteCoordinator,
    workspaceService: widget.workspaceService,
    agentRegistry: widget.agentRegistry,
    settingsService: widget.settingsService,
    sessionManager: widget.sessionManager,
    onPermissionRequested: _handlePermissionNotification,
  );

  Future<void> _openForkReview(SessionController session) async {
    _layout.setPaletteOpen(false);
    await openShellForkReview(
      context: context,
      isMounted: () => mounted,
      session: session,
      agentRegistry: widget.agentRegistry,
      settingsService: widget.settingsService,
      sessionManager: widget.sessionManager,
      composerController: _composerController,
      onRequestComposerFocus: () => _activeComposerFocusNode.requestFocus(),
      onPermissionRequested: _handlePermissionNotification,
    );
  }

  Future<void> _openAddCustomAgent() async {
    _layout.setPaletteOpen(false);
    await CustomAgentDialog.show(
      context,
      agentRegistry: widget.agentRegistry,
      workingDirectory: widget.workspaceService.activeWorkspacePath,
    );
  }

  Future<void> _openAuthenticateForSession(SessionController session) =>
      openShellAuthenticateForSession(
        context: context,
        isMounted: () => mounted,
        session: session,
        agentRegistry: widget.agentRegistry,
      );

  void _draftAgentPrompt(String prompt) {
    final trimmed = prompt.trim();
    if (trimmed.isEmpty) return;
    final cur = _composerController.text;
    final next = cur.trim().isEmpty ? trimmed : '$cur\n\n$trimmed';
    _composerController.value = TextEditingValue(
      text: next,
      selection: TextSelection.collapsed(offset: next.length),
    );
    _scheduleMainComposerFocus();
  }

  void _openSettings({SettingsTab initialTab = SettingsTab.appearance}) {
    _layout.setPaletteOpen(false);
    unawaited(
      openShellSettingsDialog(
        context: context,
        settingsService: widget.settingsService,
        agentRegistry: widget.agentRegistry,
        skillsRegistry: _skillsRegistry,
        hooksConfigService: widget.hooksConfigService,
        commandRegistry: widget.commandRegistry,
        sessionManager: widget.sessionManager,
        workspaceService: widget.workspaceService,
        browserService: widget.browserService,
        computerUseService: widget.computerUseService,
        petRuntimeService: widget.petRuntimeService,
        externalMcpService: widget.externalMcpService,
        hubRelayService: widget.hubRelayService,
        droppedFilesStream: _dropBridge.droppedPaths,
        webChipYamlPluginManager: widget.webChipYamlPluginManager,
        quickPromptHealth: _quickPromptCoordinator.hotkeyHealth,
        onOpenQuickPrompt: _quickPromptCoordinator.toggleQuickPromptMode,
        onOpenFileLink: _openFileLink,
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
        initialTab: initialTab,
      ),
    );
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
            !showLogTab && _layout.contextPanelTab == ContextPanelTab.log
            ? ContextPanelTab.plan
            : _layout.contextPanelTab;

        if (_quickPromptCoordinator.isFallbackMode) {
          return ShellQuickPromptFallbackView(
            isWindowFocused: _isWindowFocused,
            settings: settings,
            sessionManager: widget.sessionManager,
            agentRegistry: widget.agentRegistry,
            settingsService: widget.settingsService,
            initialTargetSessionId:
                _quickPromptCoordinator.fallbackInitialSessionId,
            initialWindowHeight: _quickPromptCoordinator.fallbackInitialHeight,
            initialAttachmentPaths:
                _quickPromptCoordinator.fallbackInitialAttachments,
            droppedFilesStream: _dropBridge.droppedPaths,
            isDraggingOver: _dropBridge.isDraggingOver,
            autoDetectOnInit: widget.autoDetectOnInit,
            onSubmitPrompt: _submitFromQuickPrompt,
            onExpandToMain: (sessionId) =>
                _quickPromptCoordinator.exitFallbackMode(
                  expandToMain: true,
                  selectSessionId: sessionId,
                ),
            onDismiss: () =>
                _quickPromptCoordinator.exitFallbackMode(expandToMain: false),
          );
        }

        return CallbackShortcuts(
          bindings: buildShellShortcuts(
            widget.commandRegistry,
            onToggleSidebar: _layout.toggleSidebar,
          ),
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
                          _layout.recordShellWidth(constraints.maxWidth);
                          final metrics = _layout.computeMetrics(
                            constraints.maxWidth,
                            settings,
                          );
                          final remoteController =
                              _remoteCoordinator.activeMirrorController;
                          final effectiveSession =
                              remoteController ?? activeSession;
                          final effectiveKey =
                              _remoteCoordinator.activeSessionKey ??
                              effectiveSession?.state.id;

                          final centerContent = buildShellCenterPane(
                            context: context,
                            effectiveSession: effectiveSession,
                            effectiveKey: effectiveKey,
                            settings: settings,
                            showLogTab: showLogTab,
                            composerController: _composerController,
                            emptyComposerFocusNode: _focusPool.emptyFocusNode,
                            focusNodeForSession: _focusPool.focusNodeForSession,
                            agentRegistry: widget.agentRegistry,
                            workspaceService: widget.workspaceService,
                            settingsService: widget.settingsService,
                            sessionManager: widget.sessionManager,
                            skillsRegistry: _skillsRegistry,
                            remoteCoordinator: _remoteCoordinator,
                            shellAssistant: widget.shellAssistant,
                            inputHistory: widget.inputHistory,
                            composerAttachmentInbox: _composerAttachmentInbox,
                            droppedFilesStream: _dropBridge.droppedPaths,
                            effectiveDraftAgentId: _effectiveDraftAgentId,
                            draftModelId: _draftModelId,
                            draftThoughtLevel: _draftThoughtLevel,
                            draftModeId: _draftModeId,
                            layout: _layout,
                            mainlineReadingPosition: _mainlineReadingPosition,
                            onSelectWorkspace: _selectWorkspace,
                            onSelectDraftProviderModel:
                                _selectDraftProviderModel,
                            onSetDraftThoughtLevel: (lvl) {
                              setState(() => _draftThoughtLevel = lvl);
                              unawaited(
                                widget.settingsService.setPreferredThoughtLevel(
                                  lvl,
                                  agentId: _effectiveDraftAgentId,
                                ),
                              );
                            },
                            onSetDraftMode: (mode) {
                              setState(() => _draftModeId = mode);
                              unawaited(
                                widget.settingsService.setPreferredModeId(
                                  mode,
                                  agentId: _effectiveDraftAgentId,
                                ),
                              );
                            },
                            onSubmitFromEmptyState: _submitFromEmptyState,
                            onBroadcastFromEmptyState: _broadcastFromEmptyState,
                            onRunShellFromEmptyState: _runShellFromEmptyState,
                            onOpenSettings: _openSettings,
                            onOpenAddCustomAgent: _openAddCustomAgent,
                            onUniversalCommand: _handleUniversalSlashCommand,
                            onOpenLogPanel: _openLogPanel,
                            onOpenDiffInReview: _openDiffInReview,
                            onCopyRedactedDiagnostics: _copyRedactedDiagnostics,
                            onCloseInThreadSearch: _closeInThreadSearch,
                            onSelectSessionModel: _selectSessionModel,
                            onSwitchSessionProviderModel:
                                _switchSessionProviderModel,
                            onSwitchRemoteSessionProviderModel:
                                _switchRemoteSessionProviderModel,
                            onSelectSessionThoughtLevel:
                                _selectSessionThoughtLevel,
                            onSelectSessionMode: _selectSessionMode,
                            onOpenAuthenticateForSession:
                                _openAuthenticateForSession,
                            onOpenUsageTab: () =>
                                _openContextTab(ContextPanelTab.usage),
                            onOpenFileLink: _openFileLink,
                            onOpenImageLightbox: _openImageLightboxItems,
                            onOpenTurnGraph: _openTurnGraph,
                            onClearActiveRemoteSession:
                                _clearActiveRemoteSession,
                            onSelectRemoteSession: (nodeId, sessionId) =>
                                _selectRemoteSession(nodeId, sessionId),
                          );

                          final kbNav = bindShellKnowledgeNavigation(
                            breadcrumbs: _kbJumpBreadcrumbs,
                            sessionManager: widget.sessionManager,
                            remoteCoordinator: _remoteCoordinator,
                            layout: _layout,
                            knowledgeService: widget.knowledgeService,
                            currentEntryId:
                                _mainlineReadingPosition.value.entryId,
                            onClearRemote: _clearActiveRemoteSession,
                            onSelectRemote: _selectRemoteSession,
                            closeFloatingSidebar: metrics.floatPanels,
                          );

                          final sidebar = buildShellSidebarPanel(
                            isOpen: metrics.effectiveSidebarOpen,
                            width: metrics.sidebarWidth,
                            isResizing: _layout.draggingSidebarWidth != null,
                            floatPanels: metrics.floatPanels,
                            sessionManager: widget.sessionManager,
                            workspaceService: widget.workspaceService,
                            hubRelayService: widget.hubRelayService,
                            knowledgeService: widget.knowledgeService,
                            onJumpToAnchor: kbNav.onJumpToAnchor,
                            remoteCoordinator: _remoteCoordinator,
                            agentRegistry: widget.agentRegistry,
                            commandRegistry: widget.commandRegistry,
                            onSelectRemoteSession: _selectRemoteSession,
                            onNewRemoteSession: _createAndSelectRemoteSession,
                            onOpenSettings: _openSettings,
                            onOpenAddProjectFolderDialog:
                                _openAddProjectFolderDialog,
                            onReferenceSession:
                                _referenceSessionInActiveComposer,
                            onReferenceRemoteSession:
                                _referenceRemoteSessionInActiveComposer,
                            onNewSessionInFolder: _startNewSessionInFolder,
                            onRenameProjectFolder:
                                _openRenameProjectFolderDialog,
                            onNewSession: () {
                              _startNewSessionView();
                              if (metrics.floatPanels) {
                                _layout.closeSidebar();
                              }
                            },
                            onSelectLocalSession: (id) {
                              _clearActiveRemoteSession();
                              final changed =
                                  widget.sessionManager.activeSessionId != id;
                              if (changed && _layout.transcriptSearchOpen) {
                                _layout.closeInThreadSearch();
                              }
                              widget.sessionManager.selectSession(id);
                              if (metrics.floatPanels) {
                                _layout.closeSidebar();
                              }
                              if (!changed) {
                                _scheduleMainComposerFocus();
                              }
                            },
                            onSelectSearchHit: _selectSearchHit,
                          );

                          final contextPanel = buildShellContextPanel(
                            layout: _layout,
                            metrics: metrics,
                            activeTab: effectiveContextTab,
                            showLogTab: showLogTab,
                            logBuffer: widget.logBuffer,
                            buildDiagnosticsBundle: _buildRedactedDiagnostics,
                            agentRegistry: widget.agentRegistry,
                            sessionManager: widget.sessionManager,
                            effectiveSession: effectiveSession,
                            workspacePathCatalog:
                                effectiveSession != null &&
                                    !effectiveSession.isRemoteMirror
                                ? widget.workspaceService.buildPathCatalog()
                                : WorkspacePathCatalog.empty,
                            mainlineReadingPosition: _mainlineReadingPosition,
                            onSelectEntry: _layout.jumpToTranscriptEntry,
                            onRequestFork: _requestInlineFork,
                            onPrefillComposer: _prefillComposer,
                            onOpenTurnGraph: _openTurnGraph,
                            onClearActiveRemoteSession:
                                _clearActiveRemoteSession,
                            onSelectRemoteSession: (nodeId, sessionId) =>
                                _selectRemoteSession(nodeId, sessionId),
                            onInspectDiff: _openDiffInReview,
                            onOpenFileLink: _openFileLink,
                            onOpenImageLightbox: _openSingleImageLightbox,
                            settings: settings,
                            settingsService: widget.settingsService,
                            browserService: widget.browserService,
                            remoteCoordinator: _remoteCoordinator,
                            commandRegistry: widget.commandRegistry,
                            onOpenSettings: _openSettings,
                          );

                          return ShellWorkbenchStage(
                            isEmptyState: effectiveSession == null,
                            remoteMode: _remoteCoordinator.draftNodeId != null,
                            enableAmbientIdle:
                                effectiveSession == null &&
                                _composerController.text.isEmpty,
                            settings: settings,
                            settingsService: widget.settingsService,
                            layout: _layout,
                            metrics: metrics,
                            titleBar: buildShellTitleBar(
                              activeSession: activeSession,
                              colors: colors,
                              commandRegistry: widget.commandRegistry,
                              settings: settings,
                              remoteCoordinator: _remoteCoordinator,
                              knowledgeService: widget.knowledgeService,
                              sessionManager: widget.sessionManager,
                              jumpBreadcrumbs: _kbJumpBreadcrumbs,
                              onJumpToAnchor: kbNav.onJumpToAnchor,
                              onReturnToJumpOrigin: kbNav.onReturnToOrigin,
                              isSidebarOpen: metrics.effectiveSidebarOpen,
                              isContextPanelOpen: metrics.effectiveContextOpen,
                              isPaletteOpen: _layout.paletteOpen,
                              isMaximized: _isMaximized,
                              onToggleSidebar: _layout.toggleSidebar,
                              onToggleContextPanel: _layout.toggleContextPanel,
                              onOpenPalette: _togglePalette,
                              onToggleChainOfThought: () => unawaited(
                                widget.settingsService.setShowChainOfThought(
                                  !settings.showChainOfThought,
                                ),
                              ),
                              onToggleQuickPromptMode:
                                  _quickPromptCoordinator.toggleQuickPromptMode,
                              onOpenPlanPanel: _openPlanPanel,
                              onOpenForkReview: _openForkReview,
                            ),
                            centerContent: centerContent,
                            sidebar: sidebar,
                            contextPanel: contextPanel,
                            footer: settings.showTelemetryStatusBar
                                ? ShellTelemetryFooter(
                                    effectiveSession: effectiveSession,
                                    workspaceService: widget.workspaceService,
                                    remoteNodeName:
                                        _remoteCoordinator.activeNodeName,
                                    onOpenUsage: () =>
                                        _openContextTab(ContextPanelTab.usage),
                                    onPickWorkspace: _pickWorkspaceFolder,
                                  )
                                : null,
                          );
                        },
                      ),
                      if (widget.localApiService != null)
                        ShellCrossSessionApprovalOverlay(
                          localApiService: widget.localApiService!,
                          onJumpToSession: (id) =>
                              widget.sessionManager.selectSession(id),
                        ),
                      if (widget.externalMcpService != null)
                        ShellExternalMcpApprovalOverlay(
                          externalMcpService: widget.externalMcpService!,
                        ),
                      CommandPaletteOverlay(
                        isOpen: _layout.paletteOpen,
                        registry: widget.commandRegistry,
                        onDismiss: ({required bool restoreFocus}) =>
                            _dismissPalette(restoreComposerFocus: restoreFocus),
                        onSearchSessions: widget.sessionManager.searchSessions,
                        onSelectSearchHit: (hit, query) =>
                            _selectSearchHit(hit, query),
                      ),
                      ShellWindowDropOverlay(
                        isDragging: _dropBridge.isDraggingOver,
                      ),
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
}
