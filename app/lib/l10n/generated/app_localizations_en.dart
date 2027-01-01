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
  String get tabSubagents => 'Subagents';

  @override
  String get subagentsEmptyTitle => 'No subagents in this session';

  @override
  String get subagentsEmptySubtitle =>
      'Background subagent activity spawned by the provider appears here isolated from the main transcript.';

  @override
  String get subagentsReadOnlyNotice =>
      'Read-only trace · managed by parent agent';

  @override
  String subagentsStepCount(int count) {
    return '$count steps';
  }

  @override
  String get subagentStatusRunning => 'Running';

  @override
  String get subagentStatusIdle => 'Idle';

  @override
  String get subagentStatusCompleted => 'Completed';

  @override
  String get subagentStatusFailed => 'Failed';

  @override
  String get subagentStatusCancelled => 'Cancelled';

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
  String get cmdThemeDark => 'Theme: Dark';

  @override
  String get cmdThemeLight => 'Theme: Light';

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
  String get settingsThemeAccentHeading => 'Theme & Accent Color';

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
  String get settingsAtmosphereTitle => 'Dynamic backdrop';

  @override
  String get settingsAtmosphereSubtitle =>
      'Ambient visual layer behind the empty-state home canvas';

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

  @override
  String get commonAdd => 'Add';

  @override
  String get commonEdit => 'Edit';

  @override
  String get commonConfigure => 'Configure';

  @override
  String get commonPause => 'Pause';

  @override
  String get commonDiscard => 'Discard';

  @override
  String get commonSignIn => 'Sign in';

  @override
  String get commonSignOut => 'Sign out';

  @override
  String get commonSigningOut => 'Signing out…';

  @override
  String get commonWaiting => 'Waiting…';

  @override
  String get commonTesting => 'Testing…';

  @override
  String get commonScanning => 'Scanning…';

  @override
  String get commonSearching => 'Searching…';

  @override
  String get commonImporting => 'Importing…';

  @override
  String get commonImport => 'Import';

  @override
  String get commonRecheck => 'Re-check';

  @override
  String get commonCheckAgain => 'Check Again';

  @override
  String get commonDisconnect => 'Disconnect';

  @override
  String get commonAskAgent => 'Ask Agent';

  @override
  String get commonRemove => 'Remove';

  @override
  String get commonPin => 'Pin';

  @override
  String get commonUnpin => 'Unpin';

  @override
  String get commonRetry => 'Retry';

  @override
  String get commonReconnect => 'Reconnect';

  @override
  String get commonPreview => 'Preview';

  @override
  String get commonSaveChanges => 'Save changes';

  @override
  String get commonSelectWorkspace => 'Select Workspace';

  @override
  String get commonSelectFolder => 'Select Folder';

  @override
  String get commonSelectExecutable => 'Select Executable';

  @override
  String get commonSelectDefaultWorkspace => 'Select Default Workspace';

  @override
  String get cmdCatPlugins => 'Plugins';

  @override
  String get cmdCatSafety => 'Safety';

  @override
  String get cmdOpenBrowser => 'Open Built-in Browser';

  @override
  String get cmdOpenWebChipsSettings =>
      'Web Chips: Manage website chip plugins & rules';

  @override
  String get cmdOpenBrowserSettings =>
      'Browser: Built-in browser, Edge/Chrome import & CDP auth';

  @override
  String get cmdOpenBuiltInBrowser => 'Open Polyglot Built-in Browser';

  @override
  String get cmdOpenComputerUseSettings =>
      'Computer Use: Guided OS permissions & elevated access wizard';

  @override
  String get cmdComputerUseEmergencyStop =>
      'Computer Use: Trigger Emergency Kill-Switch';

  @override
  String get cmdResumePromptQueue => 'Resume paused prompt queue';

  @override
  String get cmdClearPromptQueue => 'Clear queued prompts';

  @override
  String get tabBrowser => 'Browser';

  @override
  String get contextPanelViewHeading => 'CONTEXT PANEL VIEW';

  @override
  String get contextPanelDismissSwitcher => 'Dismiss panel view switcher';

  @override
  String contextPanelReviewCountOne(int count) {
    return 'Review ($count file)';
  }

  @override
  String contextPanelReviewCountMany(int count) {
    return 'Review ($count files)';
  }

  @override
  String get contextPanelReviewAndPreview => 'Review & Preview';

  @override
  String contextPanelPlanProgress(int completed, int total) {
    return 'Plan ($completed/$total)';
  }

  @override
  String contextPanelChangesCount(int count) {
    return 'Changes ($count files)';
  }

  @override
  String get contextPanelBuiltInBrowser => 'Built-in Browser';

  @override
  String contextPanelUsageBadge(String badge) {
    return 'Usage ($badge)';
  }

  @override
  String get contextPanelUsageTooltip => 'Usage & subscription limits';

  @override
  String get sidebarSearchHint => 'Search sessions…';

  @override
  String sidebarNoSearchMatches(String query) {
    return 'No sessions matching \"$query\".';
  }

  @override
  String sidebarMatchesHeading(int count) {
    return 'MATCHES ($count)';
  }

  @override
  String get sidebarProjectsHeading => 'PROJECTS';

  @override
  String get sidebarAddProjectTooltip => 'Add or create project folder';

  @override
  String get sidebarNoProjectsHint =>
      'No folders yet — click + to add or create one';

  @override
  String sidebarNewInWorkspace(String label) {
    return 'New in $label';
  }

  @override
  String sidebarAllWorktreesCount(int count) {
    return 'All worktrees ($count)…';
  }

  @override
  String get sidebarRefreshWorktrees => 'Refresh worktrees';

  @override
  String get sidebarEditProject => 'Edit project…';

  @override
  String get sidebarRemoveFromProjects => 'Remove from Projects';

  @override
  String sidebarWorktreeCountBadge(int count) {
    return '$count wt';
  }

  @override
  String sidebarNewSessionInFolder(String name) {
    return 'New session in $name';
  }

  @override
  String get sidebarFolderActionsTooltip => 'Folder actions';

  @override
  String get sidebarReferenceInActiveSession => 'Reference in active session';

  @override
  String get sidebarDeleteThread => 'Delete thread';

  @override
  String get sidebarDeleteThreadTitle => 'Delete thread?';

  @override
  String sidebarDeleteThreadBody(String title) {
    return 'Permanently delete \"$title\" and its local transcript history? This cannot be undone.';
  }

  @override
  String get sidebarStatusApproval => 'approval';

  @override
  String get sidebarStatusWorking => 'working';

  @override
  String get sidebarTimeNow => 'now';

  @override
  String sidebarTimeMinutes(int minutes) {
    return '${minutes}m';
  }

  @override
  String sidebarTimeHours(int hours) {
    return '${hours}h';
  }

  @override
  String get sidebarTimeYesterday => 'Yesterday';

  @override
  String sidebarTimeDays(int days) {
    return '${days}d';
  }

  @override
  String get projectFolderEditTitle => 'Edit Project Folder';

  @override
  String get projectFolderAddTitle => 'Add Project Folder';

  @override
  String get projectFolderEditSubtitle =>
      'Update display name or rebind this project to another directory';

  @override
  String get projectFolderAddSubtitle =>
      'Bind an existing workspace or create a new directory on disk';

  @override
  String get projectFolderPathLabel => 'Folder path';

  @override
  String get projectFolderDisplayNameLabel => 'Display name';

  @override
  String get projectFolderDisplayNameOptional => 'Display name (optional)';

  @override
  String get projectFolderDefaultNameHint => 'Defaults to folder name';

  @override
  String get projectFolderCreateIfMissingTitle =>
      'Create folder on disk if missing';

  @override
  String get projectFolderCreateIfMissingSubtitle =>
      'Creates the directory and any missing parents when saved.';

  @override
  String get projectFolderPinTitle => 'Pin to top of Projects';

  @override
  String get projectFolderPinSubtitle =>
      'Keep this folder pinned above other projects in the sidebar.';

  @override
  String get projectFolderRemoveSafeNote =>
      'Removing later never deletes disk files';

  @override
  String get projectFolderBadgeGitRepo => 'GIT REPO';

  @override
  String get projectFolderBadgeExists => 'EXISTS';

  @override
  String get projectFolderBadgeUsedByOther => 'USED BY OTHER PROJECT';

  @override
  String get projectFolderBadgeInProjects => 'IN PROJECTS';

  @override
  String projectFolderBadgeWorktreeOf(String projectName) {
    return 'WORKTREE · $projectName';
  }

  @override
  String get projectFolderBadgeWillCreate => 'WILL CREATE';

  @override
  String get projectFolderBadgeNotFound => 'NOT FOUND';

  @override
  String get projectFolderBadgeNotAFolder => 'NOT A FOLDER';

  @override
  String get projectFolderBadgeUseAbsolute => 'USE ABSOLUTE PATH';

  @override
  String get projectFolderRelocateAndSave => 'Relocate & Save';

  @override
  String get projectFolderCreateAndAdd => 'Create & Add';

  @override
  String get projectFolderLinkWorktree => 'Link Worktree';

  @override
  String get projectFolderUpdateProject => 'Update Project';

  @override
  String get projectFolderAddProject => 'Add Project';

  @override
  String worktreesDialogTitle(String projectName) {
    return '$projectName · Worktrees';
  }

  @override
  String worktreesCountOne(int count) {
    return '$count worktree';
  }

  @override
  String worktreesCountMany(int count) {
    return '$count worktrees';
  }

  @override
  String worktreesCountMatching(int filtered, int total) {
    return '$filtered of $total matching';
  }

  @override
  String worktreesDialogSubtitle(String countLabel) {
    return 'Pick a worktree to start a new session · $countLabel';
  }

  @override
  String get worktreesSearchHint => 'Filter by branch, folder, or path…';

  @override
  String get worktreesEmptyNone => 'No worktrees discovered for this project.';

  @override
  String worktreesEmptyNoMatch(String query) {
    return 'No worktrees match \"$query\".';
  }

  @override
  String get worktreesFooterHint =>
      '↑↓ navigate · Enter new session · Esc close';

  @override
  String get worktreesBadgeMain => 'MAIN';

  @override
  String get worktreesBadgeRoot => 'ROOT';

  @override
  String get worktreesBadgeDetached => 'DETACHED';

  @override
  String get settingsNavGroupGeneral => 'GENERAL';

  @override
  String get settingsNavGroupAgentsTools => 'AGENTS & TOOLS';

  @override
  String get settingsNavGroupIntegrations => 'INTEGRATIONS';

  @override
  String get settingsTabNetwork => 'Network';

  @override
  String get settingsTabNetworkTitle => 'Network & Proxy';

  @override
  String get settingsTabWebChips => 'Web Chips';

  @override
  String get settingsTabBrowser => 'Browser';

  @override
  String get settingsTabComputerUse => 'Computer Use';

  @override
  String get settingsSubtitleAppearance =>
      'Theme, accent color, language, subtle glow effects, and file icons';

  @override
  String get settingsSubtitleAgents =>
      'Built-in ACP providers, custom agent servers, and diagnostics';

  @override
  String get settingsSubtitleSkills =>
      'Centralized cross-provider slash skills and federated discovery';

  @override
  String get settingsSubtitleShortcuts =>
      'Global Quick-Prompt hotkey and customizable in-app keybindings';

  @override
  String get settingsSubtitleWebChips =>
      'Inline progressive-disclosure site cards, icons, and custom URL rules';

  @override
  String get settingsSubtitleBrowser =>
      'Built-in desktop browser logins, Edge/Chrome imports, and CDP reuse';

  @override
  String get settingsSubtitleComputerUse =>
      'Desktop automation tier, safety kill-switch, permissions, and denylist';

  @override
  String get settingsSubtitleUsage =>
      'Live subscription rate-limit windows across connected providers';

  @override
  String get settingsSubtitleWorkspace =>
      'Default workspace path, file previews, prompt queue, and binaries';

  @override
  String get settingsSubtitleNetwork =>
      'SOCKS5 / HTTP proxy for ACP agents, Built-in Browser toggle, and direct bypass allowlist';

  @override
  String settingsSessionDefaultsEyebrow(String agentName) {
    return 'SESSION DEFAULTS · $agentName';
  }

  @override
  String get settingsSessionDefaultsTitle => 'Default Approval & Thinking';

  @override
  String get settingsSessionDefaultsDesc =>
      'Remembered per agent and automatically applied to new chats, Quick-Prompt, and provider switches.';

  @override
  String get settingsDefaultApprovalLabel => 'Default approval level';

  @override
  String get settingsDefaultThinkingLabel => 'Default thinking level';

  @override
  String get settingsAgentDefaultOption => 'Agent default';

  @override
  String get settingsThinkingClampHint =>
      'Models with fewer thinking levels automatically clamp to their closest supported effort.';

  @override
  String get settingsModePlan => 'Plan';

  @override
  String get settingsModeAskBeforeEdits => 'Ask before edits';

  @override
  String get settingsModeAcceptEdits => 'Accept edits';

  @override
  String get settingsModeAuto => 'Auto';

  @override
  String get settingsModeBypassPermissions => 'Bypass permissions';

  @override
  String get settingsThinkingLow => 'Low';

  @override
  String get settingsThinkingMedium => 'Medium';

  @override
  String get settingsThinkingHigh => 'High';

  @override
  String get settingsThinkingExtra => 'Extra';

  @override
  String get settingsPromptQueueHeading => 'PROMPT QUEUE & INSTANT SEND';

  @override
  String get settingsBusyEnterTitle => 'While agent is busy, Enter key';

  @override
  String get settingsBusyEnterSubtitle =>
      'Ctrl/⌘+Enter automatically triggers the alternate action';

  @override
  String get settingsBusyQueuesPrompt => 'Queues prompt';

  @override
  String get settingsBusyInterruptsSends => 'Interrupts & sends';

  @override
  String get settingsPersistQueueTitle =>
      'Persist queued prompts across restarts';

  @override
  String get settingsPersistQueueSubtitle =>
      'Off keeps queues strictly ephemeral in memory; On restores them paused from SQLite';

  @override
  String get settingsQueueEphemeral => 'Ephemeral';

  @override
  String get settingsQueuePersist => 'Persist';

  @override
  String get settingsExternalEditorTitle => 'External editor';

  @override
  String settingsExternalEditorSubtitle(String editorLabel) {
    return 'Used by the \'Open in $editorLabel\' button in Preview, Review, and Changes';
  }

  @override
  String get settingsExternalEditorTooltip => 'Choose external editor preset';

  @override
  String get settingsCommandBadge => 'COMMAND';

  @override
  String get settingsExternalEditorOsDefault =>
      'Uses operating system default app';

  @override
  String get settingsExternalEditorPresetsHint =>
      'Presets: VS Code · Cursor · Zed · System';

  @override
  String get settingsImageThumbnailsTitle =>
      'Image attachment thumbnails & lightbox';

  @override
  String get settingsImageThumbnailsSubtitle =>
      'Show compact thumbnails in composer/transcript and open images in centered lightbox';

  @override
  String settingsExecLabel(String agentName, String command) {
    return '$agentName executable ($command)';
  }

  @override
  String settingsExecAutoDetectHint(String command) {
    return 'Auto-detect $command on PATH';
  }

  @override
  String get settingsExecLeaveBlank => 'Leave blank to auto-detect';

  @override
  String get settingsExecAccount => 'Account…';

  @override
  String get settingsAgentNotFound => 'Not found on PATH';

  @override
  String get settingsAgentSignInRequired => 'Sign-in required';

  @override
  String get settingsAgentDefaultBadge => 'DEFAULT';

  @override
  String get settingsAgentSetDefault => 'Set default';

  @override
  String get settingsAgentRemoveCustomTooltip => 'Remove custom agent';

  @override
  String settingsDiagnosticsStorageSummary(
    String size,
    int sessions,
    int agents,
    int models,
  ) {
    return 'polyglot.db ($size) · $sessions sessions · $agents agents · $models cached models';
  }

  @override
  String get settingsDiagnosticsInMemory => 'in-memory';

  @override
  String get settingsDiagnosticsOpenLogsFolder => 'Open logs folder';

  @override
  String get settingsDiagnosticsCopied => 'Copied diagnostics';

  @override
  String get settingsDiagnosticsCopy => 'Copy diagnostics';

  @override
  String get networkProxyEyebrow => 'PROXY';

  @override
  String get networkProxyTitle => 'Application Proxy';

  @override
  String get networkProxyDesc =>
      'Configure a SOCKS5 or HTTP proxy (identical to launching with HTTPS_PROXY / ALL_PROXY). Applies to ACP agent processes and optionally to the Built-in Browser.';

  @override
  String get networkEnableProxyTitle => 'Enable custom proxy';

  @override
  String get networkEnableProxySubtitle =>
      'Injects HTTP_PROXY, HTTPS_PROXY, and ALL_PROXY into spawned ACP agents';

  @override
  String get networkProxyHint =>
      'socks5h://127.0.0.1:17890 or http://127.0.0.1:7890';

  @override
  String get networkShellEnvDetected => 'Shell env detected:';

  @override
  String networkUseShellProxy(String url) {
    return 'Use $url';
  }

  @override
  String get networkBrowserEyebrow => 'BUILT-IN BROWSER';

  @override
  String get networkBrowserTitle => 'Browser Proxy & Direct Allowlist';

  @override
  String get networkBrowserDesc =>
      'Choose whether Polyglot\'s side-panel browser uses the proxy above, and list intranet hosts or domains that should always bypass the proxy.';

  @override
  String get networkApplyBrowserProxyTitle => 'Apply proxy to Built-in Browser';

  @override
  String networkApplyBrowserProxyUsingUrl(String url) {
    return 'Chromium launches with --proxy-server=$url';
  }

  @override
  String get networkApplyBrowserProxyWhenEnabled =>
      'Uses the proxy URL above when enabled';

  @override
  String get networkApplyBrowserProxyDirect =>
      'Built-in Browser connects directly (--no-proxy-server)';

  @override
  String get networkBypassTitle =>
      'Direct / No-Proxy Allowlist (Built-in Browser)';

  @override
  String get networkBypassDesc =>
      'Hosts, IPs, or wildcards that bypass the proxy (e.g. 192.0.2.10, *.internal.example). Loopback (localhost, 127.0.0.1, ::1) is always bypassed automatically.';

  @override
  String get networkBrowserNeedsRestart =>
      'Built-in Browser is running with previous proxy flags. Restart it to apply your changes now.';

  @override
  String get networkBrowserRunningNote =>
      'Built-in Browser is running. Restart it anytime to reload proxy flags.';

  @override
  String get networkRestartingBrowser => 'Restarting…';

  @override
  String get networkRestartBrowser => 'Restart Browser';

  @override
  String get networkNoticeCleared =>
      'Cleared custom proxy URL. Polyglot will inherit your shell environment.';

  @override
  String networkNoticeSaved(String url) {
    return 'Saved proxy $url. New ACP agent sessions use it automatically.';
  }

  @override
  String get networkNoticeEnabledEmpty =>
      'Custom proxy enabled — enter a proxy URL below (e.g. socks5h://127.0.0.1:17890).';

  @override
  String networkNoticeEnabled(String url) {
    return 'Custom proxy enabled ($url).';
  }

  @override
  String get networkNoticeDisabled =>
      'Custom proxy disabled. Polyglot will inherit your shell environment.';

  @override
  String get networkNoticeBrowserProxyOn =>
      'Built-in Browser will route traffic through the proxy (except bypass allowlist entries).';

  @override
  String get networkNoticeBrowserProxyOff =>
      'Built-in Browser will connect directly (--no-proxy-server), bypassing app and shell proxies.';

  @override
  String networkNoticeBypassAdded(String domains) {
    return 'Added $domains to the Built-in Browser direct bypass allowlist.';
  }

  @override
  String get networkNoticeBrowserRestarted =>
      'Restarted Built-in Browser with the updated proxy configuration.';

  @override
  String get networkNoticeBrowserRestartFailed =>
      'Could not restart Built-in Browser.';

  @override
  String get networkProxyModeTitle => 'Proxy routing mode';

  @override
  String get networkProxyModeInherit => 'System / Shell';

  @override
  String get networkProxyModeCustom => 'Custom Proxy';

  @override
  String get networkProxyModeDirect => 'Force Direct';

  @override
  String get networkProxyModeInheritDesc =>
      'Inherit HTTP_PROXY / HTTPS_PROXY / ALL_PROXY from your shell and OS environment.';

  @override
  String get networkProxyModeCustomDesc =>
      'Override HTTP_PROXY, HTTPS_PROXY, and ALL_PROXY for spawned ACP agents, Relay Hub HTTP/WS, and optionally the Built-in Browser.';

  @override
  String get networkProxyModeDirectDesc =>
      'Actively strip proxy environment variables from spawned ACP agents, Relay Hub, and the Built-in Browser so they connect directly.';

  @override
  String get networkNoticeDirect =>
      'Forced direct mode enabled. Spawned ACP agents, Relay Hub, and the Built-in Browser will ignore shell proxy variables.';

  @override
  String get networkTestProxy => 'Test';

  @override
  String get networkTestingProxy => 'Testing…';

  @override
  String networkProxyReachable(String url, int ms) {
    return 'Proxy $url is reachable ($ms ms).';
  }

  @override
  String networkProxyUnreachable(String url, String reason) {
    return 'Custom proxy $url failed check: $reason';
  }

  @override
  String get networkProxyExternalBrowserNote =>
      'External desktop browsers launched during OAuth sign-in follow your OS system proxy. If sign-in fails exchanging the callback code, verify the custom proxy above matches your working proxy or switch to System / Shell or Force Direct.';

  @override
  String get networkApplyBrowserProxyForcedDirect =>
      'Application proxy mode is set to Force Direct — Built-in Browser connects directly (--no-proxy-server).';

  @override
  String get browserSettingsEyebrow => 'BUILT-IN BROWSER';

  @override
  String get browserSettingsTitle => 'Polyglot Desktop Browser';

  @override
  String get browserSettingsDescOn =>
      'Browse and sign in right inside Polyglot\'s side panel. Your logins automatically unlock private link previews and AI web tasks.';

  @override
  String get browserSettingsDescOff =>
      'Side-panel browser is turned off. Turn this on to browse inside Polyglot and unlock private link previews.';

  @override
  String get browserOpenLinksTitle => 'Open web links inside Polyglot';

  @override
  String get browserOpenLinksSubtitleOn =>
      'Clicking a web link or preview chip opens it inside Polyglot\'s side panel.';

  @override
  String get browserOpenLinksSubtitleOff =>
      'Clicking a web link or preview chip opens it in your default desktop browser.';

  @override
  String get browserSignInPrivateSites => 'Sign in to private sites';

  @override
  String get browserOpenSideBrowser => 'Open Side Browser';

  @override
  String get browserOpenSideBrowserTooltip =>
      'Opens this page inside Polyglot\'s side-panel Browser tab';

  @override
  String get browserNoChromiumWarning =>
      'No Chromium browser (Chrome or Edge) was detected for the side-panel browser. Install Chrome or Edge to unlock Built-in Browser.';

  @override
  String get browserAskAgentInstall => 'Ask Agent to Install';

  @override
  String get browserAskAgentInstallChromeTooltip =>
      'Pre-fills your chat input so your agent installs Chrome in one Enter';

  @override
  String get browserCopyInstallCommand => 'Copy Install Command';

  @override
  String get browserChromeInstallDesc => 'Chrome install command';

  @override
  String browserSignedInSitesCount(int count) {
    return 'Signed-in sites ($count)';
  }

  @override
  String get browserNoSignedInSitesYet => 'No signed-in sites yet';

  @override
  String get browserAutoSavedBadge => 'AUTO-SAVED';

  @override
  String get browserSignedInSitesHint =>
      'Open GitHub, Linear, or Notion above and sign in once — Polyglot remembers your login automatically so private link previews load right in chat.';

  @override
  String browserMoreDomainsBadge(int count) {
    return '+$count MORE';
  }

  @override
  String get browserRefreshLogins => 'Refresh Logins';

  @override
  String get browserRefreshLoginsTooltip =>
      'Checks your open browser now to pick up any fresh sign-ins';

  @override
  String get browserSignOutClear => 'Sign Out & Clear';

  @override
  String get browserSignOutClearTooltip =>
      'Clears all saved logins and browsing data from Polyglot\'s side browser';

  @override
  String get browserAiEyebrow => 'AI BROWSING';

  @override
  String get browserAiTitle => 'Let AI Browse the Web';

  @override
  String get browserAiDescOn =>
      'Allow AI assistants in your chats to open web pages, read live content, fill forms, and take screenshots for you.';

  @override
  String get browserAiDescOff =>
      'AI assistants cannot open or interact with web pages. Turn this on to allow web tasks in chat.';

  @override
  String get browserModeHeading => 'Browsing Mode';

  @override
  String get browserModeEffectNote =>
      'Takes effect when starting a new chat session.';

  @override
  String get browserModeBuiltIn => 'Built-in';

  @override
  String get browserModePlaywright => 'Playwright';

  @override
  String get browserModeDevTools => 'DevTools';

  @override
  String get browserOutcomeBuiltIn =>
      'AI opens and controls Polyglot\'s side-panel browser directly. Works out of the box with zero setup — great for reading pages, clicking, and typing.';

  @override
  String get browserOutcomePlaywrightExternal =>
      'AI controls your linked Edge or Chrome window using Playwright across tabs, keeping all of your existing website logins.';

  @override
  String get browserOutcomePlaywrightSide =>
      'AI opens Polyglot\'s multi-tab side-panel browser automatically and uses Playwright for reliable form-filling, multi-tab workflows, and screenshots.';

  @override
  String get browserOutcomeDevToolsAutoChrome =>
      'AI connects directly to your open Chrome window to inspect console logs, network activity, and screenshots — keeping your active logins.';

  @override
  String get browserOutcomeDevToolsExternal =>
      'AI inspects your linked Edge or Chrome window with full developer tools, console logs, and network details.';

  @override
  String get browserOutcomeDevToolsSide =>
      'AI opens Polyglot\'s multi-tab side-panel browser automatically with full developer tools — console logs, network activity, and screenshots.';

  @override
  String browserNodeMissingWarning(String modeLabel) {
    return 'Node.js is needed for $modeLabel mode. Let your agent install it in one Enter, copy the install command, or switch to Built-in.';
  }

  @override
  String get browserAskAgentSetup => 'Ask Agent to Set Up';

  @override
  String browserAskAgentSetupNodeTooltip(String modeLabel) {
    return 'Pre-fills your chat input so your agent installs Node.js and $modeLabel in one Enter';
  }

  @override
  String get browserNodeInstallDesc => 'Node.js install command';

  @override
  String browserAskAgentSetupMode(String modeLabel) {
    return 'Ask Agent to Set Up $modeLabel';
  }

  @override
  String browserAskAgentSetupModeTooltip(String modeLabel) {
    return 'Pre-fills your chat input to pre-install & verify $modeLabel in one Enter';
  }

  @override
  String get browserCopySetupCommand => 'Copy Setup Command';

  @override
  String browserModeSetupDesc(String modeLabel) {
    return '$modeLabel setup command';
  }

  @override
  String get browserConnectOpenChromeTitle =>
      'Connect directly to my open Chrome';

  @override
  String get browserConnectOpenChromeSubtitleOn =>
      'AI uses your open Chrome tabs and existing logins without signing in again (Chrome 144+ with remote debugging enabled).';

  @override
  String get browserConnectOpenChromeSubtitleOff =>
      'AI uses Polyglot\'s side-panel browser (or the linked browser below) instead.';

  @override
  String get browserDesktopEyebrow => 'YOUR DESKTOP BROWSER';

  @override
  String get browserDesktopTitle => 'Edge & Chrome Integration';

  @override
  String get browserDesktopDesc =>
      'Optionally bring your bookmarks into Polyglot\'s address bar or let Polyglot share logins from an already signed-in Edge or Chrome window.';

  @override
  String get browserSuggestBookmarksTitle =>
      'Suggest Edge or Chrome bookmarks in address bar';

  @override
  String get browserSuggestBookmarksSubtitleOn =>
      'Imported bookmarks and recent sites appear as autocomplete suggestions. Turning this off removes them immediately.';

  @override
  String get browserSuggestBookmarksSubtitleOff =>
      'Polyglot never reads your Edge or Chrome profile unless you turn this on.';

  @override
  String browserBookmarksReadySummary(
    int bookmarkCount,
    String bookmarkWord,
    int historyCount,
    String historyWord,
    String browserName,
    String profileName,
  ) {
    return '$bookmarkCount $bookmarkWord and $historyCount $historyWord ready from $browserName ($profileName).';
  }

  @override
  String get browserBookmarkWordOne => 'bookmark';

  @override
  String get browserBookmarkWordMany => 'bookmarks';

  @override
  String get browserHistoryWordOne => 'recent page';

  @override
  String get browserHistoryWordMany => 'recent pages';

  @override
  String get browserBookmarksPrivacyNote =>
      'Only bookmarks and recent page titles are imported — your browser passwords and logins stay private.';

  @override
  String get browserNoProfilesFound =>
      'No Microsoft Edge or Google Chrome profiles were found on this computer.';

  @override
  String get browserReuseLoginsTitle =>
      'Reuse logins from an open Edge or Chrome window';

  @override
  String get browserReuseLoginsSubtitleOn =>
      'Private link previews and AI browsing use the websites you\'re signed into in that Edge or Chrome window.';

  @override
  String get browserReuseLoginsSubtitleOff =>
      'Polyglot uses its own side-panel browser instead of connecting to an external browser.';

  @override
  String get browserCdpStep1 =>
      '1. Open a connectable browser window (or turn on Remote Debugging in Chrome):';

  @override
  String get browserOpenConnectableEdge => 'Open Connectable Edge';

  @override
  String get browserOpenConnectableEdgeTooltip =>
      'Launches a dedicated Edge window that Polyglot can safely share logins with';

  @override
  String get browserOpenConnectableChrome => 'Open Connectable Chrome';

  @override
  String get browserOpenConnectableChromeTooltip =>
      'Launches a dedicated Chrome window that Polyglot can safely share logins with';

  @override
  String get browserCopyChromeSetupLink => 'Copy Chrome Setup Link';

  @override
  String get browserCopyChromeSetupLinkTooltip =>
      'Copies chrome://inspect/#remote-debugging to paste into Chrome\'s address bar';

  @override
  String get browserCopiedChromeSetupLinkNotice =>
      'Copied setup link — paste it into Chrome\'s address bar and toggle Remote Debugging on.';

  @override
  String get browserCdpStep2 => '2. Verify connection:';

  @override
  String get browserCheckConnection => 'Check Connection';

  @override
  String browserConnectedNoticeOne(String browserName, int tabCount) {
    return 'Connected to $browserName ($tabCount open tab).';
  }

  @override
  String browserConnectedNoticeMany(String browserName, int tabCount) {
    return 'Connected to $browserName ($tabCount open tabs).';
  }

  @override
  String get browserNotConnectedNotice =>
      'No connectable browser detected yet. Click Open Connectable Edge/Chrome above, then try Check Connection again.';

  @override
  String get browserYourBrowserFallback => 'your browser';

  @override
  String browserMacAccessDenied(String browserName) {
    return 'macOS blocked reading $browserName profiles (Operation not permitted). Add /Applications/polyglot.app in System Settings → Privacy & Security → Full Disk Access (click \"+\" if not listed), reopen Polyglot, then click Refresh.';
  }

  @override
  String browserGenericAccessDenied(String browserName) {
    return 'Permission denied when reading $browserName profiles.';
  }

  @override
  String get browserOpenFullDiskAccess => 'Open Full Disk Access';

  @override
  String get browserInstalledNoProfiles =>
      'Installed, but no user profiles were found.';

  @override
  String get browserBookmarksReady => 'Bookmarks ready';

  @override
  String get browserNoBookmarks => 'No bookmarks';

  @override
  String get browserRecentSitesReady => 'Recent sites ready';

  @override
  String get browserNoHistory => 'No history';

  @override
  String browserImportProfileTooltip(String profileName) {
    return 'Add bookmarks and recent sites from $profileName to Polyglot\'s address bar';
  }

  @override
  String browserNoticeOpenedUrl(String url) {
    return 'Opened $url in Polyglot\'s side-panel browser. Sign in there and your private link previews will unlock automatically.';
  }

  @override
  String get browserNoticeOpenFailed =>
      'Could not open the side-panel browser.';

  @override
  String browserNoticeRefreshedLogins(int count) {
    return 'Updated logins for $count signed-in sites.';
  }

  @override
  String get browserNoticeNoLoginsFound =>
      'No signed-in sites found yet — open a site above and sign in first.';

  @override
  String get browserNoticeSignedOutAll =>
      'Signed out of all sites and cleared saved side-panel browser data.';

  @override
  String browserNoticeCopiedCmd(String description, String cmd) {
    return 'Copied $description to your clipboard. Paste and run it in a terminal: $cmd';
  }

  @override
  String browserNoticeImportedProfile(
    int bookmarkCount,
    int historyCount,
    String browserName,
    String profileName,
  ) {
    return 'Added $bookmarkCount bookmarks and $historyCount recent pages from $browserName ($profileName) to your address bar suggestions.';
  }

  @override
  String get browserNoticeImportFailed => 'Could not import profile data.';

  @override
  String get browserTabNewTab => 'New Tab';

  @override
  String get browserTabNewTabTooltip => 'New tab';

  @override
  String get browserTabBackTooltip => 'Back';

  @override
  String get browserTabForwardTooltip => 'Forward';

  @override
  String get browserTabStopLoadingTooltip => 'Stop loading';

  @override
  String get browserTabReloadTooltip => 'Reload';

  @override
  String get browserTabAddressHint => 'Enter URL or search…';

  @override
  String browserTabSignedInTooltip(int count, String domains) {
    return 'Signed-in sites ($count): $domains — click to refresh logins';
  }

  @override
  String get browserTabPopOutTooltip => 'Pop out into standalone window';

  @override
  String get browserTabOpenSystemTooltip => 'Open in system browser';

  @override
  String get browserTabUnavailableTitle => 'Side-panel browser unavailable';

  @override
  String get browserTabPopOutAction => 'Pop out window ↗';

  @override
  String get browserTabBrowserSettings => 'Browser Settings';

  @override
  String get browserTabStartTitle => 'Polyglot Docked Browser';

  @override
  String get browserTabStartDesc =>
      'Sign in once here so private link previews load automatically and your AI assistants can read or interact with live pages across tabs.';

  @override
  String browserTabImportedBookmarks(int count) {
    return 'IMPORTED BOOKMARKS ($count)';
  }

  @override
  String get browserTabDisabledTitle => 'Built-in Browser is disabled';

  @override
  String get browserTabDisabledDesc =>
      'Enable Polyglot Desktop Browser in Settings → Browser to browse and sign in right inside the side panel.';

  @override
  String get browserTabOpenBrowserSettings => 'Open Browser Settings';

  @override
  String get browserTabStartingStatus => 'Starting side-panel browser…';

  @override
  String get browserTabLoadingPage => 'Loading page…';

  @override
  String get cuEyebrowDesktopControl => 'DESKTOP CONTROL';

  @override
  String get cuTitle => 'Computer Use';

  @override
  String get cuDescOn =>
      'On — Agents can view your screen, click buttons, type text, and switch windows under the rules below. Start a new chat or reconnect for changes to take effect.';

  @override
  String get cuDescOff =>
      'Off — Agents cannot see your screen or touch your mouse and keyboard. Turn this on to let agents handle desktop tasks for you.';

  @override
  String get cuAllowAgentsTitle => 'Allow chat agents to control desktop';

  @override
  String get cuAllowAgentsSubtitleOn =>
      'On — Agents in new chats receive screen-view, click, scroll, and typing actions.';

  @override
  String get cuAllowAgentsSubtitleOff =>
      'Off — Chat agents cannot request desktop actions.';

  @override
  String get cuScopeTitle => 'Which windows agents can control';

  @override
  String get cuScopeSubtitle =>
      'Decide whether agents only touch regular apps or can also control Administrator windows.';

  @override
  String get cuScopeNormalApps => 'Normal Apps';

  @override
  String get cuScopeAdminAppsToo => 'Admin Apps Too';

  @override
  String get cuScopeWinAdminReady =>
      'Admin Apps Too — Agents can control both regular apps and Administrator windows (like Task Manager or Admin PowerShell).';

  @override
  String get cuScopeWinAdminMissing =>
      'Admin Apps Too — Lets agents click and type inside Administrator windows after running a one-time Administrator setup below. Regular apps already work immediately.';

  @override
  String get cuScopeWinNormal =>
      'Normal Apps — Works right away on browsers, editors, Notepad, and everyday apps. Administrator windows stay protected and cannot be clicked.';

  @override
  String get cuScopeMacElevated =>
      'Admin Apps Too — Sign Polyglot.app with a personal Keychain certificate so macOS keeps your Screen Recording and Accessibility approvals after updates.';

  @override
  String get cuScopeMacNormal =>
      'Normal Apps — Uses standard macOS Accessibility and Screen Recording permissions from System Settings.';

  @override
  String get cuAskAgentSetupTooltip =>
      'Fills your chat input with a ready-to-send setup prompt — just press Enter';

  @override
  String get cuCopyAdminSetupCmd => 'Copy Admin Setup Command';

  @override
  String get cuHideSetupScript => 'Hide Setup Script';

  @override
  String get cuInspectSetupScript => 'Inspect Setup Script';

  @override
  String get cuEyebrowMethod => 'CONTROL METHOD';

  @override
  String get cuMethodTitle => 'How Agents Control Your Screen';

  @override
  String get cuMethodDesc =>
      'Pick whether agents control your current desktop directly or work inside a separate virtual desktop.';

  @override
  String cuMethodConnectedBadge(String method) {
    return '$method · CONNECTED';
  }

  @override
  String get cuBackendAutomatic => 'Automatic';

  @override
  String get cuBackendBuiltIn => 'Built-in';

  @override
  String get cuInstalledToolsHeading => 'Installed tools on this computer';

  @override
  String get cuCustomToolTitle => 'Custom desktop tool';

  @override
  String get cuCustomToolDesc =>
      'Polyglot starts this program automatically when an agent needs screen control and stops it when idle.';

  @override
  String get cuCustomToolCmdHint => 'Program or command (e.g. npx, uvx)';

  @override
  String get cuCustomToolArgsHint => 'Options (optional, e.g. -y windows-mcp)';

  @override
  String get cuEyebrowSafety => 'SAFETY';

  @override
  String get cuSafetyTitle => 'Stay in Control';

  @override
  String get cuSafetyDesc =>
      'A glowing border appears around your screen while an agent is acting. You can pause or stop it at any moment.';

  @override
  String get cuBadgeStopped => 'STOPPED';

  @override
  String get cuBadgeReady => 'READY';

  @override
  String get cuBadgeActiveNow => 'ACTIVE NOW';

  @override
  String get cuBadgePaused => 'PAUSED';

  @override
  String get cuInstantStopTitle => 'Instant stop shortcut';

  @override
  String get cuInstantStopDesc =>
      'Press from any app to stop the agent immediately and cancel pending clicks or typing.';

  @override
  String get cuAskBeforeActionTitle => 'Ask me before clicking or typing';

  @override
  String get cuAskBeforeActionSubtitleOn =>
      'On — Polyglot asks for your approval before every mouse click, drag, key press, or scroll.';

  @override
  String get cuAskBeforeActionSubtitleOff =>
      'Off — Agents can click, scroll, and type continuously without pausing for each step.';

  @override
  String get cuPauseOnMouseTitle => 'Pause automatically when I move the mouse';

  @override
  String get cuPauseOnMouseSubtitleOn =>
      'On — Moving your physical mouse immediately pauses the agent and hands control back to you.';

  @override
  String get cuPauseOnMouseSubtitleOff =>
      'Off — Moving your mouse will not interrupt an active agent action.';

  @override
  String get cuSafetyPausedText =>
      'Desktop control is paused. Click Resume when you want agents to act again.';

  @override
  String get cuSafetyActiveText =>
      'An agent currently has control of the screen.';

  @override
  String get cuSafetyIdleText =>
      'Cut off all desktop actions right away if something unexpected happens.';

  @override
  String get cuResumeControl => 'Resume Control';

  @override
  String get cuReleaseControl => 'Release Control';

  @override
  String get cuEmergencyStop => 'Emergency Stop';

  @override
  String get cuEyebrowPrivacy => 'PRIVACY';

  @override
  String get cuPrivacyTitle => 'Apps Agents Can Never Touch';

  @override
  String get cuPrivacyDesc =>
      'Agents cannot see, click, or type into any app listed below. If one is open in front, desktop actions are blocked automatically.';

  @override
  String get cuNoProtectedApps => 'No protected apps added yet.';

  @override
  String get cuAddAppHint => 'App name to protect (e.g. 1Password, Banking)';

  @override
  String get cuAddAppButton => 'Add App';

  @override
  String get cuEyebrowSystemCheck => 'SYSTEM CHECK';

  @override
  String get cuSystemCheckTitle => 'Permissions & Quick Test';

  @override
  String get cuSystemCheckDescInitial =>
      'Run Quick Test to confirm Polyglot can safely read your open windows without clicking anything.';

  @override
  String get cuSystemCheckDescReady =>
      'Your computer is ready for desktop control. Run Quick Test to see which open windows agents can detect.';

  @override
  String get cuSystemCheckDescMissing =>
      'Grant the missing permissions below so agents can see and interact with your desktop.';

  @override
  String get cuQuickTestButton => 'Quick Test';

  @override
  String get cuQuickTestPassed => 'QUICK TEST PASSED';

  @override
  String cuOpenWindowsFound(int count) {
    return '$count OPEN WINDOWS FOUND';
  }

  @override
  String get cuAdminWindowTag => ' [Admin]';

  @override
  String get cuRevealApp => 'Reveal App';

  @override
  String get cuMacGuidanceStale =>
      'System Settings still shows polyglot.app switched ON? That toggle is bound to an older build signature after updating/reinstalling. Use \"Reset & Re-open\" above (or remove polyglot.app with \"-\" and re-add with \"+\") to bind the new build.';

  @override
  String get cuMacGuidanceAdHoc =>
      'Already toggled ON in macOS System Settings? Local ad-hoc builds get a new code signature after each reinstall, so an old ON toggle no longer matches. Click \"Reset Stale\" on the row above (or \"-\" then \"+\" in System Settings) to re-bind.';

  @override
  String get cuMacGuidanceDefault =>
      'Not seeing polyglot.app in System Settings? Click \"+\" at the bottom of the Accessibility / Screen Recording list, select /Applications/polyglot.app (or drag it in from Finder), and toggle it on. Screen Recording takes effect after quitting and reopening Polyglot.';

  @override
  String cuSummaryAuto(String activeName) {
    return 'Automatic — Uses the best installed tool ($activeName) and falls back to Built-in controls if none are installed.';
  }

  @override
  String get cuSummaryBuiltIn =>
      'Built-in — Works right away with zero extra installs. Great for simple clicks, typing, and window switching.';

  @override
  String get cuSummaryCustom =>
      'Custom — Delegates clicks, screenshots, and typing to your own desktop automation tool configured below.';

  @override
  String get cuSummaryTerminator =>
      'Terminator — Fast, accurate control of your live Windows apps by reading real buttons, menus, and text fields.';

  @override
  String get cuSummaryPeekaboo =>
      'Peekaboo — Fast, accurate control of your live macOS apps with native screen capture and button detection.';

  @override
  String get cuSummaryCua =>
      'CUA — Run agents inside a separate virtual desktop (so they don\'t move your mouse) or connect directly to a remote or local CUA desktop.';

  @override
  String get cuCuaWhereRuns => 'Where CUA Runs';

  @override
  String get cuCuaWhereRunsDesc =>
      'Choose an isolated virtual desktop or connect directly to a real computer.';

  @override
  String get cuCuaSandbox => 'Sandbox';

  @override
  String get cuCuaDirect => 'Direct';

  @override
  String get cuCuaSandboxDesc =>
      'Sandbox — Agents work inside a separate container or VM desktop without moving your mouse or interrupting your apps.';

  @override
  String get cuCuaDirectDesc =>
      'Direct — Controls this computer by default (leave target blank). Run the 1-time local setup command below so CUA can accept desktop actions on this PC.';

  @override
  String get cuCuaSandboxHint => 'Sandbox name (e.g. dev)';

  @override
  String get cuCuaFindSandboxes => 'Find Sandboxes';

  @override
  String get cuCuaAskCreateSandboxTooltip =>
      'Fills your chat input to let your agent create the CUA sandbox — just press Enter';

  @override
  String get cuCuaCopyCreateSandbox => 'Copy Command to Create Sandbox';

  @override
  String get cuCuaCreateSandboxDesc => 'create sandbox command';

  @override
  String get cuCuaTargetLabel =>
      'Target computer (optional — leave blank for this PC)';

  @override
  String get cuCuaTargetHint =>
      'Leave blank for this PC (127.0.0.1:3211), or enter another machine\'s IP:port';

  @override
  String get cuCuaTokenLabel =>
      'Access token (optional — paste only if CUA setup prints one)';

  @override
  String get cuCuaTokenHint => 'Paste token here if shown (kept private)';

  @override
  String get cuCuaAskLocalSetupTooltip =>
      'Fills your chat input to let your agent run CUA local host setup — just press Enter';

  @override
  String get cuCuaCopyLocalSetup => 'Copy 1-Time Local Setup Command';

  @override
  String get cuCuaLocalSetupDesc =>
      '1-time local CUA setup command (paste token above if printed)';

  @override
  String get cuCuaFindTargets => 'Find Targets';

  @override
  String get cuToolStatusReady =>
      'Installed and ready to start automatically when needed.';

  @override
  String get cuToolBadgeOnDemand => 'ON DEMAND';

  @override
  String get cuToolStatusOnDemand =>
      'Runs automatically when needed. Install locally for faster startup.';

  @override
  String get cuToolBadgeWrongOs => 'NOT FOR THIS OS';

  @override
  String get cuToolStatusWrongOs => 'Available on another operating system.';

  @override
  String get cuToolBadgeNotInstalled => 'NOT INSTALLED';

  @override
  String get cuToolStatusNotInstalled =>
      'Install once in your terminal, then click Refresh.';

  @override
  String cuToolAskAgentTooltip(String presetName) {
    return 'Pre-fills your chat input so your agent installs $presetName in one Enter';
  }

  @override
  String get cuToolCopyInstall => 'Copy Install';

  @override
  String cuToolInstallDesc(String presetName) {
    return '$presetName install command';
  }

  @override
  String get cuCheckWinUiaTitle => 'Read buttons & menus';

  @override
  String get cuCheckWinUiaGranted =>
      'Ready — agents can inspect everyday desktop apps without extra popups.';

  @override
  String get cuCheckWinUiaMissing =>
      'Could not verify Windows app inspection. Click Re-check after checking PowerShell.';

  @override
  String get cuCheckWinDpiTitle => 'Multi-monitor click accuracy';

  @override
  String get cuCheckWinDpiDetail =>
      'Ready — click positions stay accurate across different screen scales and monitors.';

  @override
  String get cuCheckWinCaptureTitle => 'Screen view, clicking & typing';

  @override
  String get cuCheckWinCaptureDetail =>
      'Ready — works right away on browsers, editors, Notepad, and regular apps.';

  @override
  String get cuCheckWinUiAccessTitle => 'Administrator apps (optional)';

  @override
  String get cuCheckWinUiAccessGranted =>
      'Ready — agents can also click and type inside Administrator windows.';

  @override
  String get cuCheckWinUiAccessMissing =>
      'Optional — only needed if you want agents to control Administrator windows like Task Manager.';

  @override
  String get cuCheckMacSandboxTitle => 'Desktop automation access';

  @override
  String get cuCheckMacSandboxDetail =>
      'Ready — Polyglot is configured to request macOS screen and app control.';

  @override
  String get cuCheckMacAccTitleStale =>
      'Accessibility permission · Outdated after update';

  @override
  String get cuCheckMacAccTitle => 'Accessibility permission';

  @override
  String get cuCheckMacAccGranted =>
      'Granted — agents can read app buttons and send clicks or keystrokes.';

  @override
  String get cuCheckMacAccStale =>
      'System Settings may still show polyglot.app toggled ON for an older build signature. Click Reset & Re-open to clear the stale entry, then toggle Polyglot back on.';

  @override
  String get cuCheckMacAccMissing =>
      'Needed so agents can click buttons and type into macOS apps. Click Open Accessibility to register Polyglot, then enable polyglot.app (or click \"+\" to add it).';

  @override
  String get cuCheckMacScreenTitleStale =>
      'Screen Recording permission · Outdated after update';

  @override
  String get cuCheckMacScreenTitle => 'Screen Recording permission';

  @override
  String get cuCheckMacScreenGranted =>
      'Granted — agents can view screenshots of your open windows.';

  @override
  String get cuCheckMacScreenStale =>
      'System Settings may still show polyglot.app toggled ON for an older build signature. Click Reset & Re-open to clear the stale entry, enable Polyglot, then reopen Polyglot.';

  @override
  String get cuCheckMacScreenMissing =>
      'Needed so agents can see your screen and open windows. Click Open Screen Recording, enable polyglot.app (or click \"+\" to add it), then reopen Polyglot.';

  @override
  String get cuCheckMacSigningTitle =>
      'Keep permissions after updates (optional)';

  @override
  String get cuCheckMacSigningGranted =>
      'Ready — your macOS permissions stay active across app updates.';

  @override
  String get cuCheckMacSigningMissing =>
      'Optional — sign local builds once so macOS does not ask for permissions again after updates.';

  @override
  String get cuActionResetReopen => 'Reset & Re-open';

  @override
  String get cuActionOpenAccessibility => 'Open Accessibility';

  @override
  String get cuActionOpenScreenRecording => 'Open Screen Recording';

  @override
  String get cuActionCopySigningGuide => 'Copy Signing Guide';

  @override
  String get cuActionResetStale => 'Reset Stale';

  @override
  String get cuCheckAskAgentTooltip =>
      'Pre-fills your chat input with a setup prompt — just press Enter';

  @override
  String get cuNoticeCuaDirectLocal =>
      'Saved — CUA Direct will target this computer (127.0.0.1:3211).';

  @override
  String cuNoticeCuaDirectTarget(String target) {
    return 'Saved — CUA Direct will target $target.';
  }

  @override
  String get cuNoticeCuaSandboxSaved =>
      'Saved CUA Sandbox settings. Agents will use this virtual desktop on the next action.';

  @override
  String get cuNoticeCustomSaved => 'Saved custom desktop control tool.';

  @override
  String get cuNoticeAdminCmdCopied =>
      'Copied the one-time Administrator setup command. Paste it into an Administrator PowerShell window to enable control of Admin apps.';

  @override
  String get cuNoticeMacSigningCopied =>
      'Copied the macOS personal signing guide to your clipboard.';

  @override
  String get cuPermScreenRecording => 'Screen Recording';

  @override
  String get cuPermAccessibility => 'Accessibility';

  @override
  String cuNoticeTccClearedReopen(String label) {
    return 'Cleared stale $label entry via tccutil and opened System Settings. Enable polyglot.app, then quit and reopen Polyglot.';
  }

  @override
  String cuNoticeTccClearedRecheck(String label) {
    return 'Cleared stale $label entry via tccutil and opened System Settings. Enable polyglot.app, then click Re-check.';
  }

  @override
  String get webChipsBehaviorEyebrow => 'CHIP BEHAVIOR';

  @override
  String get webChipsBehaviorTitle => 'Structured Website Chips';

  @override
  String get webChipsBehaviorDesc =>
      'Turn supported links into compact inline chips with zero network latency. Click a chip to expand its full card inline; Ctrl/⌘+Click opens the URL directly.';

  @override
  String get webChipsIconSourceTitle => 'Chip icon source';

  @override
  String get webChipsIconSourceDesc =>
      'Use bundled brand SVGs, live favicons, or zero-network monochrome glyphs.';

  @override
  String get webChipsIconPrefLive => 'Live + Bundled';

  @override
  String get webChipsIconPrefBundled => 'Bundled SVGs';

  @override
  String get webChipsIconPrefMono => 'Monochrome';

  @override
  String get webChipsInlineCardsTitle => 'Inline expandable preview cards';

  @override
  String get webChipsInlineCardsSubtitle =>
      'Clicking any Website Chip smoothly reveals its site-native card directly inside the message without leaving the conversation.';

  @override
  String get webChipsLiveEnrichTitle =>
      'Live authenticated metadata enrichment';

  @override
  String get webChipsLiveEnrichSubtitle =>
      'Uses Polyglot Built-in Browser cookies (and optional local gh CLI) to load live PR status, diff metrics, and rich page summaries.';

  @override
  String get webChipsSandboxEyebrow => 'LIVE SANDBOX';

  @override
  String get webChipsSandboxTitle => 'Preview Chip Resolution';

  @override
  String get webChipsSandboxDesc =>
      'Paste any URL or pick a sample below to see which plugin matches and how the chip renders.';

  @override
  String get webChipsHideCard => 'Hide Card';

  @override
  String get webChipsPreviewCard => 'Preview Card';

  @override
  String webChipsPluginBadge(String pluginId) {
    return 'PLUGIN: $pluginId';
  }

  @override
  String get webChipsFallbackFaviconBadge => 'FALLBACK: FAVICON';

  @override
  String webChipsCustomPluginsEyebrow(int count) {
    return 'CUSTOM PLUGINS ($count)';
  }

  @override
  String get webChipsCustomRulesTitle => 'Custom URL Rules';

  @override
  String get webChipsCustomRulesDesc =>
      'Bind self-hosted GitLab, GitHub, or Jira domains to built-in styles, or add custom regex rules for internal links.';

  @override
  String get webChipsAddRule => 'Add Rule';

  @override
  String get webChipsCustomPattern => 'Custom Pattern';

  @override
  String get webChipsSelfHostedPreset => 'Self-Hosted Preset';

  @override
  String get webChipsBuiltInStyle => 'Built-in style';

  @override
  String get webChipsHostOrUrlLabel => 'Host or URL *';

  @override
  String webChipsSelfHostedApplyNote(String presetName) {
    return 'Applies full $presetName chips, card theme, quick actions & live API metadata.';
  }

  @override
  String get webChipsSaveCustomRule => 'Save Custom Rule';

  @override
  String get webChipsInternalDocsHint => 'Internal Docs';

  @override
  String get webChipsHostPatternLabel => 'Host pattern *';

  @override
  String get webChipsPathRegexLabel => 'Path regex (optional)';

  @override
  String get webChipsKindBadgeLabel => 'Kind badge (optional)';

  @override
  String webChipsLabelTemplateLabel(String tokens) {
    return 'Label template (tokens: $tokens)';
  }

  @override
  String get webChipsNoCustomRules =>
      'No custom rules yet. Click Add Rule to map a self-hosted domain or custom URL pattern.';

  @override
  String webChipsBuiltInEyebrow(int count) {
    return 'BUILT-IN PRESETS ($count)';
  }

  @override
  String get webChipsBuiltInTitle => 'Supported Website Plugins';

  @override
  String get webChipsBuiltInDesc =>
      'Filter by category and enable or disable individual site matchers.';

  @override
  String webChipsAllCount(int count) {
    return 'All ($count)';
  }

  @override
  String get webChipsCatCodeHosting => 'Code Hosting';

  @override
  String get webChipsCatRegistriesDocs => 'Registries & Docs';

  @override
  String get webChipsCatResearchQa => 'Research & Q&A';

  @override
  String get webChipsCatSocialMedia => 'Social & Media';

  @override
  String get webChipsCatDesignPm => 'Design & PM';

  @override
  String get webChipsCatNewsMedia => 'News & Media';

  @override
  String get webChipsCatCustom => 'Custom Rules';

  @override
  String webChipsYamlEyebrow(int activeCount, int totalCount) {
    return 'YAML PLUGINS ($activeCount/$totalCount ACTIVE)';
  }

  @override
  String get webChipsYamlTitle => 'Hot-Swappable Style Plugins';

  @override
  String get webChipsYamlDesc =>
      'Write or load .yaml presets to customize per-site pure or gradient colors, link & button bounding, card styling, and custom buttons with zero restart.';

  @override
  String get webChipsNewYaml => 'New YAML';

  @override
  String get webChipsStarterPresets => 'Starter presets';

  @override
  String get webChipsImportYaml => 'Import .yaml';

  @override
  String get webChipsImportYamlTooltip =>
      'Import one or more .yaml plugin files';

  @override
  String get webChipsImportSuite => 'Import Suite';

  @override
  String get webChipsImportSuiteTooltip =>
      'Batch-import a plugin suite folder (e.g. polyglot-chips/suites/aliyun)';

  @override
  String get webChipsReloadDiskTooltip => 'Reload YAML plugins from disk';

  @override
  String webChipsOpenFolderTooltip(String path) {
    return 'Open plugins folder ($path)';
  }

  @override
  String webChipsStarterPresetTooltip(String summary, String fileName) {
    return '$summary\nClick to load or reset $fileName';
  }

  @override
  String get webChipsPluginFileNameLabel => 'Plugin file name (.yaml)';

  @override
  String get webChipsValidYamlBadge => 'VALID YAML';

  @override
  String get webChipsCheckYamlBadge => 'CHECK YAML';

  @override
  String get webChipsYamlDefinition => 'YAML definition';

  @override
  String get webChipsYamlEditorHint =>
      'Write or paste a YAML Web Chip plugin...';

  @override
  String webChipsDomainsButtonOne(String domains, int count) {
    return '$domains · $count button';
  }

  @override
  String webChipsDomainsButtonMany(String domains, int count) {
    return '$domains · $count buttons';
  }

  @override
  String get webChipsCopyYaml => 'Copy YAML';

  @override
  String get webChipsSaveHotLoad => 'Save & Hot-Load';

  @override
  String get webChipsNoYamlInstalled =>
      'No YAML plugins installed yet. Pick a starter preset above, click New YAML, or import a plugin suite folder.';

  @override
  String webChipsSuiteSummaryOne(int suiteCount, int pluginCount) {
    return '$suiteCount suite · $pluginCount plugins';
  }

  @override
  String webChipsSuiteSummaryMany(int suiteCount, int pluginCount) {
    return '$suiteCount suites · $pluginCount plugins';
  }

  @override
  String webChipsPluginsInstalled(int pluginCount) {
    return '$pluginCount plugins installed';
  }

  @override
  String get webChipsDisableAll => 'Disable All';

  @override
  String get webChipsEnableAll => 'Enable All';

  @override
  String webChipsActiveCountBadge(int activeCount, int totalCount) {
    return '$activeCount/$totalCount ACTIVE';
  }

  @override
  String get webChipsCheckSuiteBadge => 'CHECK SUITE';

  @override
  String webChipsDeleteSuiteTooltip(String suiteName, int totalCount) {
    return 'Delete entire \"$suiteName\" suite ($totalCount plugins)';
  }

  @override
  String get webChipsNoMatcher => 'No matcher';

  @override
  String get webChipsInvalidYamlBadge => 'INVALID YAML';

  @override
  String webChipsButtonBadgeOne(int count) {
    return '$count BUTTON';
  }

  @override
  String webChipsButtonBadgeMany(int count) {
    return '$count BUTTONS';
  }

  @override
  String get webChipsEditYamlTooltip => 'Edit YAML plugin';

  @override
  String get webChipsDeleteYamlTooltip => 'Delete YAML plugin';

  @override
  String webChipsPresetStyleBadge(String presetName) {
    return '$presetName STYLE';
  }

  @override
  String get webChipsDeleteCustomRuleTooltip => 'Delete custom rule';

  @override
  String webChipsHostBadgeOne(int count) {
    return '$count HOST';
  }

  @override
  String webChipsHostBadgeMany(int count) {
    return '$count HOSTS';
  }

  @override
  String get webChipsCloseDomainInputTooltip =>
      'Close self-hosted domain input';

  @override
  String webChipsAddSelfHostedTooltip(String pluginName) {
    return 'Add self-hosted $pluginName domain';
  }

  @override
  String get webChipsInvalidUrl => 'Invalid URL';

  @override
  String get webChipsWebsiteFallback => 'Website';

  @override
  String webChipsCardPreviewTitle(String siteName) {
    return '$siteName · Card & Buttons Preview';
  }

  @override
  String webChipsThemeBadge(String themeId) {
    return 'THEME: $themeId';
  }

  @override
  String webChipsNoticeHotLoaded(String name, String fileName) {
    return 'Hot-loaded \"$name\" ($fileName).';
  }

  @override
  String webChipsNoticeSavedWarnings(String fileName) {
    return 'Saved \"$fileName\" with parse warnings.';
  }

  @override
  String webChipsNoticeStarterLoaded(String name) {
    return 'Loaded starter preset \"$name\".';
  }

  @override
  String get webChipsPickerYamlLabel => 'YAML Web Chip Plugins';

  @override
  String webChipsNoticeImportedOne(String name) {
    return 'Imported & hot-loaded \"$name\".';
  }

  @override
  String webChipsNoticeImportedMany(int count) {
    return 'Imported & hot-loaded $count YAML plugins.';
  }

  @override
  String get webChipsPickerSuiteConfirm => 'Import Plugin Suite';

  @override
  String get webChipsNoticeNoYamlInFolder =>
      'No .yaml or .yml plugin files found in that folder.';

  @override
  String webChipsNoticeImportedSuite(String suite, int count) {
    return 'Imported suite \"$suite\" ($count plugins hot-loaded).';
  }

  @override
  String webChipsNoticeImportedMultiSuite(int pluginCount, int suiteCount) {
    return 'Imported $pluginCount YAML plugins across $suiteCount suites.';
  }

  @override
  String get skillsHubHeading => 'CENTRALIZED SKILLS HUB';

  @override
  String get skillsHubRescan => 'Rescan';

  @override
  String get skillsHubNewSkill => 'New skill';

  @override
  String get skillsHubDesc =>
      'Skills from ~/.polyglot/skills, workspace .agents/skills, and enabled provider directories are unified in the slash picker and run cross-provider via Polyglot\'s 3-tier Compat Layer.';

  @override
  String get skillsHubSourcesHeading => 'FEDERATED DISCOVERY SOURCES';

  @override
  String get skillsHubNativeSyncHeading => 'NATIVE AUTO-DISCOVERY SYNC';

  @override
  String get skillsHubNativeSyncTitle =>
      'Sync Hub skills to native provider directories';

  @override
  String get skillsHubNativeSyncDesc =>
      'Projects ~/.polyglot/skills into ~/.agents/skills and installed provider folders via symlinks (or managed copies) so agents auto-discover Hub skills natively without overwriting existing skills.';

  @override
  String get skillsHubSyncNow => 'Sync now';

  @override
  String skillsHubNoticeSynced(int syncedCount, int dirCount) {
    return 'Synced $syncedCount projection(s) across $dirCount native director(y/ies).';
  }

  @override
  String skillsHubNoticeSyncedWithSkips(
    int syncedCount,
    int dirCount,
    int skippedCount,
  ) {
    return 'Synced $syncedCount projection(s) across $dirCount native director(y/ies) ($skippedCount existing kept untouched).';
  }

  @override
  String skillsHubNoticeSyncRemoved(int removedCount) {
    return 'Disabled native sync and cleaned up $removedCount Polyglot-managed projection(s).';
  }

  @override
  String get skillsHubFilterHint =>
      'Filter skills by name, source, or description…';

  @override
  String get skillsHubClearFilterTooltip => 'Clear filter';

  @override
  String get skillsHubEmptyNone => 'No skills discovered yet.';

  @override
  String skillsHubEmptyNoMatch(String query) {
    return 'No skills match \"$query\".';
  }

  @override
  String get skillsHubEmptySubtitle =>
      'Create a new skill in ~/.polyglot/skills or enable a federated provider source above.';

  @override
  String get skillsHubCreateHeading => 'NEW SKILL (SKILL.MD)';

  @override
  String get skillsHubScopeGlobal => 'Global Hub';

  @override
  String get skillsHubScopeWorkspace => 'Workspace';

  @override
  String get skillsHubSlugHint => 'Slug (e.g. flutter-perf-audit)';

  @override
  String get skillsHubShortDescHint => 'Short description shown in `/` picker';

  @override
  String get skillsHubInstructionsHint =>
      'Markdown instructions for the agent…';

  @override
  String get skillsHubCreateButton => 'Create SKILL.md';

  @override
  String get skillsHubInspect => 'Inspect';

  @override
  String get skillsHubPromote => 'Promote to Hub';

  @override
  String skillsHubRemoveTooltip(String sourceLabel) {
    return 'Remove from $sourceLabel';
  }

  @override
  String skillsHubUsesMcp(String mcpHints) {
    return 'Uses MCP: $mcpHints';
  }

  @override
  String get skillsHubErrEmptySlug => 'Enter a skill slug (e.g. code-audit).';

  @override
  String get skillsHubDefaultDesc => 'Reusable cross-provider skill';

  @override
  String get skillsHubDefaultInstructions =>
      'Describe step-by-step instructions for the agent here.';

  @override
  String skillsHubNoticeCreated(String slug, String sourceLabel) {
    return 'Created /$slug in $sourceLabel.';
  }

  @override
  String skillsHubNoticeCreateFailed(String error) {
    return 'Could not create skill: $error';
  }

  @override
  String skillsHubNoticePromoted(String slug) {
    return 'Promoted /$slug into ~/.polyglot/skills & ~/.agents/skills.';
  }

  @override
  String skillsHubNoticeRemoved(String slug, String sourceLabel) {
    return 'Removed /$slug from $sourceLabel.';
  }

  @override
  String get agyConfigTitle => 'Configure Antigravity (agy)';

  @override
  String get agyConfigSubtitle =>
      'Authentication mode, custom Gemini API endpoint & CLI path';

  @override
  String get agyConfigAuthModeLabel => 'Authentication & API Mode';

  @override
  String get agyConfigGoogleAccount => 'Google Account';

  @override
  String get agyConfigCustomApi => 'Custom API Key & Endpoint';

  @override
  String get agyConfigApiKeyLabel => 'Gemini API Key (GEMINI_API_KEY)';

  @override
  String get agyConfigApiKeyHint => 'AIza... or custom gateway API key';

  @override
  String get agyConfigEndpointLabel =>
      'Custom Endpoint URL (GOOGLE_GEMINI_BASE_URL, optional)';

  @override
  String agyConfigCustomApiNotice(String appDataDir) {
    return 'Polyglot launches agy acp with --app-data-dir $appDataDir (modelProvider: \"gemini\") so your terminal agy Google Account sign-in stays untouched.';
  }

  @override
  String get agyConfigGoogleAccountNotice =>
      'Uses your local Antigravity CLI Google Account / Keyring session and subscription quota.';

  @override
  String get agyConfigCliOverrideLabel => 'CLI executable override (optional)';

  @override
  String get agyConfigCliOverrideHint => 'agy (auto-detected from PATH)';

  @override
  String get agyConfigErrMissingKey =>
      'Enter a Gemini API key to use custom API mode.';

  @override
  String get agyConfigErrInvalidUrl =>
      'Base URL must be a valid http:// or https:// URL.';

  @override
  String agyConfigConnectedStatus(String agentName, String protocolVersion) {
    return 'Connected to $agentName (ACP v$protocolVersion)';
  }

  @override
  String get agyConfigHandshakeFailed => 'ACP handshake failed.';

  @override
  String get agyConfigTestConnection => 'Test connection';

  @override
  String get customAgentAddTitle => 'Add Custom ACP Agent';

  @override
  String customAgentConfigureTitle(String agentName) {
    return 'Configure $agentName';
  }

  @override
  String get customAgentSubtitle => 'Connect any stdio JSON-RPC 2.0 ACP server';

  @override
  String get customAgentNameHint => 'e.g. Claude Code (ACP)';

  @override
  String get customAgentExecutableLabel => 'Executable';

  @override
  String get customAgentArgumentsLabel => 'Arguments';

  @override
  String get customAgentEnvLabel => 'Environment variables (optional)';

  @override
  String get customAgentEnvHint => 'KEY=VALUE (one per line)';

  @override
  String customAgentHandshakeOk(String protocolVersion) {
    return 'Handshake OK · ACP v$protocolVersion';
  }

  @override
  String customAgentHandshakeConfigOptions(int count) {
    return ' · $count configOptions';
  }

  @override
  String get customAgentHandshakeFailed => 'Handshake failed';

  @override
  String get customAgentTestHandshake => 'Test handshake';

  @override
  String get customAgentSave => 'Save agent';

  @override
  String agentAuthTitle(String adapterName) {
    return 'Sign in to $adapterName';
  }

  @override
  String get agentAuthSubtitle => 'Choose an authentication method';

  @override
  String agentAuthSignedInWithTier(String tier) {
    return 'Currently signed in ($tier)';
  }

  @override
  String get agentAuthSignedIn => 'Currently signed in';

  @override
  String get agentAuthApiKeyHint =>
      'Paste API key (or leave blank to use environment variable)';

  @override
  String get agentAuthVerifyingKey => 'Verifying API key…';

  @override
  String get agentAuthOpeningBrowser =>
      'Opening your default browser to complete sign-in…';

  @override
  String agentAuthFallbackDeviceCode(String methodName) {
    return 'Browser didn’t open? Switch to $methodName →';
  }

  @override
  String get agentAuthContinue => 'Continue →';

  @override
  String get agentAuthCompleteInBrowser => 'Complete sign-in in your browser';

  @override
  String get agentAuthCopyCode => 'Copy code';

  @override
  String get agentAuthOpenInBrowser => 'Open in browser';

  @override
  String get agentAuthLinkCopied => 'Link copied';

  @override
  String get agentAuthCopyLink => 'Copy link';

  @override
  String get agentAuthMethodChatGptDeviceName => 'ChatGPT (device code)';

  @override
  String get agentAuthMethodChatGptDeviceDesc =>
      'Sign in to ChatGPT by opening a verification page and entering a one-time code.';

  @override
  String get agentAuthMethodGrokBrowserName => 'Grok Subscription (Browser)';

  @override
  String get agentAuthMethodGrokBrowserDesc =>
      'Sign in with your Grok / X account in the browser.';

  @override
  String get agentAuthMethodGrokDeviceName => 'Grok (device code)';

  @override
  String get agentAuthMethodGrokDeviceDesc =>
      'Sign in to Grok by opening a verification page and entering a one-time code.';

  @override
  String get agentAuthMethodChatGptOAuthName => 'ChatGPT Subscription (OAuth)';

  @override
  String get agentAuthMethodChatGptOAuthDesc =>
      'Sign in with your ChatGPT Plus / Pro account in the browser.';

  @override
  String get agentAuthMethodOpenAiKeyName => 'OpenAI API Key';

  @override
  String get agentAuthMethodOpenAiKeyDesc =>
      'Use a pay-as-you-go OPENAI_API_KEY from your environment or input.';

  @override
  String agentAuthMethodGenericName(String adapterName) {
    return 'Sign in with $adapterName';
  }

  @override
  String get agentAuthMethodGenericDesc => 'Authenticate via ACP.';

  @override
  String promptQueueCount(int count) {
    return 'Queued ($count)';
  }

  @override
  String promptQueuePausedWithReason(String reason) {
    return 'Paused · $reason';
  }

  @override
  String get promptQueuePaused => 'Paused';

  @override
  String get promptQueueAutoSendsHint =>
      'Auto-sends after current turn finishes';

  @override
  String get promptQueueResume => 'Resume queue';

  @override
  String promptQueueAttachedOne(String name) {
    return 'Attached: $name';
  }

  @override
  String promptQueueAttachedMany(int count) {
    return 'Attached context ($count items)';
  }

  @override
  String promptQueueFileCountOne(int count) {
    return '$count file';
  }

  @override
  String promptQueueFileCountMany(int count) {
    return '$count files';
  }

  @override
  String get promptQueueEditTooltip => 'Edit in composer';

  @override
  String get promptQueueRemoveTooltip => 'Remove from queue';

  @override
  String get promptQueueReasonCancelled => 'Turn cancelled';

  @override
  String get promptQueueReasonError => 'Turn failed';

  @override
  String get promptQueueReasonPermission => 'Awaiting approval';

  @override
  String get promptQueueReasonQuestion => 'Awaiting answer';

  @override
  String get promptQueueReasonRestored => 'Restored';

  @override
  String get composerAddContextHeading => 'ADD CONTEXT';

  @override
  String get composerRefFileOrFolder => 'Reference file or folder';

  @override
  String get composerImagesPickerLabel => 'Images';

  @override
  String get composerAttachImageConfirm => 'Attach Image';

  @override
  String get composerAttachFileConfirm => 'Attach File';

  @override
  String get composerAttachFolderConfirm => 'Attach Folder';

  @override
  String get composerNoFolderSubtitle =>
      'Start a general session without a project folder';

  @override
  String get composerOpenAnotherFolder => 'Open another folder…';

  @override
  String get composerDefaultModelDesc => 'Default model';

  @override
  String get composerNextPromptTag => 'Next prompt';

  @override
  String composerModelMenuHeading(String agentName) {
    return 'MODEL · $agentName';
  }

  @override
  String composerModelsAvailable(int count) {
    return '$count available';
  }

  @override
  String composerEffortMenuHeading(String agentName) {
    return 'REASONING EFFORT · $agentName';
  }

  @override
  String composerEffortLevelsCount(int count) {
    return '$count levels';
  }

  @override
  String get composerFastModeTitle => 'Fast mode';

  @override
  String get composerFastModeSubtitle => 'Lower latency · priority tier';

  @override
  String get composerBypassPermissionsDesc =>
      'Auto-approve all edits, commands, and computer use actions without asking.';

  @override
  String get composerApprovalLevelHeading => 'APPROVAL LEVEL';

  @override
  String get composerWorkflowHeading => 'WORKFLOW';

  @override
  String get composerPlanWorkflowTitle => 'Plan workflow';

  @override
  String get composerPlanWorkflowSubtitle =>
      'Draft a structured plan before applying edits.';

  @override
  String get composerHintPrivateShell =>
      'Run private local command (hidden from agent)…';

  @override
  String get composerHintSharedShell =>
      'Run shell command (output shared with agent on next prompt)…';

  @override
  String get composerHintAwaitingPermission =>
      'Agent is awaiting permission… (draft & queue next prompt)';

  @override
  String get composerHintHero =>
      'Describe a feature, inspect a repo, or start a conversation…';

  @override
  String composerHintDocked(String agentName) {
    return 'Follow up with $agentName… (/ commands, @ files, ! shell)';
  }

  @override
  String get composerHintResponding => 'Agent is responding…';

  @override
  String get composerSteerActionWord => 'steer';

  @override
  String get composerInterruptActionWord => 'interrupt & send';

  @override
  String composerBusyHintSteer(String steerWord, String modEnter) {
    return 'Draft follow-up… (Enter to $steerWord · $modEnter to queue)';
  }

  @override
  String composerBusyHintQueue(String modEnter, String steerWord) {
    return 'Queue a follow-up… (Enter to queue · $modEnter to $steerWord)';
  }

  @override
  String composerFocusModeExpandTooltip(String shortcut) {
    return 'Focus mode — expand & live preview ($shortcut)';
  }

  @override
  String get composerFocusModeLabel => 'Focus mode';

  @override
  String get composerReturnToEditorTooltip => 'Return to Markdown editor';

  @override
  String get composerPreviewMarkdownTooltip =>
      'Preview formatted Markdown (LaTeX, Mermaid, code)';

  @override
  String get composerNothingToPreview => 'Nothing to preview yet.';

  @override
  String get composerLocalShellPill => '!! Local shell';

  @override
  String get composerSharedShellPill => '! Shell';

  @override
  String get composerLocalShellSubtitle => 'Private · hidden from agent';

  @override
  String get composerSharedShellSubtitle => 'Shared with agent on next prompt';

  @override
  String get composerSwitchToSharedShellTooltip =>
      'Click to switch to ! (shared with agent)';

  @override
  String get composerSwitchToLocalShellTooltip =>
      'Click to switch to !! (private local-only)';

  @override
  String get composerExitShellTooltip => 'Exit shell mode (Esc)';

  @override
  String composerExitModeTooltip(String modeLabel) {
    return 'Exit $modeLabel (Esc)';
  }

  @override
  String composerModelBusyTooltip(String agentName, String display) {
    return '$agentName · $display (changes apply next prompt)';
  }

  @override
  String composerEffortFastTooltip(String optName, String currentLabel) {
    return '$optName: $currentLabel · Fast mode ON';
  }

  @override
  String composerWorkflowPlanTooltip(String label) {
    return 'Workflow: Plan ($label)';
  }

  @override
  String composerApprovalLevelTooltip(String label) {
    return 'Approval level: $label';
  }

  @override
  String composerModeWithPlan(String label) {
    return '$label · Plan';
  }

  @override
  String composerContextTooltipClickable(
    String usedText,
    String totalText,
    String pct,
  ) {
    return 'Context: $usedText / $totalText ($pct%) · Click to inspect Usage';
  }

  @override
  String composerContextTooltip(String usedText, String totalText, String pct) {
    return 'Context: $usedText / $totalText ($pct%)';
  }

  @override
  String get composerNoFolderAttachedTooltip =>
      'No folder attached — click to choose a workspace';

  @override
  String get composerRunLocalShellTooltip =>
      'Run local command (hidden from agent)';

  @override
  String get composerRunSharedShellTooltip =>
      'Run shell command (shared with agent)';

  @override
  String get composerSteerButton => 'Steer';

  @override
  String get composerSendNowButton => 'Send now';

  @override
  String composerSteerTooltip(String shortcut) {
    return 'Steer active turn ($shortcut)';
  }

  @override
  String composerInterruptSendTooltip(String shortcut) {
    return 'Interrupt active turn & send immediately ($shortcut)';
  }

  @override
  String get composerQueueButton => 'Queue';

  @override
  String composerQueueTooltip(String shortcut) {
    return 'Queue follow-up ($shortcut)';
  }

  @override
  String get composerStopTurnTooltip => 'Stop active turn';

  @override
  String get webChipCopiedUrlTooltip => 'Copied URL';

  @override
  String get webChipCopyUrlTooltip => 'Copy URL';

  @override
  String get webChipRefreshLiveTooltip => 'Refresh live info';

  @override
  String get webChipCollapseCardTooltip => 'Collapse card';

  @override
  String get webChipFetchingWithBrowser =>
      'Fetching live details with built-in browser session…';

  @override
  String get webChipFetchingPreview => 'Fetching live preview…';

  @override
  String get webChipVerifyInBrowser =>
      'Complete verification in Built-in Browser.';

  @override
  String get webChipSignInForDetails =>
      'Sign in once in Built-in Browser for live details.';

  @override
  String get webChipProvenancePublic => 'Public';

  @override
  String get webChipOpenInBuiltInTooltip => 'Open in Polyglot Built-in Browser';

  @override
  String webChipPipelineStatus(String status) {
    return 'Pipeline: $status';
  }

  @override
  String toolSourceCountOne(int count) {
    return '$count source';
  }

  @override
  String toolSourceCountMany(int count) {
    return '$count sources';
  }

  @override
  String get toolReviewAction => 'Review ↗';

  @override
  String get toolCopyOutputTooltip => 'Copy output';

  @override
  String get toolErrorOutputBadge => 'ERROR OUTPUT';

  @override
  String get toolOutputBadge => 'OUTPUT';

  @override
  String toolScheduleRecurringCron(String timingLabel) {
    return 'Recurring cron · $timingLabel';
  }

  @override
  String toolScheduleOneShotTimer(String timingLabel) {
    return 'One-shot timer · $timingLabel';
  }

  @override
  String get toolCopyWakeupPromptTooltip => 'Copy wakeup prompt';

  @override
  String get toolWakeupPromptBadge => 'WAKEUP PROMPT';

  @override
  String get toolSearchTitleFallback => 'Search';

  @override
  String get toolCopyQueryTooltip => 'Copy query';

  @override
  String toolSourcesHeading(int count) {
    return 'SOURCES ($count)';
  }

  @override
  String get toolKindRead => 'READ';

  @override
  String get toolKindEdit => 'EDIT';

  @override
  String get toolKindDelete => 'DELETE';

  @override
  String get toolKindRun => 'RUN';

  @override
  String get toolKindSearch => 'SEARCH';

  @override
  String get toolKindFetch => 'FETCH';

  @override
  String get toolKindThink => 'THINK';

  @override
  String toolSearchMetaMode(String mode) {
    return 'mode: $mode';
  }

  @override
  String toolSearchMetaDomain(String domain) {
    return 'domain: $domain';
  }

  @override
  String toolSearchMetaFrom(String fromDate) {
    return 'from $fromDate';
  }

  @override
  String toolSearchMetaTo(String toDate) {
    return 'to $toDate';
  }

  @override
  String toolSearchMetaLimit(int limit) {
    return 'limit: $limit';
  }

  @override
  String get toolScheduleBadgeCron => 'CRON';

  @override
  String get toolScheduleBadgeTimer => 'TIMER';

  @override
  String get toolScheduleFallbackTiming => 'Scheduled';

  @override
  String get toolSchedulePillDaemon => 'DAEMON';

  @override
  String get toolSchedulePillCancelOnReply => 'CANCEL ON REPLY';

  @override
  String toolSchedulePillMax(int maxIterations) {
    return 'MAX $maxIterations';
  }

  @override
  String toolScheduleSummaryCron(String timingLabel) {
    return 'Cron $timingLabel';
  }

  @override
  String toolScheduleSummaryWait(String timingLabel) {
    return 'Wait $timingLabel';
  }

  @override
  String get toolScheduleChipCancelMsg => 'cancel on message';

  @override
  String toolScheduleChipCancelCond(String cond) {
    return 'cancel on $cond';
  }

  @override
  String get toolScheduleChipDaemon => 'daemon';

  @override
  String get toolScheduleChipExactTiming => 'exact timing';

  @override
  String toolScheduleChipMaxRunsOne(int count) {
    return 'max $count run';
  }

  @override
  String toolScheduleChipMaxRunsMany(int count) {
    return 'max $count runs';
  }

  @override
  String transcriptStatIn(String count) {
    return '↑ $count in';
  }

  @override
  String transcriptStatOut(String count) {
    return '↓ $count out';
  }

  @override
  String transcriptStatCached(String count) {
    return '$count cached';
  }

  @override
  String transcriptStatThought(String count) {
    return '$count thought';
  }

  @override
  String transcriptStatTok(String count) {
    return '$count tok';
  }

  @override
  String get transcriptQuoteTurnTooltip => 'Quote & comment on this turn';

  @override
  String get transcriptCopyTurnTooltip => 'Copy turn output';

  @override
  String get transcriptSourceSessionDeleted => '(source session deleted)';

  @override
  String transcriptRefSessionDeleted(String displayName) {
    return 'Referenced session was deleted: $displayName';
  }

  @override
  String transcriptOpenRefSession(String displayName) {
    return 'Open referenced session: $displayName';
  }

  @override
  String get transcriptImageLightbox => 'Lightbox';

  @override
  String get transcriptSenderYou => 'You';

  @override
  String get transcriptSteeredBadge => 'Steered';

  @override
  String transcriptSkillBadge(String label) {
    return 'SKILL · $label';
  }

  @override
  String get transcriptCompatBadge => 'Compat';

  @override
  String get transcriptGoalBadge => 'GOAL';

  @override
  String get transcriptCopiedPromptTooltip => 'Copied prompt';

  @override
  String get transcriptCopyPromptTooltip => 'Copy prompt';

  @override
  String get transcriptShellRunning => 'Running…';

  @override
  String transcriptShellExitCode(String code) {
    return 'exit $code';
  }

  @override
  String get transcriptShellLocalOnly => '!! Local only';

  @override
  String get transcriptShellShared => '! Shared with agent';

  @override
  String get transcriptShellQueued => '! Queued for agent';

  @override
  String get transcriptShellStopTooltip => 'Stop running command';

  @override
  String get transcriptShellQuoteTooltip =>
      'Quote command output into composer';

  @override
  String get transcriptSwitchedProvider => 'Switched provider';

  @override
  String transcriptThoughtFor(int seconds) {
    return 'Thought for ${seconds}s';
  }

  @override
  String transcriptThinkingSeconds(int seconds) {
    return 'Thinking… (${seconds}s)';
  }

  @override
  String get transcriptGoalCompleted => 'Goal completed';

  @override
  String get transcriptGoalCancelled => 'Goal cancelled';

  @override
  String get transcriptConnectingAgent => 'Connecting to agent…';

  @override
  String transcriptPlanningGoal(String subSuffix, String stop) {
    return 'Planning goal$subSuffix… ($stop to stop)';
  }

  @override
  String transcriptVerifyingGoal(String subSuffix, String stop) {
    return 'Verifying goal completion$subSuffix… ($stop to stop)';
  }

  @override
  String transcriptRunningGoalStep(String sub, String stop) {
    return 'Running goal ($sub)… ($stop to stop)';
  }

  @override
  String transcriptRunningGoalAuto(String stop) {
    return 'Running goal autonomously… ($stop to stop)';
  }

  @override
  String transcriptStreamingResponse(String stop) {
    return 'Streaming response… ($stop to stop)';
  }

  @override
  String get transcriptErrAuthRequired => 'Authentication required';

  @override
  String get transcriptErrAgentExited => 'Agent exited unexpectedly';

  @override
  String get transcriptErrConnection => 'Agent connection error';

  @override
  String get transcriptErrSignIn => 'Sign in…';

  @override
  String get transcriptErrOpenLog => 'Open Log';

  @override
  String get transcriptErrNetworkSettings => 'Network Settings';

  @override
  String transcriptErrProxyUnreachable(String url, String reason) {
    return 'In-app custom proxy ($url) is unreachable: $reason External browser OAuth uses your OS system proxy while the agent process uses this override — update or disable it in Network Settings, then retry.';
  }

  @override
  String transcriptErrProxyMismatch(String url, String shellUrl) {
    return 'In-app custom proxy ($url) differs from your shell proxy ($shellUrl). External browser OAuth uses your OS system proxy while the agent process uses this override — verify Network Settings if sign-in or requests fail.';
  }

  @override
  String transcriptErrProxyActiveNote(String url) {
    return 'Agent subprocess is using in-app proxy override ($url), while external browser OAuth follows your OS system proxy.';
  }

  @override
  String get settingsTabDesktopPet => 'Desktop Pet';

  @override
  String get settingsSubtitleDesktopPet =>
      '3D companion runtime, custom .pet.zip packs, Status HUD anchor, and auto-sleep';

  @override
  String get petCardRuntimeTitle => 'Companion Runtime';

  @override
  String get petCardRuntimeDesc =>
      'Launch the transparent Godot 4.7+ desktop companion that reacts live to your agents and opens Quick-Prompt right beside it.';

  @override
  String get petStatusConnected => 'CONNECTED';

  @override
  String get petStatusStarting => 'STARTING…';

  @override
  String get petStatusRunning => 'RUNNING';

  @override
  String get petStatusOff => 'OFF';

  @override
  String get petToggleEnableTitle => 'Enable Desktop Pet';

  @override
  String get petToggleEnableSubtitle =>
      'Auto-launch the companion when Polyglot starts and stream live agent states over local IPC';

  @override
  String get petBtnLaunch => 'Launch Pet';

  @override
  String get petBtnStop => 'Stop';

  @override
  String get petBtnRestart => 'Restart';

  @override
  String get petBtnResetPosition => 'Reset Position';

  @override
  String get petCardPackTitle => 'Character Pack';

  @override
  String get petCardPackDesc =>
      'Choose a .pet.zip bundle, unpacked pack folder, or standalone .glb / .vrm model. Leave blank to use the built-in Sample Fox.';

  @override
  String get petPackBuiltInName => 'Built-in Sample Fox';

  @override
  String get petPackBuiltInSub =>
      'Zero-dependency procedural 3D starter companion';

  @override
  String get petBtnChoosePack => 'Choose Pack…';

  @override
  String get petBtnChooseFolder => 'Choose Folder…';

  @override
  String get petBtnUseBuiltIn => 'Use Built-in Fox';

  @override
  String get petCardBehaviorTitle => 'Display & Rhythm';

  @override
  String get petCardBehaviorDesc =>
      'Tune performance, Status HUD placement, and idle rest timing. Changes apply live to a running pet.';

  @override
  String get petLabelPreset => 'Performance preset';

  @override
  String get petPresetEco => 'Eco';

  @override
  String get petPresetBalanced => 'Balanced';

  @override
  String get petPresetHigh => 'High';

  @override
  String get petLabelHudAnchor => 'Status HUD anchor';

  @override
  String get petAnchorAuto => 'Auto (Pack)';

  @override
  String get petAnchorHeadLeft => 'Head Left';

  @override
  String get petAnchorHeadRight => 'Head Right';

  @override
  String get petAnchorShoulderLeft => 'Shoulder';

  @override
  String get petAnchorBottomCenter => 'Bottom';

  @override
  String get petAnchorHidden => 'Hidden';

  @override
  String get petLabelAutoSleep => 'Auto-sleep when all sessions are idle';

  @override
  String get petSleepOff => 'Off';

  @override
  String petSleepMinutes(int minutes) {
    return '$minutes min';
  }

  @override
  String get petTipSpatialWorkflow =>
      'Tip: Drag the pet anywhere (position is remembered), click the Status HUD to open Quick-Prompt right beside it, or drop files onto the pet to attach them directly.';

  @override
  String get petCardAdvancedTitle => 'Runtime Paths & Overrides';

  @override
  String get petCardAdvancedDesc =>
      'Auto-discovered by default (including WinGet, Scoop, Homebrew, and /Applications). Override only if needed.';

  @override
  String get petLabelGodotPath => 'Godot 4.7+ executable';

  @override
  String get petHintGodotAuto => 'Auto-detect Godot executable';

  @override
  String get petLabelRuntimePath => 'pet_runtime/ project directory';

  @override
  String get petHintRuntimeAuto => 'Auto-detect pet_runtime/ directory';

  @override
  String get petLabelHudScriptPath => 'Custom Status HUD script (.gd)';

  @override
  String get petHintHudScriptAuto =>
      'Inherit from pack pet.json or built-in HUD';

  @override
  String get petBadgeDetected => 'DETECTED';

  @override
  String get petBadgeMissing => 'MISSING';

  @override
  String get petGodotMissingBanner =>
      'Godot 4.7+ was not found automatically. Install Godot or pick its binary below.';

  @override
  String get petBtnCopyInstallCmd => 'Copy Install Command';

  @override
  String get petBtnBrowse => 'Browse…';

  @override
  String petNoticeCopiedCmd(String cmd) {
    return 'Copied install command: $cmd';
  }

  @override
  String get petNoticePackUpdated => 'Character pack updated.';

  @override
  String get petNoticePositionReset =>
      'Window position reset to default corner.';

  @override
  String get petNoticeRestarted => 'Desktop pet restarted.';

  @override
  String get petNoticeLaunchFailed => 'Could not launch desktop pet.';

  @override
  String get permissionAllowOnce => 'Allow';

  @override
  String get permissionAllowAlways => 'Always Allow';

  @override
  String get permissionDeny => 'Deny';

  @override
  String get petDropzoneHint =>
      'Drop a .pet.zip, .vrm, .glb, or pack folder anywhere on this window to switch live';

  @override
  String get petLabelRecentPacks => 'Installed & recent packs';

  @override
  String get petLabelEmotePreview => 'Preview emotes live';

  @override
  String get petLabelScale => 'Companion size';

  @override
  String get petAlwaysOnTopTitle => 'Always on top';

  @override
  String get petAlwaysOnTopSubtitle =>
      'Keep the floating companion above other desktop windows';

  @override
  String get petCardAudioTitle => 'Audio & Notification Chimes';

  @override
  String get petCardAudioDesc =>
      'Optional sound cues for permission prompts, long task completions, and wake-ups. Off by default.';

  @override
  String get petAudioEnableTitle => 'Enable audio cues';

  @override
  String get petAudioEnableSubtitle =>
      'Uses pack-bundled voice/SFX clips when available, or a soft built-in chime';

  @override
  String get petAudioMuteFocusedTitle => 'Quiet while Polyglot is focused';

  @override
  String get petAudioMuteFocusedSubtitle =>
      'Only chime when you are working in another app';

  @override
  String get petLabelAudioVolume => 'Volume';

  @override
  String get petBtnTestChime => 'Test Chime';

  @override
  String get petBadgePackAudio => 'PACK AUDIO';

  @override
  String get petBadgeSoftChime => 'SOFT CHIME';

  @override
  String get petNoticeSwitchedLive =>
      'Switched companion live without restart.';

  @override
  String transcriptFromSessionBadge(String title) {
    return 'From session: $title';
  }

  @override
  String transcriptFromSessionTooltip(int depth) {
    return 'Jump to originating session · Depth $depth';
  }

  @override
  String get transcriptFromSessionDeletedTooltip =>
      'Originating session was deleted';

  @override
  String get settingsCrossSessionHeading => 'CROSS-SESSION ORCHESTRATION';

  @override
  String get settingsCrossSessionEnableTitle =>
      'Allow agents to message sibling sessions';

  @override
  String get settingsCrossSessionEnableSubtitle =>
      'Enables polyglot_send_to_session over the local control API with cycle and recursion depth guards.';

  @override
  String get settingsCrossSessionPolicyTitle => 'Approval policy';

  @override
  String get settingsCrossSessionPolicySubtitle =>
      'Controls whether Polyglot asks before an agent triggers a turn in another session.';

  @override
  String get settingsCrossSessionPolicyAlwaysAsk => 'Always ask';

  @override
  String get settingsCrossSessionPolicySameProject => 'Same project';

  @override
  String get settingsCrossSessionPolicyAllowAll => 'Allow all';

  @override
  String get settingsCrossSessionMaxDepthTitle => 'Max delegation depth';

  @override
  String get settingsCrossSessionMaxDepthSubtitle =>
      'Caps chained cross-session hops (e.g. A → B → C) to prevent runaway loops.';

  @override
  String get crossSessionApprovalBadge => 'DISPATCH';

  @override
  String crossSessionApprovalTitle(String target) {
    return 'Send prompt to $target';
  }

  @override
  String crossSessionApprovalCreateTitle(String target) {
    return 'Create & start session in $target';
  }

  @override
  String crossSessionApprovalFrom(String caller) {
    return 'From: $caller';
  }

  @override
  String crossSessionApprovalDepth(int depth, int max) {
    return 'Depth $depth/$max';
  }

  @override
  String get crossSessionApprovalAllowOnce => 'Allow once';

  @override
  String get crossSessionApprovalAllowProject => 'Allow in project';

  @override
  String get crossSessionApprovalAllowAll => 'Always allow';

  @override
  String get crossSessionApprovalDeny => 'Deny';

  @override
  String crossSessionApprovalMorePending(int count) {
    return '+$count more';
  }

  @override
  String get settingsTabRelay => 'Remote Relay';

  @override
  String get settingsSubtitleRelay =>
      'Pair with a self-hosted polyglot-server Hub for cross-device C2C session mirroring and control';

  @override
  String get relayConnectionEyebrow => 'HUB CONNECTION';

  @override
  String get relayConnectionTitle => 'Self-Hosted Relay Server';

  @override
  String get relayConnectionDesc =>
      'Connect outbound over WebSocket to a polyglot-server Hub. No inbound router ports required.';

  @override
  String get relayStatusDisconnected => 'Disconnected';

  @override
  String get relayStatusConnecting => 'Connecting';

  @override
  String get relayStatusConnected => 'Connected';

  @override
  String get relayStatusError => 'Error';

  @override
  String get relayServerUrlHint => 'http://127.0.0.1:8787';

  @override
  String get relayPairingCodeHint => 'Pairing code (e.g. ABCD-1234)';

  @override
  String get relayDeviceNameHint => 'Device name (optional)';

  @override
  String get relayTestButton => 'Test';

  @override
  String get relayPairAndConnectButton => 'Pair & Connect';

  @override
  String get relayConnectButton => 'Connect';

  @override
  String get relayDisconnectButton => 'Disconnect';

  @override
  String get relayUnpairButton => 'Unpair';

  @override
  String get relayShareNodeTitle => 'Share this desktop as a Node';

  @override
  String get relayShareNodeSubtitle =>
      'Advertise local projects, sessions, and approvals to other paired devices on the Hub.';

  @override
  String get relayIrohRelayUrlTitle => 'Direct P2P Relay (iroh, optional)';

  @override
  String get relayIrohRelayUrlSubtitle =>
      'Self-hosted https:// iroh-relay URL for direct QUIC UDP hole-punching. Leave empty to disable.';

  @override
  String get relayIrohRelayUrlHint => 'https://relay.example.com';

  @override
  String get relayIrohRelayUrlSaveButton => 'Save';

  @override
  String get relayIrohRelayUrlSavedNotice =>
      'Direct P2P iroh relay URL updated.';

  @override
  String get relayIrohRelayUrlInvalidError =>
      'Enter an https:// URL with a valid host, or leave empty to disable.';

  @override
  String relayPairedAs(String deviceName, String deviceId) {
    return 'Paired as $deviceName ($deviceId)';
  }

  @override
  String relayHealthOk(String version, int protocolVersion, int onlineNodes) {
    return 'Hub reachable ($version, protocol v$protocolVersion, $onlineNodes online nodes)';
  }

  @override
  String get relayNodesEyebrow => 'PEER DEVICES';

  @override
  String get relayNodesTitle => 'Connected Peer Devices';

  @override
  String get relayNodesDesc =>
      'Online devices connected to your Relay Hub. Create and manage remote sessions directly in the main workspace.';

  @override
  String get relayRefreshNodesButton => 'Refresh';

  @override
  String get relayNoRemoteNodes => 'No peer Nodes are online on this Hub yet.';

  @override
  String relayNodeSessionsCount(int count) {
    return '$count sessions';
  }

  @override
  String get relayInspectButton => 'Inspect';

  @override
  String get relayUnsubscribeButton => 'Close';

  @override
  String get relayRemotePromptHint => 'Send a prompt to this remote session…';

  @override
  String get relaySendPromptButton => 'Send';

  @override
  String get relayCancelTurnButton => 'Stop';

  @override
  String get relayPendingApprovalTitle => 'Pending Remote Approval';

  @override
  String get relayNoTranscriptEntries =>
      'Subscribed — waiting for transcript entries…';

  @override
  String get relayGenerateCodeButton => 'New Pairing Code';

  @override
  String get relayCopyCodeButton => 'Copy';

  @override
  String get relayCodeCopiedNotice => 'Pairing code copied to clipboard.';

  @override
  String get relayGeneratedCodeLabel =>
      'Single-use pairing code for another device:';

  @override
  String get sidebarRemoteNodes => 'REMOTE NODES';

  @override
  String get relayOpenInWorkspaceButton => 'Open';

  @override
  String get relayNewRemoteSessionButton => 'New Session';

  @override
  String relayNewRemoteSessionTooltip(String nodeName) {
    return 'New session on $nodeName';
  }

  @override
  String relayRemoteOriginTooltip(String nodeName) {
    return 'Remote node: $nodeName';
  }

  @override
  String get composerLocalDevice => 'This device';

  @override
  String get composerTargetDeviceTooltip =>
      'Choose target device (this device or a remote node)';

  @override
  String composerRemoteUplinkPill(String nodeName) {
    return '$nodeName';
  }

  @override
  String get composerRemoteUplinkSubtitle => 'Creating remote session';

  @override
  String get composerExitRemoteTooltip => 'Return to this device';

  @override
  String composerHintRemoteHero(String nodeName) {
    return 'Send a prompt to $nodeName to start a remote session…';
  }

  @override
  String get composerSearchWorkspaceHint =>
      'Search devices, projects, or folders…';

  @override
  String get composerRemoteProjectsHeading => 'REMOTE PROJECTS';

  @override
  String get composerNoMatchingWorkspaces => 'No matching projects or folders';

  @override
  String get composerRemoteNoProjects =>
      'No shared projects on this device yet';

  @override
  String composerMoreDevicesPill(int count) {
    return '+$count more';
  }

  @override
  String composerAllDevicesButton(int count) {
    return 'All devices ($count)';
  }

  @override
  String get composerMatchingDevicesHeading => 'DEVICES';

  @override
  String get remoteNodesDialogTitle => 'Remote Devices';

  @override
  String remoteNodesDialogSubtitle(int onlineCount, int totalCount) {
    return '$onlineCount online · $totalCount total';
  }

  @override
  String remoteNodesDialogMatching(int matchCount, int totalCount) {
    return '$matchCount of $totalCount devices';
  }

  @override
  String get remoteNodesSearchHint => 'Search devices, platforms, or projects…';

  @override
  String get remoteNodesNoMatches => 'No matching remote devices';

  @override
  String remoteNodesProjectsCount(int count) {
    return '$count projects';
  }

  @override
  String remoteNodesSessionsCount(int count) {
    return '$count sessions';
  }

  @override
  String sidebarAllRemoteNodesCount(int count) {
    return 'View all $count devices…';
  }

  @override
  String sidebarMoreRemoteProjectsCount(int count) {
    return '+$count more remote projects…';
  }

  @override
  String get settingsOpenSourceLicenses => 'Open Source Licenses';

  @override
  String get settingsBranchingHeading => 'MULTI-AGENT & SIDE BRANCHES';

  @override
  String get settingsBranchingDesc =>
      'Configure default reply handling for parallel dispatch and autonomous side-branch orchestration.';

  @override
  String get settingsBroadcastSingleRoundTitle =>
      'Default to 1-round broadcast dispatch';

  @override
  String get settingsBroadcastSingleRoundDesc =>
      'Automatically exit Broadcast mode back to single-agent mainline chat after sending one round.';

  @override
  String get settingsDefaultBranchReturnPolicyTitle =>
      'Default dispatch behavior';

  @override
  String get settingsDefaultBranchReturnPolicyDesc =>
      'Choose where parallel replies go by default. Broadcast closes automatically after each send.';

  @override
  String get settingsAgentAutonomousBranchingTitle =>
      'Allow agents to fan out & return branches';

  @override
  String get settingsAgentAutonomousBranchingDesc =>
      'Expose polyglot_branch_fanout, polyglot_branch_peek, and polyglot_branch_return MCP tools with protocol guidance.';

  @override
  String get branchPolicyDirect => 'Auto-land';

  @override
  String get branchPolicyDirectDesc =>
      'Single-turn direct return onto mainline';

  @override
  String get branchPolicyManual => 'Compare';

  @override
  String get branchPolicyManualDesc =>
      'Keep open as side branches for multi-select adoption';

  @override
  String get branchPolicyAgentDecided => 'Agent decides';

  @override
  String get branchPolicyAgentDecidedDesc =>
      'Branch agent explores and calls return when ready';

  @override
  String get composerBroadcastTitle => 'BROADCAST';

  @override
  String get composerBroadcastTooltip =>
      'Broadcast prompt to multiple agents in parallel';

  @override
  String get composerBroadcastExitTooltip => 'Exit broadcast mode';

  @override
  String get composerBroadcastTargetsHint => 'Select 1–4 agents';

  @override
  String get composerBroadcastOneRound => '1-round';

  @override
  String get composerBroadcastOneRoundTooltip =>
      'Exit broadcast mode automatically after this turn';

  @override
  String get composerBroadcastSticky => 'Stay on';

  @override
  String get composerBroadcastStickyTooltip =>
      'Keep broadcast mode active for follow-up turns';

  @override
  String composerBroadcastSendToCount(int count) {
    return 'Broadcast to $count agents';
  }

  @override
  String branchStripHeaderCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count side branches',
      one: '1 side branch',
    );
    return '$_temp0';
  }

  @override
  String get branchStripCompare => 'Compare';

  @override
  String get branchStripSingleView => 'Single';

  @override
  String get branchStripAdopt => 'Adopt';

  @override
  String get branchStripAlsoLand => 'Also land';

  @override
  String branchStripLandSelected(int count) {
    return 'Land selected ($count)';
  }

  @override
  String branchStripLandAll(int count) {
    return 'Land all ($count)';
  }

  @override
  String get branchStripReplaceAdopted => 'Replace adopted';

  @override
  String get branchStripRelandUpdated => 'Update on main';

  @override
  String get branchStripAdopted => 'Adopted';

  @override
  String get branchStripAutoLanded => 'Auto-landed';

  @override
  String get branchStripReturnedByAgent => 'Returned by agent';

  @override
  String get branchStripAgentManaged => 'Agent decides';

  @override
  String get branchStripAwaitingAgentReturn => 'Awaiting agent return';

  @override
  String get branchStripStreaming => 'Streaming…';

  @override
  String get branchStripUpdated => 'Updated';

  @override
  String get branchStripPruned => 'Pruned';

  @override
  String get branchStripPruneTooltip => 'Prune branch';

  @override
  String get branchStripRestoreTooltip => 'Restore branch';

  @override
  String get branchStripCancelTooltip => 'Stop branch turn';

  @override
  String get branchStripFollowUpHint => 'Follow up in this branch…';

  @override
  String get branchStripSendFollowUpTooltip => 'Send branch follow-up';

  @override
  String get branchStripEmptyWaiting => 'Waiting for response…';

  @override
  String get branchStripOpenGraphTooltip => 'Inspect in Turn Graph';

  @override
  String branchProvenanceLandedFrom(String branchLabel) {
    return 'Landed from $branchLabel';
  }

  @override
  String get branchProvenanceInspect => 'Inspect branch';

  @override
  String get turnGraphTabTitle => 'Turn Graph';

  @override
  String get turnGraphOpenTooltip => 'Open Turn Graph';

  @override
  String get turnGraphHeading => 'TURN GRAPH';

  @override
  String turnGraphEpochLabel(int epoch) {
    return 'EPOCH $epoch';
  }

  @override
  String turnGraphActiveCount(int count) {
    return '$count OPEN';
  }

  @override
  String get turnGraphShowDetachedTooltip => 'Show detached & pruned history';

  @override
  String get turnGraphHideDetachedTooltip => 'Hide detached & pruned history';

  @override
  String get turnGraphBroadcastToggleTooltip => 'Broadcast to multiple agents';

  @override
  String get turnGraphBroadcastPromptHint =>
      'Broadcast prompt to selected agents…';

  @override
  String get turnGraphBroadcastButton => 'Broadcast';

  @override
  String get turnGraphSearchHint => 'Search turns, branches, or #tags…';

  @override
  String get turnGraphFilterAll => 'All';

  @override
  String get turnGraphFilterActive => 'Open';

  @override
  String get turnGraphFilterLanded => 'Landed';

  @override
  String get turnGraphFilterPinned => 'Pinned';

  @override
  String get turnGraphFilterAllAgents => 'All agents';

  @override
  String turnGraphSelectedCount(int count) {
    return '$count selected';
  }

  @override
  String get turnGraphClearSelection => 'Clear';

  @override
  String get turnGraphUndoReset => 'Undo reset';

  @override
  String get turnGraphActionPin => 'Pin branch';

  @override
  String get turnGraphActionUnpin => 'Unpin branch';

  @override
  String get turnGraphActionRenameTag => 'Rename & tag';

  @override
  String get turnGraphActionFork => 'Fork side branch';

  @override
  String get turnGraphActionPeerPeek => 'Peer peek';

  @override
  String get turnGraphActionResetMainline => 'Reset mainline here';

  @override
  String get turnGraphActionJumpToTurn => 'Jump to turn';

  @override
  String get turnGraphActionMore => 'More actions';

  @override
  String get turnGraphEditTitleHint => 'Branch title';

  @override
  String get turnGraphEditTagsHint => 'Tags (comma separated)';

  @override
  String get turnGraphEditSave => 'Save';

  @override
  String get turnGraphEditCancel => 'Cancel';

  @override
  String get turnGraphInspectorTitle => 'Branch Inspector';

  @override
  String get turnGraphInspectorCloseTooltip => 'Close inspector';

  @override
  String turnGraphInspectorStalePill(int count) {
    return '+$count mainline turns since fork';
  }

  @override
  String get turnGraphInspectorWorktreeBadge => 'Worktree';

  @override
  String turnGraphInspectorSuppressedQuestions(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count interactive prompts skipped',
      one: '1 interactive prompt skipped',
    );
    return '$_temp0';
  }

  @override
  String turnGraphInspectorPeerSummary(int deltaCount, int siblingCount) {
    return 'Mainline +$deltaCount · $siblingCount sibling(s)';
  }

  @override
  String get turnGraphResetConfirmTitle => 'Reset mainline to this turn?';

  @override
  String get turnGraphResetConfirmBody =>
      'Subsequent mainline messages and derived side branches will be marked detached (soft tombstone). You can restore them with Undo reset.';

  @override
  String get turnGraphResetConfirmAction => 'Reset mainline';

  @override
  String get turnGraphEmptyTitle => 'No turns yet';

  @override
  String get turnGraphEmptySubtitle =>
      'Send a prompt or broadcast across agents to build the Turn Graph.';

  @override
  String get turnGraphNoMatchesTitle => 'No matching nodes';

  @override
  String get turnGraphNoMatchesSubtitle =>
      'Adjust your filter or search query to view branches.';

  @override
  String get turnGraphEarlierTurnLabel => 'Earlier turn';

  @override
  String get turnGraphLoadEarlierAction => 'Load earlier history';

  @override
  String get turnGraphFollowResume => 'Follow';

  @override
  String get turnGraphCrossPageMarker => '↑ earlier';

  @override
  String turnGraphBranchTurnsCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count turns',
      one: '1 turn',
    );
    return '$_temp0';
  }

  @override
  String get branchToolBadge => 'BRANCH';

  @override
  String get branchToolFanoutTitle => 'Parallel branch fan-out';

  @override
  String get branchToolReturnTitle => 'Returned branch to mainline';

  @override
  String get branchToolPeekTitle => 'Inspected mainline & sibling branches';

  @override
  String get branchToolTargetsLabel => 'Targets';

  @override
  String get branchToolReturnPolicyLabel => 'Return mode';

  @override
  String get branchToolBranchIdLabel => 'Branch';

  @override
  String get branchToolSummaryLabel => 'Summary';

  @override
  String get branchToolPromptLabel => 'Prompt';

  @override
  String get branchToolOpenGraphAction => 'Open in Turn Graph';

  @override
  String get branchStripSideBranch => 'Side branch';

  @override
  String get branchStripCollapseTooltip => 'Collapse branch card';

  @override
  String get branchStripSelectForLandTooltip => 'Select branch to land';

  @override
  String get turnGraphForkTargetLabel => 'Target agent';

  @override
  String get turnGraphForkPromptHint =>
      'Optional initial prompt for this branch…';

  @override
  String get turnGraphForkSubmit => 'Fork branch';

  @override
  String get turnGraphBatchLand => 'Land onto main';

  @override
  String get turnGraphBatchPrune => 'Prune';

  @override
  String turnGraphNoticeBroadcastLaunched(int count) {
    return 'Broadcast launched across $count branch(es).';
  }

  @override
  String turnGraphNoticeLandedBatch(int count) {
    return 'Landed $count branches onto mainline.';
  }

  @override
  String get turnGraphNoticeLandedSingle => 'Landed branch onto mainline.';

  @override
  String get turnGraphNoticeSwitchedAdopted =>
      'Replaced adopted reply on mainline.';

  @override
  String get turnGraphNoticeUpdatedMainline =>
      'Updated landed reply on mainline.';

  @override
  String turnGraphNoticeResetMainline(int epoch) {
    return 'Reset mainline to epoch $epoch.';
  }

  @override
  String get turnGraphNoticeUndidReset => 'Restored previous mainline epoch.';

  @override
  String get turnGraphNoticePruned => 'Pruned side branch.';

  @override
  String get turnGraphNoticeRestored => 'Restored side branch.';

  @override
  String get turnGraphNoticeUpdatedMeta => 'Updated branch metadata.';

  @override
  String turnGraphNoticeForked(String agent) {
    return 'Forked branch with $agent.';
  }

  @override
  String get turnGraphNoticeNoSession =>
      'Open a session to inspect its Turn Graph.';

  @override
  String get turnGraphExpandInspectorTooltip => 'Expand inspector';

  @override
  String get turnGraphCollapseInspectorTooltip => 'Compact inspector';

  @override
  String turnGraphNodeLandedPrefix(String agent) {
    return 'Landed · $agent';
  }

  @override
  String get branchModeDirect => 'Merge to mainline';

  @override
  String get branchModeDirectDesc =>
      'One reply each, auto-merged into mainline';

  @override
  String get branchModeSideBranches => 'Open side branches';

  @override
  String get branchModeSideBranchesDesc =>
      'Isolated multi-turn threads; merge manually or let agents return';

  @override
  String get broadcastAddSlot => 'Add model slot';

  @override
  String get broadcastSlotCountHint => 'Select 1–10 model slots';

  @override
  String broadcastHighConcurrencyWarning(int count) {
    return 'Running $count models concurrently may increase local CPU and API quota usage.';
  }

  @override
  String get broadcastSlotDefaultModel => 'Default model';

  @override
  String get broadcastSlotDefaultEffort => 'Default effort';

  @override
  String get broadcastSlotRemoveTooltip => 'Remove model slot';

  @override
  String get broadcastNoAvailableProviders =>
      'No installed providers available';

  @override
  String composerForkFromTurn(int turn) {
    return 'Forking from Turn $turn';
  }

  @override
  String get composerForkCreateIdle => 'Create idle branch';

  @override
  String get composerForkExitTooltip => 'Cancel fork';

  @override
  String composerForkSubmitCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Fork $count branches',
      one: 'Fork 1 branch',
    );
    return '$_temp0';
  }

  @override
  String get branchBypassConsentTitle => 'Parallel Branch Permissions';

  @override
  String get branchBypassConsentBody =>
      'Parallel side branches run non-interactively without blocking permission prompts:\n• Read-only branches automatically block file writes and mutating shell commands at the host boundary.\n• Write-enabled branches run strictly inside isolated Git worktrees so your main workspace stays untouched.';

  @override
  String get branchBypassConsentDontShowAgain => 'Don\'t show again';

  @override
  String get branchBypassConsentConfirm => 'Continue';

  @override
  String get branchBypassConsentCancel => 'Cancel';

  @override
  String branchMergedGroupTitle(String names) {
    return 'Merged · $names';
  }

  @override
  String get branchMergedViewSideBySide => 'Side by side';

  @override
  String get branchMergedViewStacked => 'Stacked';

  @override
  String get branchMergedInspectSource => 'View original branch';

  @override
  String get branchArchivedReadOnlyBadge => 'Merged to mainline · Read-only';

  @override
  String get branchActionReopen => 'Reopen branch';

  @override
  String get branchLandSummarizing => 'Summarizing…';

  @override
  String turnGraphSkippedTurnsPill(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count turns hidden',
      one: '1 turn hidden',
    );
    return '$_temp0';
  }

  @override
  String branchToolPeekTargetLabel(String target) {
    return 'Peeked peer · $target';
  }

  @override
  String get branchToolPeekSessionLabel => 'Target session';

  @override
  String get turnGraphResetUserConfirmBody =>
      'This prompt and all subsequent mainline turns and derived branches will be detached (soft tombstone), and the prompt text will be restored into the composer for editing. You can restore everything with Undo reset.';

  @override
  String get settingsTelemetryStatusBarTitle => 'Bottom telemetry status bar';

  @override
  String get settingsTelemetryStatusBarSubtitle =>
      'Show workspace, context budget, cache hit rate, live TPS, and Compact controls along the bottom edge.';

  @override
  String get settingsShowChainOfThoughtTitle => 'Show chain of thought';

  @override
  String get settingsShowChainOfThoughtSubtitle =>
      'Display model reasoning blocks in transcripts and side branches. Underlying traces stay stored when hidden.';

  @override
  String get toggleChainOfThoughtHideTooltip => 'Hide chain of thought';

  @override
  String get toggleChainOfThoughtShowTooltip => 'Show chain of thought';

  @override
  String get cmdToggleChainOfThought => 'Toggle Chain of Thought';

  @override
  String get statusBarNoWorkspace => 'No workspace';

  @override
  String get statusBarSelectWorkspace => 'Select workspace';

  @override
  String get statusBarCompacting => 'Compacting…';

  @override
  String get statusBarCompactAction => 'Compact';

  @override
  String get statusBarCompactTooltipRunning => 'Compaction in progress…';

  @override
  String get statusBarCompactTooltipReady => 'Compact conversation context now';

  @override
  String get statusBarCompactTooltipBusy =>
      'Wait for active turn to finish before compacting';

  @override
  String statusBarCacheLabel(String value) {
    return 'Cache $value';
  }

  @override
  String get compactionStatusRunning => 'Compacting context…';

  @override
  String get compactionStatusCompleted => 'Context compacted';

  @override
  String get compactionStatusFailed => 'Compaction failed';

  @override
  String get compactionStatusCancelled => 'Compaction cancelled';

  @override
  String get compactionTriggerAuto => 'Auto';

  @override
  String get compactionTriggerManual => 'Manual';

  @override
  String get compactionTriggerIdle => 'Idle';

  @override
  String get compactionShowSummary => 'Summary';

  @override
  String get compactionHideSummary => 'Hide summary';

  @override
  String get usageAutoCompactTitle => 'Auto-compact limit';

  @override
  String usageAutoCompactSubtitleModel(String model) {
    return 'Saved per model ($model). Automatically summarizes older turns once reached.';
  }

  @override
  String get usageAutoCompactPresetCustom => 'Custom';

  @override
  String usageAutoCompactPresetCustomActive(String value) {
    return 'Custom · $value';
  }

  @override
  String get statusBarCompactedPendingRefresh =>
      'Compacted · refreshes on next turn';

  @override
  String get usageAutoCompactCustomHint => 'e.g. 180k, 0.5m, or 35%';

  @override
  String get usageAutoCompactCustomApply => 'Apply';

  @override
  String get usageAutoCompactCustomInvalid =>
      'Enter tokens (≥ 4k, e.g. 180k) or percentage (5%–99%)';

  @override
  String get usageAutoCompactNativeBadge => 'Native support';

  @override
  String usageAutoCompactNativeTooltip(String provider, String envVar) {
    return '$provider honors this threshold via $envVar on fresh connections; post-turn auto-compaction applies immediately.';
  }

  @override
  String statusBarTooltipBudget(String used, String limit, String pct) {
    return 'Auto-compact budget: $used / $limit ($pct%)';
  }

  @override
  String statusBarTooltipBudgetPending(String limit) {
    return 'Auto-compact budget: $limit';
  }

  @override
  String statusBarTooltipCapacity(String used, String capacity, String pct) {
    return 'Model capacity: $used / $capacity ($pct%)';
  }

  @override
  String statusBarTooltipCapacityPending(String capacity) {
    return 'Model capacity: $capacity';
  }

  @override
  String get statusBarTooltipAwaitingUsage =>
      'Context window: awaiting usage report';

  @override
  String statusBarTooltipCost(String currency, String amount) {
    return 'Session cost: $currency $amount';
  }

  @override
  String get statusBarTooltipOpenUsage => 'Click to open Usage panel';

  @override
  String statusBarTooltipCacheLastTurn(String pct) {
    return 'Last turn cache hit: $pct%';
  }

  @override
  String statusBarTooltipCacheSession(
    String pct,
    String cached,
    String prompt,
  ) {
    return 'Session cache hit: $pct% ($cached / $prompt)';
  }

  @override
  String get statusBarTooltipCacheUnavailable =>
      'Prompt cache hit rate: not reported by provider yet';

  @override
  String get statusBarTooltipTpsLive =>
      'Live streaming estimate (excluding tool-call pauses)';

  @override
  String get statusBarTooltipTpsSettled =>
      'Last turn decode throughput (excluding TTFT & tool waits)';

  @override
  String get statusBarTooltipTpsAwaiting =>
      'Output throughput: awaiting generation turn';

  @override
  String statusBarTooltipTtft(String duration) {
    return 'TTFT: $duration';
  }

  @override
  String statusBarTooltipGenTime(String duration) {
    return 'Generation time: $duration';
  }

  @override
  String get compactPopoverTitle => 'Compact conversation context?';

  @override
  String get compactPopoverSubtitle =>
      'Summarizes earlier turns to free context window. Optional focus instructions guide what to preserve.';

  @override
  String get compactPopoverInstructionsHint =>
      'Optional focus (e.g. keep API contracts and open TODOs)';

  @override
  String get compactPopoverConfirm => 'Compact now';

  @override
  String get usageContextBudgetLabel => 'Context budget';

  @override
  String get usageContextWindowLabel => 'Context window';

  @override
  String usageAwaitingPrompt(String model) {
    return '$model · awaiting prompt';
  }

  @override
  String get usageNoTokensYet => 'No tokens recorded yet';

  @override
  String get usageMetricCacheHit => 'Cache hit';

  @override
  String get usageMetricLiveTps => 'Live TPS';

  @override
  String get usageMetricTps => 'TPS';

  @override
  String get usageMetricTtft => 'TTFT';

  @override
  String get usageAutoCompactRemoteHint => 'Managed by remote node';

  @override
  String get usageAutoCompactManageAction => 'Manage in Settings';

  @override
  String get usageAutoCompactModeNative => 'Provider native';

  @override
  String get usageAutoCompactModeCustom => 'Custom budget';

  @override
  String get usageAutoCompactSettingsHeading => 'AUTO-COMPACT BUDGETS';

  @override
  String get usageAutoCompactSettingsSubtitle =>
      'Configure per-model context ceilings. Switching back to Provider native preserves your saved custom threshold; native env overrides apply on the next fresh connection while post-turn compaction enforces immediately.';

  @override
  String get usageAutoCompactSettingsEmpty =>
      'No per-model budgets configured yet. All models use provider native defaults.';

  @override
  String get usageAutoCompactSettingsAddModel => 'Add model budget';

  @override
  String get usageAutoCompactSettingsRemove => 'Remove';

  @override
  String get settingsTabHooks => 'Hooks';

  @override
  String get settingsSubtitleHooks =>
      'Built-in and custom lifecycle hooks, workspace trust, and redacted execution diagnostics.';

  @override
  String get hooksSectionBuiltinEyebrow => 'BUILT-IN PLUGINS';

  @override
  String get hooksSectionBuiltinTitle => 'Host-native lifecycle plugins';

  @override
  String get hooksSectionBuiltinDescription =>
      'In-process plugins with direct read access to local session history and zero subprocess overhead.';

  @override
  String get hooksBuiltinDigestTitle => 'Recent session digest';

  @override
  String get hooksBuiltinDigestSubtitle =>
      'Inject a bounded (8 KB) mainline summary from recent same-workspace sessions on SessionStart.';

  @override
  String get hooksSectionCustomEyebrow => 'DECLARATIVE CONFIG';

  @override
  String get hooksSectionCustomTitle => 'User hooks (hooks.json)';

  @override
  String get hooksSectionCustomDescription =>
      'Run local commands or signed HTTP webhooks at session, prompt, permission, and tool boundaries.';

  @override
  String get hooksEmptyUserRules =>
      'No custom hooks configured yet. Click Add Hook or open hooks.json to create one.';

  @override
  String get hooksActionAdd => 'Add hook';

  @override
  String get hooksActionReload => 'Reload';

  @override
  String get hooksActionOpenFile => 'Open hooks.json';

  @override
  String get hooksActionTest => 'Test';

  @override
  String get hooksActionEdit => 'Edit hook';

  @override
  String get hooksActionDelete => 'Delete hook';

  @override
  String get hooksActionClearLogs => 'Clear';

  @override
  String get hooksWorkspaceEyebrow => 'WORKSPACE HOOKS';

  @override
  String get hooksWorkspaceTrustedTitle =>
      'Workspace .polyglot/hooks.json (Trusted)';

  @override
  String get hooksWorkspaceUntrustedTitle =>
      'Workspace .polyglot/hooks.json (Approval Required)';

  @override
  String get hooksWorkspaceUntrustedWarning =>
      'All repository hooks (local commands and HTTP webhooks) in this workspace are blocked until you review and trust this exact hooks.json revision.';

  @override
  String get hooksWorkspaceTrustAction => 'Trust workspace hooks';

  @override
  String get hooksWorkspaceRevokeAction => 'Revoke trust';

  @override
  String get hooksBadgeUntrusted => 'untrusted';

  @override
  String get hooksSectionDiagnosticsEyebrow => 'DIAGNOSTICS';

  @override
  String get hooksSectionDiagnosticsTitle => 'Recent hook executions';

  @override
  String get hooksSectionDiagnosticsDescription =>
      'Redacted execution traces (also mirrored to the Log tab under [APP:hook]).';

  @override
  String get hooksDiagnosticsEmpty =>
      'No hook executions recorded in this session yet.';

  @override
  String hooksRuleSaved(String name) {
    return 'Saved hook \"$name\".';
  }

  @override
  String get hooksReloadedNotice => 'Reloaded hooks.json configuration.';

  @override
  String get hooksEditorCreateTitle => 'Add lifecycle hook';

  @override
  String get hooksEditorEditTitle => 'Edit lifecycle hook';

  @override
  String get hooksEditorTypeHttp => 'HTTP Webhook';

  @override
  String get hooksEditorTypeCommand => 'Local Command';

  @override
  String get hooksEditorIdLabel => 'Hook ID';

  @override
  String get hooksEditorNameLabel => 'Display name';

  @override
  String get hooksEditorNameHint => 'Display name';

  @override
  String get hooksEditorEventsLabel => 'Trigger events';

  @override
  String get hooksEditorUrlLabel => 'Webhook URL';

  @override
  String get hooksEditorSecretEnvLabel => 'HMAC secret env var (optional)';

  @override
  String get hooksEditorCommandLabel => 'Command executable';

  @override
  String get hooksEditorArgsLabel => 'Arguments (space-separated)';

  @override
  String get hooksEditorTimeoutLabel => 'Timeout (ms, 50–30000)';

  @override
  String get hooksEditorFailurePolicyLabel => 'Failure policy';

  @override
  String get hooksEditorAgentFilterLabel => 'Agent filter (optional)';

  @override
  String get hooksEditorAgentFilterHint => 'e.g. agy, codex';

  @override
  String get hooksEditorWorkspaceGlobsLabel => 'Workspace globs (optional)';

  @override
  String get hooksEditorWorkspaceGlobsHint => 'e.g. **/polyglot*';

  @override
  String get hooksEditorSaveAction => 'Save hook';

  @override
  String get childCompletionStatusCompleted => 'Child completed';

  @override
  String get childCompletionStatusFailed => 'Child failed';

  @override
  String get childCompletionStatusCancelled => 'Child cancelled';

  @override
  String get childCompletionShowSummary => 'Summary';

  @override
  String get childCompletionHideSummary => 'Hide summary';

  @override
  String get childCompletionShowError => 'Error';

  @override
  String get childCompletionHideError => 'Hide error';

  @override
  String get childCompletionOpenSessionTooltip => 'Open child session';

  @override
  String promptQueueChildWakeupLabel(String title) {
    return 'Child update · $title';
  }

  @override
  String get settingsTabExternalMcp => 'External MCP';

  @override
  String get settingsSubtitleExternalMcp =>
      'Local keyring-isolated external MCP connectors, OAuth 2.1 / API keys, and tool policies';
}
