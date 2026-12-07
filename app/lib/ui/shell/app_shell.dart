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
import '../../agents/agent_registry.dart';
import '../../agents/composer_attachment.dart';
import '../../infra/app_paths.dart';
import '../../infra/desktop_notifier.dart';
import '../../infra/desktop_window.dart';
import '../../infra/diagnostics_bundle.dart';
import '../../infra/file_preview_loader.dart';
import '../../infra/log_buffer.dart';
import '../../infra/polyglot_db.dart';
import '../../infra/quick_prompt_bridge.dart';
import '../../infra/quick_prompt_hotkey.dart';
import '../../infra/quick_prompt_ipc.dart';
import '../../infra/window_drop_bridge.dart';
import '../../l10n/l10n.dart';
import '../../services/app_settings.dart';
import '../../services/built_in_browser_service.dart';
import '../../services/command_registry.dart';
import '../../services/computer_use_service.dart';
import '../../services/skills_registry.dart';
import '../../services/web_chip_live_service.dart';
import '../../services/workspace_service.dart';
import '../../session/agent_state_event.dart';
import '../../session/session_controller.dart';
import '../../session/transcript_exporter.dart';
import '../../session/transcript_models.dart';
import '../design/glow_layer.dart';
import '../design/polyglot_theme.dart';
import '../design/shortcut_key_bridge.dart';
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
import 'sidebar_panel.dart';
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
    this.browserService,
    this.webChipLiveService,
    this.computerUseService,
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
  final BuiltInBrowserService? browserService;
  final WebChipLiveService? webChipLiveService;
  final ComputerUseService? computerUseService;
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
  FilePreviewRequest? _activePreviewRequest;
  int _previewRequestRevision = 0;
  bool _paletteOpen = false;
  bool _transcriptSearchOpen = false;
  String? _transcriptSearchQuery;
  String? _transcriptJumpEntryId;
  int _transcriptSearchEpoch = 0;
  bool _quickPromptMode = false;
  String? _quickPromptInitialSessionId;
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
  late final WindowDropBridge _dropBridge;
  late final QuickPromptHotkeyController _quickPromptHotkey;
  String? _registeredCommandsLocaleCode;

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
  late Listenable _shellListenable;

  void _rebuildShellListenable() {
    _shellListenable = Listenable.merge([
      widget.sessionManager,
      widget.workspaceService,
      widget.settingsService,
      widget.agentRegistry,
      widget.commandRegistry,
      _skillsRegistry,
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
    _rebuildShellListenable();
    _draftAgentId = s.defaultAgentId;
    _draftModelId = s.preferredModelId;
    _draftThoughtLevel = s.preferredThoughtLevel;
    _draftModeId = s.preferredModeId;

    // Instant 0% idle CPU cold restore of persisted SQLite session headers
    // (entries hydrate lazily on first open for < 1 s startup at scale).
    widget.sessionManager.restoreFromDatabase(
      executableOverrideFor: (agentId) =>
          widget.settingsService.settings.executableOverrideFor(agentId),
      onPermissionRequested: _handlePermissionNotification,
      lazyLoadEntries: true,
    );

    _dropBridge = WindowDropBridge();
    _floatingQuickPromptAgentId = s.defaultAgentId;
    _quickPromptHostBridge = QuickPromptHostBridge(
      onSubmit: (req) => unawaited(_handleFloatingQuickPromptSubmit(req)),
      onExpandToMain: _handleFloatingQuickPromptExpand,
      onDismissed: _handleFloatingQuickPromptDismissed,
      onSelectTarget: _handleFloatingQuickPromptSelectTarget,
      onSelectAgent: _handleFloatingQuickPromptSelectAgent,
    );
    _quickPromptProcessHost = QuickPromptProcessHost(
      getMainWindowHandle: _quickPromptHostBridge.getMainWindowHandle,
      onSubmit: (req) => unawaited(_handleFloatingQuickPromptSubmit(req)),
      onExpandToMain: _handleFloatingQuickPromptExpand,
      onDismissed: _handleFloatingQuickPromptDismissed,
      onSelectTarget: _handleFloatingQuickPromptSelectTarget,
      onSelectAgent: _handleFloatingQuickPromptSelectAgent,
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
    if (oldWidget.sessionManager != widget.sessionManager ||
        oldWidget.workspaceService != widget.workspaceService ||
        oldWidget.settingsService != widget.settingsService ||
        oldWidget.agentRegistry != widget.agentRegistry ||
        oldWidget.commandRegistry != widget.commandRegistry) {
      _rebuildShellListenable();
    }
  }

  void _onSettingsChanged() {
    final s = widget.settingsService.settings;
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
    final disabled = widget.settingsService.settings.disabledSkillSources;
    if (ws != _lastSkillsWorkspace ||
        disabled.join(',') != _lastDisabledSkillSources.join(',')) {
      unawaited(_refreshSkillsHub());
    }
  }

  Future<void> _refreshSkillsHub() async {
    final ws = widget.workspaceService.activeWorkspacePath;
    final disabled = widget.settingsService.settings.disabledSkillSources;
    _lastSkillsWorkspace = ws;
    _lastDisabledSkillSources = List<String>.of(disabled);
    await _skillsRegistry.refresh(
      workspacePath: ws,
      disabledSourceIds: disabled.toSet(),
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
    } else if (event is WindowBlurredEvent) {
      if (_isWindowFocused && mounted) {
        setState(() => _isWindowFocused = false);
      } else {
        _isWindowFocused = false;
      }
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
    widget.workspaceService.removeListener(_onSkillsTriggerChanged);
    widget.settingsService.removeListener(_onSettingsChanged);
    widget.browserService?.registerDockedHost(null);
    _floatingQuickPromptSyncTimer?.cancel();
    _detachFloatingQuickPromptSession();
    _quickPromptProcessHost.dispose();
    _quickPromptHostBridge.dispose();
    _quickPromptHotkey.dispose();
    _dropBridge.dispose();
    if (_ownsSkillsRegistry) {
      _skillsRegistry.dispose();
    }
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
          title: 'Open Built-in Browser',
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
        title: 'Web Chips: Manage website chip plugins & rules',
        category: 'Plugins',
        opensModal: true,
        execute: () => _openSettings(initialTab: SettingsTab.webChips),
      ),
      if (widget.browserService != null) ...[
        AppCommand(
          id: 'settings.browser',
          title: 'Browser: Built-in browser, Edge/Chrome import & CDP auth',
          category: 'Plugins',
          opensModal: true,
          execute: () => _openSettings(initialTab: SettingsTab.browser),
        ),
        AppCommand(
          id: 'browser.open',
          title: 'Open Polyglot Built-in Browser',
          category: 'Plugins',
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
          title: 'Computer Use: Guided OS permissions & elevated access wizard',
          category: 'Plugins',
          opensModal: true,
          execute: () => _openSettings(initialTab: SettingsTab.computerUse),
        ),
        AppCommand(
          id: 'computer_use.emergency_stop',
          title: 'Computer Use: Trigger Emergency Kill-Switch',
          category: 'Safety',
          execute: () => widget.computerUseService!.emergencyStop(),
        ),
      ],
      AppCommand(
        id: 'queue.resume',
        title: 'Resume paused prompt queue',
        category: 'Session',
        isEnabled: () {
          final s = widget.sessionManager.activeSession?.state;
          return s != null && s.hasQueuedPrompts && s.isQueuePaused;
        },
        execute: () {
          final active = widget.sessionManager.activeSession;
          if (active != null) {
            unawaited(active.resumeQueue(skillsRegistry: _skillsRegistry));
          }
        },
      ),
      AppCommand(
        id: 'queue.clear',
        title: 'Clear queued prompts',
        category: 'Session',
        isEnabled: () =>
            widget.sessionManager.activeSession?.state.hasQueuedPrompts ??
            false,
        execute: () =>
            widget.sessionManager.activeSession?.clearQueuedPrompts(),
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
    String? latestMarkdown;
    if (state != null) {
      for (var i = state.entries.length - 1; i >= 0; i--) {
        final entry = state.entries[i];
        if (entry is AssistantMessageEntry && entry.text.trim().isNotEmpty) {
          latestMarkdown = entry.text;
          break;
        }
      }
    }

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
      latestAssistantMarkdown: latestMarkdown,
      isBusy: state?.isBusy ?? false,
      hasPendingPermission: state?.pendingPermission != null,
      hasPendingQuestion: state?.pendingQuestion != null,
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

  void _enterFallbackQuickPromptMode() {
    if (!mounted) return;
    final settings = widget.settingsService.settings;
    final initialTarget =
        settings.quickPromptTargetMode == QuickPromptTargetMode.newGeneral
        ? null
        : (widget.sessionManager.activeSessionId ??
              widget.sessionManager.sessions.firstOrNull?.state.id);
    final initialSession = _findSessionById(initialTarget);
    initialSession?.ensureEntriesLoaded();
    final initialHeight = QuickPromptWindow.preferredHeightFor(
      initialSession?.state,
    );
    final snapshot = widget.autoDetectOnInit
        ? DesktopWindow.captureQuickPromptSnapshot()
        : null;
    setState(() {
      _paletteOpen = false;
      _quickPromptWindowSnapshot = snapshot;
      _quickPromptInitialSessionId = initialTarget;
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
        preferredModelId: settings.preferredModelId,
        preferredThoughtLevel: settings.preferredThoughtLevel,
        preferredModeId: settings.preferredModeId,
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
    final ws =
        widget.sessionManager.activeSession?.state.workspacePath ??
        widget.workspaceService.activeWorkspacePath;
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

    if (!settings.openFileLinksInPreview &&
        !isRemoteOrData &&
        !isImageTarget) {
      unawaited(
        DesktopWindow.openInExternalEditor(
          target.path,
          workspacePath: ws,
          line: target.startLine,
          settings: settings,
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
    final ws =
        widget.sessionManager.activeSession?.state.workspacePath ??
        widget.workspaceService.activeWorkspacePath;
    final safeIndex = initialIndex.clamp(0, items.length - 1);
    final item = items[safeIndex];
    final rawSource = (item.url != null && item.url!.trim().isNotEmpty)
        ? _normalizeImageSource(item.url!)
        : (item.path != null && item.path!.trim().isNotEmpty)
        ? _normalizeImageSource(item.path!)
        : item.effectiveDisplayName;

    _openInReviewPreview(
      FilePreviewRequest(
        path: rawSource,
        workspacePath: ws,
        inlineBytes: item.bytes,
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
            path: isRemoteOrData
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
    final cached = widget.agentRegistry.capabilitiesFor(agentId);
    final effectiveModelId =
        modelId ?? cached?.optionForSlot(AgentConfigSlot.model)?.currentValue;
    final thoughtOpt = cached?.thoughtLevelForModel(effectiveModelId);
    final nextThoughtLevel = thoughtOpt == null
        ? null
        : ((_draftThoughtLevel != null &&
                  thoughtOpt.options.any(
                    (o) => o.value == _draftThoughtLevel,
                  ))
              ? _draftThoughtLevel
              : thoughtOpt.currentValue);
    setState(() {
      _draftAgentId = agentId;
      _draftModelId = effectiveModelId;
      _draftThoughtLevel = nextThoughtLevel;
      _draftModeId = cached?.optionForSlot(AgentConfigSlot.mode)?.currentValue;
    });
    unawaited(widget.settingsService.setDefaultAgentId(agentId));
    if (effectiveModelId != null) {
      unawaited(widget.settingsService.setPreferredModelId(effectiveModelId));
    }
    if (nextThoughtLevel != null) {
      unawaited(
        widget.settingsService.setPreferredThoughtLevel(nextThoughtLevel),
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
  }

  void _selectSessionModel(SessionController session, String modelId) {
    final cached = widget.agentRegistry.capabilitiesFor(session.profile.id);
    unawaited(widget.settingsService.setPreferredModelId(modelId));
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
    final override = widget.settingsService.settings.executableOverrideFor(
      agentId,
    );
    final cached = widget.agentRegistry.capabilitiesFor(agentId);
    unawaited(
      session.switchProvider(
        targetProfile: adapter.profile,
        targetModelId: modelId,
        executableOverride: override,
        cachedCapabilities: cached,
      ),
    );
  }

  void _selectSessionThoughtLevel(SessionController session, String level) {
    unawaited(widget.settingsService.setPreferredThoughtLevel(level));
    unawaited(session.selectThoughtLevel(level));
  }

  void _selectSessionMode(SessionController session, String modeId) {
    unawaited(widget.settingsService.setPreferredModeId(modeId));
    unawaited(session.selectMode(modeId));
  }

  void _focusComposer() {
    if (_paletteOpen) {
      setState(() => _paletteOpen = false);
    }
    _activeComposerFocusNode.requestFocus();
  }

  void _startNewSessionView() {
    if (_transcriptSearchOpen) {
      setState(() {
        _transcriptSearchOpen = false;
        _transcriptJumpEntryId = null;
      });
    }
    widget.sessionManager.selectSession(null);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !_paletteOpen) {
        _activeComposerFocusNode.requestFocus();
      }
    });
  }

  String _buildRedactedDiagnostics() => DiagnosticsBundleBuilder.build(
    logBuffer: widget.logBuffer,
    agentRegistry: widget.agentRegistry,
    activeSession: widget.sessionManager.activeSession?.state,
  );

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

  Future<void> _pickWorkspaceFolder() async {
    final chosen = await getDirectoryPath(
      initialDirectory: widget.workspaceService.activeWorkspacePath,
      confirmButtonText: 'Select Workspace',
    );
    if (chosen != null && chosen.trim().isNotEmpty) {
      await _selectWorkspace(chosen);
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
    final pathController = TextEditingController(
      text: widget.workspaceService.activeWorkspacePath ?? '',
    );
    final nameController = TextEditingController();
    var createIfMissing = true;
    String? errorText;

    await showDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) {
          final colors = context.colors;
          Future<void> submit() async {
            final rawPath = pathController.text.trim();
            final rawName = nameController.text.trim();
            try {
              await widget.workspaceService.addProjectFolder(
                rawPath,
                name: rawName.isEmpty ? null : rawName,
                createIfMissing: createIfMissing,
                selectActive: true,
              );
              if (dialogContext.mounted) {
                Navigator.of(dialogContext).pop();
              }
            } on WorkspaceFolderException catch (err) {
              setDialogState(() => errorText = err.message);
            } catch (err) {
              setDialogState(() => errorText = err.toString());
            }
          }

          return AlertDialog(
            backgroundColor: colors.bgElevated,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
              side: BorderSide(color: colors.borderSubtle),
            ),
            title: Text(
              'Add or Create Project Folder',
              style: PolyglotTypography.uiLabel(
                colors.textPrimary,
                size: 14,
                weight: FontWeight.w600,
              ),
            ),
            content: SizedBox(
              width: 440,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: pathController,
                          autofocus: true,
                          style: PolyglotTypography.mono(
                            colors.textPrimary,
                            size: 12,
                          ),
                          decoration: const InputDecoration(
                            labelText: 'Folder path',
                            hintText: '~/projects/my-project',
                            isDense: true,
                            border: OutlineInputBorder(),
                          ),
                          onSubmitted: (_) => unawaited(submit()),
                        ),
                      ),
                      const SizedBox(width: 8),
                      OutlinedButton(
                        onPressed: () async {
                          final picked = await getDirectoryPath(
                            initialDirectory: pathController.text.trim().isNotEmpty
                                ? pathController.text.trim()
                                : widget.workspaceService.activeWorkspacePath,
                            confirmButtonText: 'Select Folder',
                          );
                          if (picked != null && picked.trim().isNotEmpty) {
                            setDialogState(() {
                              pathController.text = picked;
                              errorText = null;
                            });
                          }
                        },
                        child: const Text('Browse…'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: nameController,
                    style: PolyglotTypography.uiLabel(
                      colors.textPrimary,
                      size: 12.5,
                    ),
                    decoration: const InputDecoration(
                      labelText: 'Display name (optional)',
                      hintText: 'Defaults to folder name',
                      isDense: true,
                      border: OutlineInputBorder(),
                    ),
                    onSubmitted: (_) => unawaited(submit()),
                  ),
                  const SizedBox(height: 10),
                  InkWell(
                    borderRadius: BorderRadius.circular(6),
                    onTap: () => setDialogState(
                      () => createIfMissing = !createIfMissing,
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: Row(
                        children: [
                          SizedBox(
                            width: 20,
                            height: 20,
                            child: Checkbox(
                              value: createIfMissing,
                              onChanged: (v) => setDialogState(
                                () => createIfMissing = v ?? true,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              'Create folder on disk if it does not exist',
                              style: PolyglotTypography.uiLabel(
                                colors.textSecondary,
                                size: 12,
                                weight: FontWeight.w400,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  if (errorText != null) ...[
                    const SizedBox(height: 8),
                    Text(
                      errorText!,
                      style: PolyglotTypography.uiLabel(
                        colors.statusDanger,
                        size: 11.5,
                        weight: FontWeight.w500,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: () => unawaited(submit()),
                child: const Text('Save Folder'),
              ),
            ],
          );
        },
      ),
    );
    pathController.dispose();
    nameController.dispose();
  }

  Future<void> _openRenameProjectFolderDialog(ProjectFolder folder) async {
    final controller = TextEditingController(text: folder.displayName);
    await showDialog<void>(
      context: context,
      builder: (dialogContext) {
        final colors = dialogContext.colors;
        Future<void> submit() async {
          await widget.workspaceService.updateProjectFolder(
            folder.id,
            name: controller.text.trim(),
            clearName: controller.text.trim().isEmpty,
          );
          if (dialogContext.mounted) {
            Navigator.of(dialogContext).pop();
          }
        }

        return AlertDialog(
          backgroundColor: colors.bgElevated,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: BorderSide(color: colors.borderSubtle),
          ),
          title: Text(
            'Rename Project Folder',
            style: PolyglotTypography.uiLabel(
              colors.textPrimary,
              size: 14,
              weight: FontWeight.w600,
            ),
          ),
          content: SizedBox(
            width: 360,
            child: TextField(
              controller: controller,
              autofocus: true,
              style: PolyglotTypography.uiLabel(colors.textPrimary, size: 12.5),
              decoration: InputDecoration(
                labelText: 'Display name',
                helperText: folder.path,
                helperMaxLines: 1,
                isDense: true,
                border: const OutlineInputBorder(),
              ),
              onSubmitted: (_) => unawaited(submit()),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => unawaited(submit()),
              child: const Text('Save'),
            ),
          ],
        );
      },
    );
    controller.dispose();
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
      preferredModelId: _draftModelId ?? settings.preferredModelId,
      preferredThoughtLevel:
          _draftThoughtLevel ?? settings.preferredThoughtLevel,
      preferredModeId: _draftModeId ?? settings.preferredModeId,
      onPermissionRequested: _handlePermissionNotification,
    );
    await controller.sendPrompt(
      text,
      attachments: attachments,
      skillsRegistry: _skillsRegistry,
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
      sourceTitle: session.state.title ?? 'Session',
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
        quickPromptHealth: _quickPromptHealth,
        onOpenQuickPrompt: _toggleQuickPromptMode,
        onPreviewSkill: (skill) => _openFileLink(
          FileLinkTarget(path: skill.skillFilePath),
        ),
        onCopyDiagnostics: _copyRedactedDiagnostics,
        onOpenLogsFolder: _openLogsFolder,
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

                        final centerContent = AnimatedSwitcher(
                          duration: PolyglotMotion.normal(context),
                          switchInCurve: PolyglotMotion.easeOut,
                          switchOutCurve: Curves.easeInCubic,
                          layoutBuilder: (currentChild, previousChildren) =>
                              Stack(
                                fit: StackFit.expand,
                                children: [...previousChildren, ?currentChild],
                              ),
                          child: activeSession == null
                              ? EmptyStateView(
                                  key: const ValueKey<String>('__empty__'),
                                  composerController: _composerController,
                                  composerFocusNode: _emptyComposerFocusNode,
                                  agentRegistry: widget.agentRegistry,
                                  selectedAgentId: _effectiveDraftAgentId,
                                  selectedModelId: _draftModelId,
                                  selectedThoughtLevel: _draftThoughtLevel,
                                  selectedModeId: _draftModeId,
                                  workspacePath: widget
                                      .workspaceService
                                      .activeWorkspacePath,
                                  recentWorkspaces: widget.workspaceService
                                      .recentWorkspaces(limit: 3),
                                  onSelectWorkspace: (path) =>
                                      unawaited(_selectWorkspace(path)),
                                  onSelectModel: (id) =>
                                      _selectDraftProviderModel(
                                        _effectiveDraftAgentId,
                                        id,
                                      ),
                                  onSwitchProviderModel:
                                      _selectDraftProviderModel,
                                  onSelectThoughtLevel: (lvl) {
                                    setState(() => _draftThoughtLevel = lvl);
                                    unawaited(
                                      widget.settingsService
                                          .setPreferredThoughtLevel(lvl),
                                    );
                                  },
                                  onSelectMode: (mode) {
                                    setState(() => _draftModeId = mode);
                                    unawaited(
                                      widget.settingsService.setPreferredModeId(
                                        mode,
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
                                  onOpenSettings: _openSettings,
                                  onOpenAgentsSettings: () => _openSettings(
                                    initialTab: SettingsTab.agents,
                                  ),
                                  onAddCustomAgent: () =>
                                      unawaited(_openAddCustomAgent()),
                                  hubSkills: _skillsRegistry.skills,
                                  droppedFilesStream: _dropBridge.droppedPaths,
                                  onUniversalCommand: (actionId, args) =>
                                      _handleUniversalSlashCommand(
                                        actionId,
                                        args,
                                        null,
                                      ),
                                )
                              : TranscriptView(
                                  key: ValueKey<String>(activeSession.state.id),
                                  controller: activeSession,
                                  composerController: _composerController,
                                  composerFocusNode: _focusNodeForSession(
                                    activeSession.state.id,
                                  ),
                                  recentWorkspaces: widget.workspaceService
                                      .recentWorkspaces(limit: 3),
                                  agentRegistry: widget.agentRegistry,
                                  showLogButton: showLogTab,
                                  onOpenLog: _openLogPanel,
                                  onOpenDiffInReview: _openDiffInReview,
                                  onRetryConnect: () => unawaited(
                                    activeSession.connect(manualRetry: true),
                                  ),
                                  onCopyDiagnostics: _copyRedactedDiagnostics,
                                  isSearchOpen: _transcriptSearchOpen,
                                  initialSearchQuery: _transcriptSearchQuery,
                                  jumpToEntryId: _transcriptJumpEntryId,
                                  searchRequestEpoch: _transcriptSearchEpoch,
                                  onCloseSearch: _closeInThreadSearch,
                                  onSelectModel: (id) =>
                                      _selectSessionModel(activeSession, id),
                                  onSwitchProviderModel: (agentId, modelId) =>
                                      _switchSessionProviderModel(
                                        activeSession,
                                        agentId,
                                        modelId,
                                      ),
                                  onAddCustomAgent: () =>
                                      unawaited(_openAddCustomAgent()),
                                  onSelectThoughtLevel: (level) =>
                                      _selectSessionThoughtLevel(
                                        activeSession,
                                        level,
                                      ),
                                  onToggleFastMode: (enabled) => unawaited(
                                    activeSession.setFastMode(enabled),
                                  ),
                                  onSelectMode: (modeId) =>
                                      _selectSessionMode(activeSession, modeId),
                                  onToggleCollaborationPlan: (enabled) =>
                                      unawaited(
                                        activeSession.setCollaborationPlanMode(
                                          enabled,
                                        ),
                                      ),
                                  onAuthenticateAgent: () => unawaited(
                                    _openAuthenticateForSession(activeSession),
                                  ),
                                  onOpenUsage: () =>
                                      _openContextTab(ContextPanelTab.usage),
                                  onOpenFileLink: _openFileLink,
                                  onOpenImageLightbox: _openImageLightboxItems,
                                  showImageThumbnails:
                                      settings.showImageThumbnails,
                                  busySubmitBehavior:
                                      settings.busySubmitBehavior,
                                  skillsRegistry: _skillsRegistry,
                                  droppedFilesStream: _dropBridge.droppedPaths,
                                  onUniversalCommand: (actionId, args) =>
                                      _handleUniversalSlashCommand(
                                        actionId,
                                        args,
                                        activeSession,
                                      ),
                                ),
                        );

                        final sidebar = SidebarPanel(
                          isOpen: effectiveSidebarOpen,
                          sessionManager: widget.sessionManager,
                          workspaceService: widget.workspaceService,
                          agentRegistry: widget.agentRegistry,
                          newSessionShortcutLabel: widget.commandRegistry
                              .effectiveShortcut('session.new')
                              ?.platformLabel,
                          width: sidebarWidth,
                          isResizing: _draggingSidebarWidth != null,
                          elevatedOverlay: floatPanels,
                          onAddProjectFolder: () =>
                              unawaited(_openAddProjectFolderDialog()),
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
                          activeSession: activeSession,
                          focusedReviewToolCallId: _focusedReviewToolCallId,
                          reviewFocusRevision: _reviewFocusRevision,
                          onInspectDiff: _openDiffInReview,
                          previewRequest: _activePreviewRequest,
                          previewRequestRevision: _previewRequestRevision,
                          onOpenFileLink: _openFileLink,
                          onOpenImageLightbox: _openSingleImageLightbox,
                          settings: settings,
                          settingsService: widget.settingsService,
                          browserService: widget.browserService,
                          commandRegistry: widget.commandRegistry,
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

                        return Column(
                          children: [
                            _buildTitleBar(
                              activeSession,
                              colors,
                              isSidebarOpen: effectiveSidebarOpen,
                              isContextPanelOpen: effectiveContextOpen,
                            ),
                            Expanded(
                              child: Stack(
                                fit: StackFit.expand,
                                children: [
                                  Positioned.fill(
                                    key: const ValueKey<String>('shell-center'),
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
                                      child: centerContent,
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
                                            alpha: context.isDark ? 0.34 : 0.14,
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
                                    child: sidebar,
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
                                    child: contextPanel,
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
                          ],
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
