import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../agents/agent_registry.dart';
import '../../l10n/l10n.dart';
import '../../services/app_settings.dart';
import '../../services/built_in_browser_service.dart';
import '../../services/command_registry.dart';
import '../../services/computer_use_service.dart';
import '../../services/pet_runtime_service.dart';
import '../../services/skills_registry.dart';
import '../../session/session_controller.dart';
import '../../session/session_manager.dart';
import '../design/shortcut_key_bridge.dart';
import '../features/settings/settings_dialog.dart';
import 'context_panel.dart';

/// Registers all desktop shell commands into [commandRegistry] for the given
/// localization [l10n].
///
/// Uses live provider callbacks for mutable shell services/sessions so command
/// execution always resolves current widget state across hot swaps.
///
/// Origin: ADR 0010 (Wave 2d) — extracted from `AppShell._registerCommands`.
void registerShellCommands({
  required CommandRegistry commandRegistry,
  required AppLocalizations l10n,
  required SessionManager Function() sessionManagerProvider,
  required SessionController? Function() activeOrMirrorSessionProvider,
  required SettingsService Function() settingsServiceProvider,
  required AgentRegistry Function() agentRegistryProvider,
  required SkillsRegistry Function() skillsRegistryProvider,
  required BuiltInBrowserService? Function() browserServiceProvider,
  required ComputerUseService? Function() computerUseServiceProvider,
  required PetRuntimeService? Function() petRuntimeServiceProvider,
  required Brightness Function() brightnessProvider,
  required VoidCallback onTogglePalette,
  required VoidCallback onStartNewSession,
  required Future<void> Function(SessionController session) onOpenForkReview,
  required VoidCallback onToggleInThreadSearch,
  required Future<void> Function() onOpenExportDialog,
  required Future<void> Function() onCopyTranscriptMarkdown,
  required Future<void> Function() onCopyRedactedDiagnostics,
  required VoidCallback onToggleSidebar,
  required VoidCallback onToggleContextPanel,
  required ValueChanged<ContextPanelTab> onOpenContextTab,
  required VoidCallback onOpenTurnGraph,
  required VoidCallback onApprovePendingPermission,
  required VoidCallback onApprovePendingPermissionAlways,
  required VoidCallback onRejectPendingPermission,
  required Future<void> Function() onOpenAddCustomAgent,
  required VoidCallback onStopActiveTurn,
  required VoidCallback onFocusComposer,
  required Future<void> Function() onPickWorkspaceFolder,
  required VoidCallback onToggleQuickPromptMode,
  required void Function({SettingsTab initialTab}) onOpenSettings,
}) {
  final browserService = browserServiceProvider();
  final computerUseService = computerUseServiceProvider();
  final petRuntimeService = petRuntimeServiceProvider();

  commandRegistry.registerAll([
    AppCommand(
      id: 'palette.toggle',
      title: l10n.cmdToggleCommandPalette,
      category: l10n.cmdCatApp,
      searchAliases: 'command palette search actions',
      shortcut: DefaultShortcuts.commandPalette,
      execute: onTogglePalette,
    ),
    AppCommand(
      id: 'session.new',
      title: l10n.cmdNewSession,
      category: l10n.cmdCatSession,
      searchAliases: 'new session thread chat',
      shortcut: DefaultShortcuts.newSession,
      execute: onStartNewSession,
    ),
    AppCommand(
      id: 'session.fork_review',
      title: l10n.cmdForkReview,
      category: l10n.cmdCatSession,
      searchAliases: 'fork review another agent model',
      opensModal: true,
      isEnabled: () => sessionManagerProvider().activeSession != null,
      execute: () {
        final active = sessionManagerProvider().activeSession;
        if (active != null) unawaited(onOpenForkReview(active));
      },
    ),
    AppCommand(
      id: 'transcript.find',
      title: l10n.cmdFindInThread,
      category: l10n.cmdCatSession,
      searchAliases: 'find search thread transcript ctrl+f',
      shortcut: DefaultShortcuts.findInThread,
      isEnabled: () => sessionManagerProvider().activeSession != null,
      execute: onToggleInThreadSearch,
    ),
    AppCommand(
      id: 'session.export',
      title: l10n.cmdExportMarkdown,
      category: l10n.cmdCatSession,
      searchAliases: 'export markdown transcript save md',
      opensModal: true,
      isEnabled: () => sessionManagerProvider().activeSession != null,
      execute: () => unawaited(onOpenExportDialog()),
    ),
    AppCommand(
      id: 'session.copy_markdown',
      title: l10n.cmdCopyMarkdown,
      category: l10n.cmdCatSession,
      searchAliases: 'copy markdown transcript',
      isEnabled: () => sessionManagerProvider().activeSession != null,
      execute: () => unawaited(onCopyTranscriptMarkdown()),
    ),
    AppCommand(
      id: 'diagnostics.copy',
      title: l10n.cmdCopyDiagnostics,
      category: l10n.cmdCatApp,
      searchAliases: 'copy redacted diagnostics logs bug report',
      execute: () => unawaited(onCopyRedactedDiagnostics()),
    ),
    AppCommand(
      id: 'view.toggle_sidebar',
      title: l10n.cmdToggleSidebar,
      category: l10n.cmdCatView,
      searchAliases: 'toggle sidebar sessions',
      shortcut: DefaultShortcuts.toggleSidebar,
      execute: onToggleSidebar,
    ),
    AppCommand(
      id: 'view.toggle_context_panel',
      title: l10n.cmdToggleContextPanel,
      category: l10n.cmdCatView,
      searchAliases: 'toggle context panel right pane',
      shortcut: DefaultShortcuts.toggleContextPanel,
      execute: onToggleContextPanel,
    ),
    AppCommand(
      id: 'view.toggle_chain_of_thought',
      title: l10n.cmdToggleChainOfThought,
      category: l10n.cmdCatView,
      searchAliases: 'toggle chain of thought cot reasoning thinking hide show',
      execute: () {
        final svc = settingsServiceProvider();
        unawaited(svc.setShowChainOfThought(!svc.settings.showChainOfThought));
      },
    ),
    AppCommand(
      id: 'view.open_review',
      title: l10n.cmdOpenReview,
      category: l10n.cmdCatView,
      searchAliases: 'open review preview diff',
      shortcut: DefaultShortcuts.openReview,
      execute: () => onOpenContextTab(ContextPanelTab.review),
    ),
    AppCommand(
      id: 'view.open_plan',
      title: l10n.cmdOpenPlan,
      category: l10n.cmdCatView,
      searchAliases: 'open plan tab trajectory',
      shortcut: DefaultShortcuts.openPlan,
      execute: () => onOpenContextTab(ContextPanelTab.plan),
    ),
    AppCommand(
      id: 'view.open_turn_graph',
      title: l10n.turnGraphOpenTooltip,
      category: l10n.cmdCatView,
      searchAliases: 'open turn graph branch broadcast fork reset',
      shortcut: DefaultShortcuts.openTurnGraph,
      execute: onOpenTurnGraph,
    ),
    AppCommand(
      id: 'view.open_changes',
      title: l10n.cmdOpenChanges,
      category: l10n.cmdCatView,
      searchAliases: 'open changes tab files',
      shortcut: DefaultShortcuts.openChanges,
      execute: () => onOpenContextTab(ContextPanelTab.changes),
    ),
    AppCommand(
      id: 'view.open_usage',
      title: l10n.cmdOpenUsage,
      category: l10n.cmdCatView,
      searchAliases: 'open usage quota limits',
      shortcut: DefaultShortcuts.openUsage,
      execute: () => onOpenContextTab(ContextPanelTab.usage),
    ),
    if (browserService != null)
      AppCommand(
        id: 'view.open_browser',
        title: l10n.cmdOpenBrowser,
        category: l10n.cmdCatView,
        searchAliases: 'open browser web webview docked pane',
        execute: () => onOpenContextTab(ContextPanelTab.browser),
      ),
    AppCommand(
      id: 'view.open_log',
      title: l10n.cmdOpenLog,
      category: l10n.cmdCatView,
      searchAliases: 'open acp log diagnostics stderr',
      shortcut: DefaultShortcuts.openLog,
      isEnabled: () =>
          settingsServiceProvider().settings.developerDiagnosticsEnabled,
      execute: () => onOpenContextTab(ContextPanelTab.log),
    ),
    AppCommand(
      id: 'agent.approve_permission',
      title: l10n.cmdApproveOnce,
      category: l10n.cmdCatAgent,
      searchAliases: 'approve permission allow once',
      shortcut: DefaultShortcuts.approvePermission,
      rebindable: false,
      isEnabled: () =>
          sessionManagerProvider().activeSession?.state.pendingPermission !=
          null,
      execute: onApprovePendingPermission,
    ),
    AppCommand(
      id: 'agent.approve_permission_always',
      title: l10n.cmdApproveAlways,
      category: l10n.cmdCatAgent,
      searchAliases: 'approve permission always workspace',
      shortcut: DefaultShortcuts.approvePermissionAlways,
      rebindable: false,
      isEnabled: () =>
          sessionManagerProvider().activeSession?.state.pendingPermission !=
          null,
      execute: onApprovePendingPermissionAlways,
    ),
    AppCommand(
      id: 'agent.reject_permission',
      title: l10n.cmdRejectPermission,
      category: l10n.cmdCatAgent,
      searchAliases: 'reject deny permission',
      shortcut: DefaultShortcuts.rejectPermission,
      rebindable: false,
      isEnabled: () =>
          sessionManagerProvider().activeSession?.state.pendingPermission !=
          null,
      execute: onRejectPendingPermission,
    ),
    AppCommand(
      id: 'agent.add_custom',
      title: l10n.cmdAddCustomAgent,
      category: l10n.cmdCatAgent,
      searchAliases: 'add custom acp agent provider',
      opensModal: true,
      execute: () => unawaited(onOpenAddCustomAgent()),
    ),
    AppCommand(
      id: 'agent.recheck',
      title: l10n.cmdRecheckAgents,
      category: l10n.cmdCatAgent,
      searchAliases: 'detect refresh local agents',
      execute: () => agentRegistryProvider().detectAll(),
    ),
    AppCommand(
      id: 'agent.stop',
      title: l10n.cmdStopAgent,
      category: l10n.cmdCatAgent,
      searchAliases: 'stop cancel active turn',
      shortcut: DefaultShortcuts.stopAgent,
      isEnabled: () =>
          sessionManagerProvider().activeSession?.state.isBusy ?? false,
      execute: onStopActiveTurn,
    ),
    AppCommand(
      id: 'appearance.toggle_glow',
      title: l10n.cmdToggleGlow,
      category: l10n.cmdCatAppearance,
      searchAliases: 'toggle glow layer bloom',
      execute: () => settingsServiceProvider().setGlowEffectsEnabled(
        !settingsServiceProvider().settings.glowEffectsEnabled,
      ),
    ),
    AppCommand(
      id: 'composer.focus',
      title: l10n.cmdFocusComposer,
      category: l10n.cmdCatSession,
      searchAliases: 'focus composer input prompt',
      shortcut: DefaultShortcuts.focusComposer,
      execute: onFocusComposer,
    ),
    AppCommand(
      id: 'workspace.open',
      title: l10n.cmdOpenWorkspace,
      category: l10n.cmdCatWorkspace,
      searchAliases: 'open workspace folder directory',
      opensModal: true,
      execute: onPickWorkspaceFolder,
    ),
    AppCommand(
      id: 'app.quick_prompt',
      title: l10n.cmdToggleQuickPrompt,
      category: l10n.cmdCatApp,
      searchAliases: 'quick prompt floating window mini spotlight',
      execute: onToggleQuickPromptMode,
    ),
    if (petRuntimeService != null) ...[
      AppCommand(
        id: 'pet.toggle',
        title: 'Toggle 3D Desktop Pet',
        category: l10n.cmdCatApp,
        searchAliases: 'pet desktop companion godot fox toggle',
        execute: () => unawaited(petRuntimeServiceProvider()!.toggle()),
      ),
      AppCommand(
        id: 'pet.settings',
        title: l10n.settingsTabDesktopPet,
        category: l10n.cmdCatApp,
        searchAliases: 'pet desktop companion settings pack hud sleep godot',
        opensModal: true,
        execute: () => onOpenSettings(initialTab: SettingsTab.desktopPet),
      ),
    ],
    AppCommand(
      id: 'app.settings',
      title: l10n.cmdOpenSettings,
      category: l10n.cmdCatApp,
      searchAliases: 'open settings preferences',
      opensModal: true,
      shortcut: DefaultShortcuts.openSettings,
      execute: () => onOpenSettings(),
    ),
    AppCommand(
      id: 'app.settings_shortcuts',
      title: l10n.cmdOpenShortcutsSettings,
      category: l10n.cmdCatApp,
      searchAliases: 'shortcuts keybindings hotkey rebind',
      opensModal: true,
      execute: () => onOpenSettings(initialTab: SettingsTab.shortcuts),
    ),
    AppCommand(
      id: 'app.settings_agents',
      title: l10n.cmdManageAgents,
      category: l10n.cmdCatApp,
      searchAliases: 'manage acp agents providers',
      opensModal: true,
      execute: () => onOpenSettings(initialTab: SettingsTab.agents),
    ),
    AppCommand(
      id: 'app.settings_usage',
      title: l10n.cmdOpenUsageSettings,
      category: l10n.cmdCatApp,
      searchAliases: 'account usage limits quota',
      opensModal: true,
      execute: () => onOpenSettings(initialTab: SettingsTab.usage),
    ),
    AppCommand(
      id: 'settings.skills',
      title: l10n.cmdOpenSkillsSettings,
      category: l10n.cmdCatSkills,
      searchAliases: 'skills hub manage cross provider',
      opensModal: true,
      execute: () => onOpenSettings(initialTab: SettingsTab.skills),
    ),
    AppCommand(
      id: 'theme.system',
      title: l10n.cmdThemeSystem,
      category: l10n.cmdCatAppearance,
      searchAliases: 'theme follow system',
      execute: () =>
          settingsServiceProvider().setThemePreference(ThemePreference.system),
    ),
    AppCommand(
      id: 'theme.dark',
      title: l10n.cmdThemeDark,
      category: l10n.cmdCatAppearance,
      searchAliases: 'theme dark deep field',
      execute: () =>
          settingsServiceProvider().setThemePreference(ThemePreference.dark),
    ),
    AppCommand(
      id: 'settings.web_chips',
      title: l10n.cmdOpenWebChipsSettings,
      category: l10n.cmdCatPlugins,
      opensModal: true,
      execute: () => onOpenSettings(initialTab: SettingsTab.webChips),
    ),
    if (browserService != null) ...[
      AppCommand(
        id: 'settings.browser',
        title: l10n.cmdOpenBrowserSettings,
        category: l10n.cmdCatPlugins,
        opensModal: true,
        execute: () => onOpenSettings(initialTab: SettingsTab.browser),
      ),
      AppCommand(
        id: 'browser.open',
        title: l10n.cmdOpenBuiltInBrowser,
        category: l10n.cmdCatPlugins,
        execute: () => unawaited(
          browserServiceProvider()!.openUrl(
            'https://github.com',
            brightness: brightnessProvider(),
          ),
        ),
      ),
    ],
    if (computerUseService != null) ...[
      AppCommand(
        id: 'settings.computer_use',
        title: l10n.cmdOpenComputerUseSettings,
        category: l10n.cmdCatPlugins,
        opensModal: true,
        execute: () => onOpenSettings(initialTab: SettingsTab.computerUse),
      ),
      AppCommand(
        id: 'computer_use.emergency_stop',
        title: l10n.cmdComputerUseEmergencyStop,
        category: l10n.cmdCatSafety,
        execute: () => computerUseServiceProvider()!.emergencyStop(),
      ),
    ],
    AppCommand(
      id: 'queue.resume',
      title: l10n.cmdResumePromptQueue,
      category: l10n.cmdCatSession,
      isEnabled: () {
        final s = activeOrMirrorSessionProvider()?.state;
        return s != null && s.hasQueuedPrompts && s.isQueuePaused;
      },
      execute: () {
        final active = activeOrMirrorSessionProvider();
        if (active != null) {
          unawaited(
            active.resumeQueue(skillsRegistry: skillsRegistryProvider()),
          );
        }
      },
    ),
    AppCommand(
      id: 'queue.clear',
      title: l10n.cmdClearPromptQueue,
      category: l10n.cmdCatSession,
      isEnabled: () =>
          activeOrMirrorSessionProvider()?.state.hasQueuedPrompts ?? false,
      execute: () => activeOrMirrorSessionProvider()?.clearQueuedPrompts(),
    ),
    AppCommand(
      id: 'theme.light',
      title: l10n.cmdThemeLight,
      category: l10n.cmdCatAppearance,
      searchAliases: 'theme light flight manual',
      execute: () =>
          settingsServiceProvider().setThemePreference(ThemePreference.light),
    ),
    AppCommand(
      id: 'language.system',
      title: l10n.cmdLanguageSystem,
      category: l10n.cmdCatAppearance,
      searchAliases: 'language locale system',
      execute: () => settingsServiceProvider().setLocalePreference(
        LocalePreference.system,
      ),
    ),
    AppCommand(
      id: 'language.en',
      title: l10n.cmdLanguageEnglish,
      category: l10n.cmdCatAppearance,
      searchAliases: 'language english en',
      execute: () =>
          settingsServiceProvider().setLocalePreference(LocalePreference.en),
    ),
    AppCommand(
      id: 'language.zh_hans',
      title: l10n.cmdLanguageZhHans,
      category: l10n.cmdCatAppearance,
      searchAliases: 'language chinese zh-hans 简体中文 中文',
      execute: () => settingsServiceProvider().setLocalePreference(
        LocalePreference.zhHans,
      ),
    ),
  ]);
}

/// Builds the [CallbackShortcuts] map from all rebindable commands in
/// [commandRegistry], preserving the secondary `Ctrl+\` / `⌘\` sidebar toggle
/// alias when not overridden by a custom shortcut.
///
/// Origin: ADR 0010 (Wave 2d) — extracted from `AppShell._buildShortcuts`.
Map<ShortcutActivator, VoidCallback> buildShellShortcuts(
  CommandRegistry commandRegistry, {
  required VoidCallback onToggleSidebar,
}) {
  final isMac = Platform.isMacOS;
  final bindings = <ShortcutActivator, VoidCallback>{};
  final claimedSignatures = <String>{};

  for (final command in commandRegistry.commands) {
    if (!command.rebindable) continue;
    final effective = commandRegistry.effectiveShortcutFor(command);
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
        )] =
        onToggleSidebar;
  }

  return bindings;
}
