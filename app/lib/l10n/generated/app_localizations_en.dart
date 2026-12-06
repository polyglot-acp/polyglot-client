// ignore: unused_import
import 'package:intl/intl.dart' as intl;

import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for English (`en`).
class AppLocalizationsEn extends AppLocalizations {
  AppLocalizationsEn([String locale = 'en']) : super(locale);

  @override
  String get appTitle => 'Polyglot';

  @override
  String get commonCancel => 'Cancel';

  @override
  String get commonClose => 'Close';

  @override
  String get commonSave => 'Save';

  @override
  String get commonReset => 'Reset';

  @override
  String get commonDelete => 'Delete';

  @override
  String get commonClear => 'Clear';

  @override
  String get commonRefresh => 'Refresh';

  @override
  String get commonRefreshAll => 'Refresh all';

  @override
  String get commonChecking => 'Checking…';

  @override
  String get commonDone => 'Done';

  @override
  String get commonApply => 'Apply';

  @override
  String get commonOn => 'On';

  @override
  String get commonOff => 'Off';

  @override
  String get commonDefault => 'Default';

  @override
  String get commonCustom => 'Custom';

  @override
  String get commonSystem => 'System';

  @override
  String get commonBrowse => 'Browse…';

  @override
  String get commonOpen => 'Open';

  @override
  String get commonCopy => 'Copy';

  @override
  String get commonCopied => 'Copied';

  @override
  String get commonSubmit => 'Submit';

  @override
  String get commonDecline => 'Decline';

  @override
  String get commonNext => 'Next';

  @override
  String get commonSend => 'Send';

  @override
  String get commonStop => 'Stop';

  @override
  String toggleSidebarTooltip(String shortcut) {
    return 'Toggle sidebar ($shortcut)';
  }

  @override
  String toggleContextPanelTooltip(String shortcut) {
    return 'Toggle context panel ($shortcut)';
  }

  @override
  String commandPaletteTooltip(String shortcut) {
    return 'Command palette ($shortcut)';
  }

  @override
  String quickPromptButtonTooltip(String shortcut) {
    return 'Quick-Prompt floating window ($shortcut)';
  }

  @override
  String get reviewWithButton => 'Review with…';

  @override
  String get reviewWithTooltip =>
      'Fork & review this thread with another model';

  @override
  String planProgressTooltip(int completed, int total) {
    return 'Plan: $completed of $total completed — click to open Plan';
  }

  @override
  String planPillLabel(int completed, int total) {
    return 'plan $completed/$total';
  }

  @override
  String get newSession => 'New session';

  @override
  String get heroTitlePrefix => 'What shall we ';

  @override
  String get heroTitleAccent => 'chart';

  @override
  String get heroTitleSuffix => ' today?';

  @override
  String get manageAgentsLink => 'Manage agents →';

  @override
  String modelsCount(int count) {
    return '$count models';
  }

  @override
  String get sidebarNewThread => 'New thread';

  @override
  String get sidebarNoSessions => 'No sessions yet.';

  @override
  String get sidebarPinned => 'PINNED';

  @override
  String get sidebarToday => 'TODAY';

  @override
  String get sidebarEarlier => 'EARLIER';

  @override
  String get sidebarSettings => 'Settings';

  @override
  String get sidebarPinThread => 'Pin thread';

  @override
  String get sidebarUnpinThread => 'Unpin thread';

  @override
  String get sidebarCloseThread => 'Close thread';

  @override
  String get sidebarGeneralThread => 'General';

  @override
  String get dragResizeSidebarTooltip =>
      'Drag to resize sidebar (double-click to reset)';

  @override
  String get dragResizePanelTooltip =>
      'Drag to resize panel (double-click to reset)';

  @override
  String get tabReview => 'Review';

  @override
  String get tabPlan => 'Plan';

  @override
  String get tabChanges => 'Changes';

  @override
  String get tabUsage => 'Usage';

  @override
  String get tabLog => 'Log';

  @override
  String get planEmptyTitle => 'No active plan.';

  @override
  String get planEmptySubtitle =>
      'When the agent publishes step-by-step plan updates, progress will track here.';

  @override
  String get planMissionTrajectory => 'MISSION TRAJECTORY';

  @override
  String get planMissionComplete => 'MISSION COMPLETE';

  @override
  String get planActiveBurn => 'ACTIVE BURN';

  @override
  String get planStandby => 'STANDBY';

  @override
  String get changesEmptyTitle => 'No files changed yet.';

  @override
  String get changesEmptySubtitle =>
      'Files edited or created during this session will be listed here.';

  @override
  String get changesDeletedBadge => 'Deleted';

  @override
  String get logEmptySubtitle =>
      'Protocol traffic and agent stderr will stream here once connected.';

  @override
  String get logFilterAll => 'All';

  @override
  String get logCopyDiagnostics => 'Copy redacted diagnostics';

  @override
  String get logCopiedDiagnostics => 'Copied redacted diagnostics';

  @override
  String get logClearLogs => 'Clear logs';

  @override
  String get composerPlaceholderHero =>
      'Ask anything, / for commands, @ for files…';

  @override
  String composerPlaceholderActive(String agentName) {
    return 'Reply to $agentName…';
  }

  @override
  String get composerAttachTooltip => 'Attach image or workspace file (@)';

  @override
  String get composerAttachImage => 'Attach image…';

  @override
  String get composerAttachFile => 'Attach file…';

  @override
  String get composerAttachFolder => 'Attach folder…';

  @override
  String get composerWriteTab => 'Write';

  @override
  String get composerSplitTab => 'Split';

  @override
  String get composerPreviewTab => 'Preview';

  @override
  String composerFocusModeTooltip(String shortcut) {
    return 'Open focused composer ($shortcut)';
  }

  @override
  String get composerDropOverlayTitle => 'Drop files or images to attach';

  @override
  String get composerDropOverlaySubtitle =>
      'Images, code files, and folders are added straight to your prompt';

  @override
  String get composerPastedImageName => 'Clipboard image';

  @override
  String get composerNoFolder => 'No folder';

  @override
  String get composerOpenFolder => 'Open folder…';

  @override
  String get composerRecentWorkspaces => 'RECENT WORKSPACES';

  @override
  String get approvalNeededTitle => 'Approval needed';

  @override
  String get approvalFullDiff => 'Full diff';

  @override
  String get approvalCancelEsc => 'Cancel (Esc)';

  @override
  String get approvalNotificationTitle => 'Polyglot — Approval needed';

  @override
  String get approvalNotificationFallback =>
      'Agent requires permission to continue';

  @override
  String get questionTitle => 'Question';

  @override
  String questionStepTitle(int current, int total) {
    return 'Question $current of $total';
  }

  @override
  String get questionActionRequired => 'Action required';

  @override
  String get questionOtherHint => 'Other — type your own answer…';

  @override
  String get paletteSearchHint => 'Search commands, sessions, or messages…';

  @override
  String get paletteNoMatchingCommands => 'No matching commands or sessions.';

  @override
  String get paletteSessionsSection => 'SESSIONS & MESSAGES';

  @override
  String get cmdFindInThread => 'Find in current thread';

  @override
  String get cmdExportMarkdown => 'Export transcript as Markdown…';

  @override
  String get cmdCopyMarkdown => 'Copy transcript as Markdown';

  @override
  String get cmdCopyDiagnostics => 'Copy redacted diagnostics';

  @override
  String get transcriptFindPlaceholder => 'Find in thread…';

  @override
  String get transcriptNoMatches => 'No matches';

  @override
  String get cmdCatSession => 'Session';

  @override
  String get cmdCatView => 'View';

  @override
  String get cmdCatAgent => 'Agent';

  @override
  String get cmdCatAppearance => 'Appearance';

  @override
  String get cmdCatWorkspace => 'Workspace';

  @override
  String get cmdCatSkills => 'Skills';

  @override
  String get cmdCatApp => 'App';

  @override
  String get cmdToggleCommandPalette => 'Toggle command palette';

  @override
  String get cmdNewSession => 'New session';

  @override
  String get cmdForkReview => 'Review with another agent…';

  @override
  String get cmdToggleSidebar => 'Toggle sidebar';

  @override
  String get cmdToggleContextPanel => 'Toggle context panel';

  @override
  String get cmdOpenReview => 'Open Review & Preview';

  @override
  String get cmdOpenPlan => 'Open Plan tab';

  @override
  String get cmdOpenChanges => 'Open Changes tab';

  @override
  String get cmdOpenUsage => 'Open Usage tab';

  @override
  String get cmdOpenLog => 'Open ACP Log tab';

  @override
  String get cmdApproveOnce => 'Approve pending action (once)';

  @override
  String get cmdApproveAlways => 'Approve pending action in workspace / always';

  @override
  String get cmdRejectPermission => 'Reject pending action';

  @override
  String get cmdAddCustomAgent => 'Add custom ACP agent…';

  @override
  String get cmdRecheckAgents => 'Re-detect local agents';

  @override
  String get cmdStopAgent => 'Stop active turn';

  @override
  String get cmdToggleGlow => 'Toggle Glow Layer (Optional)';

  @override
  String get cmdFocusComposer => 'Focus composer';

  @override
  String get cmdOpenWorkspace => 'Open workspace folder…';

  @override
  String get cmdOpenSettings => 'Open Settings…';

  @override
  String get cmdManageAgents => 'Manage ACP agents…';

  @override
  String get cmdOpenUsageSettings => 'Open Account Usage & Limits…';

  @override
  String get cmdOpenSkillsSettings =>
      'Skills Hub: Manage cross-provider skills';

  @override
  String get cmdOpenShortcutsSettings => 'Customize keyboard shortcuts…';

  @override
  String get cmdToggleQuickPrompt => 'Toggle Quick-Prompt floating window';

  @override
  String get cmdThemeSystem => 'Theme: Follow system';

  @override
  String get cmdThemeDark => 'Theme: Dark (\"Deep Field\")';

  @override
  String get cmdThemeLight => 'Theme: Light (\"Flight Manual\")';

  @override
  String get cmdLanguageSystem => 'Language: Follow system';

  @override
  String get cmdLanguageEnglish => 'Language: English';

  @override
  String get cmdLanguageZhHans => 'Language: 简体中文';

  @override
  String get settingsTitle => 'Settings';

  @override
  String get settingsTabAppearance => 'Appearance';

  @override
  String get settingsTabAgents => 'Agents';

  @override
  String get settingsTabSkills => 'Skills';

  @override
  String get settingsTabShortcuts => 'Shortcuts';

  @override
  String get settingsTabUsage => 'Usage';

  @override
  String get settingsTabWorkspace => 'Workspace';

  @override
  String get settingsThemeAccentHeading => 'Theme & Aerospace Accent';

  @override
  String get settingsThemeSystem => 'System';

  @override
  String get settingsThemeLight => 'Light';

  @override
  String get settingsThemeDark => 'Dark';

  @override
  String get settingsLanguageHeading => 'Display language';

  @override
  String get settingsLanguageSubtitle =>
      'Switch interface copy between English and Simplified Chinese';

  @override
  String get settingsLanguageSystem => 'System';

  @override
  String get settingsLanguageEnglish => 'English';

  @override
  String get settingsLanguageZhHans => '简体中文';

  @override
  String get settingsGlowTitle => 'Optional glow layer';

  @override
  String get settingsGlowSubtitle => 'Subtle bloom on active telemetry icons';

  @override
  String get settingsFileIconsTitle => 'File icon pack';

  @override
  String get settingsFileIconsSubtitle =>
      'Bundled SVGs for @mentions, diffs, and changes';

  @override
  String get settingsAcpProvidersHeading => 'ACP PROVIDERS';

  @override
  String get settingsDeveloperDiagnosticsTitle => 'Developer diagnostics';

  @override
  String get settingsDeveloperDiagnosticsSubtitle =>
      'Show ACP event log tab, raw protocol frames, and storage metrics';

  @override
  String get settingsSubscriptionLimitsHeading => 'SUBSCRIPTION LIMITS';

  @override
  String get settingsSubscriptionLimitsSubtitle =>
      'Rolling 5-hour and weekly limits across connected providers, refreshed on demand.';

  @override
  String get settingsDefaultWorkspaceLabel => 'Default workspace';

  @override
  String get settingsDefaultWorkspaceHint => 'Choose a default project folder…';

  @override
  String get settingsDefaultWorkspaceFooter =>
      'Selected automatically when starting a new session';

  @override
  String get settingsFilePreviewsHeading => 'FILE PREVIEWS & EXTERNAL EDITOR';

  @override
  String get settingsOpenFileLinksTitle => 'Open clickable file:// links in';

  @override
  String get settingsOpenFileLinksSubtitle =>
      'Code, Markdown, and SVG open side-by-side; images open in Lightbox';

  @override
  String get settingsBuiltInPreview => 'Built-in Preview';

  @override
  String get settingsExternalEditor => 'External Editor';

  @override
  String get settingsDefaultMarkdownViewTitle => 'Default Markdown view';

  @override
  String get settingsDefaultMarkdownViewSubtitle =>
      'Switch between Markdown, Code & Diff, or Image plugins anytime in Preview';

  @override
  String get settingsRendered => 'Rendered';

  @override
  String get settingsCodeAndDiff => 'Code & Diff';

  @override
  String get settingsExecutableOverridesHeading => 'EXECUTABLE OVERRIDES';

  @override
  String get shortcutsSearchHint => 'Filter shortcuts by action or key…';

  @override
  String get shortcutsResetAll => 'Reset all';

  @override
  String get shortcutsResetOne => 'Reset to default';

  @override
  String get shortcutsRecordPrompt => 'Press keys…';

  @override
  String get shortcutsClickToRecord => 'Click to record shortcut';

  @override
  String get shortcutsNotBound => 'Unbound';

  @override
  String shortcutsConflictWarning(String commandTitle) {
    return 'Already assigned to \"$commandTitle\".';
  }

  @override
  String get shortcutsConflictReassign => 'Reassign';

  @override
  String get shortcutsInAppHeading => 'IN-APP SHORTCUTS';

  @override
  String get shortcutsGlobalHeading => 'QUICK-PROMPT GLOBAL HOTKEY';

  @override
  String get shortcutsQuickPromptEnableTitle => 'Quick-Prompt floating window';

  @override
  String get shortcutsQuickPromptEnableSubtitle =>
      'Summon a compact always-on-top composer from anywhere on your desktop';

  @override
  String get shortcutsQuickPromptHotkeyLabel => 'Global trigger hotkey';

  @override
  String get shortcutsQuickPromptTargetLabel => 'Default target thread';

  @override
  String get shortcutsQuickPromptTargetRecent => 'Recent session';

  @override
  String get shortcutsQuickPromptTargetGeneral => 'New General';

  @override
  String get shortcutsQuickPromptStatusActive => 'Active';

  @override
  String get shortcutsQuickPromptStatusDisabled => 'Disabled';

  @override
  String get shortcutsQuickPromptStatusUnsupported => 'Unavailable';

  @override
  String get shortcutsQuickPromptStatusConflict =>
      'Registration failed — may be in use by another app';

  @override
  String get shortcutsQuickPromptTestOpen => 'Open now';

  @override
  String get shortcutsCustomizedBadge => 'Custom';

  @override
  String get shortcutsNoResults => 'No matching shortcuts.';

  @override
  String get shortcutsRecorderHint => 'Include Ctrl/⌘/Alt · Esc cancels';

  @override
  String get quickPromptTitle => 'Quick-Prompt';

  @override
  String get quickPromptPlaceholder => 'Ask anything, or paste a screenshot…';

  @override
  String get quickPromptTargetRecent => 'Recent thread';

  @override
  String get quickPromptTargetNewGeneral => 'New General';

  @override
  String get quickPromptExpandMain => 'Expand to main window';

  @override
  String get quickPromptDismissTooltip => 'Dismiss Quick-Prompt (Esc)';

  @override
  String get quickPromptApprovalNotice => 'Approval needed — expand to review';

  @override
  String get quickPromptQuestionNotice =>
      'Agent asked a question — expand to answer';

  @override
  String quickPromptFooterHint(String expandShortcut) {
    return 'Enter send · Shift+Enter newline · $expandShortcut expand · Esc close';
  }

  @override
  String get quickPromptThinking => 'Thinking…';

  @override
  String get quickPromptWorking => 'Working…';

  @override
  String get quickPromptNoActiveSession => 'Starts a new General thread';

  @override
  String get quickPromptSwitchTargetTooltip =>
      'Choose recent session or start a new General thread';

  @override
  String usagePercentLeft(int percent) {
    return '$percent% left';
  }
}
