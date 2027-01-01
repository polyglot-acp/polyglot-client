import 'dart:async';

import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';

import '../../../agents/agent_adapter.dart';
import '../../../agents/agent_detector.dart';
import '../../../agents/agent_profile.dart';
import '../../../agents/agent_registry.dart';
import '../../../l10n/l10n.dart';
import '../../../services/app_settings.dart';
import '../../../services/built_in_browser_service.dart';
import '../../../services/command_registry.dart';
import '../../../services/computer_use_service.dart';
import '../../../services/external_mcp_service.dart';
import '../../../services/hooks_config_service.dart';
import '../../../services/hub_relay_service.dart';
import '../../../services/pet_runtime_service.dart';
import '../../../services/skills_registry.dart';
import '../../../services/web_chip_yaml_plugin.dart';
import '../../../session/transcript_models.dart';
import '../../design/atmosphere_backdrop.dart';
import '../../design/atmosphere_registry.dart';
import '../../design/file_icon_theme.dart';
import '../../design/polyglot_icons.dart';
import '../../design/polyglot_theme.dart';
import '../../design/provider_icon.dart';
import '../../design/web_chip_presets.dart';
import '../usage/usage_widgets.dart';
import 'agent_auth_dialog.dart';
import 'antigravity_config_dialog.dart';
import 'browser_settings_tab.dart';
import 'computer_use_settings_tab.dart';
import 'custom_agent_dialog.dart';
import 'desktop_pet_settings_tab.dart';
import 'external_mcp_settings_tab.dart';
import 'hooks_settings_tab.dart';
import 'network_settings_tab.dart';
import 'relay_settings_tab.dart';
import 'settings_primitives.dart';
import 'shortcuts_settings_tab.dart';
import 'skills_hub_tab.dart';
import 'web_chips_settings_tab.dart';

/// Top-level tabs inside the Settings dialog.
enum SettingsTab {
  appearance,
  agents,
  skills,
  hooks,
  shortcuts,
  webChips,
  browser,
  computerUse,
  desktopPet,
  externalMcp,
  relay,
  usage,
  workspace,
  network,
}

/// Calm tonal tabbed M3 Settings dialog (`Appearance` | `Agents` | `Usage` | `Workspace`).
///
/// - Zero nested card borders (tonal fill hierarchy with a single outer frame)
/// - `Agents` tab manages built-in Antigravity & Codex (with symmetric tier
///   badges), pluggable Custom ACP servers, and the OFF-by-default
///   `Developer diagnostics` toggle (which gates ACP logs & SQLite telemetry).
final class SettingsDialog extends StatefulWidget {
  const SettingsDialog({
    super.key,
    required this.settingsService,
    required this.agentRegistry,
    this.skillsRegistry,
    this.hooksConfigService,
    this.commandRegistry,
    this.browserService,
    this.computerUseService,
    this.petRuntimeService,
    this.externalMcpService,
    this.hubRelayService,
    this.droppedFilesStream,
    this.webChipYamlPluginManager,
    this.quickPromptHealth = QuickPromptHotkeyHealth.disabled,
    this.onOpenQuickPrompt,
    this.onPreviewSkill,
    this.onCopyDiagnostics,
    this.onOpenLogsFolder,
    this.onDraftAgentPrompt,
    this.onOpenRemoteSession,
    this.onCreateRemoteSession,
    this.nativeAutoCompactEnvVarFor,
    this.onCompactionPoliciesChanged,
    this.onHooksChanged,
    this.onOpenHookFilePath,
    this.workingDirectory,
    this.initialTab = SettingsTab.appearance,
  });

  final SettingsService settingsService;
  final AgentRegistry agentRegistry;
  final SkillsRegistry? skillsRegistry;
  final HooksConfigService? hooksConfigService;
  final CommandRegistry? commandRegistry;
  final BuiltInBrowserService? browserService;
  final ComputerUseService? computerUseService;
  final PetRuntimeService? petRuntimeService;
  final ExternalMcpManagerPort? externalMcpService;
  final HubRelayService? hubRelayService;
  final Stream<List<String>>? droppedFilesStream;
  final WebChipYamlPluginManager? webChipYamlPluginManager;
  final QuickPromptHotkeyHealth quickPromptHealth;
  final VoidCallback? onOpenQuickPrompt;
  final ValueChanged<PolyglotSkill>? onPreviewSkill;
  final Future<void> Function()? onCopyDiagnostics;
  final VoidCallback? onOpenLogsFolder;
  final ValueChanged<String>? onDraftAgentPrompt;
  final void Function(String nodeId, String sessionId)? onOpenRemoteSession;
  final Future<void> Function(
    String nodeId, {
    String? projectId,
    String? workspacePath,
  })?
  onCreateRemoteSession;
  final String? Function(String agentId)? nativeAutoCompactEnvVarFor;
  final VoidCallback? onCompactionPoliciesChanged;
  final VoidCallback? onHooksChanged;
  final ValueChanged<String>? onOpenHookFilePath;
  final String? workingDirectory;
  final SettingsTab initialTab;

  static Future<void> show(
    BuildContext context, {
    required SettingsService settingsService,
    required AgentRegistry agentRegistry,
    SkillsRegistry? skillsRegistry,
    HooksConfigService? hooksConfigService,
    CommandRegistry? commandRegistry,
    BuiltInBrowserService? browserService,
    ComputerUseService? computerUseService,
    PetRuntimeService? petRuntimeService,
    ExternalMcpManagerPort? externalMcpService,
    HubRelayService? hubRelayService,
    Stream<List<String>>? droppedFilesStream,
    WebChipYamlPluginManager? webChipYamlPluginManager,
    QuickPromptHotkeyHealth quickPromptHealth =
        QuickPromptHotkeyHealth.disabled,
    VoidCallback? onOpenQuickPrompt,
    ValueChanged<PolyglotSkill>? onPreviewSkill,
    Future<void> Function()? onCopyDiagnostics,
    VoidCallback? onOpenLogsFolder,
    ValueChanged<String>? onDraftAgentPrompt,
    void Function(String nodeId, String sessionId)? onOpenRemoteSession,
    Future<void> Function(
      String nodeId, {
      String? projectId,
      String? workspacePath,
    })?
    onCreateRemoteSession,
    String? Function(String agentId)? nativeAutoCompactEnvVarFor,
    VoidCallback? onCompactionPoliciesChanged,
    VoidCallback? onHooksChanged,
    ValueChanged<String>? onOpenHookFilePath,
    String? workingDirectory,
    SettingsTab initialTab = SettingsTab.appearance,
  }) {
    final duration = PolyglotMotion.normal(context);
    return showGeneralDialog<void>(
      context: context,
      barrierDismissible: true,
      barrierLabel: context.l10n.commonClose,
      barrierColor: Colors.black.withValues(alpha: 0.4),
      transitionDuration: duration,
      pageBuilder: (_, _, _) => SettingsDialog(
        settingsService: settingsService,
        agentRegistry: agentRegistry,
        skillsRegistry: skillsRegistry,
        hooksConfigService: hooksConfigService,
        commandRegistry: commandRegistry,
        browserService: browserService,
        computerUseService: computerUseService,
        petRuntimeService: petRuntimeService,
        externalMcpService: externalMcpService,
        hubRelayService: hubRelayService,
        droppedFilesStream: droppedFilesStream,
        webChipYamlPluginManager: webChipYamlPluginManager,
        quickPromptHealth: quickPromptHealth,
        onOpenQuickPrompt: onOpenQuickPrompt,
        onPreviewSkill: onPreviewSkill,
        onCopyDiagnostics: onCopyDiagnostics,
        onOpenLogsFolder: onOpenLogsFolder,
        onDraftAgentPrompt: onDraftAgentPrompt,
        onOpenRemoteSession: onOpenRemoteSession,
        onCreateRemoteSession: onCreateRemoteSession,
        nativeAutoCompactEnvVarFor: nativeAutoCompactEnvVarFor,
        onCompactionPoliciesChanged: onCompactionPoliciesChanged,
        onHooksChanged: onHooksChanged,
        onOpenHookFilePath: onOpenHookFilePath,
        workingDirectory: workingDirectory,
        initialTab: initialTab,
      ),
      transitionBuilder: (_, animation, _, child) {
        final curved = CurvedAnimation(
          parent: animation,
          curve: PolyglotMotion.easeOut,
          reverseCurve: Curves.easeInCubic,
        );
        // Use opacity-only transition (no fractional ScaleTransition) so
        // Impeller text glyph atlases stay pixel-aligned on Windows.
        return FadeTransition(opacity: curved, child: child);
      },
    );
  }

  @override
  State<SettingsDialog> createState() => _SettingsDialogState();
}

final class _SettingsDialogState extends State<SettingsDialog> {
  late SettingsTab _activeTab;
  late final TextEditingController _workspaceController;
  final FocusNode _workspaceFocusNode = FocusNode();
  late final TextEditingController _customEditorController;
  final FocusNode _customEditorFocusNode = FocusNode();

  final Map<String, TextEditingController> _execControllers = {};
  final Map<String, FocusNode> _execFocusNodes = {};
  Listenable? _mergedListenable;
  WebChipPresetRegistry? _webChipRegistry;

  @override
  void initState() {
    super.initState();
    _activeTab = widget.initialTab;
    final s = widget.settingsService.settings;
    _workspaceController = TextEditingController(
      text: s.defaultWorkspace ?? '',
    );
    _workspaceFocusNode.addListener(_onFocusChanged);
    _customEditorController = TextEditingController(
      text: s.externalEditorCustomCommand ?? '',
    );
    _customEditorFocusNode.addListener(_onFocusChanged);
    _ensureExecControllers();
    if (_activeTab == SettingsTab.usage) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        unawaited(
          widget.agentRegistry.refreshAllQuotas(
            workingDirectory: widget.workingDirectory,
          ),
        );
      });
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final registry = WebChipRegistryScope.read(context);
    if (!identical(registry, _webChipRegistry) || _mergedListenable == null) {
      _webChipRegistry = registry;
      _rebuildMergedListenable();
    }
  }

  @override
  void didUpdateWidget(covariant SettingsDialog oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.settingsService != widget.settingsService ||
        oldWidget.agentRegistry != widget.agentRegistry ||
        oldWidget.skillsRegistry != widget.skillsRegistry ||
        oldWidget.hooksConfigService != widget.hooksConfigService ||
        oldWidget.browserService != widget.browserService ||
        oldWidget.computerUseService != widget.computerUseService ||
        oldWidget.petRuntimeService != widget.petRuntimeService ||
        oldWidget.externalMcpService != widget.externalMcpService ||
        oldWidget.webChipYamlPluginManager != widget.webChipYamlPluginManager) {
      _rebuildMergedListenable();
    }
  }

  void _rebuildMergedListenable() {
    _mergedListenable = Listenable.merge([
      widget.settingsService,
      widget.agentRegistry,
      ?_webChipRegistry,
      ?widget.skillsRegistry,
      ?widget.hooksConfigService,
      ?widget.browserService,
      ?widget.computerUseService,
      ?widget.petRuntimeService,
      ?widget.externalMcpService,
      ?widget.hubRelayService,
      ?widget.webChipYamlPluginManager,
    ]);
  }

  void _ensureExecControllers() {
    final s = widget.settingsService.settings;
    for (final adapter in widget.agentRegistry.adapters) {
      if (!adapter.isBuiltIn) continue;
      if (!_execControllers.containsKey(adapter.id)) {
        _execControllers[adapter.id] = TextEditingController(
          text: s.executableOverrideFor(adapter.id) ?? '',
        );
        final focus = FocusNode()..addListener(_onFocusChanged);
        _execFocusNodes[adapter.id] = focus;
      }
    }
  }

  void _onFocusChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _workspaceFocusNode
      ..removeListener(_onFocusChanged)
      ..dispose();
    _workspaceController.dispose();
    _customEditorFocusNode
      ..removeListener(_onFocusChanged)
      ..dispose();
    _customEditorController.dispose();
    for (final focus in _execFocusNodes.values) {
      focus
        ..removeListener(_onFocusChanged)
        ..dispose();
    }
    for (final controller in _execControllers.values) {
      controller.dispose();
    }
    super.dispose();
  }

  Future<void> _saveExecOverrideIfChanged(String agentId, String raw) async {
    final next = raw.trim();
    final current =
        (widget.settingsService.settings.executableOverrideFor(agentId) ?? '')
            .trim();
    if (next == current) return;
    await widget.settingsService.setAgentExecutablePath(agentId, next);
    await widget.agentRegistry.detectAgent(agentId);
  }

  Future<void> _saveWorkspaceIfChanged(String raw) async {
    final next = raw.trim();
    final current = (widget.settingsService.settings.defaultWorkspace ?? '')
        .trim();
    if (next == current) return;
    await widget.settingsService.setDefaultWorkspace(next);
  }

  Future<void> _browseExecutable(String agentId) async {
    final file = await openFile(
      confirmButtonText: context.l10n.commonSelectExecutable,
    );
    if (file == null || !mounted) return;
    _execControllers[agentId]?.text = file.path;
    await _saveExecOverrideIfChanged(agentId, file.path);
  }

  Future<void> _browseWorkspace() async {
    final dir = await getDirectoryPath(
      initialDirectory: _workspaceController.text.trim().isNotEmpty
          ? _workspaceController.text.trim()
          : null,
      confirmButtonText: context.l10n.commonSelectDefaultWorkspace,
    );
    if (dir == null || !mounted) return;
    _workspaceController.text = dir;
    await _saveWorkspaceIfChanged(dir);
  }

  Future<void> _openAddCustomAgent() async {
    await CustomAgentDialog.show(
      context,
      agentRegistry: widget.agentRegistry,
      workingDirectory: widget.workingDirectory,
    );
  }

  Future<void> _openEditCustomAgent(AgentProfile profile) async {
    await CustomAgentDialog.show(
      context,
      agentRegistry: widget.agentRegistry,
      existing: profile,
      workingDirectory: widget.workingDirectory,
    );
  }

  Future<void> _openAuthenticate(AgentAdapter adapter) async {
    if (adapter is AntigravityAgentAdapter && adapter.isCustomApiMode) {
      await _openAntigravityConfig();
      return;
    }
    await AgentAuthDialog.show(
      context,
      adapter: adapter,
      agentRegistry: widget.agentRegistry,
      workingDirectory: widget.workingDirectory,
    );
  }

  Future<void> _openAntigravityConfig() async {
    await AntigravityConfigDialog.show(
      context,
      settingsService: widget.settingsService,
      agentRegistry: widget.agentRegistry,
      workingDirectory: widget.workingDirectory,
    );
  }

  void _configureBuiltInAgent(String agentId) {
    if (agentId == 'agy') {
      unawaited(_openAntigravityConfig());
      return;
    }
    setState(() => _activeTab = SettingsTab.workspace);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _execFocusNodes[agentId]?.requestFocus();
    });
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final l10n = context.l10n;
    return Dialog(
      backgroundColor: Colors.transparent,
      elevation: 0,
      shadowColor: Colors.transparent,
      insetPadding: const EdgeInsets.all(24),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 820, maxHeight: 680),
        child: Container(
          decoration: BoxDecoration(
            color: colors.bgCanvas,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: colors.borderStrong),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.32),
                offset: const Offset(0, 18),
                blurRadius: 42,
                spreadRadius: -6,
              ),
            ],
          ),
          clipBehavior: Clip.antiAlias,
          child: ListenableBuilder(
            listenable: _mergedListenable ?? widget.settingsService,
            builder: (context, _) {
              _ensureExecControllers();
              final settings = widget.settingsService.settings;
              final (activeTitle, activeSubtitle) = _activeSectionMeta(l10n);

              return Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // Left navigation rail — all tabs visible at once
                  Container(
                    width: 188,
                    color: colors.bgSubtle,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 18, 12, 10),
                          child: Text(
                            l10n.settingsTitle,
                            style: PolyglotTypography.displayTitle(
                              colors.textPrimary,
                            ),
                          ),
                        ),
                        Expanded(
                          child: SingleChildScrollView(
                            padding: const EdgeInsets.fromLTRB(10, 4, 10, 16),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                _NavGroupLabel(l10n.settingsNavGroupGeneral),
                                _NavRailItem(
                                  icon: Icons.palette_outlined,
                                  label: l10n.settingsTabAppearance,
                                  selected:
                                      _activeTab == SettingsTab.appearance,
                                  onTap: () => setState(
                                    () => _activeTab = SettingsTab.appearance,
                                  ),
                                ),
                                if (widget.commandRegistry != null)
                                  _NavRailItem(
                                    icon: Icons.keyboard_outlined,
                                    label: l10n.settingsTabShortcuts,
                                    selected:
                                        _activeTab == SettingsTab.shortcuts,
                                    onTap: () => setState(
                                      () => _activeTab = SettingsTab.shortcuts,
                                    ),
                                  ),
                                _NavRailItem(
                                  icon: Icons.folder_outlined,
                                  label: l10n.settingsTabWorkspace,
                                  selected: _activeTab == SettingsTab.workspace,
                                  onTap: () => setState(
                                    () => _activeTab = SettingsTab.workspace,
                                  ),
                                ),
                                _NavRailItem(
                                  icon: Icons.lan_outlined,
                                  label: l10n.settingsTabNetwork,
                                  selected: _activeTab == SettingsTab.network,
                                  onTap: () => setState(
                                    () => _activeTab = SettingsTab.network,
                                  ),
                                ),
                                const SizedBox(height: 12),
                                _NavGroupLabel(
                                  l10n.settingsNavGroupAgentsTools,
                                ),
                                _NavRailItem(
                                  icon: Icons.smart_toy_outlined,
                                  label: l10n.settingsTabAgents,
                                  badgeCount:
                                      widget.agentRegistry.adapters.length,
                                  selected: _activeTab == SettingsTab.agents,
                                  onTap: () => setState(
                                    () => _activeTab = SettingsTab.agents,
                                  ),
                                ),
                                if (widget.skillsRegistry != null)
                                  _NavRailItem(
                                    icon: Icons.auto_awesome_outlined,
                                    label: l10n.settingsTabSkills,
                                    badgeCount:
                                        widget.skillsRegistry!.skills.length,
                                    selected: _activeTab == SettingsTab.skills,
                                    onTap: () => setState(
                                      () => _activeTab = SettingsTab.skills,
                                    ),
                                  ),
                                if (widget.hooksConfigService != null)
                                  _NavRailItem(
                                    icon: PolyglotIcons.webhook,
                                    label: l10n.settingsTabHooks,
                                    badgeCount: widget
                                        .hooksConfigService!
                                        .allDeclarativeRules
                                        .length,
                                    selected: _activeTab == SettingsTab.hooks,
                                    onTap: () => setState(
                                      () => _activeTab = SettingsTab.hooks,
                                    ),
                                  ),
                                _NavRailItem(
                                  icon: Icons.data_usage_rounded,
                                  label: l10n.settingsTabUsage,
                                  selected: _activeTab == SettingsTab.usage,
                                  onTap: () {
                                    setState(
                                      () => _activeTab = SettingsTab.usage,
                                    );
                                    unawaited(
                                      widget.agentRegistry.refreshAllQuotas(
                                        workingDirectory:
                                            widget.workingDirectory,
                                      ),
                                    );
                                  },
                                ),
                                const SizedBox(height: 12),
                                _NavGroupLabel(
                                  l10n.settingsNavGroupIntegrations,
                                ),
                                _NavRailItem(
                                  icon: Icons.link_rounded,
                                  label: l10n.settingsTabWebChips,
                                  badgeCount:
                                      (_webChipRegistry ??
                                              WebChipRegistryScope.read(
                                                context,
                                              ))
                                          .activePluginCount,
                                  selected: _activeTab == SettingsTab.webChips,
                                  onTap: () => setState(
                                    () => _activeTab = SettingsTab.webChips,
                                  ),
                                ),
                                if (widget.browserService != null)
                                  _NavRailItem(
                                    icon: Icons.public_rounded,
                                    label: l10n.settingsTabBrowser,
                                    badgeCount:
                                        widget
                                            .browserService!
                                            .authenticatedDomains
                                            .isNotEmpty
                                        ? widget
                                              .browserService!
                                              .authenticatedDomains
                                              .length
                                        : null,
                                    selected: _activeTab == SettingsTab.browser,
                                    onTap: () => setState(
                                      () => _activeTab = SettingsTab.browser,
                                    ),
                                  ),
                                if (widget.computerUseService != null)
                                  _NavRailItem(
                                    icon: Icons.desktop_windows_outlined,
                                    label: l10n.settingsTabComputerUse,
                                    selected:
                                        _activeTab == SettingsTab.computerUse,
                                    onTap: () => setState(
                                      () =>
                                          _activeTab = SettingsTab.computerUse,
                                    ),
                                  ),
                                if (widget.petRuntimeService != null)
                                  _NavRailItem(
                                    icon: Icons.pets_rounded,
                                    label: l10n.settingsTabDesktopPet,
                                    selected:
                                        _activeTab == SettingsTab.desktopPet,
                                    onTap: () => setState(
                                      () => _activeTab = SettingsTab.desktopPet,
                                    ),
                                  ),
                                if (widget.externalMcpService != null)
                                  _NavRailItem(
                                    icon: Icons.extension_outlined,
                                    label: l10n.settingsTabExternalMcp,
                                    badgeCount:
                                        widget
                                            .externalMcpService!
                                            .connectors
                                            .isNotEmpty
                                        ? widget
                                              .externalMcpService!
                                              .connectors
                                              .length
                                        : null,
                                    selected:
                                        _activeTab == SettingsTab.externalMcp,
                                    onTap: () => setState(
                                      () =>
                                          _activeTab = SettingsTab.externalMcp,
                                    ),
                                  ),
                                if (widget.hubRelayService != null)
                                  _NavRailItem(
                                    icon: Icons.hub_outlined,
                                    label: l10n.settingsTabRelay,
                                    selected: _activeTab == SettingsTab.relay,
                                    onTap: () => setState(
                                      () => _activeTab = SettingsTab.relay,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                        Divider(
                          height: 1,
                          thickness: 1,
                          color: colors.borderSubtle.withValues(alpha: 0.55),
                        ),
                        Padding(
                          padding: const EdgeInsets.fromLTRB(10, 8, 10, 10),
                          child: _NavRailItem(
                            icon: Icons.gavel_outlined,
                            label: l10n.settingsOpenSourceLicenses,
                            selected: false,
                            onTap: () => showLicensePage(
                              context: context,
                              applicationName: 'Polyglot',
                              applicationLegalese:
                                  'Copyright 2026 Polyglot Contributors\n'
                                  'Licensed under the Apache License, Version 2.0.',
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  VerticalDivider(
                    width: 1,
                    thickness: 1,
                    color: colors.borderSubtle.withValues(alpha: 0.65),
                  ),
                  // Active section pane
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Padding(
                          padding: const EdgeInsets.fromLTRB(22, 14, 14, 13),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.center,
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      activeTitle,
                                      style: PolyglotTypography.uiLabel(
                                        colors.textPrimary,
                                        size: 14.5,
                                        weight: FontWeight.w600,
                                      ),
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      activeSubtitle,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: PolyglotTypography.uiLabel(
                                        colors.textMuted,
                                        size: 11.5,
                                        weight: FontWeight.w400,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(width: 10),
                              SettingsIconButton(
                                icon: PolyglotIcons.close,
                                tooltip: l10n.commonClose,
                                onTap: () => Navigator.of(context).pop(),
                              ),
                            ],
                          ),
                        ),
                        Divider(
                          height: 1,
                          thickness: 1,
                          color: colors.borderSubtle.withValues(alpha: 0.55),
                        ),
                        Expanded(
                          child: RepaintBoundary(
                            child: SingleChildScrollView(
                              key: PageStorageKey<SettingsTab>(_activeTab),
                              padding: const EdgeInsets.fromLTRB(
                                22,
                                18,
                                22,
                                24,
                              ),
                              child: switch (_activeTab) {
                                SettingsTab.appearance => _buildAppearanceTab(
                                  colors,
                                  settings,
                                ),
                                SettingsTab.agents => _buildAgentsTab(
                                  colors,
                                  settings,
                                ),
                                SettingsTab.skills =>
                                  widget.skillsRegistry != null
                                      ? SkillsHubTab(
                                          skillsRegistry:
                                              widget.skillsRegistry!,
                                          settingsService:
                                              widget.settingsService,
                                          workingDirectory:
                                              widget.workingDirectory,
                                          onPreviewSkill:
                                              widget.onPreviewSkill != null
                                              ? (skill) {
                                                  Navigator.of(context).pop();
                                                  widget.onPreviewSkill!(skill);
                                                }
                                              : null,
                                        )
                                      : const SizedBox.shrink(),
                                SettingsTab.hooks =>
                                  widget.hooksConfigService != null
                                      ? HooksSettingsTab(
                                          settingsService:
                                              widget.settingsService,
                                          hooksConfigService:
                                              widget.hooksConfigService!,
                                          onHooksChanged: widget.onHooksChanged,
                                          onOpenFilePath:
                                              widget.onOpenHookFilePath,
                                        )
                                      : const SizedBox.shrink(),
                                SettingsTab.shortcuts =>
                                  widget.commandRegistry != null
                                      ? ShortcutsSettingsTab(
                                          settingsService:
                                              widget.settingsService,
                                          commandRegistry:
                                              widget.commandRegistry!,
                                          quickPromptHealth:
                                              widget.quickPromptHealth,
                                          onOpenQuickPrompt:
                                              widget.onOpenQuickPrompt,
                                        )
                                      : const SizedBox.shrink(),
                                SettingsTab.webChips => WebChipsSettingsTab(
                                  settingsService: widget.settingsService,
                                  yamlPluginManager:
                                      widget.webChipYamlPluginManager,
                                ),
                                SettingsTab.browser =>
                                  widget.browserService != null
                                      ? BrowserSettingsTab(
                                          settingsService:
                                              widget.settingsService,
                                          browserService:
                                              widget.browserService!,
                                          onDraftAgentPrompt:
                                              widget.onDraftAgentPrompt != null
                                              ? (prompt) {
                                                  Navigator.of(context).pop();
                                                  widget.onDraftAgentPrompt!(
                                                    prompt,
                                                  );
                                                }
                                              : null,
                                        )
                                      : const SizedBox.shrink(),
                                SettingsTab.computerUse =>
                                  widget.computerUseService != null
                                      ? ComputerUseSettingsTab(
                                          settingsService:
                                              widget.settingsService,
                                          computerUseService:
                                              widget.computerUseService!,
                                          onDraftAgentPrompt:
                                              widget.onDraftAgentPrompt != null
                                              ? (prompt) {
                                                  Navigator.of(context).pop();
                                                  widget.onDraftAgentPrompt!(
                                                    prompt,
                                                  );
                                                }
                                              : null,
                                        )
                                      : const SizedBox.shrink(),
                                SettingsTab.desktopPet =>
                                  widget.petRuntimeService != null
                                      ? DesktopPetSettingsTab(
                                          settingsService:
                                              widget.settingsService,
                                          petRuntimeService:
                                              widget.petRuntimeService!,
                                          droppedFilesStream:
                                              widget.droppedFilesStream,
                                        )
                                      : const SizedBox.shrink(),
                                SettingsTab.externalMcp =>
                                  widget.externalMcpService != null
                                      ? ExternalMcpSettingsTab(
                                          externalMcpService:
                                              widget.externalMcpService!,
                                        )
                                      : const SizedBox.shrink(),
                                SettingsTab.relay =>
                                  widget.hubRelayService != null
                                      ? RelaySettingsTab(
                                          settingsService:
                                              widget.settingsService,
                                          hubRelayService:
                                              widget.hubRelayService!,
                                          onOpenRemoteSession:
                                              widget.onOpenRemoteSession != null
                                              ? (nodeId, sessionId) {
                                                  Navigator.of(context).pop();
                                                  widget.onOpenRemoteSession!(
                                                    nodeId,
                                                    sessionId,
                                                  );
                                                }
                                              : null,
                                          onCreateRemoteSession:
                                              widget.onCreateRemoteSession !=
                                                  null
                                              ? (
                                                  nodeId, {
                                                  projectId,
                                                  workspacePath,
                                                }) async {
                                                  Navigator.of(context).pop();
                                                  await widget
                                                      .onCreateRemoteSession!(
                                                    nodeId,
                                                    projectId: projectId,
                                                    workspacePath:
                                                        workspacePath,
                                                  );
                                                }
                                              : null,
                                        )
                                      : const SizedBox.shrink(),
                                SettingsTab.usage => _buildUsageTab(colors),
                                SettingsTab.workspace => _buildWorkspaceTab(
                                  colors,
                                  settings,
                                ),
                                SettingsTab.network => NetworkSettingsTab(
                                  settingsService: widget.settingsService,
                                  browserService: widget.browserService,
                                ),
                              },
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  (String title, String subtitle) _activeSectionMeta(
    AppLocalizations l10n,
  ) => switch (_activeTab) {
    SettingsTab.appearance => (
      l10n.settingsTabAppearance,
      l10n.settingsSubtitleAppearance,
    ),
    SettingsTab.agents => (l10n.settingsTabAgents, l10n.settingsSubtitleAgents),
    SettingsTab.skills => (l10n.settingsTabSkills, l10n.settingsSubtitleSkills),
    SettingsTab.hooks => (l10n.settingsTabHooks, l10n.settingsSubtitleHooks),
    SettingsTab.shortcuts => (
      l10n.settingsTabShortcuts,
      l10n.settingsSubtitleShortcuts,
    ),
    SettingsTab.webChips => (
      l10n.settingsTabWebChips,
      l10n.settingsSubtitleWebChips,
    ),
    SettingsTab.browser => (
      l10n.settingsTabBrowser,
      l10n.settingsSubtitleBrowser,
    ),
    SettingsTab.computerUse => (
      l10n.settingsTabComputerUse,
      l10n.settingsSubtitleComputerUse,
    ),
    SettingsTab.desktopPet => (
      l10n.settingsTabDesktopPet,
      l10n.settingsSubtitleDesktopPet,
    ),
    SettingsTab.externalMcp => (
      l10n.settingsTabExternalMcp,
      l10n.settingsSubtitleExternalMcp,
    ),
    SettingsTab.relay => (l10n.settingsTabRelay, l10n.settingsSubtitleRelay),
    SettingsTab.usage => (l10n.settingsTabUsage, l10n.settingsSubtitleUsage),
    SettingsTab.workspace => (
      l10n.settingsTabWorkspace,
      l10n.settingsSubtitleWorkspace,
    ),
    SettingsTab.network => (
      l10n.settingsTabNetworkTitle,
      l10n.settingsSubtitleNetwork,
    ),
  };

  Widget _buildAgentsTab(PolyglotColors colors, AppSettings settings) {
    final adapters = widget.agentRegistry.adapters;
    final defaultId = widget.agentRegistry.defaultAgentId;
    final devDiag = settings.developerDiagnosticsEnabled;
    final stats = devDiag ? widget.agentRegistry.readStorageStats() : null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            Text(
              context.l10n.settingsAcpProvidersHeading,
              style: PolyglotTypography.uiLabel(
                colors.textMuted,
                size: 10.5,
                weight: FontWeight.w600,
              ).copyWith(letterSpacing: 0.7),
            ),
            const Spacer(),
            _QuietActionChip(
              label: context.l10n.commonRefreshAll,
              onTap: () => unawaited(widget.agentRegistry.detectAll()),
            ),
          ],
        ),
        const SizedBox(height: 10),
        for (var i = 0; i < adapters.length; i++) ...[
          if (i > 0) const SizedBox(height: 8),
          _AgentProviderCard(
            adapter: adapters[i],
            detection: widget.agentRegistry.detectionFor(adapters[i].id),
            capabilities: widget.agentRegistry.capabilitiesFor(adapters[i].id),
            tierLabel: widget.agentRegistry.tierLabelFor(adapters[i].id),
            isDefault: adapters[i].id == defaultId,
            isProbing: widget.agentRegistry.isProbing(adapters[i].id),
            onSetDefault: () => unawaited(
              widget.settingsService.setDefaultAgentId(adapters[i].id),
            ),
            onRefresh: () =>
                unawaited(widget.agentRegistry.detectAgent(adapters[i].id)),
            onSignIn: () => unawaited(_openAuthenticate(adapters[i])),
            onConfigure: adapters[i].isBuiltIn
                ? () => _configureBuiltInAgent(adapters[i].id)
                : () => unawaited(_openEditCustomAgent(adapters[i].profile)),
            onDelete: adapters[i].isBuiltIn
                ? null
                : () => unawaited(
                    widget.agentRegistry.removeCustomProfile(adapters[i].id),
                  ),
          ),
        ],
        const SizedBox(height: 12),
        Align(
          alignment: Alignment.centerLeft,
          child: _AddCustomAgentButton(
            onTap: () => unawaited(_openAddCustomAgent()),
          ),
        ),
        const SizedBox(height: 18),
        _buildSessionDefaultsSection(colors, settings, defaultId),
        const SizedBox(height: 20),
        Divider(
          height: 1,
          thickness: 1,
          color: colors.borderSubtle.withValues(alpha: 0.55),
        ),
        const SizedBox(height: 16),
        // Developer diagnostics switch (OFF by default — gates ACP log tab & DB telemetry)
        Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    context.l10n.settingsDeveloperDiagnosticsTitle,
                    style: PolyglotTypography.uiLabel(
                      colors.textPrimary,
                      size: 13,
                      weight: FontWeight.w500,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    context.l10n.settingsDeveloperDiagnosticsSubtitle,
                    style: PolyglotTypography.uiLabel(
                      colors.textMuted,
                      size: 11.5,
                      weight: FontWeight.w400,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 16),
            SettingsToggleSwitch(
              value: devDiag,
              onChanged: (next) => unawaited(
                widget.settingsService.setDeveloperDiagnosticsEnabled(next),
              ),
            ),
          ],
        ),
        if (devDiag && stats != null) ...[
          const SizedBox(height: 12),
          _DiagnosticsTelemetryCard(
            stats: stats,
            onCopyDiagnostics: widget.onCopyDiagnostics,
            onOpenLogsFolder: widget.onOpenLogsFolder,
          ),
        ] else if (widget.onCopyDiagnostics != null) ...[
          const SizedBox(height: 10),
          Align(
            alignment: Alignment.centerLeft,
            child: _CopyDiagnosticsButton(
              onCopyDiagnostics: widget.onCopyDiagnostics!,
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildSessionDefaultsSection(
    PolyglotColors colors,
    AppSettings settings,
    String defaultAgentId,
  ) {
    final l10n = context.l10n;
    final defaultAdapter =
        widget.agentRegistry.adapterById(defaultAgentId) ??
        widget.agentRegistry.defaultAdapter;
    final caps = widget.agentRegistry.capabilitiesFor(defaultAdapter.id);
    final savedModel = settings.preferredModelForAgent(defaultAdapter.id);
    final rawModelOpt = caps?.optionForSlot(AgentConfigSlot.model);
    final effectiveModelId =
        (savedModel != null &&
            (rawModelOpt == null ||
                rawModelOpt.options.any((o) => o.value == savedModel)))
        ? savedModel
        : rawModelOpt?.currentValue;

    // Build Approval / Permission Mode choices for the active default agent.
    final modeOpt = caps?.optionForSlot(AgentConfigSlot.mode);
    final modeChoices = <(String? value, String label)>[
      (null, l10n.settingsAgentDefaultOption),
      if (modeOpt != null && modeOpt.options.isNotEmpty)
        for (final c in modeOpt.options)
          if (c.value != SessionSnapshot.bypassPermissionsModeId)
            (c.value, c.name)
          else ...[
            ('plan', l10n.settingsModePlan),
            ('default', l10n.settingsModeAskBeforeEdits),
            ('accept-edits', l10n.settingsModeAcceptEdits),
            ('auto', l10n.settingsModeAuto),
          ],
      (
        SessionSnapshot.bypassPermissionsModeId,
        l10n.settingsModeBypassPermissions,
      ),
    ];
    final rawSavedMode = settings.preferredModeForAgent(defaultAdapter.id);
    final resolvedSavedMode = rawSavedMode == null
        ? null
        : (rawSavedMode == SessionSnapshot.bypassPermissionsModeId
              ? SessionSnapshot.bypassPermissionsModeId
              : (modeOpt != null
                    ? AgentAdapter.resolvePreferredModeId(modeOpt, rawSavedMode)
                    : rawSavedMode));

    // Build Thinking Level choices for the default agent / model.
    final thoughtOpt = caps?.thoughtLevelForModel(effectiveModelId);
    final thoughtChoices = <(String? value, String label)>[
      (null, l10n.settingsAgentDefaultOption),
      if (thoughtOpt != null && thoughtOpt.options.isNotEmpty)
        for (final c in thoughtOpt.options) (c.value, c.name)
      else ...[
        ('low', l10n.settingsThinkingLow),
        ('medium', l10n.settingsThinkingMedium),
        ('high', l10n.settingsThinkingHigh),
        ('xhigh', l10n.settingsThinkingExtra),
      ],
    ];
    final rawSavedThought = settings.preferredThoughtLevelForAgent(
      defaultAdapter.id,
    );
    final resolvedSavedThought = rawSavedThought == null
        ? null
        : (thoughtOpt != null
              ? AgentAdapter.resolvePreferredThoughtLevel(
                  thoughtOpt,
                  rawSavedThought,
                )
              : rawSavedThought);

    return SettingsSectionCard(
      eyebrow: l10n.settingsSessionDefaultsEyebrow(
        defaultAdapter.name.toUpperCase(),
      ),
      title: l10n.settingsSessionDefaultsTitle,
      description: l10n.settingsSessionDefaultsDesc,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            l10n.settingsDefaultApprovalLabel,
            style: PolyglotTypography.uiLabel(
              colors.textSecondary,
              size: 11.5,
              weight: FontWeight.w500,
            ),
          ),
          const SizedBox(height: 6),
          Wrap(
            key: const ValueKey<String>('settings-default-approval-chips'),
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final (value, label) in modeChoices)
                SettingsFilterChip(
                  key: ValueKey<String>(
                    'settings-default-mode-${value ?? 'agent-default'}',
                  ),
                  label: label,
                  selected: resolvedSavedMode == value,
                  onTap: () => unawaited(
                    widget.settingsService.setPreferredModeId(
                      value,
                      agentId: defaultAdapter.id,
                    ),
                  ),
                ),
            ],
          ),
          const SettingsCardDivider(),
          Text(
            l10n.settingsDefaultThinkingLabel,
            style: PolyglotTypography.uiLabel(
              colors.textSecondary,
              size: 11.5,
              weight: FontWeight.w500,
            ),
          ),
          const SizedBox(height: 6),
          Wrap(
            key: const ValueKey<String>('settings-default-thinking-chips'),
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final (value, label) in thoughtChoices)
                SettingsFilterChip(
                  key: ValueKey<String>(
                    'settings-default-thought-${value ?? 'agent-default'}',
                  ),
                  label: label,
                  selected: resolvedSavedThought == value,
                  onTap: () => unawaited(
                    widget.settingsService.setPreferredThoughtLevel(
                      value,
                      agentId: defaultAdapter.id,
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            l10n.settingsThinkingClampHint,
            style: PolyglotTypography.uiLabel(
              colors.textMuted,
              size: 11,
              weight: FontWeight.w400,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildAppearanceTab(PolyglotColors colors, AppSettings settings) {
    final l10n = context.l10n;
    ensureBuiltinAtmospherePluginsRegistered();
    final atmospherePlugins = AtmosphereBackdropRegistry.instance.list();
    final activeAtmosphere = AtmosphereBackdropRegistry.instance.resolve(
      settings.atmospherePluginId,
    );
    final isZh = Localizations.localeOf(context).languageCode == 'zh';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          l10n.settingsThemeAccentHeading,
          style: PolyglotTypography.uiLabel(
            colors.textPrimary,
            size: 13,
            weight: FontWeight.w500,
          ),
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            SettingsSegmentedControl<ThemePreference>(
              value: settings.themePreference,
              onElevatedSurface: false,
              items: [
                (ThemePreference.system, l10n.settingsThemeSystem),
                (ThemePreference.light, l10n.settingsThemeLight),
                (ThemePreference.dark, l10n.settingsThemeDark),
              ],
              onChanged: (pref) =>
                  unawaited(widget.settingsService.setThemePreference(pref)),
            ),
            const Spacer(),
            for (var i = 0; i < AccentPreset.all.length; i++) ...[
              if (i > 0) const SizedBox(width: 8),
              _AccentSwatch(
                preset: AccentPreset.all[i],
                selected: settings.accentColorId == AccentPreset.all[i].id,
                onTap: () => unawaited(
                  widget.settingsService.setAccentColorId(
                    AccentPreset.all[i].id,
                  ),
                ),
              ),
            ],
          ],
        ),
        const SizedBox(height: 20),
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: colors.bgElevated,
            borderRadius: BorderRadius.circular(10),
          ),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      l10n.settingsLanguageHeading,
                      style: PolyglotTypography.uiLabel(
                        colors.textPrimary,
                        size: 13,
                        weight: FontWeight.w500,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      l10n.settingsLanguageSubtitle,
                      style: PolyglotTypography.uiLabel(
                        colors.textMuted,
                        size: 11.5,
                        weight: FontWeight.w400,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              SettingsSegmentedControl<LocalePreference>(
                value: settings.localePreference,
                items: [
                  (LocalePreference.system, l10n.settingsLanguageSystem),
                  (LocalePreference.en, l10n.settingsLanguageEnglish),
                  (LocalePreference.zhHans, l10n.settingsLanguageZhHans),
                ],
                onChanged: (pref) =>
                    unawaited(widget.settingsService.setLocalePreference(pref)),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: colors.bgElevated,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      l10n.settingsGlowTitle,
                      style: PolyglotTypography.uiLabel(
                        colors.textPrimary,
                        size: 13,
                        weight: FontWeight.w500,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      l10n.settingsGlowSubtitle,
                      style: PolyglotTypography.uiLabel(
                        colors.textMuted,
                        size: 11.5,
                        weight: FontWeight.w400,
                      ),
                    ),
                    const SizedBox(height: 10),
                    SettingsSegmentedControl<bool>(
                      value: settings.glowEffectsEnabled,
                      items: [(true, l10n.commonOn), (false, l10n.commonOff)],
                      onChanged: (enabled) => unawaited(
                        widget.settingsService.setGlowEffectsEnabled(enabled),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: colors.bgElevated,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      l10n.settingsFileIconsTitle,
                      style: PolyglotTypography.uiLabel(
                        colors.textPrimary,
                        size: 13,
                        weight: FontWeight.w500,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      l10n.settingsFileIconsSubtitle,
                      style: PolyglotTypography.uiLabel(
                        colors.textMuted,
                        size: 11.5,
                        weight: FontWeight.w400,
                      ),
                    ),
                    const SizedBox(height: 10),
                    SettingsSegmentedControl<String>(
                      value: settings.fileIconThemeId,
                      items: [
                        for (final pack in FileIconPackDescriptor.all)
                          (pack.id, pack.name),
                      ],
                      onChanged: (id) => unawaited(
                        widget.settingsService.setFileIconThemeId(id),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 16),
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: colors.bgElevated,
            borderRadius: BorderRadius.circular(10),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                l10n.settingsAtmosphereTitle,
                style: PolyglotTypography.uiLabel(
                  colors.textPrimary,
                  size: 13,
                  weight: FontWeight.w500,
                ),
              ),
              const SizedBox(height: 3),
              Text(
                isZh
                    ? activeAtmosphere.descriptionZh
                    : activeAtmosphere.descriptionEn,
                style: PolyglotTypography.uiLabel(
                  colors.textMuted,
                  size: 11.5,
                  weight: FontWeight.w400,
                ),
              ),
              const SizedBox(height: 10),
              SettingsSegmentedControl<String>(
                value: activeAtmosphere.id,
                items: [
                  for (final plugin in atmospherePlugins)
                    (plugin.id, isZh ? plugin.labelZh : plugin.labelEn),
                ],
                onChanged: (id) =>
                    unawaited(widget.settingsService.setAtmospherePluginId(id)),
              ),
              if (activeAtmosphere.options.isNotEmpty) ...[
                const SizedBox(height: 12),
                Divider(height: 1, color: colors.borderSubtle),
                const SizedBox(height: 10),
                for (
                  var oi = 0;
                  oi < activeAtmosphere.options.length;
                  oi++
                ) ...[
                  if (oi > 0) const SizedBox(height: 10),
                  Builder(
                    builder: (_) {
                      final opt = activeAtmosphere.options[oi];
                      final currentVal =
                          settings.atmospherePluginOptions[opt.key] ??
                          opt.defaultValue;
                      return Row(
                        children: [
                          Expanded(
                            child: Text(
                              isZh ? opt.labelZh : opt.labelEn,
                              style: PolyglotTypography.uiLabel(
                                colors.textSecondary,
                                size: 12,
                                weight: FontWeight.w500,
                              ),
                            ),
                          ),
                          const SizedBox(width: 12),
                          SettingsSegmentedControl<String>(
                            value: currentVal,
                            items: [
                              for (final choice in opt.choices)
                                (
                                  choice.value,
                                  isZh ? choice.labelZh : choice.labelEn,
                                ),
                            ],
                            onChanged: (val) => unawaited(
                              widget.settingsService.setAtmospherePluginOption(
                                opt.key,
                                val,
                              ),
                            ),
                          ),
                        ],
                      );
                    },
                  ),
                ],
              ],
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildUsageTab(PolyglotColors colors) {
    final l10n = context.l10n;
    final adapters = widget.agentRegistry.adapters;
    final refreshingAny = widget.agentRegistry.isRefreshingAnyQuota;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            Text(
              l10n.settingsSubscriptionLimitsHeading,
              style: PolyglotTypography.uiLabel(
                colors.textMuted,
                size: 10.5,
                weight: FontWeight.w600,
              ).copyWith(letterSpacing: 0.7),
            ),
            const Spacer(),
            _QuietActionChip(
              label: refreshingAny
                  ? l10n.commonChecking
                  : l10n.commonRefreshAll,
              onTap: refreshingAny
                  ? null
                  : () => unawaited(
                      widget.agentRegistry.refreshAllQuotas(
                        force: true,
                        workingDirectory: widget.workingDirectory,
                      ),
                    ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        Text(
          l10n.settingsSubscriptionLimitsSubtitle,
          style: PolyglotTypography.uiLabel(
            colors.textMuted,
            size: 11.5,
            weight: FontWeight.w400,
          ).copyWith(height: 1.4),
        ),
        const SizedBox(height: 14),
        for (var i = 0; i < adapters.length; i++) ...[
          if (i > 0) const SizedBox(height: 10),
          ProviderQuotaCard(
            adapter: adapters[i],
            snapshot: widget.agentRegistry.quotaFor(adapters[i].id),
            isLoading: widget.agentRegistry.isLoadingQuota(adapters[i].id),
            tierLabel: widget.agentRegistry.tierLabelFor(adapters[i].id),
            errorMessage: widget.agentRegistry.quotaErrorFor(adapters[i].id),
            onRefresh: adapters[i].supportsSubscriptionQuota
                ? () => unawaited(
                    widget.agentRegistry.refreshQuota(
                      adapters[i].id,
                      force: true,
                      workingDirectory: widget.workingDirectory,
                    ),
                  )
                : null,
          ),
        ],
        const SizedBox(height: 22),
        AutoCompactionSettingsSection(
          settingsService: widget.settingsService,
          agentRegistry: widget.agentRegistry,
          nativeAutoCompactEnvVarFor: widget.nativeAutoCompactEnvVarFor,
          onPoliciesChanged: widget.onCompactionPoliciesChanged,
        ),
      ],
    );
  }

  Widget _buildWorkspaceTab(PolyglotColors colors, AppSettings settings) {
    final l10n = context.l10n;
    final builtIns = widget.agentRegistry.adapters
        .where((a) => a.isBuiltIn)
        .toList(growable: false);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        _buildPathSection(
          colors,
          label: l10n.settingsDefaultWorkspaceLabel,
          controller: _workspaceController,
          focusNode: _workspaceFocusNode,
          hintText: l10n.settingsDefaultWorkspaceHint,
          onCommit: (val) => unawaited(_saveWorkspaceIfChanged(val)),
          onBrowse: _browseWorkspace,
          footer: Text(
            l10n.settingsDefaultWorkspaceFooter,
            style: PolyglotTypography.uiLabel(
              colors.textMuted,
              size: 11.5,
              weight: FontWeight.w400,
            ),
          ),
        ),
        const SizedBox(height: 22),
        _buildPreviewAndEditorSection(colors, settings),
        const SizedBox(height: 22),
        _buildPromptQueueSection(colors, settings),
        const SizedBox(height: 22),
        _buildCrossSessionSection(colors, settings),
        const SizedBox(height: 22),
        _buildBranchingSection(colors, settings),
        const SizedBox(height: 22),
        Text(
          l10n.settingsExecutableOverridesHeading,
          style: PolyglotTypography.uiLabel(
            colors.textMuted,
            size: 10.5,
            weight: FontWeight.w600,
          ).copyWith(letterSpacing: 0.7),
        ),
        const SizedBox(height: 12),
        for (var i = 0; i < builtIns.length; i++) ...[
          if (i > 0) const SizedBox(height: 16),
          _buildAgentExecOverride(colors, builtIns[i]),
        ],
      ],
    );
  }

  Widget _buildPromptQueueSection(PolyglotColors colors, AppSettings settings) {
    final l10n = context.l10n;
    final enterQueues =
        settings.busySubmitBehavior ==
        BusySubmitBehavior.enterQueuesCtrlEnterSteers;
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: colors.bgElevated,
        borderRadius: BorderRadius.circular(11),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            l10n.settingsPromptQueueHeading,
            style: PolyglotTypography.uiLabel(
              colors.textMuted,
              size: 10.5,
              weight: FontWeight.w600,
            ).copyWith(letterSpacing: 0.7),
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      l10n.settingsBusyEnterTitle,
                      style: PolyglotTypography.uiLabel(
                        colors.textPrimary,
                        size: 12.5,
                        weight: FontWeight.w500,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      l10n.settingsBusyEnterSubtitle,
                      style: PolyglotTypography.uiLabel(
                        colors.textMuted,
                        size: 11.5,
                        weight: FontWeight.w400,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              SettingsSegmentedControl<bool>(
                value: enterQueues,
                items: [
                  (true, l10n.settingsBusyQueuesPrompt),
                  (false, l10n.settingsBusyInterruptsSends),
                ],
                onChanged: (next) => unawaited(
                  widget.settingsService.setBusySubmitBehavior(
                    next
                        ? BusySubmitBehavior.enterQueuesCtrlEnterSteers
                        : BusySubmitBehavior.enterSteersCtrlEnterQueues,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      l10n.settingsPersistQueueTitle,
                      style: PolyglotTypography.uiLabel(
                        colors.textPrimary,
                        size: 12.5,
                        weight: FontWeight.w500,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      l10n.settingsPersistQueueSubtitle,
                      style: PolyglotTypography.uiLabel(
                        colors.textMuted,
                        size: 11.5,
                        weight: FontWeight.w400,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              SettingsSegmentedControl<bool>(
                value: !settings.persistPromptQueue,
                items: [
                  (true, l10n.settingsQueueEphemeral),
                  (false, l10n.settingsQueuePersist),
                ],
                onChanged: (ephemeral) => unawaited(
                  widget.settingsService.setPersistPromptQueue(!ephemeral),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildCrossSessionSection(
    PolyglotColors colors,
    AppSettings settings,
  ) {
    final l10n = context.l10n;
    final enabled = settings.crossSessionSendEnabled;
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: colors.bgElevated,
        borderRadius: BorderRadius.circular(11),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            l10n.settingsCrossSessionHeading,
            style: PolyglotTypography.uiLabel(
              colors.textMuted,
              size: 10.5,
              weight: FontWeight.w600,
            ).copyWith(letterSpacing: 0.7),
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      l10n.settingsCrossSessionEnableTitle,
                      style: PolyglotTypography.uiLabel(
                        colors.textPrimary,
                        size: 12.5,
                        weight: FontWeight.w500,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      l10n.settingsCrossSessionEnableSubtitle,
                      style: PolyglotTypography.uiLabel(
                        colors.textMuted,
                        size: 11.5,
                        weight: FontWeight.w400,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Switch.adaptive(
                value: enabled,
                activeTrackColor: colors.accentPrimary,
                onChanged: (next) => unawaited(
                  widget.settingsService.setCrossSessionSendEnabled(next),
                ),
              ),
            ],
          ),
          if (enabled) ...[
            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        l10n.settingsCrossSessionPolicyTitle,
                        style: PolyglotTypography.uiLabel(
                          colors.textPrimary,
                          size: 12.5,
                          weight: FontWeight.w500,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        l10n.settingsCrossSessionPolicySubtitle,
                        style: PolyglotTypography.uiLabel(
                          colors.textMuted,
                          size: 11.5,
                          weight: FontWeight.w400,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                SettingsSegmentedControl<CrossSessionSendPolicy>(
                  value: settings.crossSessionSendPolicy,
                  items: [
                    (
                      CrossSessionSendPolicy.alwaysAsk,
                      l10n.settingsCrossSessionPolicyAlwaysAsk,
                    ),
                    (
                      CrossSessionSendPolicy.sameProjectAuto,
                      l10n.settingsCrossSessionPolicySameProject,
                    ),
                    (
                      CrossSessionSendPolicy.allowAll,
                      l10n.settingsCrossSessionPolicyAllowAll,
                    ),
                  ],
                  onChanged: (next) => unawaited(
                    widget.settingsService.setCrossSessionSendPolicy(next),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        l10n.settingsCrossSessionMaxDepthTitle,
                        style: PolyglotTypography.uiLabel(
                          colors.textPrimary,
                          size: 12.5,
                          weight: FontWeight.w500,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        l10n.settingsCrossSessionMaxDepthSubtitle,
                        style: PolyglotTypography.uiLabel(
                          colors.textMuted,
                          size: 11.5,
                          weight: FontWeight.w400,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                SettingsSegmentedControl<int>(
                  value: settings.crossSessionMaxDepth,
                  items: const [(1, '1'), (2, '2'), (3, '3'), (5, '5')],
                  onChanged: (next) => unawaited(
                    widget.settingsService.setCrossSessionMaxDepth(next),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildBranchingSection(PolyglotColors colors, AppSettings settings) {
    final l10n = context.l10n;
    final uiMode = settings.effectiveUiBranchReturnPolicy;
    final policyHint = uiMode.isDirectMode
        ? l10n.branchModeDirectDesc
        : l10n.branchModeSideBranchesDesc;
    return SettingsSectionCard(
      key: const ValueKey<String>('settings-branching-section'),
      eyebrow: l10n.settingsBranchingHeading,
      description: l10n.settingsBranchingDesc,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                l10n.settingsDefaultBranchReturnPolicyTitle,
                style: PolyglotTypography.uiLabel(
                  colors.textPrimary,
                  size: 12.5,
                  weight: FontWeight.w500,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                l10n.settingsDefaultBranchReturnPolicyDesc,
                style: PolyglotTypography.uiLabel(
                  colors.textMuted,
                  size: 11.5,
                  weight: FontWeight.w400,
                ).copyWith(height: 1.38),
              ),
              const SizedBox(height: 10),
              SettingsSegmentedControl<BranchReturnPolicy>(
                key: const ValueKey<String>(
                  'settings-default-branch-return-policy',
                ),
                value: uiMode,
                expand: true,
                items: [
                  (BranchReturnPolicy.direct, l10n.branchModeDirect),
                  (BranchReturnPolicy.manual, l10n.branchModeSideBranches),
                ],
                onChanged: (next) => unawaited(
                  widget.settingsService.setDefaultBranchReturnPolicy(next),
                ),
              ),
              const SizedBox(height: 6),
              Text(
                policyHint,
                style: PolyglotTypography.uiLabel(
                  colors.textMuted,
                  size: 11,
                  weight: FontWeight.w400,
                ).copyWith(height: 1.35),
              ),
            ],
          ),
          const SettingsCardDivider(),
          SettingsToggleRow(
            key: const ValueKey<String>('settings-agent-autonomous-branching'),
            title: l10n.settingsAgentAutonomousBranchingTitle,
            subtitle: l10n.settingsAgentAutonomousBranchingDesc,
            value: settings.agentAutonomousBranchingEnabled,
            onChanged: (next) => unawaited(
              widget.settingsService.setAgentAutonomousBranchingEnabled(next),
            ),
          ),
        ],
      ),
    );
  }

  String _editorPresetLabel(
    AppLocalizations l10n,
    ExternalEditorPreset preset,
  ) => switch (preset) {
    ExternalEditorPreset.system => l10n.commonSystem,
    ExternalEditorPreset.custom => l10n.commonCustom,
    _ => preset.label,
  };

  Widget _buildPreviewAndEditorSection(
    PolyglotColors colors,
    AppSettings settings,
  ) {
    final l10n = context.l10n;
    final preset = settings.externalEditorPreset;
    final commandPreview = settings.effectiveExternalEditorCommand;
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: colors.bgElevated,
        borderRadius: BorderRadius.circular(11),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            l10n.settingsFilePreviewsHeading,
            style: PolyglotTypography.uiLabel(
              colors.textMuted,
              size: 10.5,
              weight: FontWeight.w600,
            ).copyWith(letterSpacing: 0.7),
          ),
          const SizedBox(height: 14),
          // 1. Open clickable file:// links in
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      l10n.settingsOpenFileLinksTitle,
                      style: PolyglotTypography.uiLabel(
                        colors.textPrimary,
                        size: 12.5,
                        weight: FontWeight.w500,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      l10n.settingsOpenFileLinksSubtitle,
                      style: PolyglotTypography.uiLabel(
                        colors.textMuted,
                        size: 11.5,
                        weight: FontWeight.w400,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              SettingsSegmentedControl<bool>(
                value: settings.openFileLinksInPreview,
                items: [
                  (true, l10n.settingsBuiltInPreview),
                  (false, l10n.settingsExternalEditor),
                ],
                onChanged: (inPreview) => unawaited(
                  widget.settingsService.setOpenFileLinksInPreview(inPreview),
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          // 2. Default Markdown view
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      l10n.settingsDefaultMarkdownViewTitle,
                      style: PolyglotTypography.uiLabel(
                        colors.textPrimary,
                        size: 12.5,
                        weight: FontWeight.w500,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      l10n.settingsDefaultMarkdownViewSubtitle,
                      style: PolyglotTypography.uiLabel(
                        colors.textMuted,
                        size: 11.5,
                        weight: FontWeight.w400,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              SettingsSegmentedControl<bool>(
                value: settings.defaultMarkdownPreviewPluginId != 'code-editor',
                items: [
                  (true, l10n.settingsRendered),
                  (false, l10n.settingsCodeAndDiff),
                ],
                onChanged: (rendered) => unawaited(
                  widget.settingsService.setDefaultMarkdownPreviewPluginId(
                    rendered ? 'markdown' : 'code-editor',
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          // 3. External editor dropdown (crisp centered stroke SVG chevron!)
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      l10n.settingsExternalEditorTitle,
                      style: PolyglotTypography.uiLabel(
                        colors.textPrimary,
                        size: 12.5,
                        weight: FontWeight.w500,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      l10n.settingsExternalEditorSubtitle(
                        _editorPresetLabel(l10n, preset),
                      ),
                      style: PolyglotTypography.uiLabel(
                        colors.textMuted,
                        size: 11.5,
                        weight: FontWeight.w400,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              PopupMenuButton<ExternalEditorPreset>(
                tooltip: l10n.settingsExternalEditorTooltip,
                initialValue: preset,
                color: colors.bgElevated,
                onSelected: (selected) => unawaited(
                  widget.settingsService.setExternalEditorPreset(selected),
                ),
                itemBuilder: (_) => [
                  for (final item in ExternalEditorPreset.values)
                    PopupMenuItem<ExternalEditorPreset>(
                      value: item,
                      height: 34,
                      child: Row(
                        children: [
                          Text(
                            _editorPresetLabel(l10n, item),
                            style: PolyglotTypography.uiLabel(
                              colors.textPrimary,
                              size: 12.5,
                            ),
                          ),
                          if (item == preset) ...[
                            const Spacer(),
                            Icon(
                              PolyglotIcons.check,
                              size: 13,
                              color: colors.accentPrimary,
                            ),
                          ],
                        ],
                      ),
                    ),
                ],
                child: _EditorDropdownTrigger(
                  label: _editorPresetLabel(l10n, preset),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          // Command template bar (optically aligned)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: colors.bgCanvas,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Text(
                  l10n.settingsCommandBadge,
                  style: PolyglotTypography.monoBadge(
                    colors.textMuted,
                    size: 10,
                    weight: FontWeight.w600,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: preset == ExternalEditorPreset.custom
                      ? TextField(
                          controller: _customEditorController,
                          focusNode: _customEditorFocusNode,
                          onSubmitted: (v) => unawaited(
                            widget.settingsService
                                .setExternalEditorCustomCommand(v),
                          ),
                          onTapOutside: (_) {
                            _customEditorFocusNode.unfocus();
                            unawaited(
                              widget.settingsService
                                  .setExternalEditorCustomCommand(
                                    _customEditorController.text,
                                  ),
                            );
                          },
                          style: PolyglotTypography.mono(
                            colors.textPrimary,
                            size: 11.5,
                          ),
                          decoration: InputDecoration(
                            isDense: true,
                            border: InputBorder.none,
                            contentPadding: EdgeInsets.zero,
                            hintText: 'code --goto "{file}:{line}"',
                            hintStyle: PolyglotTypography.mono(
                              colors.textMuted,
                              size: 11.5,
                            ),
                          ),
                        )
                      : Text(
                          commandPreview.isNotEmpty
                              ? commandPreview
                              : l10n.settingsExternalEditorOsDefault,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: PolyglotTypography.mono(
                            commandPreview.isNotEmpty
                                ? colors.textPrimary
                                : colors.textMuted,
                            size: 11.5,
                          ),
                        ),
                ),
                const SizedBox(width: 10),
                Text(
                  l10n.settingsExternalEditorPresetsHint,
                  style: PolyglotTypography.uiLabel(
                    colors.textMuted,
                    size: 10.5,
                    weight: FontWeight.w400,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          // 4. Image attachment thumbnails & lightbox toggle
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      l10n.settingsImageThumbnailsTitle,
                      style: PolyglotTypography.uiLabel(
                        colors.textPrimary,
                        size: 12.5,
                        weight: FontWeight.w500,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      l10n.settingsImageThumbnailsSubtitle,
                      style: PolyglotTypography.uiLabel(
                        colors.textMuted,
                        size: 11.5,
                        weight: FontWeight.w400,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              SettingsToggleSwitch(
                value: settings.showImageThumbnails,
                onChanged: (v) =>
                    unawaited(widget.settingsService.setShowImageThumbnails(v)),
              ),
            ],
          ),
          const SettingsCardDivider(),
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      l10n.settingsShowChainOfThoughtTitle,
                      style: PolyglotTypography.uiLabel(
                        colors.textPrimary,
                        size: 12.5,
                        weight: FontWeight.w500,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      l10n.settingsShowChainOfThoughtSubtitle,
                      style: PolyglotTypography.uiLabel(
                        colors.textMuted,
                        size: 11.5,
                        weight: FontWeight.w400,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              SettingsToggleSwitch(
                key: const ValueKey<String>('settings-show-cot-switch'),
                value: settings.showChainOfThought,
                onChanged: (v) =>
                    unawaited(widget.settingsService.setShowChainOfThought(v)),
              ),
            ],
          ),
          const SettingsCardDivider(),
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      l10n.settingsTelemetryStatusBarTitle,
                      style: PolyglotTypography.uiLabel(
                        colors.textPrimary,
                        size: 12.5,
                        weight: FontWeight.w500,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      l10n.settingsTelemetryStatusBarSubtitle,
                      style: PolyglotTypography.uiLabel(
                        colors.textMuted,
                        size: 11.5,
                        weight: FontWeight.w400,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              SettingsToggleSwitch(
                value: settings.showTelemetryStatusBar,
                onChanged: (v) => unawaited(
                  widget.settingsService.update(
                    (cur) => cur.copyWith(showTelemetryStatusBar: v),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildAgentExecOverride(PolyglotColors colors, AgentAdapter adapter) {
    final l10n = context.l10n;
    final detection = widget.agentRegistry.detectionFor(adapter.id);
    final probing = widget.agentRegistry.isProbing(adapter.id);
    final ctrl = _execControllers[adapter.id]!;
    final focus = _execFocusNodes[adapter.id]!;

    return _buildPathSection(
      colors,
      label: l10n.settingsExecLabel(adapter.name, adapter.profile.command),
      controller: ctrl,
      focusNode: focus,
      hintText:
          detection?.resolvedPath ??
          l10n.settingsExecAutoDetectHint(adapter.profile.command),
      onCommit: (val) => unawaited(_saveExecOverrideIfChanged(adapter.id, val)),
      onBrowse: () => unawaited(_browseExecutable(adapter.id)),
      footer: Row(
        children: [
          if (detection != null && detection.installed) ...[
            Icon(PolyglotIcons.check, size: 13, color: colors.statusOk),
            const SizedBox(width: 5),
            Text(
              '${adapter.profile.command}${detection.version != null ? ' ${detection.version}' : ''}',
              style: PolyglotTypography.uiLabel(colors.statusOk, size: 11.5),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 7),
              child: Text(
                '·',
                style: PolyglotTypography.uiLabel(colors.textMuted, size: 11.5),
              ),
            ),
          ],
          Expanded(
            child: Text(
              l10n.settingsExecLeaveBlank,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: PolyglotTypography.uiLabel(
                colors.textMuted,
                size: 11.5,
                weight: FontWeight.w400,
              ),
            ),
          ),
          const SizedBox(width: 8),
          _QuietActionChip(
            label: l10n.settingsExecAccount,
            onTap: () => unawaited(_openAuthenticate(adapter)),
          ),
          const SizedBox(width: 6),
          _QuietActionChip(
            label: probing ? l10n.commonChecking : l10n.commonRecheck,
            onTap: probing
                ? null
                : () => unawaited(widget.agentRegistry.detectAgent(adapter.id)),
          ),
        ],
      ),
    );
  }

  Widget _buildPathSection(
    PolyglotColors colors, {
    required String label,
    required TextEditingController controller,
    required FocusNode focusNode,
    required String hintText,
    required ValueChanged<String> onCommit,
    required VoidCallback onBrowse,
    required Widget footer,
  }) {
    final radius = BorderRadius.circular(8);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: PolyglotTypography.uiLabel(
            colors.textPrimary,
            size: 12.5,
            weight: FontWeight.w500,
          ),
        ),
        const SizedBox(height: 6),
        SizedBox(
          height: 36,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    DecoratedBox(
                      decoration: BoxDecoration(
                        color: colors.bgElevated,
                        borderRadius: radius,
                      ),
                    ),
                    IgnorePointer(
                      child: AnimatedOpacity(
                        opacity: focusNode.hasFocus ? 1.0 : 0.0,
                        duration: PolyglotMotion.fast(context),
                        curve: PolyglotMotion.easeOut,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            borderRadius: radius,
                            border: Border.all(
                              color: colors.accentPrimary.withValues(
                                alpha: 0.6,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                    Center(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 11),
                        child: TextField(
                          controller: controller,
                          focusNode: focusNode,
                          onSubmitted: onCommit,
                          onTapOutside: (_) {
                            focusNode.unfocus();
                            onCommit(controller.text);
                          },
                          style: PolyglotTypography.mono(
                            colors.textPrimary,
                            size: 12,
                            height: 1.3,
                          ),
                          decoration: InputDecoration(
                            isDense: true,
                            border: InputBorder.none,
                            contentPadding: EdgeInsets.zero,
                            hintText: hintText,
                            hintStyle: PolyglotTypography.mono(
                              colors.textMuted,
                              size: 12,
                              height: 1.3,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              _QuietActionChip(
                label: context.l10n.commonBrowse,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                onTap: onBrowse,
              ),
            ],
          ),
        ),
        const SizedBox(height: 6),
        footer,
      ],
    );
  }
}

final class _AgentProviderCard extends StatefulWidget {
  const _AgentProviderCard({
    required this.adapter,
    required this.detection,
    required this.capabilities,
    required this.tierLabel,
    required this.isDefault,
    required this.isProbing,
    required this.onSetDefault,
    required this.onRefresh,
    required this.onSignIn,
    required this.onConfigure,
    this.onDelete,
  });

  final AgentAdapter adapter;
  final AgentDetectionResult? detection;
  final AgentCapabilityProfile? capabilities;
  final String? tierLabel;
  final bool isDefault;
  final bool isProbing;
  final VoidCallback onSetDefault;
  final VoidCallback onRefresh;
  final VoidCallback onSignIn;
  final VoidCallback onConfigure;
  final VoidCallback? onDelete;

  @override
  State<_AgentProviderCard> createState() => _AgentProviderCardState();
}

final class _AgentProviderCardState extends State<_AgentProviderCard> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final l10n = context.l10n;
    final det = widget.detection;
    final installed = det?.installed ?? true;
    final needsSignIn =
        installed && det?.authStatus == AgentAuthStatus.notSignedIn;
    final dotColor = !installed
        ? colors.textMuted
        : needsSignIn
        ? colors.accentSecondary
        : colors.statusOk;

    final version = det?.version ?? widget.capabilities?.agentVersion;
    final modelCount =
        widget.capabilities
            ?.optionForSlot(AgentConfigSlot.model)
            ?.options
            .length ??
        0;

    final metaParts = <String>[
      if (version != null && version.isNotEmpty)
        version.startsWith('v') ? version : 'v$version',
      if (widget.tierLabel != null && widget.tierLabel!.isNotEmpty)
        widget.tierLabel!,
      if (!installed)
        l10n.settingsAgentNotFound
      else if (needsSignIn)
        l10n.settingsAgentSignInRequired
      else if (modelCount > 0)
        l10n.modelsCount(modelCount),
    ];

    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: AnimatedContainer(
        duration: PolyglotMotion.fast(context),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: BoxDecoration(
          color: _hovered
              ? colors.bgSubtle.withValues(alpha: 0.95)
              : colors.bgElevated,
          borderRadius: BorderRadius.circular(10),
        ),
        child: Row(
          children: [
            // Official provider icon on calm tonal tile
            Container(
              width: 34,
              height: 34,
              decoration: BoxDecoration(
                color: colors.bgCanvas.withValues(alpha: 0.72),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Center(
                child: ProviderIcon(
                  kind: widget.adapter.providerKind,
                  size: 18,
                  branded: true,
                ),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Container(
                        width: 6.5,
                        height: 6.5,
                        decoration: BoxDecoration(
                          color: dotColor,
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 7),
                      Flexible(
                        child: Text(
                          widget.adapter.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: PolyglotTypography.uiLabel(
                            colors.textPrimary,
                            size: 13,
                            weight: FontWeight.w500,
                          ),
                        ),
                      ),
                      if (widget.isDefault) ...[
                        const SizedBox(width: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 1.5,
                          ),
                          decoration: BoxDecoration(
                            color: colors.accentPrimary.withValues(alpha: 0.14),
                            borderRadius: BorderRadius.circular(4),
                          ),
                          child: Text(
                            l10n.settingsAgentDefaultBadge,
                            style: PolyglotTypography.uiLabel(
                              colors.accentPrimary,
                              size: 9.5,
                              weight: FontWeight.w600,
                            ).copyWith(letterSpacing: 0.5),
                          ),
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: 3),
                  Text(
                    metaParts.isNotEmpty
                        ? metaParts.join(' · ')
                        : widget.adapter.profile.commandSummary,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: PolyglotTypography.uiLabel(
                      colors.textMuted,
                      size: 11.5,
                      weight: FontWeight.w400,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 10),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (!widget.isDefault) ...[
                  _QuietActionChip(
                    label: l10n.settingsAgentSetDefault,
                    onTap: widget.onSetDefault,
                  ),
                  const SizedBox(width: 6),
                ],
                if (needsSignIn) ...[
                  _QuietActionChip(
                    label: l10n.commonSignIn,
                    accented: true,
                    onTap: widget.onSignIn,
                  ),
                  const SizedBox(width: 6),
                ],
                _QuietActionChip(
                  label: widget.isProbing ? '…' : l10n.commonRefresh,
                  onTap: widget.isProbing ? null : widget.onRefresh,
                ),
                const SizedBox(width: 6),
                _QuietActionChip(
                  label: widget.adapter.isBuiltIn
                      ? l10n.commonConfigure
                      : l10n.commonEdit,
                  onTap: widget.onConfigure,
                ),
                if (widget.onDelete != null) ...[
                  const SizedBox(width: 4),
                  _DeleteIconButton(onTap: widget.onDelete!),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }
}

final class _DiagnosticsTelemetryCard extends StatelessWidget {
  const _DiagnosticsTelemetryCard({
    required this.stats,
    this.onCopyDiagnostics,
    this.onOpenLogsFolder,
  });

  final PolyglotStorageStats stats;
  final Future<void> Function()? onCopyDiagnostics;
  final VoidCallback? onOpenLogsFolder;

  String _formattedSize(AppLocalizations l10n) {
    final bytes = stats.fileSizeBytes;
    if (bytes <= 0) return l10n.settingsDiagnosticsInMemory;
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) {
      return '${(bytes / 1024).toStringAsFixed(1)} KB';
    }
    return '${(bytes / (1024 * 1024)).toStringAsFixed(2)} MB';
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final l10n = context.l10n;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: colors.bgElevated,
        borderRadius: BorderRadius.circular(9),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(PolyglotIcons.terminal, size: 13.5, color: colors.textMuted),
              const SizedBox(width: 9),
              Expanded(
                child: Text(
                  l10n.settingsDiagnosticsStorageSummary(
                    _formattedSize(l10n),
                    stats.sessionCount,
                    stats.agentCount,
                    stats.cachedModelCount,
                  ),
                  style: PolyglotTypography.mono(
                    colors.textSecondary,
                    size: 11,
                  ),
                ),
              ),
            ],
          ),
          if (onCopyDiagnostics != null || onOpenLogsFolder != null) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                if (onCopyDiagnostics != null)
                  _CopyDiagnosticsButton(onCopyDiagnostics: onCopyDiagnostics!),
                if (onOpenLogsFolder != null)
                  _QuietActionChip(
                    icon: PolyglotIcons.folder,
                    label: l10n.settingsDiagnosticsOpenLogsFolder,
                    onTap: onOpenLogsFolder!,
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

final class _CopyDiagnosticsButton extends StatefulWidget {
  const _CopyDiagnosticsButton({required this.onCopyDiagnostics});

  final Future<void> Function() onCopyDiagnostics;

  @override
  State<_CopyDiagnosticsButton> createState() => _CopyDiagnosticsButtonState();
}

final class _CopyDiagnosticsButtonState extends State<_CopyDiagnosticsButton> {
  bool _copied = false;

  Future<void> _handleTap() async {
    await widget.onCopyDiagnostics();
    if (!mounted) return;
    setState(() => _copied = true);
    await Future<void>.delayed(const Duration(milliseconds: 1600));
    if (mounted) setState(() => _copied = false);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return _QuietActionChip(
      icon: _copied ? PolyglotIcons.check : PolyglotIcons.copy,
      label: _copied
          ? l10n.settingsDiagnosticsCopied
          : l10n.settingsDiagnosticsCopy,
      onTap: _handleTap,
    );
  }
}

final class _NavGroupLabel extends StatelessWidget {
  const _NavGroupLabel(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(10, 4, 10, 5),
    child: Text(
      text,
      style: PolyglotTypography.uiLabel(
        context.colors.textMuted,
        size: 9.5,
        weight: FontWeight.w600,
      ).copyWith(letterSpacing: 0.75),
    ),
  );
}

final class _NavRailItem extends StatefulWidget {
  const _NavRailItem({
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
    this.badgeCount,
  });

  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;
  final int? badgeCount;

  @override
  State<_NavRailItem> createState() => _NavRailItemState();
}

final class _NavRailItemState extends State<_NavRailItem> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final isDark = context.isDark;
    final hoverWash = colors.textPrimary.withValues(
      alpha: isDark ? 0.055 : 0.045,
    );
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: Container(
          height: 32,
          margin: const EdgeInsets.only(bottom: 2),
          padding: const EdgeInsets.symmetric(horizontal: 10),
          decoration: BoxDecoration(
            color: widget.selected
                ? colors.bgElevated
                : (_hovered ? hoverWash : Colors.transparent),
            borderRadius: BorderRadius.circular(7),
            border: widget.selected
                ? Border.all(
                    color: colors.accentPrimary.withValues(
                      alpha: isDark ? 0.34 : 0.28,
                    ),
                  )
                : Border.all(color: Colors.transparent),
          ),
          child: Row(
            children: [
              Icon(
                widget.icon,
                size: 14.5,
                color: widget.selected
                    ? colors.accentPrimary
                    : (_hovered ? colors.textPrimary : colors.textMuted),
              ),
              const SizedBox(width: 8.5),
              Expanded(
                child: Text(
                  widget.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: PolyglotTypography.uiLabel(
                    widget.selected
                        ? colors.textPrimary
                        : (_hovered
                              ? colors.textPrimary
                              : colors.textSecondary),
                    size: 12.5,
                    weight: widget.selected ? FontWeight.w600 : FontWeight.w400,
                  ),
                ),
              ),
              if (widget.badgeCount != null) ...[
                const SizedBox(width: 6),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 5.5,
                    vertical: 1,
                  ),
                  decoration: BoxDecoration(
                    color: widget.selected
                        ? colors.bgAccentSubtle
                        : colors.bgCanvas.withValues(alpha: 0.7),
                    borderRadius: BorderRadius.circular(4.5),
                  ),
                  child: Text(
                    '${widget.badgeCount}',
                    style: PolyglotTypography.mono(
                      widget.selected ? colors.accentPrimary : colors.textMuted,
                      size: 10,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

final class _EditorDropdownTrigger extends StatefulWidget {
  const _EditorDropdownTrigger({required this.label});

  final String label;

  @override
  State<_EditorDropdownTrigger> createState() => _EditorDropdownTriggerState();
}

final class _EditorDropdownTriggerState extends State<_EditorDropdownTrigger> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: AnimatedContainer(
        duration: PolyglotMotion.fast(context),
        height: 30,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        decoration: BoxDecoration(
          color: _hovered ? colors.bgHover : colors.bgCanvas,
          borderRadius: BorderRadius.circular(7),
          border: Border.all(
            color: _hovered
                ? colors.borderStrong
                : colors.borderSubtle.withValues(alpha: 0.8),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Text(
              widget.label,
              style: PolyglotTypography.uiLabel(
                colors.textPrimary,
                size: 12,
                weight: FontWeight.w500,
              ),
            ),
            const SizedBox(width: 6),
            Icon(
              PolyglotIcons.chevronDown,
              size: 13.5,
              color: colors.textMuted,
            ),
          ],
        ),
      ),
    );
  }
}

final class _AddCustomAgentButton extends StatefulWidget {
  const _AddCustomAgentButton({required this.onTap});

  final VoidCallback onTap;

  @override
  State<_AddCustomAgentButton> createState() => _AddCustomAgentButtonState();
}

final class _AddCustomAgentButtonState extends State<_AddCustomAgentButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: PolyglotMotion.fast(context),
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
          decoration: BoxDecoration(
            color: _hovered ? colors.bgElevated : colors.bgSubtle,
            borderRadius: BorderRadius.circular(8),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                PolyglotIcons.newSession,
                size: 13.5,
                color: colors.accentPrimary,
              ),
              const SizedBox(width: 6),
              Text(
                context.l10n.cmdAddCustomAgent,
                style: PolyglotTypography.uiLabel(
                  colors.textPrimary,
                  size: 12,
                  weight: FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

final class _QuietActionChip extends StatefulWidget {
  const _QuietActionChip({
    required this.label,
    required this.onTap,
    this.icon,
    this.accented = false,
    this.padding = const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
  });

  final String label;
  final VoidCallback? onTap;
  final IconData? icon;
  final bool accented;
  final EdgeInsetsGeometry padding;

  @override
  State<_QuietActionChip> createState() => _QuietActionChipState();
}

final class _QuietActionChipState extends State<_QuietActionChip> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final enabled = widget.onTap != null;
    final fg = widget.accented
        ? colors.accentPrimary
        : enabled
        ? colors.textSecondary
        : colors.textMuted;
    final bg = widget.accented
        ? colors.accentPrimary.withValues(alpha: _hovered ? 0.22 : 0.14)
        : _hovered && enabled
        ? colors.bgCanvas.withValues(alpha: 0.9)
        : colors.bgSubtle.withValues(alpha: 0.8);
    return MouseRegion(
      cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: PolyglotMotion.fast(context),
          padding: widget.padding,
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(6),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (widget.icon != null) ...[
                Icon(widget.icon, size: 12.5, color: fg),
                const SizedBox(width: 5),
              ],
              Text(
                widget.label,
                style: PolyglotTypography.uiLabel(
                  fg,
                  size: 11.5,
                  weight: FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

final class _DeleteIconButton extends StatefulWidget {
  const _DeleteIconButton({required this.onTap});

  final VoidCallback onTap;

  @override
  State<_DeleteIconButton> createState() => _DeleteIconButtonState();
}

final class _DeleteIconButtonState extends State<_DeleteIconButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Tooltip(
      message: context.l10n.settingsAgentRemoveCustomTooltip,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: SizedBox(
            width: 26,
            height: 26,
            child: Stack(
              alignment: Alignment.center,
              children: [
                Positioned.fill(
                  child: AnimatedOpacity(
                    opacity: _hovered ? 1.0 : 0.0,
                    duration: PolyglotMotion.fast(context),
                    curve: PolyglotMotion.easeOut,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: colors.statusDanger.withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(6),
                      ),
                    ),
                  ),
                ),
                Icon(
                  PolyglotIcons.close,
                  size: 13.5,
                  color: _hovered ? colors.statusDanger : colors.textMuted,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

final class _AccentSwatch extends StatelessWidget {
  const _AccentSwatch({
    required this.preset,
    required this.selected,
    required this.onTap,
  });

  final AccentPreset preset;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final fill = context.isDark ? preset.darkColor : preset.lightColor;
    return Tooltip(
      message: '${preset.name} — ${preset.reference}',
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.all(2.5),
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              border: Border.all(
                color: selected ? colors.accentPrimary : Colors.transparent,
                width: 1.6,
              ),
            ),
            child: Container(
              width: 20,
              height: 20,
              decoration: BoxDecoration(color: fill, shape: BoxShape.circle),
            ),
          ),
        ),
      ),
    );
  }
}
