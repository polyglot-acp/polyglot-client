import 'dart:async';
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
import '../../services/app_settings.dart';
import '../../services/command_registry.dart';
import '../../services/skills_registry.dart';
import '../../services/workspace_service.dart';
import '../../session/agent_state_event.dart';
import '../../session/session_controller.dart';
import '../../session/transcript_exporter.dart';
import '../design/glow_layer.dart';
import '../design/polyglot_theme.dart';
import '../features/composer/markdown_text_controller.dart';
import '../features/empty/empty_state_view.dart';
import '../features/palette/command_palette.dart';
import '../features/preview/image_lightbox_dialog.dart';
import '../features/preview/plugins/image_media_preview_plugin.dart';
import '../features/preview/preview_plugin.dart';
import '../features/review/fork_review_dialog.dart';
import '../features/settings/agent_auth_dialog.dart';
import '../features/settings/custom_agent_dialog.dart';
import '../features/settings/settings_dialog.dart';
import '../features/transcript/transcript_export_dialog.dart';
import '../features/transcript/transcript_view.dart';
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
    this.autoDetectOnInit = true,
  });

  final SettingsService settingsService;
  final WorkspaceService workspaceService;
  final SessionManager sessionManager;
  final CommandRegistry commandRegistry;
  final AgentRegistry agentRegistry;
  final LogBuffer logBuffer;
  final SkillsRegistry? skillsRegistry;
  final bool autoDetectOnInit;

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
    _draftAgentId = s.defaultAgentId;
    _draftModelId = s.preferredModelId;
    _draftThoughtLevel = s.preferredThoughtLevel;
    _draftModeId = s.preferredModeId;

    // Instant 0% idle CPU cold restore of persisted SQLite sessions
    widget.sessionManager.restoreFromDatabase(
      executableOverrideFor: (agentId) =>
          widget.settingsService.settings.executableOverrideFor(agentId),
      onPermissionRequested: _handlePermissionNotification,
    );

    _registerCommands();
    _isMaximized = DesktopWindow.current?.isMaximized ?? false;
    if (DesktopWindow.isSupported) {
      try {
        _windowListenerId = WindowManager.instance.addListener(_onWindowEvent);
      } catch (_) {
        // Ignore in headless/test environments.
      }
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
    widget.settingsService.addListener(_onSkillsTriggerChanged);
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
      oldWidget.settingsService.removeListener(_onSkillsTriggerChanged);
      widget.settingsService.addListener(_onSkillsTriggerChanged);
    }
  }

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
    widget.settingsService.removeListener(_onSkillsTriggerChanged);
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

  void _registerCommands() {
    widget.commandRegistry.registerAll([
      AppCommand(
        id: 'session.new',
        title: 'New session',
        category: 'Session',
        shortcut: DefaultShortcuts.newSession,
        execute: _startNewSessionView,
      ),
      AppCommand(
        id: 'session.fork_review',
        title: 'Review with another agent…',
        category: 'Session',
        opensModal: true,
        isEnabled: () => widget.sessionManager.activeSession != null,
        execute: () {
          final active = widget.sessionManager.activeSession;
          if (active != null) unawaited(_openForkReview(active));
        },
      ),
      AppCommand(
        id: 'transcript.find',
        title: 'Find in current thread',
        category: 'Session',
        shortcut: DefaultShortcuts.findInThread,
        isEnabled: () => widget.sessionManager.activeSession != null,
        execute: () => _openInThreadSearch(),
      ),
      AppCommand(
        id: 'session.export',
        title: 'Export transcript as Markdown…',
        category: 'Session',
        opensModal: true,
        isEnabled: () => widget.sessionManager.activeSession != null,
        execute: () => unawaited(_openExportDialog()),
      ),
      AppCommand(
        id: 'session.copy_markdown',
        title: 'Copy transcript as Markdown',
        category: 'Session',
        isEnabled: () => widget.sessionManager.activeSession != null,
        execute: () => unawaited(_copyTranscriptMarkdown()),
      ),
      AppCommand(
        id: 'diagnostics.copy',
        title: 'Copy redacted diagnostics',
        category: 'App',
        execute: () => unawaited(_copyRedactedDiagnostics()),
      ),
      AppCommand(
        id: 'view.toggle_sidebar',
        title: 'Toggle sidebar',
        category: 'View',
        shortcut: DefaultShortcuts.toggleSidebar,
        execute: _toggleSidebar,
      ),
      AppCommand(
        id: 'view.toggle_context_panel',
        title: 'Toggle context panel',
        category: 'View',
        shortcut: DefaultShortcuts.toggleContextPanel,
        execute: _toggleContextPanel,
      ),
      AppCommand(
        id: 'view.open_review',
        title: 'Open Review & Preview',
        category: 'View',
        execute: () => _openContextTab(ContextPanelTab.review),
      ),
      AppCommand(
        id: 'view.open_plan',
        title: 'Open Plan tab',
        category: 'View',
        execute: () => _openContextTab(ContextPanelTab.plan),
      ),
      AppCommand(
        id: 'view.open_changes',
        title: 'Open Changes tab',
        category: 'View',
        execute: () => _openContextTab(ContextPanelTab.changes),
      ),
      AppCommand(
        id: 'view.open_usage',
        title: 'Open Usage tab',
        category: 'View',
        execute: () => _openContextTab(ContextPanelTab.usage),
      ),
      AppCommand(
        id: 'view.open_log',
        title: 'Open ACP Log tab',
        category: 'View',
        isEnabled: () =>
            widget.settingsService.settings.developerDiagnosticsEnabled,
        execute: () => _openContextTab(ContextPanelTab.log),
      ),
      AppCommand(
        id: 'agent.approve_permission',
        title: 'Approve pending action (once)',
        category: 'Agent',
        shortcut: DefaultShortcuts.approvePermission,
        isEnabled: () =>
            widget.sessionManager.activeSession?.state.pendingPermission !=
            null,
        execute: _approvePendingPermission,
      ),
      AppCommand(
        id: 'agent.approve_permission_always',
        title: 'Approve pending action in workspace / always',
        category: 'Agent',
        shortcut: DefaultShortcuts.approvePermissionAlways,
        isEnabled: () =>
            widget.sessionManager.activeSession?.state.pendingPermission !=
            null,
        execute: _approvePendingPermissionAlways,
      ),
      AppCommand(
        id: 'agent.reject_permission',
        title: 'Reject pending action',
        category: 'Agent',
        shortcut: DefaultShortcuts.rejectPermission,
        isEnabled: () =>
            widget.sessionManager.activeSession?.state.pendingPermission !=
            null,
        execute: _rejectPendingPermission,
      ),
      AppCommand(
        id: 'agent.add_custom',
        title: 'Add custom ACP agent…',
        category: 'Agent',
        opensModal: true,
        execute: () => unawaited(_openAddCustomAgent()),
      ),
      AppCommand(
        id: 'agent.recheck',
        title: 'Re-detect local agents',
        category: 'Agent',
        execute: () => widget.agentRegistry.detectAll(),
      ),
      AppCommand(
        id: 'agent.stop',
        title: 'Stop active turn',
        category: 'Agent',
        shortcut: DefaultShortcuts.stopAgent,
        isEnabled: () =>
            widget.sessionManager.activeSession?.state.isBusy ?? false,
        execute: _stopActiveTurn,
      ),
      AppCommand(
        id: 'appearance.toggle_glow',
        title: 'Toggle Glow Layer (Optional)',
        category: 'Appearance',
        execute: () => widget.settingsService.setGlowEffectsEnabled(
          !widget.settingsService.settings.glowEffectsEnabled,
        ),
      ),
      AppCommand(
        id: 'composer.focus',
        title: 'Focus composer',
        category: 'Session',
        shortcut: DefaultShortcuts.focusComposer,
        execute: _focusComposer,
      ),
      AppCommand(
        id: 'workspace.open',
        title: 'Open workspace folder…',
        category: 'Workspace',
        opensModal: true,
        execute: _pickWorkspaceFolder,
      ),
      AppCommand(
        id: 'app.settings',
        title: 'Open Settings…',
        category: 'App',
        opensModal: true,
        shortcut: const ShortcutDescriptor(
          keyId: ',',
          macLabel: '⌘,',
          windowsLabel: 'Ctrl+,',
        ),
        execute: _openSettings,
      ),
      AppCommand(
        id: 'app.settings_agents',
        title: 'Manage ACP agents…',
        category: 'App',
        opensModal: true,
        execute: () => _openSettings(initialTab: SettingsTab.agents),
      ),
      AppCommand(
        id: 'app.settings_usage',
        title: 'Open Account Usage & Limits…',
        category: 'App',
        opensModal: true,
        execute: () => _openSettings(initialTab: SettingsTab.usage),
      ),
      AppCommand(
        id: 'theme.system',
        title: 'Theme: Follow system',
        category: 'Appearance',
        execute: () =>
            widget.settingsService.setThemePreference(ThemePreference.system),
      ),
      AppCommand(
        id: 'theme.dark',
        title: 'Theme: Dark ("Deep Field")',
        category: 'Appearance',
        execute: () =>
            widget.settingsService.setThemePreference(ThemePreference.dark),
      ),
      AppCommand(
        id: 'settings.skills',
        title: 'Skills Hub: Manage cross-provider skills',
        category: 'Skills',
        opensModal: true,
        execute: () => _openSettings(initialTab: SettingsTab.skills),
      ),
      AppCommand(
        id: 'theme.light',
        title: 'Theme: Light ("Flight Manual")',
        category: 'Appearance',
        execute: () =>
            widget.settingsService.setThemePreference(ThemePreference.light),
      ),
    ]);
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
    final detail =
        request.title ??
        request.commandPreview ??
        'Agent requires permission to continue';
    unawaited(
      DesktopNotifier.notify(
        title: 'Polyglot — Approval needed',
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
    setState(() {
      _draftAgentId = agentId;
      _draftModelId =
          modelId ?? cached?.optionForSlot(AgentConfigSlot.model)?.currentValue;
      _draftThoughtLevel =
          cached?.optionForSlot(AgentConfigSlot.thoughtLevel)?.currentValue;
      _draftModeId = cached?.optionForSlot(AgentConfigSlot.mode)?.currentValue;
    });
    unawaited(widget.settingsService.setDefaultAgentId(agentId));
    if (modelId != null) {
      unawaited(widget.settingsService.setPreferredModelId(modelId));
    }
  }

  void _selectSessionModel(SessionController session, String modelId) {
    unawaited(widget.settingsService.setPreferredModelId(modelId));
    unawaited(session.selectModel(modelId));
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
    SingleActivator primary(LogicalKeyboardKey key) =>
        SingleActivator(key, meta: isMac, control: !isMac);

    return <ShortcutActivator, VoidCallback>{
      primary(LogicalKeyboardKey.keyK): _togglePalette,
      primary(LogicalKeyboardKey.keyF): _toggleInThreadSearch,
      primary(LogicalKeyboardKey.keyN): _startNewSessionView,
      primary(LogicalKeyboardKey.keyB): _toggleSidebar,
      primary(LogicalKeyboardKey.backslash): _toggleSidebar,
      primary(LogicalKeyboardKey.keyJ): _toggleContextPanel,
      primary(LogicalKeyboardKey.period): _stopActiveTurn,
      primary(LogicalKeyboardKey.keyL): _focusComposer,
      primary(LogicalKeyboardKey.comma): _openSettings,
      primary(LogicalKeyboardKey.digit1): () =>
          _openContextTab(ContextPanelTab.review),
      primary(LogicalKeyboardKey.digit2): () =>
          _openContextTab(ContextPanelTab.plan),
      primary(LogicalKeyboardKey.digit3): () =>
          _openContextTab(ContextPanelTab.changes),
      primary(LogicalKeyboardKey.digit4): () =>
          _openContextTab(ContextPanelTab.usage),
      primary(LogicalKeyboardKey.digit5): () =>
          _openContextTab(ContextPanelTab.review),
      SingleActivator(
        LogicalKeyboardKey.keyL,
        meta: isMac,
        control: !isMac,
        shift: true,
      ): () {
        if (widget.settingsService.settings.developerDiagnosticsEnabled) {
          _openContextTab(ContextPanelTab.log);
        }
      },
    };
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;

    final shellContent = CallbackShortcuts(
      bindings: _buildShortcuts(),
      child: Focus(
        autofocus: true,
        child: Scaffold(
          backgroundColor: colors.bgCanvas,
          body: ListenableBuilder(
            listenable: Listenable.merge([
              widget.sessionManager,
              widget.workspaceService,
              widget.settingsService,
              widget.agentRegistry,
              _skillsRegistry,
            ]),
            builder: (context, _) {
              final activeSession = widget.sessionManager.activeSession;
              final settings = widget.settingsService.settings;
              final showLogTab = settings.developerDiagnosticsEnabled;
              final effectiveContextTab =
                  !showLogTab && _contextPanelTab == ContextPanelTab.log
                  ? ContextPanelTab.plan
                  : _contextPanelTab;

              return PolyglotWindowScope(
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
                                  onSelectModel: (id) {
                                    setState(() => _draftModelId = id);
                                    unawaited(
                                      widget.settingsService
                                          .setPreferredModelId(id),
                                    );
                                  },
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
                                  skillsRegistry: _skillsRegistry,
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
                          agentRegistry: widget.agentRegistry,
                          width: sidebarWidth,
                          isResizing: _draggingSidebarWidth != null,
                          elevatedOverlay: floatPanels,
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
                          onOpenAllUsage: () =>
                              _openSettings(initialTab: SettingsTab.usage),
                          width: contextPanelWidth,
                          isResizing: _draggingContextPanelWidth != null,
                          elevatedOverlay: floatPanels,
                        );

                        final sidebarHandle = _PanelResizeHandle(
                          tooltip:
                              'Drag to resize sidebar (double-click to reset)',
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
                          tooltip:
                              'Drag to resize panel (double-click to reset)',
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
                  ],
                ),
              );
            },
          ),
        ),
      ),
    );

    if (!DesktopWindow.isSupported) return shellContent;
    return DragToResizeArea(
      resizeEdgeSize: 4,
      enableResizeEdges: _isMaximized ? const [] : null,
      child: shellContent,
    );
  }

  Widget _buildTitleBar(
    SessionController? activeSession,
    PolyglotColors colors, {
    required bool isSidebarOpen,
    required bool isContextPanelOpen,
  }) {
    if (activeSession == null) {
      return PolyglotTitleBar(
        isSidebarOpen: isSidebarOpen,
        isContextPanelOpen: isContextPanelOpen,
        isPaletteOpen: _paletteOpen,
        isMaximized: _isMaximized,
        onToggleSidebar: _toggleSidebar,
        onToggleContextPanel: _toggleContextPanel,
        onOpenPalette: _togglePalette,
      );
    }

    return ListenableBuilder(
      listenable: activeSession,
      builder: (context, _) {
        final state = activeSession.state;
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
          workspaceLabel: wsLabel,
          sessionTitle: state.title ?? 'New session',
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
