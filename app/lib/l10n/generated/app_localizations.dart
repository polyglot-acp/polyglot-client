import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:material_ui/material_ui.dart' show GlobalMaterialLocalizations;
import 'package:intl/intl.dart' as intl;

import 'app_localizations_en.dart';
import 'app_localizations_zh.dart';

// ignore_for_file: type=lint

/// Callers can lookup localized strings with an instance of AppLocalizations
/// returned by `AppLocalizations.of(context)`.
///
/// Applications need to include `AppLocalizations.delegate()` in their app's
/// `localizationDelegates` list, and the locales they support in the app's
/// `supportedLocales` list. For example:
///
/// ```dart
/// import 'generated/app_localizations.dart';
///
/// return MaterialApp(
///   localizationsDelegates: AppLocalizations.localizationsDelegates,
///   supportedLocales: AppLocalizations.supportedLocales,
///   home: MyApplicationHome(),
/// );
/// ```
///
/// ## Update pubspec.yaml
///
/// Please make sure to update your pubspec.yaml to include the following
/// packages:
///
/// ```yaml
/// dependencies:
///   # Internationalization support.
///   flutter_localizations:
///     sdk: flutter
///   intl: any # Use the pinned version from flutter_localizations
///
///   # Rest of dependencies
/// ```
///
/// ## iOS Applications
///
/// iOS applications define key application metadata, including supported
/// locales, in an Info.plist file that is built into the application bundle.
/// To configure the locales supported by your app, you’ll need to edit this
/// file.
///
/// First, open your project’s ios/Runner.xcworkspace Xcode workspace file.
/// Then, in the Project Navigator, open the Info.plist file under the Runner
/// project’s Runner folder.
///
/// Next, select the Information Property List item, select Add Item from the
/// Editor menu, then select Localizations from the pop-up menu.
///
/// Select and expand the newly-created Localizations item then, for each
/// locale your application supports, add a new item and select the locale
/// you wish to add from the pop-up menu in the Value field. This list should
/// be consistent with the languages listed in the AppLocalizations.supportedLocales
/// property.
abstract class AppLocalizations {
  AppLocalizations(String locale)
    : localeName = intl.Intl.canonicalizedLocale(locale.toString());

  final String localeName;

  static AppLocalizations? of(BuildContext context) {
    return Localizations.of<AppLocalizations>(context, AppLocalizations);
  }

  static const LocalizationsDelegate<AppLocalizations> delegate =
      _AppLocalizationsDelegate();

  /// A list of this localizations delegate along with the default localizations
  /// delegates.
  ///
  /// Returns a list of localizations delegates containing this delegate along with
  /// GlobalMaterialLocalizations.delegates.
  ///
  /// Additional delegates can be added by appending to this list in
  /// MaterialApp. This list does not have to be used at all if a custom list
  /// of delegates is preferred or required.
  static const List<LocalizationsDelegate<dynamic>> localizationsDelegates =
      <LocalizationsDelegate<dynamic>>[
        delegate,
        ...GlobalMaterialLocalizations.delegates,
      ];

  /// A list of this localizations delegate's supported locales.
  static const List<Locale> supportedLocales = <Locale>[
    Locale('en'),
    Locale('zh'),
  ];

  /// Application display name
  ///
  /// In en, this message translates to:
  /// **'Polyglot'**
  String get appTitle;

  /// No description provided for @commonCancel.
  ///
  /// In en, this message translates to:
  /// **'Cancel'**
  String get commonCancel;

  /// No description provided for @commonClose.
  ///
  /// In en, this message translates to:
  /// **'Close'**
  String get commonClose;

  /// No description provided for @commonSave.
  ///
  /// In en, this message translates to:
  /// **'Save'**
  String get commonSave;

  /// No description provided for @commonReset.
  ///
  /// In en, this message translates to:
  /// **'Reset'**
  String get commonReset;

  /// No description provided for @commonDelete.
  ///
  /// In en, this message translates to:
  /// **'Delete'**
  String get commonDelete;

  /// No description provided for @commonClear.
  ///
  /// In en, this message translates to:
  /// **'Clear'**
  String get commonClear;

  /// No description provided for @commonRefresh.
  ///
  /// In en, this message translates to:
  /// **'Refresh'**
  String get commonRefresh;

  /// No description provided for @commonRefreshAll.
  ///
  /// In en, this message translates to:
  /// **'Refresh all'**
  String get commonRefreshAll;

  /// No description provided for @commonChecking.
  ///
  /// In en, this message translates to:
  /// **'Checking…'**
  String get commonChecking;

  /// No description provided for @commonDone.
  ///
  /// In en, this message translates to:
  /// **'Done'**
  String get commonDone;

  /// No description provided for @commonApply.
  ///
  /// In en, this message translates to:
  /// **'Apply'**
  String get commonApply;

  /// No description provided for @commonOn.
  ///
  /// In en, this message translates to:
  /// **'On'**
  String get commonOn;

  /// No description provided for @commonOff.
  ///
  /// In en, this message translates to:
  /// **'Off'**
  String get commonOff;

  /// No description provided for @commonDefault.
  ///
  /// In en, this message translates to:
  /// **'Default'**
  String get commonDefault;

  /// No description provided for @commonCustom.
  ///
  /// In en, this message translates to:
  /// **'Custom'**
  String get commonCustom;

  /// No description provided for @commonSystem.
  ///
  /// In en, this message translates to:
  /// **'System'**
  String get commonSystem;

  /// No description provided for @commonBrowse.
  ///
  /// In en, this message translates to:
  /// **'Browse…'**
  String get commonBrowse;

  /// No description provided for @commonOpen.
  ///
  /// In en, this message translates to:
  /// **'Open'**
  String get commonOpen;

  /// No description provided for @commonCopy.
  ///
  /// In en, this message translates to:
  /// **'Copy'**
  String get commonCopy;

  /// No description provided for @commonCopied.
  ///
  /// In en, this message translates to:
  /// **'Copied'**
  String get commonCopied;

  /// No description provided for @commonSubmit.
  ///
  /// In en, this message translates to:
  /// **'Submit'**
  String get commonSubmit;

  /// No description provided for @commonDecline.
  ///
  /// In en, this message translates to:
  /// **'Decline'**
  String get commonDecline;

  /// No description provided for @commonNext.
  ///
  /// In en, this message translates to:
  /// **'Next'**
  String get commonNext;

  /// No description provided for @commonSend.
  ///
  /// In en, this message translates to:
  /// **'Send'**
  String get commonSend;

  /// No description provided for @commonStop.
  ///
  /// In en, this message translates to:
  /// **'Stop'**
  String get commonStop;

  /// No description provided for @toggleSidebarTooltip.
  ///
  /// In en, this message translates to:
  /// **'Toggle sidebar ({shortcut})'**
  String toggleSidebarTooltip(String shortcut);

  /// No description provided for @toggleContextPanelTooltip.
  ///
  /// In en, this message translates to:
  /// **'Toggle context panel ({shortcut})'**
  String toggleContextPanelTooltip(String shortcut);

  /// No description provided for @commandPaletteTooltip.
  ///
  /// In en, this message translates to:
  /// **'Command palette ({shortcut})'**
  String commandPaletteTooltip(String shortcut);

  /// No description provided for @quickPromptButtonTooltip.
  ///
  /// In en, this message translates to:
  /// **'Quick-Prompt floating window ({shortcut})'**
  String quickPromptButtonTooltip(String shortcut);

  /// No description provided for @reviewWithButton.
  ///
  /// In en, this message translates to:
  /// **'Review with…'**
  String get reviewWithButton;

  /// No description provided for @reviewWithTooltip.
  ///
  /// In en, this message translates to:
  /// **'Fork & review this thread with another model'**
  String get reviewWithTooltip;

  /// No description provided for @planProgressTooltip.
  ///
  /// In en, this message translates to:
  /// **'Plan: {completed} of {total} completed — click to open Plan'**
  String planProgressTooltip(int completed, int total);

  /// No description provided for @planPillLabel.
  ///
  /// In en, this message translates to:
  /// **'plan {completed}/{total}'**
  String planPillLabel(int completed, int total);

  /// No description provided for @newSession.
  ///
  /// In en, this message translates to:
  /// **'New session'**
  String get newSession;

  /// No description provided for @heroTitlePrefix.
  ///
  /// In en, this message translates to:
  /// **'What shall we '**
  String get heroTitlePrefix;

  /// No description provided for @heroTitleAccent.
  ///
  /// In en, this message translates to:
  /// **'chart'**
  String get heroTitleAccent;

  /// No description provided for @heroTitleSuffix.
  ///
  /// In en, this message translates to:
  /// **' today?'**
  String get heroTitleSuffix;

  /// No description provided for @manageAgentsLink.
  ///
  /// In en, this message translates to:
  /// **'Manage agents →'**
  String get manageAgentsLink;

  /// No description provided for @modelsCount.
  ///
  /// In en, this message translates to:
  /// **'{count} models'**
  String modelsCount(int count);

  /// No description provided for @sidebarNewThread.
  ///
  /// In en, this message translates to:
  /// **'New thread'**
  String get sidebarNewThread;

  /// No description provided for @sidebarNoSessions.
  ///
  /// In en, this message translates to:
  /// **'No sessions yet.'**
  String get sidebarNoSessions;

  /// No description provided for @sidebarPinned.
  ///
  /// In en, this message translates to:
  /// **'PINNED'**
  String get sidebarPinned;

  /// No description provided for @sidebarToday.
  ///
  /// In en, this message translates to:
  /// **'TODAY'**
  String get sidebarToday;

  /// No description provided for @sidebarEarlier.
  ///
  /// In en, this message translates to:
  /// **'EARLIER'**
  String get sidebarEarlier;

  /// No description provided for @sidebarSettings.
  ///
  /// In en, this message translates to:
  /// **'Settings'**
  String get sidebarSettings;

  /// No description provided for @sidebarPinThread.
  ///
  /// In en, this message translates to:
  /// **'Pin thread'**
  String get sidebarPinThread;

  /// No description provided for @sidebarUnpinThread.
  ///
  /// In en, this message translates to:
  /// **'Unpin thread'**
  String get sidebarUnpinThread;

  /// No description provided for @sidebarCloseThread.
  ///
  /// In en, this message translates to:
  /// **'Close thread'**
  String get sidebarCloseThread;

  /// No description provided for @sidebarGeneralThread.
  ///
  /// In en, this message translates to:
  /// **'General'**
  String get sidebarGeneralThread;

  /// No description provided for @dragResizeSidebarTooltip.
  ///
  /// In en, this message translates to:
  /// **'Drag to resize sidebar (double-click to reset)'**
  String get dragResizeSidebarTooltip;

  /// No description provided for @dragResizePanelTooltip.
  ///
  /// In en, this message translates to:
  /// **'Drag to resize panel (double-click to reset)'**
  String get dragResizePanelTooltip;

  /// No description provided for @tabReview.
  ///
  /// In en, this message translates to:
  /// **'Review'**
  String get tabReview;

  /// No description provided for @tabPlan.
  ///
  /// In en, this message translates to:
  /// **'Plan'**
  String get tabPlan;

  /// No description provided for @tabSubagents.
  ///
  /// In en, this message translates to:
  /// **'Subagents'**
  String get tabSubagents;

  /// No description provided for @subagentsEmptyTitle.
  ///
  /// In en, this message translates to:
  /// **'No subagents in this session'**
  String get subagentsEmptyTitle;

  /// No description provided for @subagentsEmptySubtitle.
  ///
  /// In en, this message translates to:
  /// **'Background subagent activity spawned by the provider appears here isolated from the main transcript.'**
  String get subagentsEmptySubtitle;

  /// No description provided for @subagentsReadOnlyNotice.
  ///
  /// In en, this message translates to:
  /// **'Read-only trace · managed by parent agent'**
  String get subagentsReadOnlyNotice;

  /// No description provided for @subagentsStepCount.
  ///
  /// In en, this message translates to:
  /// **'{count} steps'**
  String subagentsStepCount(int count);

  /// No description provided for @subagentStatusRunning.
  ///
  /// In en, this message translates to:
  /// **'Running'**
  String get subagentStatusRunning;

  /// No description provided for @subagentStatusIdle.
  ///
  /// In en, this message translates to:
  /// **'Idle'**
  String get subagentStatusIdle;

  /// No description provided for @subagentStatusCompleted.
  ///
  /// In en, this message translates to:
  /// **'Completed'**
  String get subagentStatusCompleted;

  /// No description provided for @subagentStatusFailed.
  ///
  /// In en, this message translates to:
  /// **'Failed'**
  String get subagentStatusFailed;

  /// No description provided for @subagentStatusCancelled.
  ///
  /// In en, this message translates to:
  /// **'Cancelled'**
  String get subagentStatusCancelled;

  /// No description provided for @tabChanges.
  ///
  /// In en, this message translates to:
  /// **'Changes'**
  String get tabChanges;

  /// No description provided for @tabUsage.
  ///
  /// In en, this message translates to:
  /// **'Usage'**
  String get tabUsage;

  /// No description provided for @tabLog.
  ///
  /// In en, this message translates to:
  /// **'Log'**
  String get tabLog;

  /// No description provided for @planEmptyTitle.
  ///
  /// In en, this message translates to:
  /// **'No active plan.'**
  String get planEmptyTitle;

  /// No description provided for @planEmptySubtitle.
  ///
  /// In en, this message translates to:
  /// **'When the agent publishes step-by-step plan updates, progress will track here.'**
  String get planEmptySubtitle;

  /// No description provided for @planMissionTrajectory.
  ///
  /// In en, this message translates to:
  /// **'MISSION TRAJECTORY'**
  String get planMissionTrajectory;

  /// No description provided for @planMissionComplete.
  ///
  /// In en, this message translates to:
  /// **'MISSION COMPLETE'**
  String get planMissionComplete;

  /// No description provided for @planActiveBurn.
  ///
  /// In en, this message translates to:
  /// **'ACTIVE BURN'**
  String get planActiveBurn;

  /// No description provided for @planStandby.
  ///
  /// In en, this message translates to:
  /// **'STANDBY'**
  String get planStandby;

  /// No description provided for @changesEmptyTitle.
  ///
  /// In en, this message translates to:
  /// **'No files changed yet.'**
  String get changesEmptyTitle;

  /// No description provided for @changesEmptySubtitle.
  ///
  /// In en, this message translates to:
  /// **'Files edited or created during this session will be listed here.'**
  String get changesEmptySubtitle;

  /// No description provided for @changesDeletedBadge.
  ///
  /// In en, this message translates to:
  /// **'Deleted'**
  String get changesDeletedBadge;

  /// No description provided for @logEmptySubtitle.
  ///
  /// In en, this message translates to:
  /// **'Protocol traffic and agent stderr will stream here once connected.'**
  String get logEmptySubtitle;

  /// No description provided for @logFilterAll.
  ///
  /// In en, this message translates to:
  /// **'All'**
  String get logFilterAll;

  /// No description provided for @logCopyDiagnostics.
  ///
  /// In en, this message translates to:
  /// **'Copy redacted diagnostics'**
  String get logCopyDiagnostics;

  /// No description provided for @logCopiedDiagnostics.
  ///
  /// In en, this message translates to:
  /// **'Copied redacted diagnostics'**
  String get logCopiedDiagnostics;

  /// No description provided for @logClearLogs.
  ///
  /// In en, this message translates to:
  /// **'Clear logs'**
  String get logClearLogs;

  /// No description provided for @composerPlaceholderHero.
  ///
  /// In en, this message translates to:
  /// **'Ask anything, / for commands, @ for files…'**
  String get composerPlaceholderHero;

  /// No description provided for @composerPlaceholderActive.
  ///
  /// In en, this message translates to:
  /// **'Reply to {agentName}…'**
  String composerPlaceholderActive(String agentName);

  /// No description provided for @composerAttachTooltip.
  ///
  /// In en, this message translates to:
  /// **'Attach image or workspace file (@)'**
  String get composerAttachTooltip;

  /// No description provided for @composerAttachImage.
  ///
  /// In en, this message translates to:
  /// **'Attach image…'**
  String get composerAttachImage;

  /// No description provided for @composerAttachFile.
  ///
  /// In en, this message translates to:
  /// **'Attach file…'**
  String get composerAttachFile;

  /// No description provided for @composerAttachFolder.
  ///
  /// In en, this message translates to:
  /// **'Attach folder…'**
  String get composerAttachFolder;

  /// No description provided for @composerWriteTab.
  ///
  /// In en, this message translates to:
  /// **'Write'**
  String get composerWriteTab;

  /// No description provided for @composerSplitTab.
  ///
  /// In en, this message translates to:
  /// **'Split'**
  String get composerSplitTab;

  /// No description provided for @composerPreviewTab.
  ///
  /// In en, this message translates to:
  /// **'Preview'**
  String get composerPreviewTab;

  /// No description provided for @composerFocusModeTooltip.
  ///
  /// In en, this message translates to:
  /// **'Open focused composer ({shortcut})'**
  String composerFocusModeTooltip(String shortcut);

  /// No description provided for @composerDropOverlayTitle.
  ///
  /// In en, this message translates to:
  /// **'Drop files or images to attach'**
  String get composerDropOverlayTitle;

  /// No description provided for @composerDropOverlaySubtitle.
  ///
  /// In en, this message translates to:
  /// **'Images, code files, and folders are added straight to your prompt'**
  String get composerDropOverlaySubtitle;

  /// No description provided for @composerPastedImageName.
  ///
  /// In en, this message translates to:
  /// **'Clipboard image'**
  String get composerPastedImageName;

  /// No description provided for @composerNoFolder.
  ///
  /// In en, this message translates to:
  /// **'No folder'**
  String get composerNoFolder;

  /// No description provided for @composerOpenFolder.
  ///
  /// In en, this message translates to:
  /// **'Open folder…'**
  String get composerOpenFolder;

  /// No description provided for @composerRecentWorkspaces.
  ///
  /// In en, this message translates to:
  /// **'RECENT WORKSPACES'**
  String get composerRecentWorkspaces;

  /// No description provided for @approvalNeededTitle.
  ///
  /// In en, this message translates to:
  /// **'Approval needed'**
  String get approvalNeededTitle;

  /// No description provided for @approvalFullDiff.
  ///
  /// In en, this message translates to:
  /// **'Full diff'**
  String get approvalFullDiff;

  /// No description provided for @approvalCancelEsc.
  ///
  /// In en, this message translates to:
  /// **'Cancel (Esc)'**
  String get approvalCancelEsc;

  /// No description provided for @approvalNotificationTitle.
  ///
  /// In en, this message translates to:
  /// **'Polyglot — Approval needed'**
  String get approvalNotificationTitle;

  /// No description provided for @approvalNotificationFallback.
  ///
  /// In en, this message translates to:
  /// **'Agent requires permission to continue'**
  String get approvalNotificationFallback;

  /// No description provided for @questionTitle.
  ///
  /// In en, this message translates to:
  /// **'Question'**
  String get questionTitle;

  /// No description provided for @questionStepTitle.
  ///
  /// In en, this message translates to:
  /// **'Question {current} of {total}'**
  String questionStepTitle(int current, int total);

  /// No description provided for @questionActionRequired.
  ///
  /// In en, this message translates to:
  /// **'Action required'**
  String get questionActionRequired;

  /// No description provided for @questionOtherHint.
  ///
  /// In en, this message translates to:
  /// **'Other — type your own answer…'**
  String get questionOtherHint;

  /// No description provided for @paletteSearchHint.
  ///
  /// In en, this message translates to:
  /// **'Search commands, sessions, or messages…'**
  String get paletteSearchHint;

  /// No description provided for @paletteNoMatchingCommands.
  ///
  /// In en, this message translates to:
  /// **'No matching commands or sessions.'**
  String get paletteNoMatchingCommands;

  /// No description provided for @paletteSessionsSection.
  ///
  /// In en, this message translates to:
  /// **'SESSIONS & MESSAGES'**
  String get paletteSessionsSection;

  /// No description provided for @cmdFindInThread.
  ///
  /// In en, this message translates to:
  /// **'Find in current thread'**
  String get cmdFindInThread;

  /// No description provided for @cmdExportMarkdown.
  ///
  /// In en, this message translates to:
  /// **'Export transcript as Markdown…'**
  String get cmdExportMarkdown;

  /// No description provided for @cmdCopyMarkdown.
  ///
  /// In en, this message translates to:
  /// **'Copy transcript as Markdown'**
  String get cmdCopyMarkdown;

  /// No description provided for @cmdCopyDiagnostics.
  ///
  /// In en, this message translates to:
  /// **'Copy redacted diagnostics'**
  String get cmdCopyDiagnostics;

  /// No description provided for @transcriptFindPlaceholder.
  ///
  /// In en, this message translates to:
  /// **'Find in thread…'**
  String get transcriptFindPlaceholder;

  /// No description provided for @transcriptNoMatches.
  ///
  /// In en, this message translates to:
  /// **'No matches'**
  String get transcriptNoMatches;

  /// No description provided for @cmdCatSession.
  ///
  /// In en, this message translates to:
  /// **'Session'**
  String get cmdCatSession;

  /// No description provided for @cmdCatView.
  ///
  /// In en, this message translates to:
  /// **'View'**
  String get cmdCatView;

  /// No description provided for @cmdCatAgent.
  ///
  /// In en, this message translates to:
  /// **'Agent'**
  String get cmdCatAgent;

  /// No description provided for @cmdCatAppearance.
  ///
  /// In en, this message translates to:
  /// **'Appearance'**
  String get cmdCatAppearance;

  /// No description provided for @cmdCatWorkspace.
  ///
  /// In en, this message translates to:
  /// **'Workspace'**
  String get cmdCatWorkspace;

  /// No description provided for @cmdCatSkills.
  ///
  /// In en, this message translates to:
  /// **'Skills'**
  String get cmdCatSkills;

  /// No description provided for @cmdCatApp.
  ///
  /// In en, this message translates to:
  /// **'App'**
  String get cmdCatApp;

  /// No description provided for @cmdToggleCommandPalette.
  ///
  /// In en, this message translates to:
  /// **'Toggle command palette'**
  String get cmdToggleCommandPalette;

  /// No description provided for @cmdNewSession.
  ///
  /// In en, this message translates to:
  /// **'New session'**
  String get cmdNewSession;

  /// No description provided for @cmdForkReview.
  ///
  /// In en, this message translates to:
  /// **'Review with another agent…'**
  String get cmdForkReview;

  /// No description provided for @cmdToggleSidebar.
  ///
  /// In en, this message translates to:
  /// **'Toggle sidebar'**
  String get cmdToggleSidebar;

  /// No description provided for @cmdToggleContextPanel.
  ///
  /// In en, this message translates to:
  /// **'Toggle context panel'**
  String get cmdToggleContextPanel;

  /// No description provided for @cmdOpenReview.
  ///
  /// In en, this message translates to:
  /// **'Open Review & Preview'**
  String get cmdOpenReview;

  /// No description provided for @cmdOpenPlan.
  ///
  /// In en, this message translates to:
  /// **'Open Plan tab'**
  String get cmdOpenPlan;

  /// No description provided for @cmdOpenChanges.
  ///
  /// In en, this message translates to:
  /// **'Open Changes tab'**
  String get cmdOpenChanges;

  /// No description provided for @cmdOpenUsage.
  ///
  /// In en, this message translates to:
  /// **'Open Usage tab'**
  String get cmdOpenUsage;

  /// No description provided for @cmdOpenLog.
  ///
  /// In en, this message translates to:
  /// **'Open ACP Log tab'**
  String get cmdOpenLog;

  /// No description provided for @cmdApproveOnce.
  ///
  /// In en, this message translates to:
  /// **'Approve pending action (once)'**
  String get cmdApproveOnce;

  /// No description provided for @cmdApproveAlways.
  ///
  /// In en, this message translates to:
  /// **'Approve pending action in workspace / always'**
  String get cmdApproveAlways;

  /// No description provided for @cmdRejectPermission.
  ///
  /// In en, this message translates to:
  /// **'Reject pending action'**
  String get cmdRejectPermission;

  /// No description provided for @cmdAddCustomAgent.
  ///
  /// In en, this message translates to:
  /// **'Add custom ACP agent…'**
  String get cmdAddCustomAgent;

  /// No description provided for @cmdRecheckAgents.
  ///
  /// In en, this message translates to:
  /// **'Re-detect local agents'**
  String get cmdRecheckAgents;

  /// No description provided for @cmdStopAgent.
  ///
  /// In en, this message translates to:
  /// **'Stop active turn'**
  String get cmdStopAgent;

  /// No description provided for @cmdToggleGlow.
  ///
  /// In en, this message translates to:
  /// **'Toggle Glow Layer (Optional)'**
  String get cmdToggleGlow;

  /// No description provided for @cmdFocusComposer.
  ///
  /// In en, this message translates to:
  /// **'Focus composer'**
  String get cmdFocusComposer;

  /// No description provided for @cmdOpenWorkspace.
  ///
  /// In en, this message translates to:
  /// **'Open workspace folder…'**
  String get cmdOpenWorkspace;

  /// No description provided for @cmdOpenSettings.
  ///
  /// In en, this message translates to:
  /// **'Open Settings…'**
  String get cmdOpenSettings;

  /// No description provided for @cmdManageAgents.
  ///
  /// In en, this message translates to:
  /// **'Manage ACP agents…'**
  String get cmdManageAgents;

  /// No description provided for @cmdOpenUsageSettings.
  ///
  /// In en, this message translates to:
  /// **'Open Account Usage & Limits…'**
  String get cmdOpenUsageSettings;

  /// No description provided for @cmdOpenSkillsSettings.
  ///
  /// In en, this message translates to:
  /// **'Skills Hub: Manage cross-provider skills'**
  String get cmdOpenSkillsSettings;

  /// No description provided for @cmdOpenShortcutsSettings.
  ///
  /// In en, this message translates to:
  /// **'Customize keyboard shortcuts…'**
  String get cmdOpenShortcutsSettings;

  /// No description provided for @cmdToggleQuickPrompt.
  ///
  /// In en, this message translates to:
  /// **'Toggle Quick-Prompt floating window'**
  String get cmdToggleQuickPrompt;

  /// No description provided for @cmdThemeSystem.
  ///
  /// In en, this message translates to:
  /// **'Theme: Follow system'**
  String get cmdThemeSystem;

  /// No description provided for @cmdThemeDark.
  ///
  /// In en, this message translates to:
  /// **'Theme: Dark'**
  String get cmdThemeDark;

  /// No description provided for @cmdThemeLight.
  ///
  /// In en, this message translates to:
  /// **'Theme: Light'**
  String get cmdThemeLight;

  /// No description provided for @cmdLanguageSystem.
  ///
  /// In en, this message translates to:
  /// **'Language: Follow system'**
  String get cmdLanguageSystem;

  /// No description provided for @cmdLanguageEnglish.
  ///
  /// In en, this message translates to:
  /// **'Language: English'**
  String get cmdLanguageEnglish;

  /// No description provided for @cmdLanguageZhHans.
  ///
  /// In en, this message translates to:
  /// **'Language: 简体中文'**
  String get cmdLanguageZhHans;

  /// No description provided for @settingsTitle.
  ///
  /// In en, this message translates to:
  /// **'Settings'**
  String get settingsTitle;

  /// No description provided for @settingsTabAppearance.
  ///
  /// In en, this message translates to:
  /// **'Appearance'**
  String get settingsTabAppearance;

  /// No description provided for @settingsTabAgents.
  ///
  /// In en, this message translates to:
  /// **'Agents'**
  String get settingsTabAgents;

  /// No description provided for @settingsTabSkills.
  ///
  /// In en, this message translates to:
  /// **'Skills'**
  String get settingsTabSkills;

  /// No description provided for @settingsTabShortcuts.
  ///
  /// In en, this message translates to:
  /// **'Shortcuts'**
  String get settingsTabShortcuts;

  /// No description provided for @settingsTabUsage.
  ///
  /// In en, this message translates to:
  /// **'Usage'**
  String get settingsTabUsage;

  /// No description provided for @settingsTabWorkspace.
  ///
  /// In en, this message translates to:
  /// **'Workspace'**
  String get settingsTabWorkspace;

  /// No description provided for @settingsThemeAccentHeading.
  ///
  /// In en, this message translates to:
  /// **'Theme & Accent Color'**
  String get settingsThemeAccentHeading;

  /// No description provided for @settingsThemeSystem.
  ///
  /// In en, this message translates to:
  /// **'System'**
  String get settingsThemeSystem;

  /// No description provided for @settingsThemeLight.
  ///
  /// In en, this message translates to:
  /// **'Light'**
  String get settingsThemeLight;

  /// No description provided for @settingsThemeDark.
  ///
  /// In en, this message translates to:
  /// **'Dark'**
  String get settingsThemeDark;

  /// No description provided for @settingsLanguageHeading.
  ///
  /// In en, this message translates to:
  /// **'Display language'**
  String get settingsLanguageHeading;

  /// No description provided for @settingsLanguageSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Switch interface copy between English and Simplified Chinese'**
  String get settingsLanguageSubtitle;

  /// No description provided for @settingsLanguageSystem.
  ///
  /// In en, this message translates to:
  /// **'System'**
  String get settingsLanguageSystem;

  /// No description provided for @settingsLanguageEnglish.
  ///
  /// In en, this message translates to:
  /// **'English'**
  String get settingsLanguageEnglish;

  /// No description provided for @settingsLanguageZhHans.
  ///
  /// In en, this message translates to:
  /// **'简体中文'**
  String get settingsLanguageZhHans;

  /// No description provided for @settingsGlowTitle.
  ///
  /// In en, this message translates to:
  /// **'Optional glow layer'**
  String get settingsGlowTitle;

  /// No description provided for @settingsGlowSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Subtle bloom on active telemetry icons'**
  String get settingsGlowSubtitle;

  /// No description provided for @settingsFileIconsTitle.
  ///
  /// In en, this message translates to:
  /// **'File icon pack'**
  String get settingsFileIconsTitle;

  /// No description provided for @settingsFileIconsSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Bundled SVGs for @mentions, diffs, and changes'**
  String get settingsFileIconsSubtitle;

  /// No description provided for @settingsAtmosphereTitle.
  ///
  /// In en, this message translates to:
  /// **'Dynamic backdrop'**
  String get settingsAtmosphereTitle;

  /// No description provided for @settingsAtmosphereSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Ambient visual layer behind the empty-state home canvas'**
  String get settingsAtmosphereSubtitle;

  /// No description provided for @settingsAcpProvidersHeading.
  ///
  /// In en, this message translates to:
  /// **'ACP PROVIDERS'**
  String get settingsAcpProvidersHeading;

  /// No description provided for @settingsDeveloperDiagnosticsTitle.
  ///
  /// In en, this message translates to:
  /// **'Developer diagnostics'**
  String get settingsDeveloperDiagnosticsTitle;

  /// No description provided for @settingsDeveloperDiagnosticsSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Show ACP event log tab, raw protocol frames, and storage metrics'**
  String get settingsDeveloperDiagnosticsSubtitle;

  /// No description provided for @settingsSubscriptionLimitsHeading.
  ///
  /// In en, this message translates to:
  /// **'SUBSCRIPTION LIMITS'**
  String get settingsSubscriptionLimitsHeading;

  /// No description provided for @settingsSubscriptionLimitsSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Rolling 5-hour and weekly limits across connected providers, refreshed on demand.'**
  String get settingsSubscriptionLimitsSubtitle;

  /// No description provided for @settingsDefaultWorkspaceLabel.
  ///
  /// In en, this message translates to:
  /// **'Default workspace'**
  String get settingsDefaultWorkspaceLabel;

  /// No description provided for @settingsDefaultWorkspaceHint.
  ///
  /// In en, this message translates to:
  /// **'Choose a default project folder…'**
  String get settingsDefaultWorkspaceHint;

  /// No description provided for @settingsDefaultWorkspaceFooter.
  ///
  /// In en, this message translates to:
  /// **'Selected automatically when starting a new session'**
  String get settingsDefaultWorkspaceFooter;

  /// No description provided for @settingsFilePreviewsHeading.
  ///
  /// In en, this message translates to:
  /// **'FILE PREVIEWS & EXTERNAL EDITOR'**
  String get settingsFilePreviewsHeading;

  /// No description provided for @settingsOpenFileLinksTitle.
  ///
  /// In en, this message translates to:
  /// **'Open clickable file:// links in'**
  String get settingsOpenFileLinksTitle;

  /// No description provided for @settingsOpenFileLinksSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Code, Markdown, and SVG open side-by-side; images open in Lightbox'**
  String get settingsOpenFileLinksSubtitle;

  /// No description provided for @settingsBuiltInPreview.
  ///
  /// In en, this message translates to:
  /// **'Built-in Preview'**
  String get settingsBuiltInPreview;

  /// No description provided for @settingsExternalEditor.
  ///
  /// In en, this message translates to:
  /// **'External Editor'**
  String get settingsExternalEditor;

  /// No description provided for @settingsDefaultMarkdownViewTitle.
  ///
  /// In en, this message translates to:
  /// **'Default Markdown view'**
  String get settingsDefaultMarkdownViewTitle;

  /// No description provided for @settingsDefaultMarkdownViewSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Switch between Markdown, Code & Diff, or Image plugins anytime in Preview'**
  String get settingsDefaultMarkdownViewSubtitle;

  /// No description provided for @settingsRendered.
  ///
  /// In en, this message translates to:
  /// **'Rendered'**
  String get settingsRendered;

  /// No description provided for @settingsCodeAndDiff.
  ///
  /// In en, this message translates to:
  /// **'Code & Diff'**
  String get settingsCodeAndDiff;

  /// No description provided for @settingsExecutableOverridesHeading.
  ///
  /// In en, this message translates to:
  /// **'EXECUTABLE OVERRIDES'**
  String get settingsExecutableOverridesHeading;

  /// No description provided for @shortcutsSearchHint.
  ///
  /// In en, this message translates to:
  /// **'Filter shortcuts by action or key…'**
  String get shortcutsSearchHint;

  /// No description provided for @shortcutsResetAll.
  ///
  /// In en, this message translates to:
  /// **'Reset all'**
  String get shortcutsResetAll;

  /// No description provided for @shortcutsResetOne.
  ///
  /// In en, this message translates to:
  /// **'Reset to default'**
  String get shortcutsResetOne;

  /// No description provided for @shortcutsRecordPrompt.
  ///
  /// In en, this message translates to:
  /// **'Press keys…'**
  String get shortcutsRecordPrompt;

  /// No description provided for @shortcutsClickToRecord.
  ///
  /// In en, this message translates to:
  /// **'Click to record shortcut'**
  String get shortcutsClickToRecord;

  /// No description provided for @shortcutsNotBound.
  ///
  /// In en, this message translates to:
  /// **'Unbound'**
  String get shortcutsNotBound;

  /// No description provided for @shortcutsConflictWarning.
  ///
  /// In en, this message translates to:
  /// **'Already assigned to \"{commandTitle}\".'**
  String shortcutsConflictWarning(String commandTitle);

  /// No description provided for @shortcutsConflictReassign.
  ///
  /// In en, this message translates to:
  /// **'Reassign'**
  String get shortcutsConflictReassign;

  /// No description provided for @shortcutsInAppHeading.
  ///
  /// In en, this message translates to:
  /// **'IN-APP SHORTCUTS'**
  String get shortcutsInAppHeading;

  /// No description provided for @shortcutsGlobalHeading.
  ///
  /// In en, this message translates to:
  /// **'QUICK-PROMPT GLOBAL HOTKEY'**
  String get shortcutsGlobalHeading;

  /// No description provided for @shortcutsQuickPromptEnableTitle.
  ///
  /// In en, this message translates to:
  /// **'Quick-Prompt floating window'**
  String get shortcutsQuickPromptEnableTitle;

  /// No description provided for @shortcutsQuickPromptEnableSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Summon a compact always-on-top composer from anywhere on your desktop'**
  String get shortcutsQuickPromptEnableSubtitle;

  /// No description provided for @shortcutsQuickPromptHotkeyLabel.
  ///
  /// In en, this message translates to:
  /// **'Global trigger hotkey'**
  String get shortcutsQuickPromptHotkeyLabel;

  /// No description provided for @shortcutsQuickPromptTargetLabel.
  ///
  /// In en, this message translates to:
  /// **'Default target thread'**
  String get shortcutsQuickPromptTargetLabel;

  /// No description provided for @shortcutsQuickPromptTargetRecent.
  ///
  /// In en, this message translates to:
  /// **'Recent session'**
  String get shortcutsQuickPromptTargetRecent;

  /// No description provided for @shortcutsQuickPromptTargetGeneral.
  ///
  /// In en, this message translates to:
  /// **'New General'**
  String get shortcutsQuickPromptTargetGeneral;

  /// No description provided for @shortcutsQuickPromptStatusActive.
  ///
  /// In en, this message translates to:
  /// **'Active'**
  String get shortcutsQuickPromptStatusActive;

  /// No description provided for @shortcutsQuickPromptStatusDisabled.
  ///
  /// In en, this message translates to:
  /// **'Disabled'**
  String get shortcutsQuickPromptStatusDisabled;

  /// No description provided for @shortcutsQuickPromptStatusUnsupported.
  ///
  /// In en, this message translates to:
  /// **'Unavailable'**
  String get shortcutsQuickPromptStatusUnsupported;

  /// No description provided for @shortcutsQuickPromptStatusConflict.
  ///
  /// In en, this message translates to:
  /// **'Registration failed — may be in use by another app'**
  String get shortcutsQuickPromptStatusConflict;

  /// No description provided for @shortcutsQuickPromptTestOpen.
  ///
  /// In en, this message translates to:
  /// **'Open now'**
  String get shortcutsQuickPromptTestOpen;

  /// No description provided for @shortcutsCustomizedBadge.
  ///
  /// In en, this message translates to:
  /// **'Custom'**
  String get shortcutsCustomizedBadge;

  /// No description provided for @shortcutsNoResults.
  ///
  /// In en, this message translates to:
  /// **'No matching shortcuts.'**
  String get shortcutsNoResults;

  /// No description provided for @shortcutsRecorderHint.
  ///
  /// In en, this message translates to:
  /// **'Include Ctrl/⌘/Alt · Esc cancels'**
  String get shortcutsRecorderHint;

  /// No description provided for @quickPromptTitle.
  ///
  /// In en, this message translates to:
  /// **'Quick-Prompt'**
  String get quickPromptTitle;

  /// No description provided for @quickPromptPlaceholder.
  ///
  /// In en, this message translates to:
  /// **'Ask anything, or paste a screenshot…'**
  String get quickPromptPlaceholder;

  /// No description provided for @quickPromptTargetRecent.
  ///
  /// In en, this message translates to:
  /// **'Recent thread'**
  String get quickPromptTargetRecent;

  /// No description provided for @quickPromptTargetNewGeneral.
  ///
  /// In en, this message translates to:
  /// **'New General'**
  String get quickPromptTargetNewGeneral;

  /// No description provided for @quickPromptExpandMain.
  ///
  /// In en, this message translates to:
  /// **'Expand to main window'**
  String get quickPromptExpandMain;

  /// No description provided for @quickPromptDismissTooltip.
  ///
  /// In en, this message translates to:
  /// **'Dismiss Quick-Prompt (Esc)'**
  String get quickPromptDismissTooltip;

  /// No description provided for @quickPromptApprovalNotice.
  ///
  /// In en, this message translates to:
  /// **'Approval needed — expand to review'**
  String get quickPromptApprovalNotice;

  /// No description provided for @quickPromptQuestionNotice.
  ///
  /// In en, this message translates to:
  /// **'Agent asked a question — expand to answer'**
  String get quickPromptQuestionNotice;

  /// No description provided for @quickPromptFooterHint.
  ///
  /// In en, this message translates to:
  /// **'Enter send · Shift+Enter newline · {expandShortcut} expand · Esc close'**
  String quickPromptFooterHint(String expandShortcut);

  /// No description provided for @quickPromptThinking.
  ///
  /// In en, this message translates to:
  /// **'Thinking…'**
  String get quickPromptThinking;

  /// No description provided for @quickPromptWorking.
  ///
  /// In en, this message translates to:
  /// **'Working…'**
  String get quickPromptWorking;

  /// No description provided for @quickPromptNoActiveSession.
  ///
  /// In en, this message translates to:
  /// **'Starts a new General thread'**
  String get quickPromptNoActiveSession;

  /// No description provided for @quickPromptSwitchTargetTooltip.
  ///
  /// In en, this message translates to:
  /// **'Choose recent session or start a new General thread'**
  String get quickPromptSwitchTargetTooltip;

  /// No description provided for @usagePercentLeft.
  ///
  /// In en, this message translates to:
  /// **'{percent}% left'**
  String usagePercentLeft(int percent);

  /// No description provided for @commonAdd.
  ///
  /// In en, this message translates to:
  /// **'Add'**
  String get commonAdd;

  /// No description provided for @commonEdit.
  ///
  /// In en, this message translates to:
  /// **'Edit'**
  String get commonEdit;

  /// No description provided for @commonConfigure.
  ///
  /// In en, this message translates to:
  /// **'Configure'**
  String get commonConfigure;

  /// No description provided for @commonPause.
  ///
  /// In en, this message translates to:
  /// **'Pause'**
  String get commonPause;

  /// No description provided for @commonDiscard.
  ///
  /// In en, this message translates to:
  /// **'Discard'**
  String get commonDiscard;

  /// No description provided for @commonSignIn.
  ///
  /// In en, this message translates to:
  /// **'Sign in'**
  String get commonSignIn;

  /// No description provided for @commonSignOut.
  ///
  /// In en, this message translates to:
  /// **'Sign out'**
  String get commonSignOut;

  /// No description provided for @commonSigningOut.
  ///
  /// In en, this message translates to:
  /// **'Signing out…'**
  String get commonSigningOut;

  /// No description provided for @commonWaiting.
  ///
  /// In en, this message translates to:
  /// **'Waiting…'**
  String get commonWaiting;

  /// No description provided for @commonTesting.
  ///
  /// In en, this message translates to:
  /// **'Testing…'**
  String get commonTesting;

  /// No description provided for @commonScanning.
  ///
  /// In en, this message translates to:
  /// **'Scanning…'**
  String get commonScanning;

  /// No description provided for @commonSearching.
  ///
  /// In en, this message translates to:
  /// **'Searching…'**
  String get commonSearching;

  /// No description provided for @commonImporting.
  ///
  /// In en, this message translates to:
  /// **'Importing…'**
  String get commonImporting;

  /// No description provided for @commonImport.
  ///
  /// In en, this message translates to:
  /// **'Import'**
  String get commonImport;

  /// No description provided for @commonRecheck.
  ///
  /// In en, this message translates to:
  /// **'Re-check'**
  String get commonRecheck;

  /// No description provided for @commonCheckAgain.
  ///
  /// In en, this message translates to:
  /// **'Check Again'**
  String get commonCheckAgain;

  /// No description provided for @commonDisconnect.
  ///
  /// In en, this message translates to:
  /// **'Disconnect'**
  String get commonDisconnect;

  /// No description provided for @commonAskAgent.
  ///
  /// In en, this message translates to:
  /// **'Ask Agent'**
  String get commonAskAgent;

  /// No description provided for @commonRemove.
  ///
  /// In en, this message translates to:
  /// **'Remove'**
  String get commonRemove;

  /// No description provided for @commonPin.
  ///
  /// In en, this message translates to:
  /// **'Pin'**
  String get commonPin;

  /// No description provided for @commonUnpin.
  ///
  /// In en, this message translates to:
  /// **'Unpin'**
  String get commonUnpin;

  /// No description provided for @commonRetry.
  ///
  /// In en, this message translates to:
  /// **'Retry'**
  String get commonRetry;

  /// No description provided for @commonReconnect.
  ///
  /// In en, this message translates to:
  /// **'Reconnect'**
  String get commonReconnect;

  /// No description provided for @commonPreview.
  ///
  /// In en, this message translates to:
  /// **'Preview'**
  String get commonPreview;

  /// No description provided for @commonSaveChanges.
  ///
  /// In en, this message translates to:
  /// **'Save changes'**
  String get commonSaveChanges;

  /// No description provided for @commonSelectWorkspace.
  ///
  /// In en, this message translates to:
  /// **'Select Workspace'**
  String get commonSelectWorkspace;

  /// No description provided for @commonSelectFolder.
  ///
  /// In en, this message translates to:
  /// **'Select Folder'**
  String get commonSelectFolder;

  /// No description provided for @commonSelectExecutable.
  ///
  /// In en, this message translates to:
  /// **'Select Executable'**
  String get commonSelectExecutable;

  /// No description provided for @commonSelectDefaultWorkspace.
  ///
  /// In en, this message translates to:
  /// **'Select Default Workspace'**
  String get commonSelectDefaultWorkspace;

  /// No description provided for @cmdCatPlugins.
  ///
  /// In en, this message translates to:
  /// **'Plugins'**
  String get cmdCatPlugins;

  /// No description provided for @cmdCatSafety.
  ///
  /// In en, this message translates to:
  /// **'Safety'**
  String get cmdCatSafety;

  /// No description provided for @cmdOpenBrowser.
  ///
  /// In en, this message translates to:
  /// **'Open Built-in Browser'**
  String get cmdOpenBrowser;

  /// No description provided for @cmdOpenWebChipsSettings.
  ///
  /// In en, this message translates to:
  /// **'Web Chips: Manage website chip plugins & rules'**
  String get cmdOpenWebChipsSettings;

  /// No description provided for @cmdOpenBrowserSettings.
  ///
  /// In en, this message translates to:
  /// **'Browser: Built-in browser, Edge/Chrome import & CDP auth'**
  String get cmdOpenBrowserSettings;

  /// No description provided for @cmdOpenBuiltInBrowser.
  ///
  /// In en, this message translates to:
  /// **'Open Polyglot Built-in Browser'**
  String get cmdOpenBuiltInBrowser;

  /// No description provided for @cmdOpenComputerUseSettings.
  ///
  /// In en, this message translates to:
  /// **'Computer Use: Guided OS permissions & elevated access wizard'**
  String get cmdOpenComputerUseSettings;

  /// No description provided for @cmdComputerUseEmergencyStop.
  ///
  /// In en, this message translates to:
  /// **'Computer Use: Trigger Emergency Kill-Switch'**
  String get cmdComputerUseEmergencyStop;

  /// No description provided for @cmdResumePromptQueue.
  ///
  /// In en, this message translates to:
  /// **'Resume paused prompt queue'**
  String get cmdResumePromptQueue;

  /// No description provided for @cmdClearPromptQueue.
  ///
  /// In en, this message translates to:
  /// **'Clear queued prompts'**
  String get cmdClearPromptQueue;

  /// No description provided for @tabBrowser.
  ///
  /// In en, this message translates to:
  /// **'Browser'**
  String get tabBrowser;

  /// No description provided for @contextPanelViewHeading.
  ///
  /// In en, this message translates to:
  /// **'CONTEXT PANEL VIEW'**
  String get contextPanelViewHeading;

  /// No description provided for @contextPanelDismissSwitcher.
  ///
  /// In en, this message translates to:
  /// **'Dismiss panel view switcher'**
  String get contextPanelDismissSwitcher;

  /// No description provided for @contextPanelReviewCountOne.
  ///
  /// In en, this message translates to:
  /// **'Review ({count} file)'**
  String contextPanelReviewCountOne(int count);

  /// No description provided for @contextPanelReviewCountMany.
  ///
  /// In en, this message translates to:
  /// **'Review ({count} files)'**
  String contextPanelReviewCountMany(int count);

  /// No description provided for @contextPanelReviewAndPreview.
  ///
  /// In en, this message translates to:
  /// **'Review & Preview'**
  String get contextPanelReviewAndPreview;

  /// No description provided for @contextPanelPlanProgress.
  ///
  /// In en, this message translates to:
  /// **'Plan ({completed}/{total})'**
  String contextPanelPlanProgress(int completed, int total);

  /// No description provided for @contextPanelChangesCount.
  ///
  /// In en, this message translates to:
  /// **'Changes ({count} files)'**
  String contextPanelChangesCount(int count);

  /// No description provided for @contextPanelBuiltInBrowser.
  ///
  /// In en, this message translates to:
  /// **'Built-in Browser'**
  String get contextPanelBuiltInBrowser;

  /// No description provided for @contextPanelUsageBadge.
  ///
  /// In en, this message translates to:
  /// **'Usage ({badge})'**
  String contextPanelUsageBadge(String badge);

  /// No description provided for @contextPanelUsageTooltip.
  ///
  /// In en, this message translates to:
  /// **'Usage & subscription limits'**
  String get contextPanelUsageTooltip;

  /// No description provided for @sidebarSearchHint.
  ///
  /// In en, this message translates to:
  /// **'Search sessions…'**
  String get sidebarSearchHint;

  /// No description provided for @sidebarNoSearchMatches.
  ///
  /// In en, this message translates to:
  /// **'No sessions matching \"{query}\".'**
  String sidebarNoSearchMatches(String query);

  /// No description provided for @sidebarMatchesHeading.
  ///
  /// In en, this message translates to:
  /// **'MATCHES ({count})'**
  String sidebarMatchesHeading(int count);

  /// No description provided for @sidebarProjectsHeading.
  ///
  /// In en, this message translates to:
  /// **'PROJECTS'**
  String get sidebarProjectsHeading;

  /// No description provided for @sidebarAddProjectTooltip.
  ///
  /// In en, this message translates to:
  /// **'Add or create project folder'**
  String get sidebarAddProjectTooltip;

  /// No description provided for @sidebarNoProjectsHint.
  ///
  /// In en, this message translates to:
  /// **'No folders yet — click + to add or create one'**
  String get sidebarNoProjectsHint;

  /// No description provided for @sidebarNewInWorkspace.
  ///
  /// In en, this message translates to:
  /// **'New in {label}'**
  String sidebarNewInWorkspace(String label);

  /// No description provided for @sidebarAllWorktreesCount.
  ///
  /// In en, this message translates to:
  /// **'All worktrees ({count})…'**
  String sidebarAllWorktreesCount(int count);

  /// No description provided for @sidebarRefreshWorktrees.
  ///
  /// In en, this message translates to:
  /// **'Refresh worktrees'**
  String get sidebarRefreshWorktrees;

  /// No description provided for @sidebarEditProject.
  ///
  /// In en, this message translates to:
  /// **'Edit project…'**
  String get sidebarEditProject;

  /// No description provided for @sidebarRemoveFromProjects.
  ///
  /// In en, this message translates to:
  /// **'Remove from Projects'**
  String get sidebarRemoveFromProjects;

  /// No description provided for @sidebarWorktreeCountBadge.
  ///
  /// In en, this message translates to:
  /// **'{count} wt'**
  String sidebarWorktreeCountBadge(int count);

  /// No description provided for @sidebarNewSessionInFolder.
  ///
  /// In en, this message translates to:
  /// **'New session in {name}'**
  String sidebarNewSessionInFolder(String name);

  /// No description provided for @sidebarFolderActionsTooltip.
  ///
  /// In en, this message translates to:
  /// **'Folder actions'**
  String get sidebarFolderActionsTooltip;

  /// No description provided for @sidebarReferenceInActiveSession.
  ///
  /// In en, this message translates to:
  /// **'Reference in active session'**
  String get sidebarReferenceInActiveSession;

  /// No description provided for @sidebarDeleteThread.
  ///
  /// In en, this message translates to:
  /// **'Delete thread'**
  String get sidebarDeleteThread;

  /// No description provided for @sidebarDeleteThreadTitle.
  ///
  /// In en, this message translates to:
  /// **'Delete thread?'**
  String get sidebarDeleteThreadTitle;

  /// No description provided for @sidebarDeleteThreadBody.
  ///
  /// In en, this message translates to:
  /// **'Permanently delete \"{title}\" and its local transcript history? This cannot be undone.'**
  String sidebarDeleteThreadBody(String title);

  /// No description provided for @sidebarStatusApproval.
  ///
  /// In en, this message translates to:
  /// **'approval'**
  String get sidebarStatusApproval;

  /// No description provided for @sidebarStatusWorking.
  ///
  /// In en, this message translates to:
  /// **'working'**
  String get sidebarStatusWorking;

  /// No description provided for @sidebarTimeNow.
  ///
  /// In en, this message translates to:
  /// **'now'**
  String get sidebarTimeNow;

  /// No description provided for @sidebarTimeMinutes.
  ///
  /// In en, this message translates to:
  /// **'{minutes}m'**
  String sidebarTimeMinutes(int minutes);

  /// No description provided for @sidebarTimeHours.
  ///
  /// In en, this message translates to:
  /// **'{hours}h'**
  String sidebarTimeHours(int hours);

  /// No description provided for @sidebarTimeYesterday.
  ///
  /// In en, this message translates to:
  /// **'Yesterday'**
  String get sidebarTimeYesterday;

  /// No description provided for @sidebarTimeDays.
  ///
  /// In en, this message translates to:
  /// **'{days}d'**
  String sidebarTimeDays(int days);

  /// No description provided for @projectFolderEditTitle.
  ///
  /// In en, this message translates to:
  /// **'Edit Project Folder'**
  String get projectFolderEditTitle;

  /// No description provided for @projectFolderAddTitle.
  ///
  /// In en, this message translates to:
  /// **'Add Project Folder'**
  String get projectFolderAddTitle;

  /// No description provided for @projectFolderEditSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Update display name or rebind this project to another directory'**
  String get projectFolderEditSubtitle;

  /// No description provided for @projectFolderAddSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Bind an existing workspace or create a new directory on disk'**
  String get projectFolderAddSubtitle;

  /// No description provided for @projectFolderPathLabel.
  ///
  /// In en, this message translates to:
  /// **'Folder path'**
  String get projectFolderPathLabel;

  /// No description provided for @projectFolderDisplayNameLabel.
  ///
  /// In en, this message translates to:
  /// **'Display name'**
  String get projectFolderDisplayNameLabel;

  /// No description provided for @projectFolderDisplayNameOptional.
  ///
  /// In en, this message translates to:
  /// **'Display name (optional)'**
  String get projectFolderDisplayNameOptional;

  /// No description provided for @projectFolderDefaultNameHint.
  ///
  /// In en, this message translates to:
  /// **'Defaults to folder name'**
  String get projectFolderDefaultNameHint;

  /// No description provided for @projectFolderCreateIfMissingTitle.
  ///
  /// In en, this message translates to:
  /// **'Create folder on disk if missing'**
  String get projectFolderCreateIfMissingTitle;

  /// No description provided for @projectFolderCreateIfMissingSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Creates the directory and any missing parents when saved.'**
  String get projectFolderCreateIfMissingSubtitle;

  /// No description provided for @projectFolderPinTitle.
  ///
  /// In en, this message translates to:
  /// **'Pin to top of Projects'**
  String get projectFolderPinTitle;

  /// No description provided for @projectFolderPinSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Keep this folder pinned above other projects in the sidebar.'**
  String get projectFolderPinSubtitle;

  /// No description provided for @projectFolderRemoveSafeNote.
  ///
  /// In en, this message translates to:
  /// **'Removing later never deletes disk files'**
  String get projectFolderRemoveSafeNote;

  /// No description provided for @projectFolderBadgeGitRepo.
  ///
  /// In en, this message translates to:
  /// **'GIT REPO'**
  String get projectFolderBadgeGitRepo;

  /// No description provided for @projectFolderBadgeExists.
  ///
  /// In en, this message translates to:
  /// **'EXISTS'**
  String get projectFolderBadgeExists;

  /// No description provided for @projectFolderBadgeUsedByOther.
  ///
  /// In en, this message translates to:
  /// **'USED BY OTHER PROJECT'**
  String get projectFolderBadgeUsedByOther;

  /// No description provided for @projectFolderBadgeInProjects.
  ///
  /// In en, this message translates to:
  /// **'IN PROJECTS'**
  String get projectFolderBadgeInProjects;

  /// No description provided for @projectFolderBadgeWorktreeOf.
  ///
  /// In en, this message translates to:
  /// **'WORKTREE · {projectName}'**
  String projectFolderBadgeWorktreeOf(String projectName);

  /// No description provided for @projectFolderBadgeWillCreate.
  ///
  /// In en, this message translates to:
  /// **'WILL CREATE'**
  String get projectFolderBadgeWillCreate;

  /// No description provided for @projectFolderBadgeNotFound.
  ///
  /// In en, this message translates to:
  /// **'NOT FOUND'**
  String get projectFolderBadgeNotFound;

  /// No description provided for @projectFolderBadgeNotAFolder.
  ///
  /// In en, this message translates to:
  /// **'NOT A FOLDER'**
  String get projectFolderBadgeNotAFolder;

  /// No description provided for @projectFolderBadgeUseAbsolute.
  ///
  /// In en, this message translates to:
  /// **'USE ABSOLUTE PATH'**
  String get projectFolderBadgeUseAbsolute;

  /// No description provided for @projectFolderRelocateAndSave.
  ///
  /// In en, this message translates to:
  /// **'Relocate & Save'**
  String get projectFolderRelocateAndSave;

  /// No description provided for @projectFolderCreateAndAdd.
  ///
  /// In en, this message translates to:
  /// **'Create & Add'**
  String get projectFolderCreateAndAdd;

  /// No description provided for @projectFolderLinkWorktree.
  ///
  /// In en, this message translates to:
  /// **'Link Worktree'**
  String get projectFolderLinkWorktree;

  /// No description provided for @projectFolderUpdateProject.
  ///
  /// In en, this message translates to:
  /// **'Update Project'**
  String get projectFolderUpdateProject;

  /// No description provided for @projectFolderAddProject.
  ///
  /// In en, this message translates to:
  /// **'Add Project'**
  String get projectFolderAddProject;

  /// No description provided for @worktreesDialogTitle.
  ///
  /// In en, this message translates to:
  /// **'{projectName} · Worktrees'**
  String worktreesDialogTitle(String projectName);

  /// No description provided for @worktreesCountOne.
  ///
  /// In en, this message translates to:
  /// **'{count} worktree'**
  String worktreesCountOne(int count);

  /// No description provided for @worktreesCountMany.
  ///
  /// In en, this message translates to:
  /// **'{count} worktrees'**
  String worktreesCountMany(int count);

  /// No description provided for @worktreesCountMatching.
  ///
  /// In en, this message translates to:
  /// **'{filtered} of {total} matching'**
  String worktreesCountMatching(int filtered, int total);

  /// No description provided for @worktreesDialogSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Pick a worktree to start a new session · {countLabel}'**
  String worktreesDialogSubtitle(String countLabel);

  /// No description provided for @worktreesSearchHint.
  ///
  /// In en, this message translates to:
  /// **'Filter by branch, folder, or path…'**
  String get worktreesSearchHint;

  /// No description provided for @worktreesEmptyNone.
  ///
  /// In en, this message translates to:
  /// **'No worktrees discovered for this project.'**
  String get worktreesEmptyNone;

  /// No description provided for @worktreesEmptyNoMatch.
  ///
  /// In en, this message translates to:
  /// **'No worktrees match \"{query}\".'**
  String worktreesEmptyNoMatch(String query);

  /// No description provided for @worktreesFooterHint.
  ///
  /// In en, this message translates to:
  /// **'↑↓ navigate · Enter new session · Esc close'**
  String get worktreesFooterHint;

  /// No description provided for @worktreesBadgeMain.
  ///
  /// In en, this message translates to:
  /// **'MAIN'**
  String get worktreesBadgeMain;

  /// No description provided for @worktreesBadgeRoot.
  ///
  /// In en, this message translates to:
  /// **'ROOT'**
  String get worktreesBadgeRoot;

  /// No description provided for @worktreesBadgeDetached.
  ///
  /// In en, this message translates to:
  /// **'DETACHED'**
  String get worktreesBadgeDetached;

  /// No description provided for @settingsNavGroupGeneral.
  ///
  /// In en, this message translates to:
  /// **'GENERAL'**
  String get settingsNavGroupGeneral;

  /// No description provided for @settingsNavGroupAgentsTools.
  ///
  /// In en, this message translates to:
  /// **'AGENTS & TOOLS'**
  String get settingsNavGroupAgentsTools;

  /// No description provided for @settingsNavGroupIntegrations.
  ///
  /// In en, this message translates to:
  /// **'INTEGRATIONS'**
  String get settingsNavGroupIntegrations;

  /// No description provided for @settingsTabNetwork.
  ///
  /// In en, this message translates to:
  /// **'Network'**
  String get settingsTabNetwork;

  /// No description provided for @settingsTabNetworkTitle.
  ///
  /// In en, this message translates to:
  /// **'Network & Proxy'**
  String get settingsTabNetworkTitle;

  /// No description provided for @settingsTabWebChips.
  ///
  /// In en, this message translates to:
  /// **'Web Chips'**
  String get settingsTabWebChips;

  /// No description provided for @settingsTabBrowser.
  ///
  /// In en, this message translates to:
  /// **'Browser'**
  String get settingsTabBrowser;

  /// No description provided for @settingsTabComputerUse.
  ///
  /// In en, this message translates to:
  /// **'Computer Use'**
  String get settingsTabComputerUse;

  /// No description provided for @settingsSubtitleAppearance.
  ///
  /// In en, this message translates to:
  /// **'Theme, accent color, language, subtle glow effects, and file icons'**
  String get settingsSubtitleAppearance;

  /// No description provided for @settingsSubtitleAgents.
  ///
  /// In en, this message translates to:
  /// **'Built-in ACP providers, custom agent servers, and diagnostics'**
  String get settingsSubtitleAgents;

  /// No description provided for @settingsSubtitleSkills.
  ///
  /// In en, this message translates to:
  /// **'Centralized cross-provider slash skills and federated discovery'**
  String get settingsSubtitleSkills;

  /// No description provided for @settingsSubtitleShortcuts.
  ///
  /// In en, this message translates to:
  /// **'Global Quick-Prompt hotkey and customizable in-app keybindings'**
  String get settingsSubtitleShortcuts;

  /// No description provided for @settingsSubtitleWebChips.
  ///
  /// In en, this message translates to:
  /// **'Inline progressive-disclosure site cards, icons, and custom URL rules'**
  String get settingsSubtitleWebChips;

  /// No description provided for @settingsSubtitleBrowser.
  ///
  /// In en, this message translates to:
  /// **'Built-in desktop browser logins, Edge/Chrome imports, and CDP reuse'**
  String get settingsSubtitleBrowser;

  /// No description provided for @settingsSubtitleComputerUse.
  ///
  /// In en, this message translates to:
  /// **'Desktop automation tier, safety kill-switch, permissions, and denylist'**
  String get settingsSubtitleComputerUse;

  /// No description provided for @settingsSubtitleUsage.
  ///
  /// In en, this message translates to:
  /// **'Live subscription rate-limit windows across connected providers'**
  String get settingsSubtitleUsage;

  /// No description provided for @settingsSubtitleWorkspace.
  ///
  /// In en, this message translates to:
  /// **'Default workspace path, file previews, prompt queue, and binaries'**
  String get settingsSubtitleWorkspace;

  /// No description provided for @settingsSubtitleNetwork.
  ///
  /// In en, this message translates to:
  /// **'SOCKS5 / HTTP proxy for ACP agents, Built-in Browser toggle, and direct bypass allowlist'**
  String get settingsSubtitleNetwork;

  /// No description provided for @settingsSessionDefaultsEyebrow.
  ///
  /// In en, this message translates to:
  /// **'SESSION DEFAULTS · {agentName}'**
  String settingsSessionDefaultsEyebrow(String agentName);

  /// No description provided for @settingsSessionDefaultsTitle.
  ///
  /// In en, this message translates to:
  /// **'Default Approval & Thinking'**
  String get settingsSessionDefaultsTitle;

  /// No description provided for @settingsSessionDefaultsDesc.
  ///
  /// In en, this message translates to:
  /// **'Remembered per agent and automatically applied to new chats, Quick-Prompt, and provider switches.'**
  String get settingsSessionDefaultsDesc;

  /// No description provided for @settingsDefaultApprovalLabel.
  ///
  /// In en, this message translates to:
  /// **'Default approval level'**
  String get settingsDefaultApprovalLabel;

  /// No description provided for @settingsDefaultThinkingLabel.
  ///
  /// In en, this message translates to:
  /// **'Default thinking level'**
  String get settingsDefaultThinkingLabel;

  /// No description provided for @settingsAgentDefaultOption.
  ///
  /// In en, this message translates to:
  /// **'Agent default'**
  String get settingsAgentDefaultOption;

  /// No description provided for @settingsThinkingClampHint.
  ///
  /// In en, this message translates to:
  /// **'Models with fewer thinking levels automatically clamp to their closest supported effort.'**
  String get settingsThinkingClampHint;

  /// No description provided for @settingsModePlan.
  ///
  /// In en, this message translates to:
  /// **'Plan'**
  String get settingsModePlan;

  /// No description provided for @settingsModeAskBeforeEdits.
  ///
  /// In en, this message translates to:
  /// **'Ask before edits'**
  String get settingsModeAskBeforeEdits;

  /// No description provided for @settingsModeAcceptEdits.
  ///
  /// In en, this message translates to:
  /// **'Accept edits'**
  String get settingsModeAcceptEdits;

  /// No description provided for @settingsModeAuto.
  ///
  /// In en, this message translates to:
  /// **'Auto'**
  String get settingsModeAuto;

  /// No description provided for @settingsModeBypassPermissions.
  ///
  /// In en, this message translates to:
  /// **'Bypass permissions'**
  String get settingsModeBypassPermissions;

  /// No description provided for @settingsThinkingLow.
  ///
  /// In en, this message translates to:
  /// **'Low'**
  String get settingsThinkingLow;

  /// No description provided for @settingsThinkingMedium.
  ///
  /// In en, this message translates to:
  /// **'Medium'**
  String get settingsThinkingMedium;

  /// No description provided for @settingsThinkingHigh.
  ///
  /// In en, this message translates to:
  /// **'High'**
  String get settingsThinkingHigh;

  /// No description provided for @settingsThinkingExtra.
  ///
  /// In en, this message translates to:
  /// **'Extra'**
  String get settingsThinkingExtra;

  /// No description provided for @settingsPromptQueueHeading.
  ///
  /// In en, this message translates to:
  /// **'PROMPT QUEUE & INSTANT SEND'**
  String get settingsPromptQueueHeading;

  /// No description provided for @settingsBusyEnterTitle.
  ///
  /// In en, this message translates to:
  /// **'While agent is busy, Enter key'**
  String get settingsBusyEnterTitle;

  /// No description provided for @settingsBusyEnterSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Ctrl/⌘+Enter automatically triggers the alternate action'**
  String get settingsBusyEnterSubtitle;

  /// No description provided for @settingsBusyQueuesPrompt.
  ///
  /// In en, this message translates to:
  /// **'Queues prompt'**
  String get settingsBusyQueuesPrompt;

  /// No description provided for @settingsBusyInterruptsSends.
  ///
  /// In en, this message translates to:
  /// **'Interrupts & sends'**
  String get settingsBusyInterruptsSends;

  /// No description provided for @settingsPersistQueueTitle.
  ///
  /// In en, this message translates to:
  /// **'Persist queued prompts across restarts'**
  String get settingsPersistQueueTitle;

  /// No description provided for @settingsPersistQueueSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Off keeps queues strictly ephemeral in memory; On restores them paused from SQLite'**
  String get settingsPersistQueueSubtitle;

  /// No description provided for @settingsQueueEphemeral.
  ///
  /// In en, this message translates to:
  /// **'Ephemeral'**
  String get settingsQueueEphemeral;

  /// No description provided for @settingsQueuePersist.
  ///
  /// In en, this message translates to:
  /// **'Persist'**
  String get settingsQueuePersist;

  /// No description provided for @settingsExternalEditorTitle.
  ///
  /// In en, this message translates to:
  /// **'External editor'**
  String get settingsExternalEditorTitle;

  /// No description provided for @settingsExternalEditorSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Used by the \'Open in {editorLabel}\' button in Preview, Review, and Changes'**
  String settingsExternalEditorSubtitle(String editorLabel);

  /// No description provided for @settingsExternalEditorTooltip.
  ///
  /// In en, this message translates to:
  /// **'Choose external editor preset'**
  String get settingsExternalEditorTooltip;

  /// No description provided for @settingsCommandBadge.
  ///
  /// In en, this message translates to:
  /// **'COMMAND'**
  String get settingsCommandBadge;

  /// No description provided for @settingsExternalEditorOsDefault.
  ///
  /// In en, this message translates to:
  /// **'Uses operating system default app'**
  String get settingsExternalEditorOsDefault;

  /// No description provided for @settingsExternalEditorPresetsHint.
  ///
  /// In en, this message translates to:
  /// **'Presets: VS Code · Cursor · Zed · System'**
  String get settingsExternalEditorPresetsHint;

  /// No description provided for @settingsImageThumbnailsTitle.
  ///
  /// In en, this message translates to:
  /// **'Image attachment thumbnails & lightbox'**
  String get settingsImageThumbnailsTitle;

  /// No description provided for @settingsImageThumbnailsSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Show compact thumbnails in composer/transcript and open images in centered lightbox'**
  String get settingsImageThumbnailsSubtitle;

  /// No description provided for @settingsExecLabel.
  ///
  /// In en, this message translates to:
  /// **'{agentName} executable ({command})'**
  String settingsExecLabel(String agentName, String command);

  /// No description provided for @settingsExecAutoDetectHint.
  ///
  /// In en, this message translates to:
  /// **'Auto-detect {command} on PATH'**
  String settingsExecAutoDetectHint(String command);

  /// No description provided for @settingsExecLeaveBlank.
  ///
  /// In en, this message translates to:
  /// **'Leave blank to auto-detect'**
  String get settingsExecLeaveBlank;

  /// No description provided for @settingsExecAccount.
  ///
  /// In en, this message translates to:
  /// **'Account…'**
  String get settingsExecAccount;

  /// No description provided for @settingsAgentNotFound.
  ///
  /// In en, this message translates to:
  /// **'Not found on PATH'**
  String get settingsAgentNotFound;

  /// No description provided for @settingsAgentSignInRequired.
  ///
  /// In en, this message translates to:
  /// **'Sign-in required'**
  String get settingsAgentSignInRequired;

  /// No description provided for @settingsAgentDefaultBadge.
  ///
  /// In en, this message translates to:
  /// **'DEFAULT'**
  String get settingsAgentDefaultBadge;

  /// No description provided for @settingsAgentSetDefault.
  ///
  /// In en, this message translates to:
  /// **'Set default'**
  String get settingsAgentSetDefault;

  /// No description provided for @settingsAgentRemoveCustomTooltip.
  ///
  /// In en, this message translates to:
  /// **'Remove custom agent'**
  String get settingsAgentRemoveCustomTooltip;

  /// No description provided for @settingsDiagnosticsStorageSummary.
  ///
  /// In en, this message translates to:
  /// **'polyglot.db ({size}) · {sessions} sessions · {agents} agents · {models} cached models'**
  String settingsDiagnosticsStorageSummary(
    String size,
    int sessions,
    int agents,
    int models,
  );

  /// No description provided for @settingsDiagnosticsInMemory.
  ///
  /// In en, this message translates to:
  /// **'in-memory'**
  String get settingsDiagnosticsInMemory;

  /// No description provided for @settingsDiagnosticsOpenLogsFolder.
  ///
  /// In en, this message translates to:
  /// **'Open logs folder'**
  String get settingsDiagnosticsOpenLogsFolder;

  /// No description provided for @settingsDiagnosticsCopied.
  ///
  /// In en, this message translates to:
  /// **'Copied diagnostics'**
  String get settingsDiagnosticsCopied;

  /// No description provided for @settingsDiagnosticsCopy.
  ///
  /// In en, this message translates to:
  /// **'Copy diagnostics'**
  String get settingsDiagnosticsCopy;

  /// No description provided for @networkProxyEyebrow.
  ///
  /// In en, this message translates to:
  /// **'PROXY'**
  String get networkProxyEyebrow;

  /// No description provided for @networkProxyTitle.
  ///
  /// In en, this message translates to:
  /// **'Application Proxy'**
  String get networkProxyTitle;

  /// No description provided for @networkProxyDesc.
  ///
  /// In en, this message translates to:
  /// **'Configure a SOCKS5 or HTTP proxy (identical to launching with HTTPS_PROXY / ALL_PROXY). Applies to ACP agent processes and optionally to the Built-in Browser.'**
  String get networkProxyDesc;

  /// No description provided for @networkEnableProxyTitle.
  ///
  /// In en, this message translates to:
  /// **'Enable custom proxy'**
  String get networkEnableProxyTitle;

  /// No description provided for @networkEnableProxySubtitle.
  ///
  /// In en, this message translates to:
  /// **'Injects HTTP_PROXY, HTTPS_PROXY, and ALL_PROXY into spawned ACP agents'**
  String get networkEnableProxySubtitle;

  /// No description provided for @networkProxyHint.
  ///
  /// In en, this message translates to:
  /// **'socks5h://127.0.0.1:17890 or http://127.0.0.1:7890'**
  String get networkProxyHint;

  /// No description provided for @networkShellEnvDetected.
  ///
  /// In en, this message translates to:
  /// **'Shell env detected:'**
  String get networkShellEnvDetected;

  /// No description provided for @networkUseShellProxy.
  ///
  /// In en, this message translates to:
  /// **'Use {url}'**
  String networkUseShellProxy(String url);

  /// No description provided for @networkBrowserEyebrow.
  ///
  /// In en, this message translates to:
  /// **'BUILT-IN BROWSER'**
  String get networkBrowserEyebrow;

  /// No description provided for @networkBrowserTitle.
  ///
  /// In en, this message translates to:
  /// **'Browser Proxy & Direct Allowlist'**
  String get networkBrowserTitle;

  /// No description provided for @networkBrowserDesc.
  ///
  /// In en, this message translates to:
  /// **'Choose whether Polyglot\'s side-panel browser uses the proxy above, and list intranet hosts or domains that should always bypass the proxy.'**
  String get networkBrowserDesc;

  /// No description provided for @networkApplyBrowserProxyTitle.
  ///
  /// In en, this message translates to:
  /// **'Apply proxy to Built-in Browser'**
  String get networkApplyBrowserProxyTitle;

  /// No description provided for @networkApplyBrowserProxyUsingUrl.
  ///
  /// In en, this message translates to:
  /// **'Chromium launches with --proxy-server={url}'**
  String networkApplyBrowserProxyUsingUrl(String url);

  /// No description provided for @networkApplyBrowserProxyWhenEnabled.
  ///
  /// In en, this message translates to:
  /// **'Uses the proxy URL above when enabled'**
  String get networkApplyBrowserProxyWhenEnabled;

  /// No description provided for @networkApplyBrowserProxyDirect.
  ///
  /// In en, this message translates to:
  /// **'Built-in Browser connects directly (--no-proxy-server)'**
  String get networkApplyBrowserProxyDirect;

  /// No description provided for @networkBypassTitle.
  ///
  /// In en, this message translates to:
  /// **'Direct / No-Proxy Allowlist (Built-in Browser)'**
  String get networkBypassTitle;

  /// No description provided for @networkBypassDesc.
  ///
  /// In en, this message translates to:
  /// **'Hosts, IPs, or wildcards that bypass the proxy (e.g. 192.0.2.10, *.internal.example). Loopback (localhost, 127.0.0.1, ::1) is always bypassed automatically.'**
  String get networkBypassDesc;

  /// No description provided for @networkBrowserNeedsRestart.
  ///
  /// In en, this message translates to:
  /// **'Built-in Browser is running with previous proxy flags. Restart it to apply your changes now.'**
  String get networkBrowserNeedsRestart;

  /// No description provided for @networkBrowserRunningNote.
  ///
  /// In en, this message translates to:
  /// **'Built-in Browser is running. Restart it anytime to reload proxy flags.'**
  String get networkBrowserRunningNote;

  /// No description provided for @networkRestartingBrowser.
  ///
  /// In en, this message translates to:
  /// **'Restarting…'**
  String get networkRestartingBrowser;

  /// No description provided for @networkRestartBrowser.
  ///
  /// In en, this message translates to:
  /// **'Restart Browser'**
  String get networkRestartBrowser;

  /// No description provided for @networkNoticeCleared.
  ///
  /// In en, this message translates to:
  /// **'Cleared custom proxy URL. Polyglot will inherit your shell environment.'**
  String get networkNoticeCleared;

  /// No description provided for @networkNoticeSaved.
  ///
  /// In en, this message translates to:
  /// **'Saved proxy {url}. New ACP agent sessions use it automatically.'**
  String networkNoticeSaved(String url);

  /// No description provided for @networkNoticeEnabledEmpty.
  ///
  /// In en, this message translates to:
  /// **'Custom proxy enabled — enter a proxy URL below (e.g. socks5h://127.0.0.1:17890).'**
  String get networkNoticeEnabledEmpty;

  /// No description provided for @networkNoticeEnabled.
  ///
  /// In en, this message translates to:
  /// **'Custom proxy enabled ({url}).'**
  String networkNoticeEnabled(String url);

  /// No description provided for @networkNoticeDisabled.
  ///
  /// In en, this message translates to:
  /// **'Custom proxy disabled. Polyglot will inherit your shell environment.'**
  String get networkNoticeDisabled;

  /// No description provided for @networkNoticeBrowserProxyOn.
  ///
  /// In en, this message translates to:
  /// **'Built-in Browser will route traffic through the proxy (except bypass allowlist entries).'**
  String get networkNoticeBrowserProxyOn;

  /// No description provided for @networkNoticeBrowserProxyOff.
  ///
  /// In en, this message translates to:
  /// **'Built-in Browser will connect directly (--no-proxy-server), bypassing app and shell proxies.'**
  String get networkNoticeBrowserProxyOff;

  /// No description provided for @networkNoticeBypassAdded.
  ///
  /// In en, this message translates to:
  /// **'Added {domains} to the Built-in Browser direct bypass allowlist.'**
  String networkNoticeBypassAdded(String domains);

  /// No description provided for @networkNoticeBrowserRestarted.
  ///
  /// In en, this message translates to:
  /// **'Restarted Built-in Browser with the updated proxy configuration.'**
  String get networkNoticeBrowserRestarted;

  /// No description provided for @networkNoticeBrowserRestartFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not restart Built-in Browser.'**
  String get networkNoticeBrowserRestartFailed;

  /// No description provided for @networkProxyModeTitle.
  ///
  /// In en, this message translates to:
  /// **'Proxy routing mode'**
  String get networkProxyModeTitle;

  /// No description provided for @networkProxyModeInherit.
  ///
  /// In en, this message translates to:
  /// **'System / Shell'**
  String get networkProxyModeInherit;

  /// No description provided for @networkProxyModeCustom.
  ///
  /// In en, this message translates to:
  /// **'Custom Proxy'**
  String get networkProxyModeCustom;

  /// No description provided for @networkProxyModeDirect.
  ///
  /// In en, this message translates to:
  /// **'Force Direct'**
  String get networkProxyModeDirect;

  /// No description provided for @networkProxyModeInheritDesc.
  ///
  /// In en, this message translates to:
  /// **'Inherit HTTP_PROXY / HTTPS_PROXY / ALL_PROXY from your shell and OS environment.'**
  String get networkProxyModeInheritDesc;

  /// No description provided for @networkProxyModeCustomDesc.
  ///
  /// In en, this message translates to:
  /// **'Override HTTP_PROXY, HTTPS_PROXY, and ALL_PROXY for spawned ACP agents, Relay Hub HTTP/WS, and optionally the Built-in Browser.'**
  String get networkProxyModeCustomDesc;

  /// No description provided for @networkProxyModeDirectDesc.
  ///
  /// In en, this message translates to:
  /// **'Actively strip proxy environment variables from spawned ACP agents, Relay Hub, and the Built-in Browser so they connect directly.'**
  String get networkProxyModeDirectDesc;

  /// No description provided for @networkNoticeDirect.
  ///
  /// In en, this message translates to:
  /// **'Forced direct mode enabled. Spawned ACP agents, Relay Hub, and the Built-in Browser will ignore shell proxy variables.'**
  String get networkNoticeDirect;

  /// No description provided for @networkTestProxy.
  ///
  /// In en, this message translates to:
  /// **'Test'**
  String get networkTestProxy;

  /// No description provided for @networkTestingProxy.
  ///
  /// In en, this message translates to:
  /// **'Testing…'**
  String get networkTestingProxy;

  /// No description provided for @networkProxyReachable.
  ///
  /// In en, this message translates to:
  /// **'Proxy {url} is reachable ({ms} ms).'**
  String networkProxyReachable(String url, int ms);

  /// No description provided for @networkProxyUnreachable.
  ///
  /// In en, this message translates to:
  /// **'Custom proxy {url} failed check: {reason}'**
  String networkProxyUnreachable(String url, String reason);

  /// No description provided for @networkProxyExternalBrowserNote.
  ///
  /// In en, this message translates to:
  /// **'External desktop browsers launched during OAuth sign-in follow your OS system proxy. If sign-in fails exchanging the callback code, verify the custom proxy above matches your working proxy or switch to System / Shell or Force Direct.'**
  String get networkProxyExternalBrowserNote;

  /// No description provided for @networkApplyBrowserProxyForcedDirect.
  ///
  /// In en, this message translates to:
  /// **'Application proxy mode is set to Force Direct — Built-in Browser connects directly (--no-proxy-server).'**
  String get networkApplyBrowserProxyForcedDirect;

  /// No description provided for @browserSettingsEyebrow.
  ///
  /// In en, this message translates to:
  /// **'BUILT-IN BROWSER'**
  String get browserSettingsEyebrow;

  /// No description provided for @browserSettingsTitle.
  ///
  /// In en, this message translates to:
  /// **'Polyglot Desktop Browser'**
  String get browserSettingsTitle;

  /// No description provided for @browserSettingsDescOn.
  ///
  /// In en, this message translates to:
  /// **'Browse and sign in right inside Polyglot\'s side panel. Your logins automatically unlock private link previews and AI web tasks.'**
  String get browserSettingsDescOn;

  /// No description provided for @browserSettingsDescOff.
  ///
  /// In en, this message translates to:
  /// **'Side-panel browser is turned off. Turn this on to browse inside Polyglot and unlock private link previews.'**
  String get browserSettingsDescOff;

  /// No description provided for @browserOpenLinksTitle.
  ///
  /// In en, this message translates to:
  /// **'Open web links inside Polyglot'**
  String get browserOpenLinksTitle;

  /// No description provided for @browserOpenLinksSubtitleOn.
  ///
  /// In en, this message translates to:
  /// **'Clicking a web link or preview chip opens it inside Polyglot\'s side panel.'**
  String get browserOpenLinksSubtitleOn;

  /// No description provided for @browserOpenLinksSubtitleOff.
  ///
  /// In en, this message translates to:
  /// **'Clicking a web link or preview chip opens it in your default desktop browser.'**
  String get browserOpenLinksSubtitleOff;

  /// No description provided for @browserSignInPrivateSites.
  ///
  /// In en, this message translates to:
  /// **'Sign in to private sites'**
  String get browserSignInPrivateSites;

  /// No description provided for @browserOpenSideBrowser.
  ///
  /// In en, this message translates to:
  /// **'Open Side Browser'**
  String get browserOpenSideBrowser;

  /// No description provided for @browserOpenSideBrowserTooltip.
  ///
  /// In en, this message translates to:
  /// **'Opens this page inside Polyglot\'s side-panel Browser tab'**
  String get browserOpenSideBrowserTooltip;

  /// No description provided for @browserNoChromiumWarning.
  ///
  /// In en, this message translates to:
  /// **'No Chromium browser (Chrome or Edge) was detected for the side-panel browser. Install Chrome or Edge to unlock Built-in Browser.'**
  String get browserNoChromiumWarning;

  /// No description provided for @browserAskAgentInstall.
  ///
  /// In en, this message translates to:
  /// **'Ask Agent to Install'**
  String get browserAskAgentInstall;

  /// No description provided for @browserAskAgentInstallChromeTooltip.
  ///
  /// In en, this message translates to:
  /// **'Pre-fills your chat input so your agent installs Chrome in one Enter'**
  String get browserAskAgentInstallChromeTooltip;

  /// No description provided for @browserCopyInstallCommand.
  ///
  /// In en, this message translates to:
  /// **'Copy Install Command'**
  String get browserCopyInstallCommand;

  /// No description provided for @browserChromeInstallDesc.
  ///
  /// In en, this message translates to:
  /// **'Chrome install command'**
  String get browserChromeInstallDesc;

  /// No description provided for @browserSignedInSitesCount.
  ///
  /// In en, this message translates to:
  /// **'Signed-in sites ({count})'**
  String browserSignedInSitesCount(int count);

  /// No description provided for @browserNoSignedInSitesYet.
  ///
  /// In en, this message translates to:
  /// **'No signed-in sites yet'**
  String get browserNoSignedInSitesYet;

  /// No description provided for @browserAutoSavedBadge.
  ///
  /// In en, this message translates to:
  /// **'AUTO-SAVED'**
  String get browserAutoSavedBadge;

  /// No description provided for @browserSignedInSitesHint.
  ///
  /// In en, this message translates to:
  /// **'Open GitHub, Linear, or Notion above and sign in once — Polyglot remembers your login automatically so private link previews load right in chat.'**
  String get browserSignedInSitesHint;

  /// No description provided for @browserMoreDomainsBadge.
  ///
  /// In en, this message translates to:
  /// **'+{count} MORE'**
  String browserMoreDomainsBadge(int count);

  /// No description provided for @browserRefreshLogins.
  ///
  /// In en, this message translates to:
  /// **'Refresh Logins'**
  String get browserRefreshLogins;

  /// No description provided for @browserRefreshLoginsTooltip.
  ///
  /// In en, this message translates to:
  /// **'Checks your open browser now to pick up any fresh sign-ins'**
  String get browserRefreshLoginsTooltip;

  /// No description provided for @browserSignOutClear.
  ///
  /// In en, this message translates to:
  /// **'Sign Out & Clear'**
  String get browserSignOutClear;

  /// No description provided for @browserSignOutClearTooltip.
  ///
  /// In en, this message translates to:
  /// **'Clears all saved logins and browsing data from Polyglot\'s side browser'**
  String get browserSignOutClearTooltip;

  /// No description provided for @browserAiEyebrow.
  ///
  /// In en, this message translates to:
  /// **'AI BROWSING'**
  String get browserAiEyebrow;

  /// No description provided for @browserAiTitle.
  ///
  /// In en, this message translates to:
  /// **'Let AI Browse the Web'**
  String get browserAiTitle;

  /// No description provided for @browserAiDescOn.
  ///
  /// In en, this message translates to:
  /// **'Allow AI assistants in your chats to open web pages, read live content, fill forms, and take screenshots for you.'**
  String get browserAiDescOn;

  /// No description provided for @browserAiDescOff.
  ///
  /// In en, this message translates to:
  /// **'AI assistants cannot open or interact with web pages. Turn this on to allow web tasks in chat.'**
  String get browserAiDescOff;

  /// No description provided for @browserModeHeading.
  ///
  /// In en, this message translates to:
  /// **'Browsing Mode'**
  String get browserModeHeading;

  /// No description provided for @browserModeEffectNote.
  ///
  /// In en, this message translates to:
  /// **'Takes effect when starting a new chat session.'**
  String get browserModeEffectNote;

  /// No description provided for @browserModeBuiltIn.
  ///
  /// In en, this message translates to:
  /// **'Built-in'**
  String get browserModeBuiltIn;

  /// No description provided for @browserModePlaywright.
  ///
  /// In en, this message translates to:
  /// **'Playwright'**
  String get browserModePlaywright;

  /// No description provided for @browserModeDevTools.
  ///
  /// In en, this message translates to:
  /// **'DevTools'**
  String get browserModeDevTools;

  /// No description provided for @browserOutcomeBuiltIn.
  ///
  /// In en, this message translates to:
  /// **'AI opens and controls Polyglot\'s side-panel browser directly. Works out of the box with zero setup — great for reading pages, clicking, and typing.'**
  String get browserOutcomeBuiltIn;

  /// No description provided for @browserOutcomePlaywrightExternal.
  ///
  /// In en, this message translates to:
  /// **'AI controls your linked Edge or Chrome window using Playwright across tabs, keeping all of your existing website logins.'**
  String get browserOutcomePlaywrightExternal;

  /// No description provided for @browserOutcomePlaywrightSide.
  ///
  /// In en, this message translates to:
  /// **'AI opens Polyglot\'s multi-tab side-panel browser automatically and uses Playwright for reliable form-filling, multi-tab workflows, and screenshots.'**
  String get browserOutcomePlaywrightSide;

  /// No description provided for @browserOutcomeDevToolsAutoChrome.
  ///
  /// In en, this message translates to:
  /// **'AI connects directly to your open Chrome window to inspect console logs, network activity, and screenshots — keeping your active logins.'**
  String get browserOutcomeDevToolsAutoChrome;

  /// No description provided for @browserOutcomeDevToolsExternal.
  ///
  /// In en, this message translates to:
  /// **'AI inspects your linked Edge or Chrome window with full developer tools, console logs, and network details.'**
  String get browserOutcomeDevToolsExternal;

  /// No description provided for @browserOutcomeDevToolsSide.
  ///
  /// In en, this message translates to:
  /// **'AI opens Polyglot\'s multi-tab side-panel browser automatically with full developer tools — console logs, network activity, and screenshots.'**
  String get browserOutcomeDevToolsSide;

  /// No description provided for @browserNodeMissingWarning.
  ///
  /// In en, this message translates to:
  /// **'Node.js is needed for {modeLabel} mode. Let your agent install it in one Enter, copy the install command, or switch to Built-in.'**
  String browserNodeMissingWarning(String modeLabel);

  /// No description provided for @browserAskAgentSetup.
  ///
  /// In en, this message translates to:
  /// **'Ask Agent to Set Up'**
  String get browserAskAgentSetup;

  /// No description provided for @browserAskAgentSetupNodeTooltip.
  ///
  /// In en, this message translates to:
  /// **'Pre-fills your chat input so your agent installs Node.js and {modeLabel} in one Enter'**
  String browserAskAgentSetupNodeTooltip(String modeLabel);

  /// No description provided for @browserNodeInstallDesc.
  ///
  /// In en, this message translates to:
  /// **'Node.js install command'**
  String get browserNodeInstallDesc;

  /// No description provided for @browserAskAgentSetupMode.
  ///
  /// In en, this message translates to:
  /// **'Ask Agent to Set Up {modeLabel}'**
  String browserAskAgentSetupMode(String modeLabel);

  /// No description provided for @browserAskAgentSetupModeTooltip.
  ///
  /// In en, this message translates to:
  /// **'Pre-fills your chat input to pre-install & verify {modeLabel} in one Enter'**
  String browserAskAgentSetupModeTooltip(String modeLabel);

  /// No description provided for @browserCopySetupCommand.
  ///
  /// In en, this message translates to:
  /// **'Copy Setup Command'**
  String get browserCopySetupCommand;

  /// No description provided for @browserModeSetupDesc.
  ///
  /// In en, this message translates to:
  /// **'{modeLabel} setup command'**
  String browserModeSetupDesc(String modeLabel);

  /// No description provided for @browserConnectOpenChromeTitle.
  ///
  /// In en, this message translates to:
  /// **'Connect directly to my open Chrome'**
  String get browserConnectOpenChromeTitle;

  /// No description provided for @browserConnectOpenChromeSubtitleOn.
  ///
  /// In en, this message translates to:
  /// **'AI uses your open Chrome tabs and existing logins without signing in again (Chrome 144+ with remote debugging enabled).'**
  String get browserConnectOpenChromeSubtitleOn;

  /// No description provided for @browserConnectOpenChromeSubtitleOff.
  ///
  /// In en, this message translates to:
  /// **'AI uses Polyglot\'s side-panel browser (or the linked browser below) instead.'**
  String get browserConnectOpenChromeSubtitleOff;

  /// No description provided for @browserDesktopEyebrow.
  ///
  /// In en, this message translates to:
  /// **'YOUR DESKTOP BROWSER'**
  String get browserDesktopEyebrow;

  /// No description provided for @browserDesktopTitle.
  ///
  /// In en, this message translates to:
  /// **'Edge & Chrome Integration'**
  String get browserDesktopTitle;

  /// No description provided for @browserDesktopDesc.
  ///
  /// In en, this message translates to:
  /// **'Optionally bring your bookmarks into Polyglot\'s address bar or let Polyglot share logins from an already signed-in Edge or Chrome window.'**
  String get browserDesktopDesc;

  /// No description provided for @browserSuggestBookmarksTitle.
  ///
  /// In en, this message translates to:
  /// **'Suggest Edge or Chrome bookmarks in address bar'**
  String get browserSuggestBookmarksTitle;

  /// No description provided for @browserSuggestBookmarksSubtitleOn.
  ///
  /// In en, this message translates to:
  /// **'Imported bookmarks and recent sites appear as autocomplete suggestions. Turning this off removes them immediately.'**
  String get browserSuggestBookmarksSubtitleOn;

  /// No description provided for @browserSuggestBookmarksSubtitleOff.
  ///
  /// In en, this message translates to:
  /// **'Polyglot never reads your Edge or Chrome profile unless you turn this on.'**
  String get browserSuggestBookmarksSubtitleOff;

  /// No description provided for @browserBookmarksReadySummary.
  ///
  /// In en, this message translates to:
  /// **'{bookmarkCount} {bookmarkWord} and {historyCount} {historyWord} ready from {browserName} ({profileName}).'**
  String browserBookmarksReadySummary(
    int bookmarkCount,
    String bookmarkWord,
    int historyCount,
    String historyWord,
    String browserName,
    String profileName,
  );

  /// No description provided for @browserBookmarkWordOne.
  ///
  /// In en, this message translates to:
  /// **'bookmark'**
  String get browserBookmarkWordOne;

  /// No description provided for @browserBookmarkWordMany.
  ///
  /// In en, this message translates to:
  /// **'bookmarks'**
  String get browserBookmarkWordMany;

  /// No description provided for @browserHistoryWordOne.
  ///
  /// In en, this message translates to:
  /// **'recent page'**
  String get browserHistoryWordOne;

  /// No description provided for @browserHistoryWordMany.
  ///
  /// In en, this message translates to:
  /// **'recent pages'**
  String get browserHistoryWordMany;

  /// No description provided for @browserBookmarksPrivacyNote.
  ///
  /// In en, this message translates to:
  /// **'Only bookmarks and recent page titles are imported — your browser passwords and logins stay private.'**
  String get browserBookmarksPrivacyNote;

  /// No description provided for @browserNoProfilesFound.
  ///
  /// In en, this message translates to:
  /// **'No Microsoft Edge or Google Chrome profiles were found on this computer.'**
  String get browserNoProfilesFound;

  /// No description provided for @browserReuseLoginsTitle.
  ///
  /// In en, this message translates to:
  /// **'Reuse logins from an open Edge or Chrome window'**
  String get browserReuseLoginsTitle;

  /// No description provided for @browserReuseLoginsSubtitleOn.
  ///
  /// In en, this message translates to:
  /// **'Private link previews and AI browsing use the websites you\'re signed into in that Edge or Chrome window.'**
  String get browserReuseLoginsSubtitleOn;

  /// No description provided for @browserReuseLoginsSubtitleOff.
  ///
  /// In en, this message translates to:
  /// **'Polyglot uses its own side-panel browser instead of connecting to an external browser.'**
  String get browserReuseLoginsSubtitleOff;

  /// No description provided for @browserCdpStep1.
  ///
  /// In en, this message translates to:
  /// **'1. Open a connectable browser window (or turn on Remote Debugging in Chrome):'**
  String get browserCdpStep1;

  /// No description provided for @browserOpenConnectableEdge.
  ///
  /// In en, this message translates to:
  /// **'Open Connectable Edge'**
  String get browserOpenConnectableEdge;

  /// No description provided for @browserOpenConnectableEdgeTooltip.
  ///
  /// In en, this message translates to:
  /// **'Launches a dedicated Edge window that Polyglot can safely share logins with'**
  String get browserOpenConnectableEdgeTooltip;

  /// No description provided for @browserOpenConnectableChrome.
  ///
  /// In en, this message translates to:
  /// **'Open Connectable Chrome'**
  String get browserOpenConnectableChrome;

  /// No description provided for @browserOpenConnectableChromeTooltip.
  ///
  /// In en, this message translates to:
  /// **'Launches a dedicated Chrome window that Polyglot can safely share logins with'**
  String get browserOpenConnectableChromeTooltip;

  /// No description provided for @browserCopyChromeSetupLink.
  ///
  /// In en, this message translates to:
  /// **'Copy Chrome Setup Link'**
  String get browserCopyChromeSetupLink;

  /// No description provided for @browserCopyChromeSetupLinkTooltip.
  ///
  /// In en, this message translates to:
  /// **'Copies chrome://inspect/#remote-debugging to paste into Chrome\'s address bar'**
  String get browserCopyChromeSetupLinkTooltip;

  /// No description provided for @browserCopiedChromeSetupLinkNotice.
  ///
  /// In en, this message translates to:
  /// **'Copied setup link — paste it into Chrome\'s address bar and toggle Remote Debugging on.'**
  String get browserCopiedChromeSetupLinkNotice;

  /// No description provided for @browserCdpStep2.
  ///
  /// In en, this message translates to:
  /// **'2. Verify connection:'**
  String get browserCdpStep2;

  /// No description provided for @browserCheckConnection.
  ///
  /// In en, this message translates to:
  /// **'Check Connection'**
  String get browserCheckConnection;

  /// No description provided for @browserConnectedNoticeOne.
  ///
  /// In en, this message translates to:
  /// **'Connected to {browserName} ({tabCount} open tab).'**
  String browserConnectedNoticeOne(String browserName, int tabCount);

  /// No description provided for @browserConnectedNoticeMany.
  ///
  /// In en, this message translates to:
  /// **'Connected to {browserName} ({tabCount} open tabs).'**
  String browserConnectedNoticeMany(String browserName, int tabCount);

  /// No description provided for @browserNotConnectedNotice.
  ///
  /// In en, this message translates to:
  /// **'No connectable browser detected yet. Click Open Connectable Edge/Chrome above, then try Check Connection again.'**
  String get browserNotConnectedNotice;

  /// No description provided for @browserYourBrowserFallback.
  ///
  /// In en, this message translates to:
  /// **'your browser'**
  String get browserYourBrowserFallback;

  /// No description provided for @browserMacAccessDenied.
  ///
  /// In en, this message translates to:
  /// **'macOS blocked reading {browserName} profiles (Operation not permitted). Add /Applications/polyglot.app in System Settings → Privacy & Security → Full Disk Access (click \"+\" if not listed), reopen Polyglot, then click Refresh.'**
  String browserMacAccessDenied(String browserName);

  /// No description provided for @browserGenericAccessDenied.
  ///
  /// In en, this message translates to:
  /// **'Permission denied when reading {browserName} profiles.'**
  String browserGenericAccessDenied(String browserName);

  /// No description provided for @browserOpenFullDiskAccess.
  ///
  /// In en, this message translates to:
  /// **'Open Full Disk Access'**
  String get browserOpenFullDiskAccess;

  /// No description provided for @browserInstalledNoProfiles.
  ///
  /// In en, this message translates to:
  /// **'Installed, but no user profiles were found.'**
  String get browserInstalledNoProfiles;

  /// No description provided for @browserBookmarksReady.
  ///
  /// In en, this message translates to:
  /// **'Bookmarks ready'**
  String get browserBookmarksReady;

  /// No description provided for @browserNoBookmarks.
  ///
  /// In en, this message translates to:
  /// **'No bookmarks'**
  String get browserNoBookmarks;

  /// No description provided for @browserRecentSitesReady.
  ///
  /// In en, this message translates to:
  /// **'Recent sites ready'**
  String get browserRecentSitesReady;

  /// No description provided for @browserNoHistory.
  ///
  /// In en, this message translates to:
  /// **'No history'**
  String get browserNoHistory;

  /// No description provided for @browserImportProfileTooltip.
  ///
  /// In en, this message translates to:
  /// **'Add bookmarks and recent sites from {profileName} to Polyglot\'s address bar'**
  String browserImportProfileTooltip(String profileName);

  /// No description provided for @browserNoticeOpenedUrl.
  ///
  /// In en, this message translates to:
  /// **'Opened {url} in Polyglot\'s side-panel browser. Sign in there and your private link previews will unlock automatically.'**
  String browserNoticeOpenedUrl(String url);

  /// No description provided for @browserNoticeOpenFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not open the side-panel browser.'**
  String get browserNoticeOpenFailed;

  /// No description provided for @browserNoticeRefreshedLogins.
  ///
  /// In en, this message translates to:
  /// **'Updated logins for {count} signed-in sites.'**
  String browserNoticeRefreshedLogins(int count);

  /// No description provided for @browserNoticeNoLoginsFound.
  ///
  /// In en, this message translates to:
  /// **'No signed-in sites found yet — open a site above and sign in first.'**
  String get browserNoticeNoLoginsFound;

  /// No description provided for @browserNoticeSignedOutAll.
  ///
  /// In en, this message translates to:
  /// **'Signed out of all sites and cleared saved side-panel browser data.'**
  String get browserNoticeSignedOutAll;

  /// No description provided for @browserNoticeCopiedCmd.
  ///
  /// In en, this message translates to:
  /// **'Copied {description} to your clipboard. Paste and run it in a terminal: {cmd}'**
  String browserNoticeCopiedCmd(String description, String cmd);

  /// No description provided for @browserNoticeImportedProfile.
  ///
  /// In en, this message translates to:
  /// **'Added {bookmarkCount} bookmarks and {historyCount} recent pages from {browserName} ({profileName}) to your address bar suggestions.'**
  String browserNoticeImportedProfile(
    int bookmarkCount,
    int historyCount,
    String browserName,
    String profileName,
  );

  /// No description provided for @browserNoticeImportFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not import profile data.'**
  String get browserNoticeImportFailed;

  /// No description provided for @browserTabNewTab.
  ///
  /// In en, this message translates to:
  /// **'New Tab'**
  String get browserTabNewTab;

  /// No description provided for @browserTabNewTabTooltip.
  ///
  /// In en, this message translates to:
  /// **'New tab'**
  String get browserTabNewTabTooltip;

  /// No description provided for @browserTabBackTooltip.
  ///
  /// In en, this message translates to:
  /// **'Back'**
  String get browserTabBackTooltip;

  /// No description provided for @browserTabForwardTooltip.
  ///
  /// In en, this message translates to:
  /// **'Forward'**
  String get browserTabForwardTooltip;

  /// No description provided for @browserTabStopLoadingTooltip.
  ///
  /// In en, this message translates to:
  /// **'Stop loading'**
  String get browserTabStopLoadingTooltip;

  /// No description provided for @browserTabReloadTooltip.
  ///
  /// In en, this message translates to:
  /// **'Reload'**
  String get browserTabReloadTooltip;

  /// No description provided for @browserTabAddressHint.
  ///
  /// In en, this message translates to:
  /// **'Enter URL or search…'**
  String get browserTabAddressHint;

  /// No description provided for @browserTabSignedInTooltip.
  ///
  /// In en, this message translates to:
  /// **'Signed-in sites ({count}): {domains} — click to refresh logins'**
  String browserTabSignedInTooltip(int count, String domains);

  /// No description provided for @browserTabPopOutTooltip.
  ///
  /// In en, this message translates to:
  /// **'Pop out into standalone window'**
  String get browserTabPopOutTooltip;

  /// No description provided for @browserTabOpenSystemTooltip.
  ///
  /// In en, this message translates to:
  /// **'Open in system browser'**
  String get browserTabOpenSystemTooltip;

  /// No description provided for @browserTabUnavailableTitle.
  ///
  /// In en, this message translates to:
  /// **'Side-panel browser unavailable'**
  String get browserTabUnavailableTitle;

  /// No description provided for @browserTabPopOutAction.
  ///
  /// In en, this message translates to:
  /// **'Pop out window ↗'**
  String get browserTabPopOutAction;

  /// No description provided for @browserTabBrowserSettings.
  ///
  /// In en, this message translates to:
  /// **'Browser Settings'**
  String get browserTabBrowserSettings;

  /// No description provided for @browserTabStartTitle.
  ///
  /// In en, this message translates to:
  /// **'Polyglot Docked Browser'**
  String get browserTabStartTitle;

  /// No description provided for @browserTabStartDesc.
  ///
  /// In en, this message translates to:
  /// **'Sign in once here so private link previews load automatically and your AI assistants can read or interact with live pages across tabs.'**
  String get browserTabStartDesc;

  /// No description provided for @browserTabImportedBookmarks.
  ///
  /// In en, this message translates to:
  /// **'IMPORTED BOOKMARKS ({count})'**
  String browserTabImportedBookmarks(int count);

  /// No description provided for @browserTabDisabledTitle.
  ///
  /// In en, this message translates to:
  /// **'Built-in Browser is disabled'**
  String get browserTabDisabledTitle;

  /// No description provided for @browserTabDisabledDesc.
  ///
  /// In en, this message translates to:
  /// **'Enable Polyglot Desktop Browser in Settings → Browser to browse and sign in right inside the side panel.'**
  String get browserTabDisabledDesc;

  /// No description provided for @browserTabOpenBrowserSettings.
  ///
  /// In en, this message translates to:
  /// **'Open Browser Settings'**
  String get browserTabOpenBrowserSettings;

  /// No description provided for @browserTabStartingStatus.
  ///
  /// In en, this message translates to:
  /// **'Starting side-panel browser…'**
  String get browserTabStartingStatus;

  /// No description provided for @browserTabLoadingPage.
  ///
  /// In en, this message translates to:
  /// **'Loading page…'**
  String get browserTabLoadingPage;

  /// No description provided for @cuEyebrowDesktopControl.
  ///
  /// In en, this message translates to:
  /// **'DESKTOP CONTROL'**
  String get cuEyebrowDesktopControl;

  /// No description provided for @cuTitle.
  ///
  /// In en, this message translates to:
  /// **'Computer Use'**
  String get cuTitle;

  /// No description provided for @cuDescOn.
  ///
  /// In en, this message translates to:
  /// **'On — Agents can view your screen, click buttons, type text, and switch windows under the rules below. Start a new chat or reconnect for changes to take effect.'**
  String get cuDescOn;

  /// No description provided for @cuDescOff.
  ///
  /// In en, this message translates to:
  /// **'Off — Agents cannot see your screen or touch your mouse and keyboard. Turn this on to let agents handle desktop tasks for you.'**
  String get cuDescOff;

  /// No description provided for @cuAllowAgentsTitle.
  ///
  /// In en, this message translates to:
  /// **'Allow chat agents to control desktop'**
  String get cuAllowAgentsTitle;

  /// No description provided for @cuAllowAgentsSubtitleOn.
  ///
  /// In en, this message translates to:
  /// **'On — Agents in new chats receive screen-view, click, scroll, and typing actions.'**
  String get cuAllowAgentsSubtitleOn;

  /// No description provided for @cuAllowAgentsSubtitleOff.
  ///
  /// In en, this message translates to:
  /// **'Off — Chat agents cannot request desktop actions.'**
  String get cuAllowAgentsSubtitleOff;

  /// No description provided for @cuScopeTitle.
  ///
  /// In en, this message translates to:
  /// **'Which windows agents can control'**
  String get cuScopeTitle;

  /// No description provided for @cuScopeSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Decide whether agents only touch regular apps or can also control Administrator windows.'**
  String get cuScopeSubtitle;

  /// No description provided for @cuScopeNormalApps.
  ///
  /// In en, this message translates to:
  /// **'Normal Apps'**
  String get cuScopeNormalApps;

  /// No description provided for @cuScopeAdminAppsToo.
  ///
  /// In en, this message translates to:
  /// **'Admin Apps Too'**
  String get cuScopeAdminAppsToo;

  /// No description provided for @cuScopeWinAdminReady.
  ///
  /// In en, this message translates to:
  /// **'Admin Apps Too — Agents can control both regular apps and Administrator windows (like Task Manager or Admin PowerShell).'**
  String get cuScopeWinAdminReady;

  /// No description provided for @cuScopeWinAdminMissing.
  ///
  /// In en, this message translates to:
  /// **'Admin Apps Too — Lets agents click and type inside Administrator windows after running a one-time Administrator setup below. Regular apps already work immediately.'**
  String get cuScopeWinAdminMissing;

  /// No description provided for @cuScopeWinNormal.
  ///
  /// In en, this message translates to:
  /// **'Normal Apps — Works right away on browsers, editors, Notepad, and everyday apps. Administrator windows stay protected and cannot be clicked.'**
  String get cuScopeWinNormal;

  /// No description provided for @cuScopeMacElevated.
  ///
  /// In en, this message translates to:
  /// **'Admin Apps Too — Sign Polyglot.app with a personal Keychain certificate so macOS keeps your Screen Recording and Accessibility approvals after updates.'**
  String get cuScopeMacElevated;

  /// No description provided for @cuScopeMacNormal.
  ///
  /// In en, this message translates to:
  /// **'Normal Apps — Uses standard macOS Accessibility and Screen Recording permissions from System Settings.'**
  String get cuScopeMacNormal;

  /// No description provided for @cuAskAgentSetupTooltip.
  ///
  /// In en, this message translates to:
  /// **'Fills your chat input with a ready-to-send setup prompt — just press Enter'**
  String get cuAskAgentSetupTooltip;

  /// No description provided for @cuCopyAdminSetupCmd.
  ///
  /// In en, this message translates to:
  /// **'Copy Admin Setup Command'**
  String get cuCopyAdminSetupCmd;

  /// No description provided for @cuHideSetupScript.
  ///
  /// In en, this message translates to:
  /// **'Hide Setup Script'**
  String get cuHideSetupScript;

  /// No description provided for @cuInspectSetupScript.
  ///
  /// In en, this message translates to:
  /// **'Inspect Setup Script'**
  String get cuInspectSetupScript;

  /// No description provided for @cuEyebrowMethod.
  ///
  /// In en, this message translates to:
  /// **'CONTROL METHOD'**
  String get cuEyebrowMethod;

  /// No description provided for @cuMethodTitle.
  ///
  /// In en, this message translates to:
  /// **'How Agents Control Your Screen'**
  String get cuMethodTitle;

  /// No description provided for @cuMethodDesc.
  ///
  /// In en, this message translates to:
  /// **'Pick whether agents control your current desktop directly or work inside a separate virtual desktop.'**
  String get cuMethodDesc;

  /// No description provided for @cuMethodConnectedBadge.
  ///
  /// In en, this message translates to:
  /// **'{method} · CONNECTED'**
  String cuMethodConnectedBadge(String method);

  /// No description provided for @cuBackendAutomatic.
  ///
  /// In en, this message translates to:
  /// **'Automatic'**
  String get cuBackendAutomatic;

  /// No description provided for @cuBackendBuiltIn.
  ///
  /// In en, this message translates to:
  /// **'Built-in'**
  String get cuBackendBuiltIn;

  /// No description provided for @cuInstalledToolsHeading.
  ///
  /// In en, this message translates to:
  /// **'Installed tools on this computer'**
  String get cuInstalledToolsHeading;

  /// No description provided for @cuCustomToolTitle.
  ///
  /// In en, this message translates to:
  /// **'Custom desktop tool'**
  String get cuCustomToolTitle;

  /// No description provided for @cuCustomToolDesc.
  ///
  /// In en, this message translates to:
  /// **'Polyglot starts this program automatically when an agent needs screen control and stops it when idle.'**
  String get cuCustomToolDesc;

  /// No description provided for @cuCustomToolCmdHint.
  ///
  /// In en, this message translates to:
  /// **'Program or command (e.g. npx, uvx)'**
  String get cuCustomToolCmdHint;

  /// No description provided for @cuCustomToolArgsHint.
  ///
  /// In en, this message translates to:
  /// **'Options (optional, e.g. -y windows-mcp)'**
  String get cuCustomToolArgsHint;

  /// No description provided for @cuEyebrowSafety.
  ///
  /// In en, this message translates to:
  /// **'SAFETY'**
  String get cuEyebrowSafety;

  /// No description provided for @cuSafetyTitle.
  ///
  /// In en, this message translates to:
  /// **'Stay in Control'**
  String get cuSafetyTitle;

  /// No description provided for @cuSafetyDesc.
  ///
  /// In en, this message translates to:
  /// **'A glowing border appears around your screen while an agent is acting. You can pause or stop it at any moment.'**
  String get cuSafetyDesc;

  /// No description provided for @cuBadgeStopped.
  ///
  /// In en, this message translates to:
  /// **'STOPPED'**
  String get cuBadgeStopped;

  /// No description provided for @cuBadgeReady.
  ///
  /// In en, this message translates to:
  /// **'READY'**
  String get cuBadgeReady;

  /// No description provided for @cuBadgeActiveNow.
  ///
  /// In en, this message translates to:
  /// **'ACTIVE NOW'**
  String get cuBadgeActiveNow;

  /// No description provided for @cuBadgePaused.
  ///
  /// In en, this message translates to:
  /// **'PAUSED'**
  String get cuBadgePaused;

  /// No description provided for @cuInstantStopTitle.
  ///
  /// In en, this message translates to:
  /// **'Instant stop shortcut'**
  String get cuInstantStopTitle;

  /// No description provided for @cuInstantStopDesc.
  ///
  /// In en, this message translates to:
  /// **'Press from any app to stop the agent immediately and cancel pending clicks or typing.'**
  String get cuInstantStopDesc;

  /// No description provided for @cuAskBeforeActionTitle.
  ///
  /// In en, this message translates to:
  /// **'Ask me before clicking or typing'**
  String get cuAskBeforeActionTitle;

  /// No description provided for @cuAskBeforeActionSubtitleOn.
  ///
  /// In en, this message translates to:
  /// **'On — Polyglot asks for your approval before every mouse click, drag, key press, or scroll.'**
  String get cuAskBeforeActionSubtitleOn;

  /// No description provided for @cuAskBeforeActionSubtitleOff.
  ///
  /// In en, this message translates to:
  /// **'Off — Agents can click, scroll, and type continuously without pausing for each step.'**
  String get cuAskBeforeActionSubtitleOff;

  /// No description provided for @cuPauseOnMouseTitle.
  ///
  /// In en, this message translates to:
  /// **'Pause automatically when I move the mouse'**
  String get cuPauseOnMouseTitle;

  /// No description provided for @cuPauseOnMouseSubtitleOn.
  ///
  /// In en, this message translates to:
  /// **'On — Moving your physical mouse immediately pauses the agent and hands control back to you.'**
  String get cuPauseOnMouseSubtitleOn;

  /// No description provided for @cuPauseOnMouseSubtitleOff.
  ///
  /// In en, this message translates to:
  /// **'Off — Moving your mouse will not interrupt an active agent action.'**
  String get cuPauseOnMouseSubtitleOff;

  /// No description provided for @cuSafetyPausedText.
  ///
  /// In en, this message translates to:
  /// **'Desktop control is paused. Click Resume when you want agents to act again.'**
  String get cuSafetyPausedText;

  /// No description provided for @cuSafetyActiveText.
  ///
  /// In en, this message translates to:
  /// **'An agent currently has control of the screen.'**
  String get cuSafetyActiveText;

  /// No description provided for @cuSafetyIdleText.
  ///
  /// In en, this message translates to:
  /// **'Cut off all desktop actions right away if something unexpected happens.'**
  String get cuSafetyIdleText;

  /// No description provided for @cuResumeControl.
  ///
  /// In en, this message translates to:
  /// **'Resume Control'**
  String get cuResumeControl;

  /// No description provided for @cuReleaseControl.
  ///
  /// In en, this message translates to:
  /// **'Release Control'**
  String get cuReleaseControl;

  /// No description provided for @cuEmergencyStop.
  ///
  /// In en, this message translates to:
  /// **'Emergency Stop'**
  String get cuEmergencyStop;

  /// No description provided for @cuEyebrowPrivacy.
  ///
  /// In en, this message translates to:
  /// **'PRIVACY'**
  String get cuEyebrowPrivacy;

  /// No description provided for @cuPrivacyTitle.
  ///
  /// In en, this message translates to:
  /// **'Apps Agents Can Never Touch'**
  String get cuPrivacyTitle;

  /// No description provided for @cuPrivacyDesc.
  ///
  /// In en, this message translates to:
  /// **'Agents cannot see, click, or type into any app listed below. If one is open in front, desktop actions are blocked automatically.'**
  String get cuPrivacyDesc;

  /// No description provided for @cuNoProtectedApps.
  ///
  /// In en, this message translates to:
  /// **'No protected apps added yet.'**
  String get cuNoProtectedApps;

  /// No description provided for @cuAddAppHint.
  ///
  /// In en, this message translates to:
  /// **'App name to protect (e.g. 1Password, Banking)'**
  String get cuAddAppHint;

  /// No description provided for @cuAddAppButton.
  ///
  /// In en, this message translates to:
  /// **'Add App'**
  String get cuAddAppButton;

  /// No description provided for @cuEyebrowSystemCheck.
  ///
  /// In en, this message translates to:
  /// **'SYSTEM CHECK'**
  String get cuEyebrowSystemCheck;

  /// No description provided for @cuSystemCheckTitle.
  ///
  /// In en, this message translates to:
  /// **'Permissions & Quick Test'**
  String get cuSystemCheckTitle;

  /// No description provided for @cuSystemCheckDescInitial.
  ///
  /// In en, this message translates to:
  /// **'Run Quick Test to confirm Polyglot can safely read your open windows without clicking anything.'**
  String get cuSystemCheckDescInitial;

  /// No description provided for @cuSystemCheckDescReady.
  ///
  /// In en, this message translates to:
  /// **'Your computer is ready for desktop control. Run Quick Test to see which open windows agents can detect.'**
  String get cuSystemCheckDescReady;

  /// No description provided for @cuSystemCheckDescMissing.
  ///
  /// In en, this message translates to:
  /// **'Grant the missing permissions below so agents can see and interact with your desktop.'**
  String get cuSystemCheckDescMissing;

  /// No description provided for @cuQuickTestButton.
  ///
  /// In en, this message translates to:
  /// **'Quick Test'**
  String get cuQuickTestButton;

  /// No description provided for @cuQuickTestPassed.
  ///
  /// In en, this message translates to:
  /// **'QUICK TEST PASSED'**
  String get cuQuickTestPassed;

  /// No description provided for @cuOpenWindowsFound.
  ///
  /// In en, this message translates to:
  /// **'{count} OPEN WINDOWS FOUND'**
  String cuOpenWindowsFound(int count);

  /// No description provided for @cuAdminWindowTag.
  ///
  /// In en, this message translates to:
  /// **' [Admin]'**
  String get cuAdminWindowTag;

  /// No description provided for @cuRevealApp.
  ///
  /// In en, this message translates to:
  /// **'Reveal App'**
  String get cuRevealApp;

  /// No description provided for @cuMacGuidanceStale.
  ///
  /// In en, this message translates to:
  /// **'System Settings still shows polyglot.app switched ON? That toggle is bound to an older build signature after updating/reinstalling. Use \"Reset & Re-open\" above (or remove polyglot.app with \"-\" and re-add with \"+\") to bind the new build.'**
  String get cuMacGuidanceStale;

  /// No description provided for @cuMacGuidanceAdHoc.
  ///
  /// In en, this message translates to:
  /// **'Already toggled ON in macOS System Settings? Local ad-hoc builds get a new code signature after each reinstall, so an old ON toggle no longer matches. Click \"Reset Stale\" on the row above (or \"-\" then \"+\" in System Settings) to re-bind.'**
  String get cuMacGuidanceAdHoc;

  /// No description provided for @cuMacGuidanceDefault.
  ///
  /// In en, this message translates to:
  /// **'Not seeing polyglot.app in System Settings? Click \"+\" at the bottom of the Accessibility / Screen Recording list, select /Applications/polyglot.app (or drag it in from Finder), and toggle it on. Screen Recording takes effect after quitting and reopening Polyglot.'**
  String get cuMacGuidanceDefault;

  /// No description provided for @cuSummaryAuto.
  ///
  /// In en, this message translates to:
  /// **'Automatic — Uses the best installed tool ({activeName}) and falls back to Built-in controls if none are installed.'**
  String cuSummaryAuto(String activeName);

  /// No description provided for @cuSummaryBuiltIn.
  ///
  /// In en, this message translates to:
  /// **'Built-in — Works right away with zero extra installs. Great for simple clicks, typing, and window switching.'**
  String get cuSummaryBuiltIn;

  /// No description provided for @cuSummaryCustom.
  ///
  /// In en, this message translates to:
  /// **'Custom — Delegates clicks, screenshots, and typing to your own desktop automation tool configured below.'**
  String get cuSummaryCustom;

  /// No description provided for @cuSummaryTerminator.
  ///
  /// In en, this message translates to:
  /// **'Terminator — Fast, accurate control of your live Windows apps by reading real buttons, menus, and text fields.'**
  String get cuSummaryTerminator;

  /// No description provided for @cuSummaryPeekaboo.
  ///
  /// In en, this message translates to:
  /// **'Peekaboo — Fast, accurate control of your live macOS apps with native screen capture and button detection.'**
  String get cuSummaryPeekaboo;

  /// No description provided for @cuSummaryCua.
  ///
  /// In en, this message translates to:
  /// **'CUA — Run agents inside a separate virtual desktop (so they don\'t move your mouse) or connect directly to a remote or local CUA desktop.'**
  String get cuSummaryCua;

  /// No description provided for @cuCuaWhereRuns.
  ///
  /// In en, this message translates to:
  /// **'Where CUA Runs'**
  String get cuCuaWhereRuns;

  /// No description provided for @cuCuaWhereRunsDesc.
  ///
  /// In en, this message translates to:
  /// **'Choose an isolated virtual desktop or connect directly to a real computer.'**
  String get cuCuaWhereRunsDesc;

  /// No description provided for @cuCuaSandbox.
  ///
  /// In en, this message translates to:
  /// **'Sandbox'**
  String get cuCuaSandbox;

  /// No description provided for @cuCuaDirect.
  ///
  /// In en, this message translates to:
  /// **'Direct'**
  String get cuCuaDirect;

  /// No description provided for @cuCuaSandboxDesc.
  ///
  /// In en, this message translates to:
  /// **'Sandbox — Agents work inside a separate container or VM desktop without moving your mouse or interrupting your apps.'**
  String get cuCuaSandboxDesc;

  /// No description provided for @cuCuaDirectDesc.
  ///
  /// In en, this message translates to:
  /// **'Direct — Controls this computer by default (leave target blank). Run the 1-time local setup command below so CUA can accept desktop actions on this PC.'**
  String get cuCuaDirectDesc;

  /// No description provided for @cuCuaSandboxHint.
  ///
  /// In en, this message translates to:
  /// **'Sandbox name (e.g. dev)'**
  String get cuCuaSandboxHint;

  /// No description provided for @cuCuaFindSandboxes.
  ///
  /// In en, this message translates to:
  /// **'Find Sandboxes'**
  String get cuCuaFindSandboxes;

  /// No description provided for @cuCuaAskCreateSandboxTooltip.
  ///
  /// In en, this message translates to:
  /// **'Fills your chat input to let your agent create the CUA sandbox — just press Enter'**
  String get cuCuaAskCreateSandboxTooltip;

  /// No description provided for @cuCuaCopyCreateSandbox.
  ///
  /// In en, this message translates to:
  /// **'Copy Command to Create Sandbox'**
  String get cuCuaCopyCreateSandbox;

  /// No description provided for @cuCuaCreateSandboxDesc.
  ///
  /// In en, this message translates to:
  /// **'create sandbox command'**
  String get cuCuaCreateSandboxDesc;

  /// No description provided for @cuCuaTargetLabel.
  ///
  /// In en, this message translates to:
  /// **'Target computer (optional — leave blank for this PC)'**
  String get cuCuaTargetLabel;

  /// No description provided for @cuCuaTargetHint.
  ///
  /// In en, this message translates to:
  /// **'Leave blank for this PC (127.0.0.1:3211), or enter another machine\'s IP:port'**
  String get cuCuaTargetHint;

  /// No description provided for @cuCuaTokenLabel.
  ///
  /// In en, this message translates to:
  /// **'Access token (optional — paste only if CUA setup prints one)'**
  String get cuCuaTokenLabel;

  /// No description provided for @cuCuaTokenHint.
  ///
  /// In en, this message translates to:
  /// **'Paste token here if shown (kept private)'**
  String get cuCuaTokenHint;

  /// No description provided for @cuCuaAskLocalSetupTooltip.
  ///
  /// In en, this message translates to:
  /// **'Fills your chat input to let your agent run CUA local host setup — just press Enter'**
  String get cuCuaAskLocalSetupTooltip;

  /// No description provided for @cuCuaCopyLocalSetup.
  ///
  /// In en, this message translates to:
  /// **'Copy 1-Time Local Setup Command'**
  String get cuCuaCopyLocalSetup;

  /// No description provided for @cuCuaLocalSetupDesc.
  ///
  /// In en, this message translates to:
  /// **'1-time local CUA setup command (paste token above if printed)'**
  String get cuCuaLocalSetupDesc;

  /// No description provided for @cuCuaFindTargets.
  ///
  /// In en, this message translates to:
  /// **'Find Targets'**
  String get cuCuaFindTargets;

  /// No description provided for @cuToolStatusReady.
  ///
  /// In en, this message translates to:
  /// **'Installed and ready to start automatically when needed.'**
  String get cuToolStatusReady;

  /// No description provided for @cuToolBadgeOnDemand.
  ///
  /// In en, this message translates to:
  /// **'ON DEMAND'**
  String get cuToolBadgeOnDemand;

  /// No description provided for @cuToolStatusOnDemand.
  ///
  /// In en, this message translates to:
  /// **'Runs automatically when needed. Install locally for faster startup.'**
  String get cuToolStatusOnDemand;

  /// No description provided for @cuToolBadgeWrongOs.
  ///
  /// In en, this message translates to:
  /// **'NOT FOR THIS OS'**
  String get cuToolBadgeWrongOs;

  /// No description provided for @cuToolStatusWrongOs.
  ///
  /// In en, this message translates to:
  /// **'Available on another operating system.'**
  String get cuToolStatusWrongOs;

  /// No description provided for @cuToolBadgeNotInstalled.
  ///
  /// In en, this message translates to:
  /// **'NOT INSTALLED'**
  String get cuToolBadgeNotInstalled;

  /// No description provided for @cuToolStatusNotInstalled.
  ///
  /// In en, this message translates to:
  /// **'Install once in your terminal, then click Refresh.'**
  String get cuToolStatusNotInstalled;

  /// No description provided for @cuToolAskAgentTooltip.
  ///
  /// In en, this message translates to:
  /// **'Pre-fills your chat input so your agent installs {presetName} in one Enter'**
  String cuToolAskAgentTooltip(String presetName);

  /// No description provided for @cuToolCopyInstall.
  ///
  /// In en, this message translates to:
  /// **'Copy Install'**
  String get cuToolCopyInstall;

  /// No description provided for @cuToolInstallDesc.
  ///
  /// In en, this message translates to:
  /// **'{presetName} install command'**
  String cuToolInstallDesc(String presetName);

  /// No description provided for @cuCheckWinUiaTitle.
  ///
  /// In en, this message translates to:
  /// **'Read buttons & menus'**
  String get cuCheckWinUiaTitle;

  /// No description provided for @cuCheckWinUiaGranted.
  ///
  /// In en, this message translates to:
  /// **'Ready — agents can inspect everyday desktop apps without extra popups.'**
  String get cuCheckWinUiaGranted;

  /// No description provided for @cuCheckWinUiaMissing.
  ///
  /// In en, this message translates to:
  /// **'Could not verify Windows app inspection. Click Re-check after checking PowerShell.'**
  String get cuCheckWinUiaMissing;

  /// No description provided for @cuCheckWinDpiTitle.
  ///
  /// In en, this message translates to:
  /// **'Multi-monitor click accuracy'**
  String get cuCheckWinDpiTitle;

  /// No description provided for @cuCheckWinDpiDetail.
  ///
  /// In en, this message translates to:
  /// **'Ready — click positions stay accurate across different screen scales and monitors.'**
  String get cuCheckWinDpiDetail;

  /// No description provided for @cuCheckWinCaptureTitle.
  ///
  /// In en, this message translates to:
  /// **'Screen view, clicking & typing'**
  String get cuCheckWinCaptureTitle;

  /// No description provided for @cuCheckWinCaptureDetail.
  ///
  /// In en, this message translates to:
  /// **'Ready — works right away on browsers, editors, Notepad, and regular apps.'**
  String get cuCheckWinCaptureDetail;

  /// No description provided for @cuCheckWinUiAccessTitle.
  ///
  /// In en, this message translates to:
  /// **'Administrator apps (optional)'**
  String get cuCheckWinUiAccessTitle;

  /// No description provided for @cuCheckWinUiAccessGranted.
  ///
  /// In en, this message translates to:
  /// **'Ready — agents can also click and type inside Administrator windows.'**
  String get cuCheckWinUiAccessGranted;

  /// No description provided for @cuCheckWinUiAccessMissing.
  ///
  /// In en, this message translates to:
  /// **'Optional — only needed if you want agents to control Administrator windows like Task Manager.'**
  String get cuCheckWinUiAccessMissing;

  /// No description provided for @cuCheckMacSandboxTitle.
  ///
  /// In en, this message translates to:
  /// **'Desktop automation access'**
  String get cuCheckMacSandboxTitle;

  /// No description provided for @cuCheckMacSandboxDetail.
  ///
  /// In en, this message translates to:
  /// **'Ready — Polyglot is configured to request macOS screen and app control.'**
  String get cuCheckMacSandboxDetail;

  /// No description provided for @cuCheckMacAccTitleStale.
  ///
  /// In en, this message translates to:
  /// **'Accessibility permission · Outdated after update'**
  String get cuCheckMacAccTitleStale;

  /// No description provided for @cuCheckMacAccTitle.
  ///
  /// In en, this message translates to:
  /// **'Accessibility permission'**
  String get cuCheckMacAccTitle;

  /// No description provided for @cuCheckMacAccGranted.
  ///
  /// In en, this message translates to:
  /// **'Granted — agents can read app buttons and send clicks or keystrokes.'**
  String get cuCheckMacAccGranted;

  /// No description provided for @cuCheckMacAccStale.
  ///
  /// In en, this message translates to:
  /// **'System Settings may still show polyglot.app toggled ON for an older build signature. Click Reset & Re-open to clear the stale entry, then toggle Polyglot back on.'**
  String get cuCheckMacAccStale;

  /// No description provided for @cuCheckMacAccMissing.
  ///
  /// In en, this message translates to:
  /// **'Needed so agents can click buttons and type into macOS apps. Click Open Accessibility to register Polyglot, then enable polyglot.app (or click \"+\" to add it).'**
  String get cuCheckMacAccMissing;

  /// No description provided for @cuCheckMacScreenTitleStale.
  ///
  /// In en, this message translates to:
  /// **'Screen Recording permission · Outdated after update'**
  String get cuCheckMacScreenTitleStale;

  /// No description provided for @cuCheckMacScreenTitle.
  ///
  /// In en, this message translates to:
  /// **'Screen Recording permission'**
  String get cuCheckMacScreenTitle;

  /// No description provided for @cuCheckMacScreenGranted.
  ///
  /// In en, this message translates to:
  /// **'Granted — agents can view screenshots of your open windows.'**
  String get cuCheckMacScreenGranted;

  /// No description provided for @cuCheckMacScreenStale.
  ///
  /// In en, this message translates to:
  /// **'System Settings may still show polyglot.app toggled ON for an older build signature. Click Reset & Re-open to clear the stale entry, enable Polyglot, then reopen Polyglot.'**
  String get cuCheckMacScreenStale;

  /// No description provided for @cuCheckMacScreenMissing.
  ///
  /// In en, this message translates to:
  /// **'Needed so agents can see your screen and open windows. Click Open Screen Recording, enable polyglot.app (or click \"+\" to add it), then reopen Polyglot.'**
  String get cuCheckMacScreenMissing;

  /// No description provided for @cuCheckMacSigningTitle.
  ///
  /// In en, this message translates to:
  /// **'Keep permissions after updates (optional)'**
  String get cuCheckMacSigningTitle;

  /// No description provided for @cuCheckMacSigningGranted.
  ///
  /// In en, this message translates to:
  /// **'Ready — your macOS permissions stay active across app updates.'**
  String get cuCheckMacSigningGranted;

  /// No description provided for @cuCheckMacSigningMissing.
  ///
  /// In en, this message translates to:
  /// **'Optional — sign local builds once so macOS does not ask for permissions again after updates.'**
  String get cuCheckMacSigningMissing;

  /// No description provided for @cuActionResetReopen.
  ///
  /// In en, this message translates to:
  /// **'Reset & Re-open'**
  String get cuActionResetReopen;

  /// No description provided for @cuActionOpenAccessibility.
  ///
  /// In en, this message translates to:
  /// **'Open Accessibility'**
  String get cuActionOpenAccessibility;

  /// No description provided for @cuActionOpenScreenRecording.
  ///
  /// In en, this message translates to:
  /// **'Open Screen Recording'**
  String get cuActionOpenScreenRecording;

  /// No description provided for @cuActionCopySigningGuide.
  ///
  /// In en, this message translates to:
  /// **'Copy Signing Guide'**
  String get cuActionCopySigningGuide;

  /// No description provided for @cuActionResetStale.
  ///
  /// In en, this message translates to:
  /// **'Reset Stale'**
  String get cuActionResetStale;

  /// No description provided for @cuCheckAskAgentTooltip.
  ///
  /// In en, this message translates to:
  /// **'Pre-fills your chat input with a setup prompt — just press Enter'**
  String get cuCheckAskAgentTooltip;

  /// No description provided for @cuNoticeCuaDirectLocal.
  ///
  /// In en, this message translates to:
  /// **'Saved — CUA Direct will target this computer (127.0.0.1:3211).'**
  String get cuNoticeCuaDirectLocal;

  /// No description provided for @cuNoticeCuaDirectTarget.
  ///
  /// In en, this message translates to:
  /// **'Saved — CUA Direct will target {target}.'**
  String cuNoticeCuaDirectTarget(String target);

  /// No description provided for @cuNoticeCuaSandboxSaved.
  ///
  /// In en, this message translates to:
  /// **'Saved CUA Sandbox settings. Agents will use this virtual desktop on the next action.'**
  String get cuNoticeCuaSandboxSaved;

  /// No description provided for @cuNoticeCustomSaved.
  ///
  /// In en, this message translates to:
  /// **'Saved custom desktop control tool.'**
  String get cuNoticeCustomSaved;

  /// No description provided for @cuNoticeAdminCmdCopied.
  ///
  /// In en, this message translates to:
  /// **'Copied the one-time Administrator setup command. Paste it into an Administrator PowerShell window to enable control of Admin apps.'**
  String get cuNoticeAdminCmdCopied;

  /// No description provided for @cuNoticeMacSigningCopied.
  ///
  /// In en, this message translates to:
  /// **'Copied the macOS personal signing guide to your clipboard.'**
  String get cuNoticeMacSigningCopied;

  /// No description provided for @cuPermScreenRecording.
  ///
  /// In en, this message translates to:
  /// **'Screen Recording'**
  String get cuPermScreenRecording;

  /// No description provided for @cuPermAccessibility.
  ///
  /// In en, this message translates to:
  /// **'Accessibility'**
  String get cuPermAccessibility;

  /// No description provided for @cuNoticeTccClearedReopen.
  ///
  /// In en, this message translates to:
  /// **'Cleared stale {label} entry via tccutil and opened System Settings. Enable polyglot.app, then quit and reopen Polyglot.'**
  String cuNoticeTccClearedReopen(String label);

  /// No description provided for @cuNoticeTccClearedRecheck.
  ///
  /// In en, this message translates to:
  /// **'Cleared stale {label} entry via tccutil and opened System Settings. Enable polyglot.app, then click Re-check.'**
  String cuNoticeTccClearedRecheck(String label);

  /// No description provided for @webChipsBehaviorEyebrow.
  ///
  /// In en, this message translates to:
  /// **'CHIP BEHAVIOR'**
  String get webChipsBehaviorEyebrow;

  /// No description provided for @webChipsBehaviorTitle.
  ///
  /// In en, this message translates to:
  /// **'Structured Website Chips'**
  String get webChipsBehaviorTitle;

  /// No description provided for @webChipsBehaviorDesc.
  ///
  /// In en, this message translates to:
  /// **'Turn supported links into compact inline chips with zero network latency. Click a chip to expand its full card inline; Ctrl/⌘+Click opens the URL directly.'**
  String get webChipsBehaviorDesc;

  /// No description provided for @webChipsIconSourceTitle.
  ///
  /// In en, this message translates to:
  /// **'Chip icon source'**
  String get webChipsIconSourceTitle;

  /// No description provided for @webChipsIconSourceDesc.
  ///
  /// In en, this message translates to:
  /// **'Use bundled brand SVGs, live favicons, or zero-network monochrome glyphs.'**
  String get webChipsIconSourceDesc;

  /// No description provided for @webChipsIconPrefLive.
  ///
  /// In en, this message translates to:
  /// **'Live + Bundled'**
  String get webChipsIconPrefLive;

  /// No description provided for @webChipsIconPrefBundled.
  ///
  /// In en, this message translates to:
  /// **'Bundled SVGs'**
  String get webChipsIconPrefBundled;

  /// No description provided for @webChipsIconPrefMono.
  ///
  /// In en, this message translates to:
  /// **'Monochrome'**
  String get webChipsIconPrefMono;

  /// No description provided for @webChipsInlineCardsTitle.
  ///
  /// In en, this message translates to:
  /// **'Inline expandable preview cards'**
  String get webChipsInlineCardsTitle;

  /// No description provided for @webChipsInlineCardsSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Clicking any Website Chip smoothly reveals its site-native card directly inside the message without leaving the conversation.'**
  String get webChipsInlineCardsSubtitle;

  /// No description provided for @webChipsLiveEnrichTitle.
  ///
  /// In en, this message translates to:
  /// **'Live authenticated metadata enrichment'**
  String get webChipsLiveEnrichTitle;

  /// No description provided for @webChipsLiveEnrichSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Uses Polyglot Built-in Browser cookies (and optional local gh CLI) to load live PR status, diff metrics, and rich page summaries.'**
  String get webChipsLiveEnrichSubtitle;

  /// No description provided for @webChipsSandboxEyebrow.
  ///
  /// In en, this message translates to:
  /// **'LIVE SANDBOX'**
  String get webChipsSandboxEyebrow;

  /// No description provided for @webChipsSandboxTitle.
  ///
  /// In en, this message translates to:
  /// **'Preview Chip Resolution'**
  String get webChipsSandboxTitle;

  /// No description provided for @webChipsSandboxDesc.
  ///
  /// In en, this message translates to:
  /// **'Paste any URL or pick a sample below to see which plugin matches and how the chip renders.'**
  String get webChipsSandboxDesc;

  /// No description provided for @webChipsHideCard.
  ///
  /// In en, this message translates to:
  /// **'Hide Card'**
  String get webChipsHideCard;

  /// No description provided for @webChipsPreviewCard.
  ///
  /// In en, this message translates to:
  /// **'Preview Card'**
  String get webChipsPreviewCard;

  /// No description provided for @webChipsPluginBadge.
  ///
  /// In en, this message translates to:
  /// **'PLUGIN: {pluginId}'**
  String webChipsPluginBadge(String pluginId);

  /// No description provided for @webChipsFallbackFaviconBadge.
  ///
  /// In en, this message translates to:
  /// **'FALLBACK: FAVICON'**
  String get webChipsFallbackFaviconBadge;

  /// No description provided for @webChipsCustomPluginsEyebrow.
  ///
  /// In en, this message translates to:
  /// **'CUSTOM PLUGINS ({count})'**
  String webChipsCustomPluginsEyebrow(int count);

  /// No description provided for @webChipsCustomRulesTitle.
  ///
  /// In en, this message translates to:
  /// **'Custom URL Rules'**
  String get webChipsCustomRulesTitle;

  /// No description provided for @webChipsCustomRulesDesc.
  ///
  /// In en, this message translates to:
  /// **'Bind self-hosted GitLab, GitHub, or Jira domains to built-in styles, or add custom regex rules for internal links.'**
  String get webChipsCustomRulesDesc;

  /// No description provided for @webChipsAddRule.
  ///
  /// In en, this message translates to:
  /// **'Add Rule'**
  String get webChipsAddRule;

  /// No description provided for @webChipsCustomPattern.
  ///
  /// In en, this message translates to:
  /// **'Custom Pattern'**
  String get webChipsCustomPattern;

  /// No description provided for @webChipsSelfHostedPreset.
  ///
  /// In en, this message translates to:
  /// **'Self-Hosted Preset'**
  String get webChipsSelfHostedPreset;

  /// No description provided for @webChipsBuiltInStyle.
  ///
  /// In en, this message translates to:
  /// **'Built-in style'**
  String get webChipsBuiltInStyle;

  /// No description provided for @webChipsHostOrUrlLabel.
  ///
  /// In en, this message translates to:
  /// **'Host or URL *'**
  String get webChipsHostOrUrlLabel;

  /// No description provided for @webChipsSelfHostedApplyNote.
  ///
  /// In en, this message translates to:
  /// **'Applies full {presetName} chips, card theme, quick actions & live API metadata.'**
  String webChipsSelfHostedApplyNote(String presetName);

  /// No description provided for @webChipsSaveCustomRule.
  ///
  /// In en, this message translates to:
  /// **'Save Custom Rule'**
  String get webChipsSaveCustomRule;

  /// No description provided for @webChipsInternalDocsHint.
  ///
  /// In en, this message translates to:
  /// **'Internal Docs'**
  String get webChipsInternalDocsHint;

  /// No description provided for @webChipsHostPatternLabel.
  ///
  /// In en, this message translates to:
  /// **'Host pattern *'**
  String get webChipsHostPatternLabel;

  /// No description provided for @webChipsPathRegexLabel.
  ///
  /// In en, this message translates to:
  /// **'Path regex (optional)'**
  String get webChipsPathRegexLabel;

  /// No description provided for @webChipsKindBadgeLabel.
  ///
  /// In en, this message translates to:
  /// **'Kind badge (optional)'**
  String get webChipsKindBadgeLabel;

  /// No description provided for @webChipsLabelTemplateLabel.
  ///
  /// In en, this message translates to:
  /// **'Label template (tokens: {tokens})'**
  String webChipsLabelTemplateLabel(String tokens);

  /// No description provided for @webChipsNoCustomRules.
  ///
  /// In en, this message translates to:
  /// **'No custom rules yet. Click Add Rule to map a self-hosted domain or custom URL pattern.'**
  String get webChipsNoCustomRules;

  /// No description provided for @webChipsBuiltInEyebrow.
  ///
  /// In en, this message translates to:
  /// **'BUILT-IN PRESETS ({count})'**
  String webChipsBuiltInEyebrow(int count);

  /// No description provided for @webChipsBuiltInTitle.
  ///
  /// In en, this message translates to:
  /// **'Supported Website Plugins'**
  String get webChipsBuiltInTitle;

  /// No description provided for @webChipsBuiltInDesc.
  ///
  /// In en, this message translates to:
  /// **'Filter by category and enable or disable individual site matchers.'**
  String get webChipsBuiltInDesc;

  /// No description provided for @webChipsAllCount.
  ///
  /// In en, this message translates to:
  /// **'All ({count})'**
  String webChipsAllCount(int count);

  /// No description provided for @webChipsCatCodeHosting.
  ///
  /// In en, this message translates to:
  /// **'Code Hosting'**
  String get webChipsCatCodeHosting;

  /// No description provided for @webChipsCatRegistriesDocs.
  ///
  /// In en, this message translates to:
  /// **'Registries & Docs'**
  String get webChipsCatRegistriesDocs;

  /// No description provided for @webChipsCatResearchQa.
  ///
  /// In en, this message translates to:
  /// **'Research & Q&A'**
  String get webChipsCatResearchQa;

  /// No description provided for @webChipsCatSocialMedia.
  ///
  /// In en, this message translates to:
  /// **'Social & Media'**
  String get webChipsCatSocialMedia;

  /// No description provided for @webChipsCatDesignPm.
  ///
  /// In en, this message translates to:
  /// **'Design & PM'**
  String get webChipsCatDesignPm;

  /// No description provided for @webChipsCatNewsMedia.
  ///
  /// In en, this message translates to:
  /// **'News & Media'**
  String get webChipsCatNewsMedia;

  /// No description provided for @webChipsCatCustom.
  ///
  /// In en, this message translates to:
  /// **'Custom Rules'**
  String get webChipsCatCustom;

  /// No description provided for @webChipsYamlEyebrow.
  ///
  /// In en, this message translates to:
  /// **'YAML PLUGINS ({activeCount}/{totalCount} ACTIVE)'**
  String webChipsYamlEyebrow(int activeCount, int totalCount);

  /// No description provided for @webChipsYamlTitle.
  ///
  /// In en, this message translates to:
  /// **'Hot-Swappable Style Plugins'**
  String get webChipsYamlTitle;

  /// No description provided for @webChipsYamlDesc.
  ///
  /// In en, this message translates to:
  /// **'Write or load .yaml presets to customize per-site pure or gradient colors, link & button bounding, card styling, and custom buttons with zero restart.'**
  String get webChipsYamlDesc;

  /// No description provided for @webChipsNewYaml.
  ///
  /// In en, this message translates to:
  /// **'New YAML'**
  String get webChipsNewYaml;

  /// No description provided for @webChipsStarterPresets.
  ///
  /// In en, this message translates to:
  /// **'Starter presets'**
  String get webChipsStarterPresets;

  /// No description provided for @webChipsImportYaml.
  ///
  /// In en, this message translates to:
  /// **'Import .yaml'**
  String get webChipsImportYaml;

  /// No description provided for @webChipsImportYamlTooltip.
  ///
  /// In en, this message translates to:
  /// **'Import one or more .yaml plugin files'**
  String get webChipsImportYamlTooltip;

  /// No description provided for @webChipsImportSuite.
  ///
  /// In en, this message translates to:
  /// **'Import Suite'**
  String get webChipsImportSuite;

  /// No description provided for @webChipsImportSuiteTooltip.
  ///
  /// In en, this message translates to:
  /// **'Batch-import a plugin suite folder (e.g. polyglot-chips/suites/aliyun)'**
  String get webChipsImportSuiteTooltip;

  /// No description provided for @webChipsReloadDiskTooltip.
  ///
  /// In en, this message translates to:
  /// **'Reload YAML plugins from disk'**
  String get webChipsReloadDiskTooltip;

  /// No description provided for @webChipsOpenFolderTooltip.
  ///
  /// In en, this message translates to:
  /// **'Open plugins folder ({path})'**
  String webChipsOpenFolderTooltip(String path);

  /// No description provided for @webChipsStarterPresetTooltip.
  ///
  /// In en, this message translates to:
  /// **'{summary}\nClick to load or reset {fileName}'**
  String webChipsStarterPresetTooltip(String summary, String fileName);

  /// No description provided for @webChipsPluginFileNameLabel.
  ///
  /// In en, this message translates to:
  /// **'Plugin file name (.yaml)'**
  String get webChipsPluginFileNameLabel;

  /// No description provided for @webChipsValidYamlBadge.
  ///
  /// In en, this message translates to:
  /// **'VALID YAML'**
  String get webChipsValidYamlBadge;

  /// No description provided for @webChipsCheckYamlBadge.
  ///
  /// In en, this message translates to:
  /// **'CHECK YAML'**
  String get webChipsCheckYamlBadge;

  /// No description provided for @webChipsYamlDefinition.
  ///
  /// In en, this message translates to:
  /// **'YAML definition'**
  String get webChipsYamlDefinition;

  /// No description provided for @webChipsYamlEditorHint.
  ///
  /// In en, this message translates to:
  /// **'Write or paste a YAML Web Chip plugin...'**
  String get webChipsYamlEditorHint;

  /// No description provided for @webChipsDomainsButtonOne.
  ///
  /// In en, this message translates to:
  /// **'{domains} · {count} button'**
  String webChipsDomainsButtonOne(String domains, int count);

  /// No description provided for @webChipsDomainsButtonMany.
  ///
  /// In en, this message translates to:
  /// **'{domains} · {count} buttons'**
  String webChipsDomainsButtonMany(String domains, int count);

  /// No description provided for @webChipsCopyYaml.
  ///
  /// In en, this message translates to:
  /// **'Copy YAML'**
  String get webChipsCopyYaml;

  /// No description provided for @webChipsSaveHotLoad.
  ///
  /// In en, this message translates to:
  /// **'Save & Hot-Load'**
  String get webChipsSaveHotLoad;

  /// No description provided for @webChipsNoYamlInstalled.
  ///
  /// In en, this message translates to:
  /// **'No YAML plugins installed yet. Pick a starter preset above, click New YAML, or import a plugin suite folder.'**
  String get webChipsNoYamlInstalled;

  /// No description provided for @webChipsSuiteSummaryOne.
  ///
  /// In en, this message translates to:
  /// **'{suiteCount} suite · {pluginCount} plugins'**
  String webChipsSuiteSummaryOne(int suiteCount, int pluginCount);

  /// No description provided for @webChipsSuiteSummaryMany.
  ///
  /// In en, this message translates to:
  /// **'{suiteCount} suites · {pluginCount} plugins'**
  String webChipsSuiteSummaryMany(int suiteCount, int pluginCount);

  /// No description provided for @webChipsPluginsInstalled.
  ///
  /// In en, this message translates to:
  /// **'{pluginCount} plugins installed'**
  String webChipsPluginsInstalled(int pluginCount);

  /// No description provided for @webChipsDisableAll.
  ///
  /// In en, this message translates to:
  /// **'Disable All'**
  String get webChipsDisableAll;

  /// No description provided for @webChipsEnableAll.
  ///
  /// In en, this message translates to:
  /// **'Enable All'**
  String get webChipsEnableAll;

  /// No description provided for @webChipsActiveCountBadge.
  ///
  /// In en, this message translates to:
  /// **'{activeCount}/{totalCount} ACTIVE'**
  String webChipsActiveCountBadge(int activeCount, int totalCount);

  /// No description provided for @webChipsCheckSuiteBadge.
  ///
  /// In en, this message translates to:
  /// **'CHECK SUITE'**
  String get webChipsCheckSuiteBadge;

  /// No description provided for @webChipsDeleteSuiteTooltip.
  ///
  /// In en, this message translates to:
  /// **'Delete entire \"{suiteName}\" suite ({totalCount} plugins)'**
  String webChipsDeleteSuiteTooltip(String suiteName, int totalCount);

  /// No description provided for @webChipsNoMatcher.
  ///
  /// In en, this message translates to:
  /// **'No matcher'**
  String get webChipsNoMatcher;

  /// No description provided for @webChipsInvalidYamlBadge.
  ///
  /// In en, this message translates to:
  /// **'INVALID YAML'**
  String get webChipsInvalidYamlBadge;

  /// No description provided for @webChipsButtonBadgeOne.
  ///
  /// In en, this message translates to:
  /// **'{count} BUTTON'**
  String webChipsButtonBadgeOne(int count);

  /// No description provided for @webChipsButtonBadgeMany.
  ///
  /// In en, this message translates to:
  /// **'{count} BUTTONS'**
  String webChipsButtonBadgeMany(int count);

  /// No description provided for @webChipsEditYamlTooltip.
  ///
  /// In en, this message translates to:
  /// **'Edit YAML plugin'**
  String get webChipsEditYamlTooltip;

  /// No description provided for @webChipsDeleteYamlTooltip.
  ///
  /// In en, this message translates to:
  /// **'Delete YAML plugin'**
  String get webChipsDeleteYamlTooltip;

  /// No description provided for @webChipsPresetStyleBadge.
  ///
  /// In en, this message translates to:
  /// **'{presetName} STYLE'**
  String webChipsPresetStyleBadge(String presetName);

  /// No description provided for @webChipsDeleteCustomRuleTooltip.
  ///
  /// In en, this message translates to:
  /// **'Delete custom rule'**
  String get webChipsDeleteCustomRuleTooltip;

  /// No description provided for @webChipsHostBadgeOne.
  ///
  /// In en, this message translates to:
  /// **'{count} HOST'**
  String webChipsHostBadgeOne(int count);

  /// No description provided for @webChipsHostBadgeMany.
  ///
  /// In en, this message translates to:
  /// **'{count} HOSTS'**
  String webChipsHostBadgeMany(int count);

  /// No description provided for @webChipsCloseDomainInputTooltip.
  ///
  /// In en, this message translates to:
  /// **'Close self-hosted domain input'**
  String get webChipsCloseDomainInputTooltip;

  /// No description provided for @webChipsAddSelfHostedTooltip.
  ///
  /// In en, this message translates to:
  /// **'Add self-hosted {pluginName} domain'**
  String webChipsAddSelfHostedTooltip(String pluginName);

  /// No description provided for @webChipsInvalidUrl.
  ///
  /// In en, this message translates to:
  /// **'Invalid URL'**
  String get webChipsInvalidUrl;

  /// No description provided for @webChipsWebsiteFallback.
  ///
  /// In en, this message translates to:
  /// **'Website'**
  String get webChipsWebsiteFallback;

  /// No description provided for @webChipsCardPreviewTitle.
  ///
  /// In en, this message translates to:
  /// **'{siteName} · Card & Buttons Preview'**
  String webChipsCardPreviewTitle(String siteName);

  /// No description provided for @webChipsThemeBadge.
  ///
  /// In en, this message translates to:
  /// **'THEME: {themeId}'**
  String webChipsThemeBadge(String themeId);

  /// No description provided for @webChipsNoticeHotLoaded.
  ///
  /// In en, this message translates to:
  /// **'Hot-loaded \"{name}\" ({fileName}).'**
  String webChipsNoticeHotLoaded(String name, String fileName);

  /// No description provided for @webChipsNoticeSavedWarnings.
  ///
  /// In en, this message translates to:
  /// **'Saved \"{fileName}\" with parse warnings.'**
  String webChipsNoticeSavedWarnings(String fileName);

  /// No description provided for @webChipsNoticeStarterLoaded.
  ///
  /// In en, this message translates to:
  /// **'Loaded starter preset \"{name}\".'**
  String webChipsNoticeStarterLoaded(String name);

  /// No description provided for @webChipsPickerYamlLabel.
  ///
  /// In en, this message translates to:
  /// **'YAML Web Chip Plugins'**
  String get webChipsPickerYamlLabel;

  /// No description provided for @webChipsNoticeImportedOne.
  ///
  /// In en, this message translates to:
  /// **'Imported & hot-loaded \"{name}\".'**
  String webChipsNoticeImportedOne(String name);

  /// No description provided for @webChipsNoticeImportedMany.
  ///
  /// In en, this message translates to:
  /// **'Imported & hot-loaded {count} YAML plugins.'**
  String webChipsNoticeImportedMany(int count);

  /// No description provided for @webChipsPickerSuiteConfirm.
  ///
  /// In en, this message translates to:
  /// **'Import Plugin Suite'**
  String get webChipsPickerSuiteConfirm;

  /// No description provided for @webChipsNoticeNoYamlInFolder.
  ///
  /// In en, this message translates to:
  /// **'No .yaml or .yml plugin files found in that folder.'**
  String get webChipsNoticeNoYamlInFolder;

  /// No description provided for @webChipsNoticeImportedSuite.
  ///
  /// In en, this message translates to:
  /// **'Imported suite \"{suite}\" ({count} plugins hot-loaded).'**
  String webChipsNoticeImportedSuite(String suite, int count);

  /// No description provided for @webChipsNoticeImportedMultiSuite.
  ///
  /// In en, this message translates to:
  /// **'Imported {pluginCount} YAML plugins across {suiteCount} suites.'**
  String webChipsNoticeImportedMultiSuite(int pluginCount, int suiteCount);

  /// No description provided for @skillsHubHeading.
  ///
  /// In en, this message translates to:
  /// **'CENTRALIZED SKILLS HUB'**
  String get skillsHubHeading;

  /// No description provided for @skillsHubRescan.
  ///
  /// In en, this message translates to:
  /// **'Rescan'**
  String get skillsHubRescan;

  /// No description provided for @skillsHubNewSkill.
  ///
  /// In en, this message translates to:
  /// **'New skill'**
  String get skillsHubNewSkill;

  /// No description provided for @skillsHubDesc.
  ///
  /// In en, this message translates to:
  /// **'Skills from ~/.polyglot/skills, workspace .agents/skills, and enabled provider directories are unified in the slash picker and run cross-provider via Polyglot\'s 3-tier Compat Layer.'**
  String get skillsHubDesc;

  /// No description provided for @skillsHubSourcesHeading.
  ///
  /// In en, this message translates to:
  /// **'FEDERATED DISCOVERY SOURCES'**
  String get skillsHubSourcesHeading;

  /// No description provided for @skillsHubNativeSyncHeading.
  ///
  /// In en, this message translates to:
  /// **'NATIVE AUTO-DISCOVERY SYNC'**
  String get skillsHubNativeSyncHeading;

  /// No description provided for @skillsHubNativeSyncTitle.
  ///
  /// In en, this message translates to:
  /// **'Sync Hub skills to native provider directories'**
  String get skillsHubNativeSyncTitle;

  /// No description provided for @skillsHubNativeSyncDesc.
  ///
  /// In en, this message translates to:
  /// **'Projects ~/.polyglot/skills into ~/.agents/skills and installed provider folders via symlinks (or managed copies) so agents auto-discover Hub skills natively without overwriting existing skills.'**
  String get skillsHubNativeSyncDesc;

  /// No description provided for @skillsHubSyncNow.
  ///
  /// In en, this message translates to:
  /// **'Sync now'**
  String get skillsHubSyncNow;

  /// No description provided for @skillsHubNoticeSynced.
  ///
  /// In en, this message translates to:
  /// **'Synced {syncedCount} projection(s) across {dirCount} native director(y/ies).'**
  String skillsHubNoticeSynced(int syncedCount, int dirCount);

  /// No description provided for @skillsHubNoticeSyncedWithSkips.
  ///
  /// In en, this message translates to:
  /// **'Synced {syncedCount} projection(s) across {dirCount} native director(y/ies) ({skippedCount} existing kept untouched).'**
  String skillsHubNoticeSyncedWithSkips(
    int syncedCount,
    int dirCount,
    int skippedCount,
  );

  /// No description provided for @skillsHubNoticeSyncRemoved.
  ///
  /// In en, this message translates to:
  /// **'Disabled native sync and cleaned up {removedCount} Polyglot-managed projection(s).'**
  String skillsHubNoticeSyncRemoved(int removedCount);

  /// No description provided for @skillsHubFilterHint.
  ///
  /// In en, this message translates to:
  /// **'Filter skills by name, source, or description…'**
  String get skillsHubFilterHint;

  /// No description provided for @skillsHubClearFilterTooltip.
  ///
  /// In en, this message translates to:
  /// **'Clear filter'**
  String get skillsHubClearFilterTooltip;

  /// No description provided for @skillsHubEmptyNone.
  ///
  /// In en, this message translates to:
  /// **'No skills discovered yet.'**
  String get skillsHubEmptyNone;

  /// No description provided for @skillsHubEmptyNoMatch.
  ///
  /// In en, this message translates to:
  /// **'No skills match \"{query}\".'**
  String skillsHubEmptyNoMatch(String query);

  /// No description provided for @skillsHubEmptySubtitle.
  ///
  /// In en, this message translates to:
  /// **'Create a new skill in ~/.polyglot/skills or enable a federated provider source above.'**
  String get skillsHubEmptySubtitle;

  /// No description provided for @skillsHubCreateHeading.
  ///
  /// In en, this message translates to:
  /// **'NEW SKILL (SKILL.MD)'**
  String get skillsHubCreateHeading;

  /// No description provided for @skillsHubScopeGlobal.
  ///
  /// In en, this message translates to:
  /// **'Global Hub'**
  String get skillsHubScopeGlobal;

  /// No description provided for @skillsHubScopeWorkspace.
  ///
  /// In en, this message translates to:
  /// **'Workspace'**
  String get skillsHubScopeWorkspace;

  /// No description provided for @skillsHubSlugHint.
  ///
  /// In en, this message translates to:
  /// **'Slug (e.g. flutter-perf-audit)'**
  String get skillsHubSlugHint;

  /// No description provided for @skillsHubShortDescHint.
  ///
  /// In en, this message translates to:
  /// **'Short description shown in `/` picker'**
  String get skillsHubShortDescHint;

  /// No description provided for @skillsHubInstructionsHint.
  ///
  /// In en, this message translates to:
  /// **'Markdown instructions for the agent…'**
  String get skillsHubInstructionsHint;

  /// No description provided for @skillsHubCreateButton.
  ///
  /// In en, this message translates to:
  /// **'Create SKILL.md'**
  String get skillsHubCreateButton;

  /// No description provided for @skillsHubInspect.
  ///
  /// In en, this message translates to:
  /// **'Inspect'**
  String get skillsHubInspect;

  /// No description provided for @skillsHubPromote.
  ///
  /// In en, this message translates to:
  /// **'Promote to Hub'**
  String get skillsHubPromote;

  /// No description provided for @skillsHubRemoveTooltip.
  ///
  /// In en, this message translates to:
  /// **'Remove from {sourceLabel}'**
  String skillsHubRemoveTooltip(String sourceLabel);

  /// No description provided for @skillsHubUsesMcp.
  ///
  /// In en, this message translates to:
  /// **'Uses MCP: {mcpHints}'**
  String skillsHubUsesMcp(String mcpHints);

  /// No description provided for @skillsHubErrEmptySlug.
  ///
  /// In en, this message translates to:
  /// **'Enter a skill slug (e.g. code-audit).'**
  String get skillsHubErrEmptySlug;

  /// No description provided for @skillsHubDefaultDesc.
  ///
  /// In en, this message translates to:
  /// **'Reusable cross-provider skill'**
  String get skillsHubDefaultDesc;

  /// No description provided for @skillsHubDefaultInstructions.
  ///
  /// In en, this message translates to:
  /// **'Describe step-by-step instructions for the agent here.'**
  String get skillsHubDefaultInstructions;

  /// No description provided for @skillsHubNoticeCreated.
  ///
  /// In en, this message translates to:
  /// **'Created /{slug} in {sourceLabel}.'**
  String skillsHubNoticeCreated(String slug, String sourceLabel);

  /// No description provided for @skillsHubNoticeCreateFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not create skill: {error}'**
  String skillsHubNoticeCreateFailed(String error);

  /// No description provided for @skillsHubNoticePromoted.
  ///
  /// In en, this message translates to:
  /// **'Promoted /{slug} into ~/.polyglot/skills & ~/.agents/skills.'**
  String skillsHubNoticePromoted(String slug);

  /// No description provided for @skillsHubNoticeRemoved.
  ///
  /// In en, this message translates to:
  /// **'Removed /{slug} from {sourceLabel}.'**
  String skillsHubNoticeRemoved(String slug, String sourceLabel);

  /// No description provided for @agyConfigTitle.
  ///
  /// In en, this message translates to:
  /// **'Configure Antigravity (agy)'**
  String get agyConfigTitle;

  /// No description provided for @agyConfigSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Authentication mode, custom Gemini API endpoint & CLI path'**
  String get agyConfigSubtitle;

  /// No description provided for @agyConfigAuthModeLabel.
  ///
  /// In en, this message translates to:
  /// **'Authentication & API Mode'**
  String get agyConfigAuthModeLabel;

  /// No description provided for @agyConfigGoogleAccount.
  ///
  /// In en, this message translates to:
  /// **'Google Account'**
  String get agyConfigGoogleAccount;

  /// No description provided for @agyConfigCustomApi.
  ///
  /// In en, this message translates to:
  /// **'Custom API Key & Endpoint'**
  String get agyConfigCustomApi;

  /// No description provided for @agyConfigApiKeyLabel.
  ///
  /// In en, this message translates to:
  /// **'Gemini API Key (GEMINI_API_KEY)'**
  String get agyConfigApiKeyLabel;

  /// No description provided for @agyConfigApiKeyHint.
  ///
  /// In en, this message translates to:
  /// **'AIza... or custom gateway API key'**
  String get agyConfigApiKeyHint;

  /// No description provided for @agyConfigEndpointLabel.
  ///
  /// In en, this message translates to:
  /// **'Custom Endpoint URL (GOOGLE_GEMINI_BASE_URL, optional)'**
  String get agyConfigEndpointLabel;

  /// No description provided for @agyConfigCustomApiNotice.
  ///
  /// In en, this message translates to:
  /// **'Polyglot launches agy acp with --app-data-dir {appDataDir} (modelProvider: \"gemini\") so your terminal agy Google Account sign-in stays untouched.'**
  String agyConfigCustomApiNotice(String appDataDir);

  /// No description provided for @agyConfigGoogleAccountNotice.
  ///
  /// In en, this message translates to:
  /// **'Uses your local Antigravity CLI Google Account / Keyring session and subscription quota.'**
  String get agyConfigGoogleAccountNotice;

  /// No description provided for @agyConfigCliOverrideLabel.
  ///
  /// In en, this message translates to:
  /// **'CLI executable override (optional)'**
  String get agyConfigCliOverrideLabel;

  /// No description provided for @agyConfigCliOverrideHint.
  ///
  /// In en, this message translates to:
  /// **'agy (auto-detected from PATH)'**
  String get agyConfigCliOverrideHint;

  /// No description provided for @agyConfigErrMissingKey.
  ///
  /// In en, this message translates to:
  /// **'Enter a Gemini API key to use custom API mode.'**
  String get agyConfigErrMissingKey;

  /// No description provided for @agyConfigErrInvalidUrl.
  ///
  /// In en, this message translates to:
  /// **'Base URL must be a valid http:// or https:// URL.'**
  String get agyConfigErrInvalidUrl;

  /// No description provided for @agyConfigConnectedStatus.
  ///
  /// In en, this message translates to:
  /// **'Connected to {agentName} (ACP v{protocolVersion})'**
  String agyConfigConnectedStatus(String agentName, String protocolVersion);

  /// No description provided for @agyConfigHandshakeFailed.
  ///
  /// In en, this message translates to:
  /// **'ACP handshake failed.'**
  String get agyConfigHandshakeFailed;

  /// No description provided for @agyConfigTestConnection.
  ///
  /// In en, this message translates to:
  /// **'Test connection'**
  String get agyConfigTestConnection;

  /// No description provided for @customAgentAddTitle.
  ///
  /// In en, this message translates to:
  /// **'Add Custom ACP Agent'**
  String get customAgentAddTitle;

  /// No description provided for @customAgentConfigureTitle.
  ///
  /// In en, this message translates to:
  /// **'Configure {agentName}'**
  String customAgentConfigureTitle(String agentName);

  /// No description provided for @customAgentSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Connect any stdio JSON-RPC 2.0 ACP server'**
  String get customAgentSubtitle;

  /// No description provided for @customAgentNameHint.
  ///
  /// In en, this message translates to:
  /// **'e.g. Claude Code (ACP)'**
  String get customAgentNameHint;

  /// No description provided for @customAgentExecutableLabel.
  ///
  /// In en, this message translates to:
  /// **'Executable'**
  String get customAgentExecutableLabel;

  /// No description provided for @customAgentArgumentsLabel.
  ///
  /// In en, this message translates to:
  /// **'Arguments'**
  String get customAgentArgumentsLabel;

  /// No description provided for @customAgentEnvLabel.
  ///
  /// In en, this message translates to:
  /// **'Environment variables (optional)'**
  String get customAgentEnvLabel;

  /// No description provided for @customAgentEnvHint.
  ///
  /// In en, this message translates to:
  /// **'KEY=VALUE (one per line)'**
  String get customAgentEnvHint;

  /// No description provided for @customAgentHandshakeOk.
  ///
  /// In en, this message translates to:
  /// **'Handshake OK · ACP v{protocolVersion}'**
  String customAgentHandshakeOk(String protocolVersion);

  /// No description provided for @customAgentHandshakeConfigOptions.
  ///
  /// In en, this message translates to:
  /// **' · {count} configOptions'**
  String customAgentHandshakeConfigOptions(int count);

  /// No description provided for @customAgentHandshakeFailed.
  ///
  /// In en, this message translates to:
  /// **'Handshake failed'**
  String get customAgentHandshakeFailed;

  /// No description provided for @customAgentTestHandshake.
  ///
  /// In en, this message translates to:
  /// **'Test handshake'**
  String get customAgentTestHandshake;

  /// No description provided for @customAgentSave.
  ///
  /// In en, this message translates to:
  /// **'Save agent'**
  String get customAgentSave;

  /// No description provided for @agentAuthTitle.
  ///
  /// In en, this message translates to:
  /// **'Sign in to {adapterName}'**
  String agentAuthTitle(String adapterName);

  /// No description provided for @agentAuthSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Choose an authentication method'**
  String get agentAuthSubtitle;

  /// No description provided for @agentAuthSignedInWithTier.
  ///
  /// In en, this message translates to:
  /// **'Currently signed in ({tier})'**
  String agentAuthSignedInWithTier(String tier);

  /// No description provided for @agentAuthSignedIn.
  ///
  /// In en, this message translates to:
  /// **'Currently signed in'**
  String get agentAuthSignedIn;

  /// No description provided for @agentAuthApiKeyHint.
  ///
  /// In en, this message translates to:
  /// **'Paste API key (or leave blank to use environment variable)'**
  String get agentAuthApiKeyHint;

  /// No description provided for @agentAuthVerifyingKey.
  ///
  /// In en, this message translates to:
  /// **'Verifying API key…'**
  String get agentAuthVerifyingKey;

  /// No description provided for @agentAuthOpeningBrowser.
  ///
  /// In en, this message translates to:
  /// **'Opening your default browser to complete sign-in…'**
  String get agentAuthOpeningBrowser;

  /// No description provided for @agentAuthFallbackDeviceCode.
  ///
  /// In en, this message translates to:
  /// **'Browser didn’t open? Switch to {methodName} →'**
  String agentAuthFallbackDeviceCode(String methodName);

  /// No description provided for @agentAuthContinue.
  ///
  /// In en, this message translates to:
  /// **'Continue →'**
  String get agentAuthContinue;

  /// No description provided for @agentAuthCompleteInBrowser.
  ///
  /// In en, this message translates to:
  /// **'Complete sign-in in your browser'**
  String get agentAuthCompleteInBrowser;

  /// No description provided for @agentAuthCopyCode.
  ///
  /// In en, this message translates to:
  /// **'Copy code'**
  String get agentAuthCopyCode;

  /// No description provided for @agentAuthOpenInBrowser.
  ///
  /// In en, this message translates to:
  /// **'Open in browser'**
  String get agentAuthOpenInBrowser;

  /// No description provided for @agentAuthLinkCopied.
  ///
  /// In en, this message translates to:
  /// **'Link copied'**
  String get agentAuthLinkCopied;

  /// No description provided for @agentAuthCopyLink.
  ///
  /// In en, this message translates to:
  /// **'Copy link'**
  String get agentAuthCopyLink;

  /// No description provided for @agentAuthMethodChatGptDeviceName.
  ///
  /// In en, this message translates to:
  /// **'ChatGPT (device code)'**
  String get agentAuthMethodChatGptDeviceName;

  /// No description provided for @agentAuthMethodChatGptDeviceDesc.
  ///
  /// In en, this message translates to:
  /// **'Sign in to ChatGPT by opening a verification page and entering a one-time code.'**
  String get agentAuthMethodChatGptDeviceDesc;

  /// No description provided for @agentAuthMethodGrokBrowserName.
  ///
  /// In en, this message translates to:
  /// **'Grok Subscription (Browser)'**
  String get agentAuthMethodGrokBrowserName;

  /// No description provided for @agentAuthMethodGrokBrowserDesc.
  ///
  /// In en, this message translates to:
  /// **'Sign in with your Grok / X account in the browser.'**
  String get agentAuthMethodGrokBrowserDesc;

  /// No description provided for @agentAuthMethodGrokDeviceName.
  ///
  /// In en, this message translates to:
  /// **'Grok (device code)'**
  String get agentAuthMethodGrokDeviceName;

  /// No description provided for @agentAuthMethodGrokDeviceDesc.
  ///
  /// In en, this message translates to:
  /// **'Sign in to Grok by opening a verification page and entering a one-time code.'**
  String get agentAuthMethodGrokDeviceDesc;

  /// No description provided for @agentAuthMethodChatGptOAuthName.
  ///
  /// In en, this message translates to:
  /// **'ChatGPT Subscription (OAuth)'**
  String get agentAuthMethodChatGptOAuthName;

  /// No description provided for @agentAuthMethodChatGptOAuthDesc.
  ///
  /// In en, this message translates to:
  /// **'Sign in with your ChatGPT Plus / Pro account in the browser.'**
  String get agentAuthMethodChatGptOAuthDesc;

  /// No description provided for @agentAuthMethodOpenAiKeyName.
  ///
  /// In en, this message translates to:
  /// **'OpenAI API Key'**
  String get agentAuthMethodOpenAiKeyName;

  /// No description provided for @agentAuthMethodOpenAiKeyDesc.
  ///
  /// In en, this message translates to:
  /// **'Use a pay-as-you-go OPENAI_API_KEY from your environment or input.'**
  String get agentAuthMethodOpenAiKeyDesc;

  /// No description provided for @agentAuthMethodGenericName.
  ///
  /// In en, this message translates to:
  /// **'Sign in with {adapterName}'**
  String agentAuthMethodGenericName(String adapterName);

  /// No description provided for @agentAuthMethodGenericDesc.
  ///
  /// In en, this message translates to:
  /// **'Authenticate via ACP.'**
  String get agentAuthMethodGenericDesc;

  /// No description provided for @promptQueueCount.
  ///
  /// In en, this message translates to:
  /// **'Queued ({count})'**
  String promptQueueCount(int count);

  /// No description provided for @promptQueuePausedWithReason.
  ///
  /// In en, this message translates to:
  /// **'Paused · {reason}'**
  String promptQueuePausedWithReason(String reason);

  /// No description provided for @promptQueuePaused.
  ///
  /// In en, this message translates to:
  /// **'Paused'**
  String get promptQueuePaused;

  /// No description provided for @promptQueueAutoSendsHint.
  ///
  /// In en, this message translates to:
  /// **'Auto-sends after current turn finishes'**
  String get promptQueueAutoSendsHint;

  /// No description provided for @promptQueueResume.
  ///
  /// In en, this message translates to:
  /// **'Resume queue'**
  String get promptQueueResume;

  /// No description provided for @promptQueueAttachedOne.
  ///
  /// In en, this message translates to:
  /// **'Attached: {name}'**
  String promptQueueAttachedOne(String name);

  /// No description provided for @promptQueueAttachedMany.
  ///
  /// In en, this message translates to:
  /// **'Attached context ({count} items)'**
  String promptQueueAttachedMany(int count);

  /// No description provided for @promptQueueFileCountOne.
  ///
  /// In en, this message translates to:
  /// **'{count} file'**
  String promptQueueFileCountOne(int count);

  /// No description provided for @promptQueueFileCountMany.
  ///
  /// In en, this message translates to:
  /// **'{count} files'**
  String promptQueueFileCountMany(int count);

  /// No description provided for @promptQueueEditTooltip.
  ///
  /// In en, this message translates to:
  /// **'Edit in composer'**
  String get promptQueueEditTooltip;

  /// No description provided for @promptQueueRemoveTooltip.
  ///
  /// In en, this message translates to:
  /// **'Remove from queue'**
  String get promptQueueRemoveTooltip;

  /// No description provided for @promptQueueReasonCancelled.
  ///
  /// In en, this message translates to:
  /// **'Turn cancelled'**
  String get promptQueueReasonCancelled;

  /// No description provided for @promptQueueReasonError.
  ///
  /// In en, this message translates to:
  /// **'Turn failed'**
  String get promptQueueReasonError;

  /// No description provided for @promptQueueReasonPermission.
  ///
  /// In en, this message translates to:
  /// **'Awaiting approval'**
  String get promptQueueReasonPermission;

  /// No description provided for @promptQueueReasonQuestion.
  ///
  /// In en, this message translates to:
  /// **'Awaiting answer'**
  String get promptQueueReasonQuestion;

  /// No description provided for @promptQueueReasonRestored.
  ///
  /// In en, this message translates to:
  /// **'Restored'**
  String get promptQueueReasonRestored;

  /// No description provided for @composerAddContextHeading.
  ///
  /// In en, this message translates to:
  /// **'ADD CONTEXT'**
  String get composerAddContextHeading;

  /// No description provided for @composerRefFileOrFolder.
  ///
  /// In en, this message translates to:
  /// **'Reference file or folder'**
  String get composerRefFileOrFolder;

  /// No description provided for @composerImagesPickerLabel.
  ///
  /// In en, this message translates to:
  /// **'Images'**
  String get composerImagesPickerLabel;

  /// No description provided for @composerAttachImageConfirm.
  ///
  /// In en, this message translates to:
  /// **'Attach Image'**
  String get composerAttachImageConfirm;

  /// No description provided for @composerAttachFileConfirm.
  ///
  /// In en, this message translates to:
  /// **'Attach File'**
  String get composerAttachFileConfirm;

  /// No description provided for @composerAttachFolderConfirm.
  ///
  /// In en, this message translates to:
  /// **'Attach Folder'**
  String get composerAttachFolderConfirm;

  /// No description provided for @composerNoFolderSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Start a general session without a project folder'**
  String get composerNoFolderSubtitle;

  /// No description provided for @composerOpenAnotherFolder.
  ///
  /// In en, this message translates to:
  /// **'Open another folder…'**
  String get composerOpenAnotherFolder;

  /// No description provided for @composerDefaultModelDesc.
  ///
  /// In en, this message translates to:
  /// **'Default model'**
  String get composerDefaultModelDesc;

  /// No description provided for @composerNextPromptTag.
  ///
  /// In en, this message translates to:
  /// **'Next prompt'**
  String get composerNextPromptTag;

  /// No description provided for @composerModelMenuHeading.
  ///
  /// In en, this message translates to:
  /// **'MODEL · {agentName}'**
  String composerModelMenuHeading(String agentName);

  /// No description provided for @composerModelsAvailable.
  ///
  /// In en, this message translates to:
  /// **'{count} available'**
  String composerModelsAvailable(int count);

  /// No description provided for @composerEffortMenuHeading.
  ///
  /// In en, this message translates to:
  /// **'REASONING EFFORT · {agentName}'**
  String composerEffortMenuHeading(String agentName);

  /// No description provided for @composerEffortLevelsCount.
  ///
  /// In en, this message translates to:
  /// **'{count} levels'**
  String composerEffortLevelsCount(int count);

  /// No description provided for @composerFastModeTitle.
  ///
  /// In en, this message translates to:
  /// **'Fast mode'**
  String get composerFastModeTitle;

  /// No description provided for @composerFastModeSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Lower latency · priority tier'**
  String get composerFastModeSubtitle;

  /// No description provided for @composerBypassPermissionsDesc.
  ///
  /// In en, this message translates to:
  /// **'Auto-approve all edits, commands, and computer use actions without asking.'**
  String get composerBypassPermissionsDesc;

  /// No description provided for @composerApprovalLevelHeading.
  ///
  /// In en, this message translates to:
  /// **'APPROVAL LEVEL'**
  String get composerApprovalLevelHeading;

  /// No description provided for @composerWorkflowHeading.
  ///
  /// In en, this message translates to:
  /// **'WORKFLOW'**
  String get composerWorkflowHeading;

  /// No description provided for @composerPlanWorkflowTitle.
  ///
  /// In en, this message translates to:
  /// **'Plan workflow'**
  String get composerPlanWorkflowTitle;

  /// No description provided for @composerPlanWorkflowSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Draft a structured plan before applying edits.'**
  String get composerPlanWorkflowSubtitle;

  /// No description provided for @composerHintPrivateShell.
  ///
  /// In en, this message translates to:
  /// **'Run private local command (hidden from agent)…'**
  String get composerHintPrivateShell;

  /// No description provided for @composerHintSharedShell.
  ///
  /// In en, this message translates to:
  /// **'Run shell command (output shared with agent on next prompt)…'**
  String get composerHintSharedShell;

  /// No description provided for @composerHintAwaitingPermission.
  ///
  /// In en, this message translates to:
  /// **'Agent is awaiting permission… (draft & queue next prompt)'**
  String get composerHintAwaitingPermission;

  /// No description provided for @composerHintHero.
  ///
  /// In en, this message translates to:
  /// **'Describe a feature, inspect a repo, or start a conversation…'**
  String get composerHintHero;

  /// No description provided for @composerHintDocked.
  ///
  /// In en, this message translates to:
  /// **'Follow up with {agentName}… (/ commands, @ files, ! shell)'**
  String composerHintDocked(String agentName);

  /// No description provided for @composerHintResponding.
  ///
  /// In en, this message translates to:
  /// **'Agent is responding…'**
  String get composerHintResponding;

  /// No description provided for @composerSteerActionWord.
  ///
  /// In en, this message translates to:
  /// **'steer'**
  String get composerSteerActionWord;

  /// No description provided for @composerInterruptActionWord.
  ///
  /// In en, this message translates to:
  /// **'interrupt & send'**
  String get composerInterruptActionWord;

  /// No description provided for @composerBusyHintSteer.
  ///
  /// In en, this message translates to:
  /// **'Draft follow-up… (Enter to {steerWord} · {modEnter} to queue)'**
  String composerBusyHintSteer(String steerWord, String modEnter);

  /// No description provided for @composerBusyHintQueue.
  ///
  /// In en, this message translates to:
  /// **'Queue a follow-up… (Enter to queue · {modEnter} to {steerWord})'**
  String composerBusyHintQueue(String modEnter, String steerWord);

  /// No description provided for @composerFocusModeExpandTooltip.
  ///
  /// In en, this message translates to:
  /// **'Focus mode — expand & live preview ({shortcut})'**
  String composerFocusModeExpandTooltip(String shortcut);

  /// No description provided for @composerFocusModeLabel.
  ///
  /// In en, this message translates to:
  /// **'Focus mode'**
  String get composerFocusModeLabel;

  /// No description provided for @composerReturnToEditorTooltip.
  ///
  /// In en, this message translates to:
  /// **'Return to Markdown editor'**
  String get composerReturnToEditorTooltip;

  /// No description provided for @composerPreviewMarkdownTooltip.
  ///
  /// In en, this message translates to:
  /// **'Preview formatted Markdown (LaTeX, Mermaid, code)'**
  String get composerPreviewMarkdownTooltip;

  /// No description provided for @composerNothingToPreview.
  ///
  /// In en, this message translates to:
  /// **'Nothing to preview yet.'**
  String get composerNothingToPreview;

  /// No description provided for @composerLocalShellPill.
  ///
  /// In en, this message translates to:
  /// **'!! Local shell'**
  String get composerLocalShellPill;

  /// No description provided for @composerSharedShellPill.
  ///
  /// In en, this message translates to:
  /// **'! Shell'**
  String get composerSharedShellPill;

  /// No description provided for @composerLocalShellSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Private · hidden from agent'**
  String get composerLocalShellSubtitle;

  /// No description provided for @composerSharedShellSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Shared with agent on next prompt'**
  String get composerSharedShellSubtitle;

  /// No description provided for @composerSwitchToSharedShellTooltip.
  ///
  /// In en, this message translates to:
  /// **'Click to switch to ! (shared with agent)'**
  String get composerSwitchToSharedShellTooltip;

  /// No description provided for @composerSwitchToLocalShellTooltip.
  ///
  /// In en, this message translates to:
  /// **'Click to switch to !! (private local-only)'**
  String get composerSwitchToLocalShellTooltip;

  /// No description provided for @composerExitShellTooltip.
  ///
  /// In en, this message translates to:
  /// **'Exit shell mode (Esc)'**
  String get composerExitShellTooltip;

  /// No description provided for @composerExitModeTooltip.
  ///
  /// In en, this message translates to:
  /// **'Exit {modeLabel} (Esc)'**
  String composerExitModeTooltip(String modeLabel);

  /// No description provided for @composerModelBusyTooltip.
  ///
  /// In en, this message translates to:
  /// **'{agentName} · {display} (changes apply next prompt)'**
  String composerModelBusyTooltip(String agentName, String display);

  /// No description provided for @composerEffortFastTooltip.
  ///
  /// In en, this message translates to:
  /// **'{optName}: {currentLabel} · Fast mode ON'**
  String composerEffortFastTooltip(String optName, String currentLabel);

  /// No description provided for @composerWorkflowPlanTooltip.
  ///
  /// In en, this message translates to:
  /// **'Workflow: Plan ({label})'**
  String composerWorkflowPlanTooltip(String label);

  /// No description provided for @composerApprovalLevelTooltip.
  ///
  /// In en, this message translates to:
  /// **'Approval level: {label}'**
  String composerApprovalLevelTooltip(String label);

  /// No description provided for @composerModeWithPlan.
  ///
  /// In en, this message translates to:
  /// **'{label} · Plan'**
  String composerModeWithPlan(String label);

  /// No description provided for @composerContextTooltipClickable.
  ///
  /// In en, this message translates to:
  /// **'Context: {usedText} / {totalText} ({pct}%) · Click to inspect Usage'**
  String composerContextTooltipClickable(
    String usedText,
    String totalText,
    String pct,
  );

  /// No description provided for @composerContextTooltip.
  ///
  /// In en, this message translates to:
  /// **'Context: {usedText} / {totalText} ({pct}%)'**
  String composerContextTooltip(String usedText, String totalText, String pct);

  /// No description provided for @composerNoFolderAttachedTooltip.
  ///
  /// In en, this message translates to:
  /// **'No folder attached — click to choose a workspace'**
  String get composerNoFolderAttachedTooltip;

  /// No description provided for @composerRunLocalShellTooltip.
  ///
  /// In en, this message translates to:
  /// **'Run local command (hidden from agent)'**
  String get composerRunLocalShellTooltip;

  /// No description provided for @composerRunSharedShellTooltip.
  ///
  /// In en, this message translates to:
  /// **'Run shell command (shared with agent)'**
  String get composerRunSharedShellTooltip;

  /// No description provided for @composerSteerButton.
  ///
  /// In en, this message translates to:
  /// **'Steer'**
  String get composerSteerButton;

  /// No description provided for @composerSendNowButton.
  ///
  /// In en, this message translates to:
  /// **'Send now'**
  String get composerSendNowButton;

  /// No description provided for @composerSteerTooltip.
  ///
  /// In en, this message translates to:
  /// **'Steer active turn ({shortcut})'**
  String composerSteerTooltip(String shortcut);

  /// No description provided for @composerInterruptSendTooltip.
  ///
  /// In en, this message translates to:
  /// **'Interrupt active turn & send immediately ({shortcut})'**
  String composerInterruptSendTooltip(String shortcut);

  /// No description provided for @composerQueueButton.
  ///
  /// In en, this message translates to:
  /// **'Queue'**
  String get composerQueueButton;

  /// No description provided for @composerQueueTooltip.
  ///
  /// In en, this message translates to:
  /// **'Queue follow-up ({shortcut})'**
  String composerQueueTooltip(String shortcut);

  /// No description provided for @composerStopTurnTooltip.
  ///
  /// In en, this message translates to:
  /// **'Stop active turn'**
  String get composerStopTurnTooltip;

  /// No description provided for @webChipCopiedUrlTooltip.
  ///
  /// In en, this message translates to:
  /// **'Copied URL'**
  String get webChipCopiedUrlTooltip;

  /// No description provided for @webChipCopyUrlTooltip.
  ///
  /// In en, this message translates to:
  /// **'Copy URL'**
  String get webChipCopyUrlTooltip;

  /// No description provided for @webChipRefreshLiveTooltip.
  ///
  /// In en, this message translates to:
  /// **'Refresh live info'**
  String get webChipRefreshLiveTooltip;

  /// No description provided for @webChipCollapseCardTooltip.
  ///
  /// In en, this message translates to:
  /// **'Collapse card'**
  String get webChipCollapseCardTooltip;

  /// No description provided for @webChipFetchingWithBrowser.
  ///
  /// In en, this message translates to:
  /// **'Fetching live details with built-in browser session…'**
  String get webChipFetchingWithBrowser;

  /// No description provided for @webChipFetchingPreview.
  ///
  /// In en, this message translates to:
  /// **'Fetching live preview…'**
  String get webChipFetchingPreview;

  /// No description provided for @webChipVerifyInBrowser.
  ///
  /// In en, this message translates to:
  /// **'Complete verification in Built-in Browser.'**
  String get webChipVerifyInBrowser;

  /// No description provided for @webChipSignInForDetails.
  ///
  /// In en, this message translates to:
  /// **'Sign in once in Built-in Browser for live details.'**
  String get webChipSignInForDetails;

  /// No description provided for @webChipProvenancePublic.
  ///
  /// In en, this message translates to:
  /// **'Public'**
  String get webChipProvenancePublic;

  /// No description provided for @webChipOpenInBuiltInTooltip.
  ///
  /// In en, this message translates to:
  /// **'Open in Polyglot Built-in Browser'**
  String get webChipOpenInBuiltInTooltip;

  /// No description provided for @webChipPipelineStatus.
  ///
  /// In en, this message translates to:
  /// **'Pipeline: {status}'**
  String webChipPipelineStatus(String status);

  /// No description provided for @toolSourceCountOne.
  ///
  /// In en, this message translates to:
  /// **'{count} source'**
  String toolSourceCountOne(int count);

  /// No description provided for @toolSourceCountMany.
  ///
  /// In en, this message translates to:
  /// **'{count} sources'**
  String toolSourceCountMany(int count);

  /// No description provided for @toolReviewAction.
  ///
  /// In en, this message translates to:
  /// **'Review ↗'**
  String get toolReviewAction;

  /// No description provided for @toolCopyOutputTooltip.
  ///
  /// In en, this message translates to:
  /// **'Copy output'**
  String get toolCopyOutputTooltip;

  /// No description provided for @toolErrorOutputBadge.
  ///
  /// In en, this message translates to:
  /// **'ERROR OUTPUT'**
  String get toolErrorOutputBadge;

  /// No description provided for @toolOutputBadge.
  ///
  /// In en, this message translates to:
  /// **'OUTPUT'**
  String get toolOutputBadge;

  /// No description provided for @toolScheduleRecurringCron.
  ///
  /// In en, this message translates to:
  /// **'Recurring cron · {timingLabel}'**
  String toolScheduleRecurringCron(String timingLabel);

  /// No description provided for @toolScheduleOneShotTimer.
  ///
  /// In en, this message translates to:
  /// **'One-shot timer · {timingLabel}'**
  String toolScheduleOneShotTimer(String timingLabel);

  /// No description provided for @toolCopyWakeupPromptTooltip.
  ///
  /// In en, this message translates to:
  /// **'Copy wakeup prompt'**
  String get toolCopyWakeupPromptTooltip;

  /// No description provided for @toolWakeupPromptBadge.
  ///
  /// In en, this message translates to:
  /// **'WAKEUP PROMPT'**
  String get toolWakeupPromptBadge;

  /// No description provided for @toolSearchTitleFallback.
  ///
  /// In en, this message translates to:
  /// **'Search'**
  String get toolSearchTitleFallback;

  /// No description provided for @toolCopyQueryTooltip.
  ///
  /// In en, this message translates to:
  /// **'Copy query'**
  String get toolCopyQueryTooltip;

  /// No description provided for @toolSourcesHeading.
  ///
  /// In en, this message translates to:
  /// **'SOURCES ({count})'**
  String toolSourcesHeading(int count);

  /// No description provided for @toolKindRead.
  ///
  /// In en, this message translates to:
  /// **'READ'**
  String get toolKindRead;

  /// No description provided for @toolKindEdit.
  ///
  /// In en, this message translates to:
  /// **'EDIT'**
  String get toolKindEdit;

  /// No description provided for @toolKindDelete.
  ///
  /// In en, this message translates to:
  /// **'DELETE'**
  String get toolKindDelete;

  /// No description provided for @toolKindRun.
  ///
  /// In en, this message translates to:
  /// **'RUN'**
  String get toolKindRun;

  /// No description provided for @toolKindSearch.
  ///
  /// In en, this message translates to:
  /// **'SEARCH'**
  String get toolKindSearch;

  /// No description provided for @toolKindFetch.
  ///
  /// In en, this message translates to:
  /// **'FETCH'**
  String get toolKindFetch;

  /// No description provided for @toolKindThink.
  ///
  /// In en, this message translates to:
  /// **'THINK'**
  String get toolKindThink;

  /// No description provided for @toolSearchMetaMode.
  ///
  /// In en, this message translates to:
  /// **'mode: {mode}'**
  String toolSearchMetaMode(String mode);

  /// No description provided for @toolSearchMetaDomain.
  ///
  /// In en, this message translates to:
  /// **'domain: {domain}'**
  String toolSearchMetaDomain(String domain);

  /// No description provided for @toolSearchMetaFrom.
  ///
  /// In en, this message translates to:
  /// **'from {fromDate}'**
  String toolSearchMetaFrom(String fromDate);

  /// No description provided for @toolSearchMetaTo.
  ///
  /// In en, this message translates to:
  /// **'to {toDate}'**
  String toolSearchMetaTo(String toDate);

  /// No description provided for @toolSearchMetaLimit.
  ///
  /// In en, this message translates to:
  /// **'limit: {limit}'**
  String toolSearchMetaLimit(int limit);

  /// No description provided for @toolScheduleBadgeCron.
  ///
  /// In en, this message translates to:
  /// **'CRON'**
  String get toolScheduleBadgeCron;

  /// No description provided for @toolScheduleBadgeTimer.
  ///
  /// In en, this message translates to:
  /// **'TIMER'**
  String get toolScheduleBadgeTimer;

  /// No description provided for @toolScheduleFallbackTiming.
  ///
  /// In en, this message translates to:
  /// **'Scheduled'**
  String get toolScheduleFallbackTiming;

  /// No description provided for @toolSchedulePillDaemon.
  ///
  /// In en, this message translates to:
  /// **'DAEMON'**
  String get toolSchedulePillDaemon;

  /// No description provided for @toolSchedulePillCancelOnReply.
  ///
  /// In en, this message translates to:
  /// **'CANCEL ON REPLY'**
  String get toolSchedulePillCancelOnReply;

  /// No description provided for @toolSchedulePillMax.
  ///
  /// In en, this message translates to:
  /// **'MAX {maxIterations}'**
  String toolSchedulePillMax(int maxIterations);

  /// No description provided for @toolScheduleSummaryCron.
  ///
  /// In en, this message translates to:
  /// **'Cron {timingLabel}'**
  String toolScheduleSummaryCron(String timingLabel);

  /// No description provided for @toolScheduleSummaryWait.
  ///
  /// In en, this message translates to:
  /// **'Wait {timingLabel}'**
  String toolScheduleSummaryWait(String timingLabel);

  /// No description provided for @toolScheduleChipCancelMsg.
  ///
  /// In en, this message translates to:
  /// **'cancel on message'**
  String get toolScheduleChipCancelMsg;

  /// No description provided for @toolScheduleChipCancelCond.
  ///
  /// In en, this message translates to:
  /// **'cancel on {cond}'**
  String toolScheduleChipCancelCond(String cond);

  /// No description provided for @toolScheduleChipDaemon.
  ///
  /// In en, this message translates to:
  /// **'daemon'**
  String get toolScheduleChipDaemon;

  /// No description provided for @toolScheduleChipExactTiming.
  ///
  /// In en, this message translates to:
  /// **'exact timing'**
  String get toolScheduleChipExactTiming;

  /// No description provided for @toolScheduleChipMaxRunsOne.
  ///
  /// In en, this message translates to:
  /// **'max {count} run'**
  String toolScheduleChipMaxRunsOne(int count);

  /// No description provided for @toolScheduleChipMaxRunsMany.
  ///
  /// In en, this message translates to:
  /// **'max {count} runs'**
  String toolScheduleChipMaxRunsMany(int count);

  /// No description provided for @transcriptStatIn.
  ///
  /// In en, this message translates to:
  /// **'↑ {count} in'**
  String transcriptStatIn(String count);

  /// No description provided for @transcriptStatOut.
  ///
  /// In en, this message translates to:
  /// **'↓ {count} out'**
  String transcriptStatOut(String count);

  /// No description provided for @transcriptStatCached.
  ///
  /// In en, this message translates to:
  /// **'{count} cached'**
  String transcriptStatCached(String count);

  /// No description provided for @transcriptStatThought.
  ///
  /// In en, this message translates to:
  /// **'{count} thought'**
  String transcriptStatThought(String count);

  /// No description provided for @transcriptStatTok.
  ///
  /// In en, this message translates to:
  /// **'{count} tok'**
  String transcriptStatTok(String count);

  /// No description provided for @transcriptQuoteTurnTooltip.
  ///
  /// In en, this message translates to:
  /// **'Quote & comment on this turn'**
  String get transcriptQuoteTurnTooltip;

  /// No description provided for @transcriptCopyTurnTooltip.
  ///
  /// In en, this message translates to:
  /// **'Copy turn output'**
  String get transcriptCopyTurnTooltip;

  /// No description provided for @transcriptSourceSessionDeleted.
  ///
  /// In en, this message translates to:
  /// **'(source session deleted)'**
  String get transcriptSourceSessionDeleted;

  /// No description provided for @transcriptRefSessionDeleted.
  ///
  /// In en, this message translates to:
  /// **'Referenced session was deleted: {displayName}'**
  String transcriptRefSessionDeleted(String displayName);

  /// No description provided for @transcriptOpenRefSession.
  ///
  /// In en, this message translates to:
  /// **'Open referenced session: {displayName}'**
  String transcriptOpenRefSession(String displayName);

  /// No description provided for @transcriptImageLightbox.
  ///
  /// In en, this message translates to:
  /// **'Lightbox'**
  String get transcriptImageLightbox;

  /// No description provided for @transcriptSenderYou.
  ///
  /// In en, this message translates to:
  /// **'You'**
  String get transcriptSenderYou;

  /// No description provided for @transcriptSteeredBadge.
  ///
  /// In en, this message translates to:
  /// **'Steered'**
  String get transcriptSteeredBadge;

  /// No description provided for @transcriptSkillBadge.
  ///
  /// In en, this message translates to:
  /// **'SKILL · {label}'**
  String transcriptSkillBadge(String label);

  /// No description provided for @transcriptCompatBadge.
  ///
  /// In en, this message translates to:
  /// **'Compat'**
  String get transcriptCompatBadge;

  /// No description provided for @transcriptGoalBadge.
  ///
  /// In en, this message translates to:
  /// **'GOAL'**
  String get transcriptGoalBadge;

  /// No description provided for @transcriptCopiedPromptTooltip.
  ///
  /// In en, this message translates to:
  /// **'Copied prompt'**
  String get transcriptCopiedPromptTooltip;

  /// No description provided for @transcriptCopyPromptTooltip.
  ///
  /// In en, this message translates to:
  /// **'Copy prompt'**
  String get transcriptCopyPromptTooltip;

  /// No description provided for @transcriptShellRunning.
  ///
  /// In en, this message translates to:
  /// **'Running…'**
  String get transcriptShellRunning;

  /// No description provided for @transcriptShellExitCode.
  ///
  /// In en, this message translates to:
  /// **'exit {code}'**
  String transcriptShellExitCode(String code);

  /// No description provided for @transcriptShellLocalOnly.
  ///
  /// In en, this message translates to:
  /// **'!! Local only'**
  String get transcriptShellLocalOnly;

  /// No description provided for @transcriptShellShared.
  ///
  /// In en, this message translates to:
  /// **'! Shared with agent'**
  String get transcriptShellShared;

  /// No description provided for @transcriptShellQueued.
  ///
  /// In en, this message translates to:
  /// **'! Queued for agent'**
  String get transcriptShellQueued;

  /// No description provided for @transcriptShellStopTooltip.
  ///
  /// In en, this message translates to:
  /// **'Stop running command'**
  String get transcriptShellStopTooltip;

  /// No description provided for @transcriptShellQuoteTooltip.
  ///
  /// In en, this message translates to:
  /// **'Quote command output into composer'**
  String get transcriptShellQuoteTooltip;

  /// No description provided for @transcriptSwitchedProvider.
  ///
  /// In en, this message translates to:
  /// **'Switched provider'**
  String get transcriptSwitchedProvider;

  /// No description provided for @transcriptThoughtFor.
  ///
  /// In en, this message translates to:
  /// **'Thought for {seconds}s'**
  String transcriptThoughtFor(int seconds);

  /// No description provided for @transcriptThinkingSeconds.
  ///
  /// In en, this message translates to:
  /// **'Thinking… ({seconds}s)'**
  String transcriptThinkingSeconds(int seconds);

  /// No description provided for @transcriptGoalCompleted.
  ///
  /// In en, this message translates to:
  /// **'Goal completed'**
  String get transcriptGoalCompleted;

  /// No description provided for @transcriptGoalCancelled.
  ///
  /// In en, this message translates to:
  /// **'Goal cancelled'**
  String get transcriptGoalCancelled;

  /// No description provided for @transcriptConnectingAgent.
  ///
  /// In en, this message translates to:
  /// **'Connecting to agent…'**
  String get transcriptConnectingAgent;

  /// No description provided for @transcriptPlanningGoal.
  ///
  /// In en, this message translates to:
  /// **'Planning goal{subSuffix}… ({stop} to stop)'**
  String transcriptPlanningGoal(String subSuffix, String stop);

  /// No description provided for @transcriptVerifyingGoal.
  ///
  /// In en, this message translates to:
  /// **'Verifying goal completion{subSuffix}… ({stop} to stop)'**
  String transcriptVerifyingGoal(String subSuffix, String stop);

  /// No description provided for @transcriptRunningGoalStep.
  ///
  /// In en, this message translates to:
  /// **'Running goal ({sub})… ({stop} to stop)'**
  String transcriptRunningGoalStep(String sub, String stop);

  /// No description provided for @transcriptRunningGoalAuto.
  ///
  /// In en, this message translates to:
  /// **'Running goal autonomously… ({stop} to stop)'**
  String transcriptRunningGoalAuto(String stop);

  /// No description provided for @transcriptStreamingResponse.
  ///
  /// In en, this message translates to:
  /// **'Streaming response… ({stop} to stop)'**
  String transcriptStreamingResponse(String stop);

  /// No description provided for @transcriptErrAuthRequired.
  ///
  /// In en, this message translates to:
  /// **'Authentication required'**
  String get transcriptErrAuthRequired;

  /// No description provided for @transcriptErrAgentExited.
  ///
  /// In en, this message translates to:
  /// **'Agent exited unexpectedly'**
  String get transcriptErrAgentExited;

  /// No description provided for @transcriptErrConnection.
  ///
  /// In en, this message translates to:
  /// **'Agent connection error'**
  String get transcriptErrConnection;

  /// No description provided for @transcriptErrSignIn.
  ///
  /// In en, this message translates to:
  /// **'Sign in…'**
  String get transcriptErrSignIn;

  /// No description provided for @transcriptErrOpenLog.
  ///
  /// In en, this message translates to:
  /// **'Open Log'**
  String get transcriptErrOpenLog;

  /// No description provided for @transcriptErrNetworkSettings.
  ///
  /// In en, this message translates to:
  /// **'Network Settings'**
  String get transcriptErrNetworkSettings;

  /// No description provided for @transcriptErrProxyUnreachable.
  ///
  /// In en, this message translates to:
  /// **'In-app custom proxy ({url}) is unreachable: {reason} External browser OAuth uses your OS system proxy while the agent process uses this override — update or disable it in Network Settings, then retry.'**
  String transcriptErrProxyUnreachable(String url, String reason);

  /// No description provided for @transcriptErrProxyMismatch.
  ///
  /// In en, this message translates to:
  /// **'In-app custom proxy ({url}) differs from your shell proxy ({shellUrl}). External browser OAuth uses your OS system proxy while the agent process uses this override — verify Network Settings if sign-in or requests fail.'**
  String transcriptErrProxyMismatch(String url, String shellUrl);

  /// No description provided for @transcriptErrProxyActiveNote.
  ///
  /// In en, this message translates to:
  /// **'Agent subprocess is using in-app proxy override ({url}), while external browser OAuth follows your OS system proxy.'**
  String transcriptErrProxyActiveNote(String url);

  /// No description provided for @settingsTabDesktopPet.
  ///
  /// In en, this message translates to:
  /// **'Desktop Pet'**
  String get settingsTabDesktopPet;

  /// No description provided for @settingsSubtitleDesktopPet.
  ///
  /// In en, this message translates to:
  /// **'3D companion runtime, custom .pet.zip packs, Status HUD anchor, and auto-sleep'**
  String get settingsSubtitleDesktopPet;

  /// No description provided for @petCardRuntimeTitle.
  ///
  /// In en, this message translates to:
  /// **'Companion Runtime'**
  String get petCardRuntimeTitle;

  /// No description provided for @petCardRuntimeDesc.
  ///
  /// In en, this message translates to:
  /// **'Launch the transparent Godot 4.7+ desktop companion that reacts live to your agents and opens Quick-Prompt right beside it.'**
  String get petCardRuntimeDesc;

  /// No description provided for @petStatusConnected.
  ///
  /// In en, this message translates to:
  /// **'CONNECTED'**
  String get petStatusConnected;

  /// No description provided for @petStatusStarting.
  ///
  /// In en, this message translates to:
  /// **'STARTING…'**
  String get petStatusStarting;

  /// No description provided for @petStatusRunning.
  ///
  /// In en, this message translates to:
  /// **'RUNNING'**
  String get petStatusRunning;

  /// No description provided for @petStatusOff.
  ///
  /// In en, this message translates to:
  /// **'OFF'**
  String get petStatusOff;

  /// No description provided for @petToggleEnableTitle.
  ///
  /// In en, this message translates to:
  /// **'Enable Desktop Pet'**
  String get petToggleEnableTitle;

  /// No description provided for @petToggleEnableSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Auto-launch the companion when Polyglot starts and stream live agent states over local IPC'**
  String get petToggleEnableSubtitle;

  /// No description provided for @petBtnLaunch.
  ///
  /// In en, this message translates to:
  /// **'Launch Pet'**
  String get petBtnLaunch;

  /// No description provided for @petBtnStop.
  ///
  /// In en, this message translates to:
  /// **'Stop'**
  String get petBtnStop;

  /// No description provided for @petBtnRestart.
  ///
  /// In en, this message translates to:
  /// **'Restart'**
  String get petBtnRestart;

  /// No description provided for @petBtnResetPosition.
  ///
  /// In en, this message translates to:
  /// **'Reset Position'**
  String get petBtnResetPosition;

  /// No description provided for @petCardPackTitle.
  ///
  /// In en, this message translates to:
  /// **'Character Pack'**
  String get petCardPackTitle;

  /// No description provided for @petCardPackDesc.
  ///
  /// In en, this message translates to:
  /// **'Choose a .pet.zip bundle, unpacked pack folder, or standalone .glb / .vrm model. Leave blank to use the built-in Sample Fox.'**
  String get petCardPackDesc;

  /// No description provided for @petPackBuiltInName.
  ///
  /// In en, this message translates to:
  /// **'Built-in Sample Fox'**
  String get petPackBuiltInName;

  /// No description provided for @petPackBuiltInSub.
  ///
  /// In en, this message translates to:
  /// **'Zero-dependency procedural 3D starter companion'**
  String get petPackBuiltInSub;

  /// No description provided for @petBtnChoosePack.
  ///
  /// In en, this message translates to:
  /// **'Choose Pack…'**
  String get petBtnChoosePack;

  /// No description provided for @petBtnChooseFolder.
  ///
  /// In en, this message translates to:
  /// **'Choose Folder…'**
  String get petBtnChooseFolder;

  /// No description provided for @petBtnUseBuiltIn.
  ///
  /// In en, this message translates to:
  /// **'Use Built-in Fox'**
  String get petBtnUseBuiltIn;

  /// No description provided for @petCardBehaviorTitle.
  ///
  /// In en, this message translates to:
  /// **'Display & Rhythm'**
  String get petCardBehaviorTitle;

  /// No description provided for @petCardBehaviorDesc.
  ///
  /// In en, this message translates to:
  /// **'Tune performance, Status HUD placement, and idle rest timing. Changes apply live to a running pet.'**
  String get petCardBehaviorDesc;

  /// No description provided for @petLabelPreset.
  ///
  /// In en, this message translates to:
  /// **'Performance preset'**
  String get petLabelPreset;

  /// No description provided for @petPresetEco.
  ///
  /// In en, this message translates to:
  /// **'Eco'**
  String get petPresetEco;

  /// No description provided for @petPresetBalanced.
  ///
  /// In en, this message translates to:
  /// **'Balanced'**
  String get petPresetBalanced;

  /// No description provided for @petPresetHigh.
  ///
  /// In en, this message translates to:
  /// **'High'**
  String get petPresetHigh;

  /// No description provided for @petLabelHudAnchor.
  ///
  /// In en, this message translates to:
  /// **'Status HUD anchor'**
  String get petLabelHudAnchor;

  /// No description provided for @petAnchorAuto.
  ///
  /// In en, this message translates to:
  /// **'Auto (Pack)'**
  String get petAnchorAuto;

  /// No description provided for @petAnchorHeadLeft.
  ///
  /// In en, this message translates to:
  /// **'Head Left'**
  String get petAnchorHeadLeft;

  /// No description provided for @petAnchorHeadRight.
  ///
  /// In en, this message translates to:
  /// **'Head Right'**
  String get petAnchorHeadRight;

  /// No description provided for @petAnchorShoulderLeft.
  ///
  /// In en, this message translates to:
  /// **'Shoulder'**
  String get petAnchorShoulderLeft;

  /// No description provided for @petAnchorBottomCenter.
  ///
  /// In en, this message translates to:
  /// **'Bottom'**
  String get petAnchorBottomCenter;

  /// No description provided for @petAnchorHidden.
  ///
  /// In en, this message translates to:
  /// **'Hidden'**
  String get petAnchorHidden;

  /// No description provided for @petLabelAutoSleep.
  ///
  /// In en, this message translates to:
  /// **'Auto-sleep when all sessions are idle'**
  String get petLabelAutoSleep;

  /// No description provided for @petSleepOff.
  ///
  /// In en, this message translates to:
  /// **'Off'**
  String get petSleepOff;

  /// No description provided for @petSleepMinutes.
  ///
  /// In en, this message translates to:
  /// **'{minutes} min'**
  String petSleepMinutes(int minutes);

  /// No description provided for @petTipSpatialWorkflow.
  ///
  /// In en, this message translates to:
  /// **'Tip: Drag the pet anywhere (position is remembered), click the Status HUD to open Quick-Prompt right beside it, or drop files onto the pet to attach them directly.'**
  String get petTipSpatialWorkflow;

  /// No description provided for @petCardAdvancedTitle.
  ///
  /// In en, this message translates to:
  /// **'Runtime Paths & Overrides'**
  String get petCardAdvancedTitle;

  /// No description provided for @petCardAdvancedDesc.
  ///
  /// In en, this message translates to:
  /// **'Auto-discovered by default (including WinGet, Scoop, Homebrew, and /Applications). Override only if needed.'**
  String get petCardAdvancedDesc;

  /// No description provided for @petLabelGodotPath.
  ///
  /// In en, this message translates to:
  /// **'Godot 4.7+ executable'**
  String get petLabelGodotPath;

  /// No description provided for @petHintGodotAuto.
  ///
  /// In en, this message translates to:
  /// **'Auto-detect Godot executable'**
  String get petHintGodotAuto;

  /// No description provided for @petLabelRuntimePath.
  ///
  /// In en, this message translates to:
  /// **'pet_runtime/ project directory'**
  String get petLabelRuntimePath;

  /// No description provided for @petHintRuntimeAuto.
  ///
  /// In en, this message translates to:
  /// **'Auto-detect pet_runtime/ directory'**
  String get petHintRuntimeAuto;

  /// No description provided for @petLabelHudScriptPath.
  ///
  /// In en, this message translates to:
  /// **'Custom Status HUD script (.gd)'**
  String get petLabelHudScriptPath;

  /// No description provided for @petHintHudScriptAuto.
  ///
  /// In en, this message translates to:
  /// **'Inherit from pack pet.json or built-in HUD'**
  String get petHintHudScriptAuto;

  /// No description provided for @petBadgeDetected.
  ///
  /// In en, this message translates to:
  /// **'DETECTED'**
  String get petBadgeDetected;

  /// No description provided for @petBadgeMissing.
  ///
  /// In en, this message translates to:
  /// **'MISSING'**
  String get petBadgeMissing;

  /// No description provided for @petGodotMissingBanner.
  ///
  /// In en, this message translates to:
  /// **'Godot 4.7+ was not found automatically. Install Godot or pick its binary below.'**
  String get petGodotMissingBanner;

  /// No description provided for @petBtnCopyInstallCmd.
  ///
  /// In en, this message translates to:
  /// **'Copy Install Command'**
  String get petBtnCopyInstallCmd;

  /// No description provided for @petBtnBrowse.
  ///
  /// In en, this message translates to:
  /// **'Browse…'**
  String get petBtnBrowse;

  /// No description provided for @petNoticeCopiedCmd.
  ///
  /// In en, this message translates to:
  /// **'Copied install command: {cmd}'**
  String petNoticeCopiedCmd(String cmd);

  /// No description provided for @petNoticePackUpdated.
  ///
  /// In en, this message translates to:
  /// **'Character pack updated.'**
  String get petNoticePackUpdated;

  /// No description provided for @petNoticePositionReset.
  ///
  /// In en, this message translates to:
  /// **'Window position reset to default corner.'**
  String get petNoticePositionReset;

  /// No description provided for @petNoticeRestarted.
  ///
  /// In en, this message translates to:
  /// **'Desktop pet restarted.'**
  String get petNoticeRestarted;

  /// No description provided for @petNoticeLaunchFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not launch desktop pet.'**
  String get petNoticeLaunchFailed;

  /// No description provided for @permissionAllowOnce.
  ///
  /// In en, this message translates to:
  /// **'Allow'**
  String get permissionAllowOnce;

  /// No description provided for @permissionAllowAlways.
  ///
  /// In en, this message translates to:
  /// **'Always Allow'**
  String get permissionAllowAlways;

  /// No description provided for @permissionDeny.
  ///
  /// In en, this message translates to:
  /// **'Deny'**
  String get permissionDeny;

  /// No description provided for @petDropzoneHint.
  ///
  /// In en, this message translates to:
  /// **'Drop a .pet.zip, .vrm, .glb, or pack folder anywhere on this window to switch live'**
  String get petDropzoneHint;

  /// No description provided for @petLabelRecentPacks.
  ///
  /// In en, this message translates to:
  /// **'Installed & recent packs'**
  String get petLabelRecentPacks;

  /// No description provided for @petLabelEmotePreview.
  ///
  /// In en, this message translates to:
  /// **'Preview emotes live'**
  String get petLabelEmotePreview;

  /// No description provided for @petLabelScale.
  ///
  /// In en, this message translates to:
  /// **'Companion size'**
  String get petLabelScale;

  /// No description provided for @petAlwaysOnTopTitle.
  ///
  /// In en, this message translates to:
  /// **'Always on top'**
  String get petAlwaysOnTopTitle;

  /// No description provided for @petAlwaysOnTopSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Keep the floating companion above other desktop windows'**
  String get petAlwaysOnTopSubtitle;

  /// No description provided for @petCardAudioTitle.
  ///
  /// In en, this message translates to:
  /// **'Audio & Notification Chimes'**
  String get petCardAudioTitle;

  /// No description provided for @petCardAudioDesc.
  ///
  /// In en, this message translates to:
  /// **'Optional sound cues for permission prompts, long task completions, and wake-ups. Off by default.'**
  String get petCardAudioDesc;

  /// No description provided for @petAudioEnableTitle.
  ///
  /// In en, this message translates to:
  /// **'Enable audio cues'**
  String get petAudioEnableTitle;

  /// No description provided for @petAudioEnableSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Uses pack-bundled voice/SFX clips when available, or a soft built-in chime'**
  String get petAudioEnableSubtitle;

  /// No description provided for @petAudioMuteFocusedTitle.
  ///
  /// In en, this message translates to:
  /// **'Quiet while Polyglot is focused'**
  String get petAudioMuteFocusedTitle;

  /// No description provided for @petAudioMuteFocusedSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Only chime when you are working in another app'**
  String get petAudioMuteFocusedSubtitle;

  /// No description provided for @petLabelAudioVolume.
  ///
  /// In en, this message translates to:
  /// **'Volume'**
  String get petLabelAudioVolume;

  /// No description provided for @petBtnTestChime.
  ///
  /// In en, this message translates to:
  /// **'Test Chime'**
  String get petBtnTestChime;

  /// No description provided for @petBadgePackAudio.
  ///
  /// In en, this message translates to:
  /// **'PACK AUDIO'**
  String get petBadgePackAudio;

  /// No description provided for @petBadgeSoftChime.
  ///
  /// In en, this message translates to:
  /// **'SOFT CHIME'**
  String get petBadgeSoftChime;

  /// No description provided for @petNoticeSwitchedLive.
  ///
  /// In en, this message translates to:
  /// **'Switched companion live without restart.'**
  String get petNoticeSwitchedLive;

  /// No description provided for @transcriptFromSessionBadge.
  ///
  /// In en, this message translates to:
  /// **'From session: {title}'**
  String transcriptFromSessionBadge(String title);

  /// No description provided for @transcriptFromSessionTooltip.
  ///
  /// In en, this message translates to:
  /// **'Jump to originating session · Depth {depth}'**
  String transcriptFromSessionTooltip(int depth);

  /// No description provided for @transcriptFromSessionDeletedTooltip.
  ///
  /// In en, this message translates to:
  /// **'Originating session was deleted'**
  String get transcriptFromSessionDeletedTooltip;

  /// No description provided for @settingsCrossSessionHeading.
  ///
  /// In en, this message translates to:
  /// **'CROSS-SESSION ORCHESTRATION'**
  String get settingsCrossSessionHeading;

  /// No description provided for @settingsCrossSessionEnableTitle.
  ///
  /// In en, this message translates to:
  /// **'Allow agents to message sibling sessions'**
  String get settingsCrossSessionEnableTitle;

  /// No description provided for @settingsCrossSessionEnableSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Enables polyglot_send_to_session over the local control API with cycle and recursion depth guards.'**
  String get settingsCrossSessionEnableSubtitle;

  /// No description provided for @settingsCrossSessionPolicyTitle.
  ///
  /// In en, this message translates to:
  /// **'Approval policy'**
  String get settingsCrossSessionPolicyTitle;

  /// No description provided for @settingsCrossSessionPolicySubtitle.
  ///
  /// In en, this message translates to:
  /// **'Controls whether Polyglot asks before an agent triggers a turn in another session.'**
  String get settingsCrossSessionPolicySubtitle;

  /// No description provided for @settingsCrossSessionPolicyAlwaysAsk.
  ///
  /// In en, this message translates to:
  /// **'Always ask'**
  String get settingsCrossSessionPolicyAlwaysAsk;

  /// No description provided for @settingsCrossSessionPolicySameProject.
  ///
  /// In en, this message translates to:
  /// **'Same project'**
  String get settingsCrossSessionPolicySameProject;

  /// No description provided for @settingsCrossSessionPolicyAllowAll.
  ///
  /// In en, this message translates to:
  /// **'Allow all'**
  String get settingsCrossSessionPolicyAllowAll;

  /// No description provided for @settingsCrossSessionMaxDepthTitle.
  ///
  /// In en, this message translates to:
  /// **'Max delegation depth'**
  String get settingsCrossSessionMaxDepthTitle;

  /// No description provided for @settingsCrossSessionMaxDepthSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Caps chained cross-session hops (e.g. A → B → C) to prevent runaway loops.'**
  String get settingsCrossSessionMaxDepthSubtitle;

  /// No description provided for @crossSessionApprovalBadge.
  ///
  /// In en, this message translates to:
  /// **'DISPATCH'**
  String get crossSessionApprovalBadge;

  /// No description provided for @crossSessionApprovalTitle.
  ///
  /// In en, this message translates to:
  /// **'Send prompt to {target}'**
  String crossSessionApprovalTitle(String target);

  /// No description provided for @crossSessionApprovalCreateTitle.
  ///
  /// In en, this message translates to:
  /// **'Create & start session in {target}'**
  String crossSessionApprovalCreateTitle(String target);

  /// No description provided for @crossSessionApprovalFrom.
  ///
  /// In en, this message translates to:
  /// **'From: {caller}'**
  String crossSessionApprovalFrom(String caller);

  /// No description provided for @crossSessionApprovalDepth.
  ///
  /// In en, this message translates to:
  /// **'Depth {depth}/{max}'**
  String crossSessionApprovalDepth(int depth, int max);

  /// No description provided for @crossSessionApprovalAllowOnce.
  ///
  /// In en, this message translates to:
  /// **'Allow once'**
  String get crossSessionApprovalAllowOnce;

  /// No description provided for @crossSessionApprovalAllowProject.
  ///
  /// In en, this message translates to:
  /// **'Allow in project'**
  String get crossSessionApprovalAllowProject;

  /// No description provided for @crossSessionApprovalAllowAll.
  ///
  /// In en, this message translates to:
  /// **'Always allow'**
  String get crossSessionApprovalAllowAll;

  /// No description provided for @crossSessionApprovalDeny.
  ///
  /// In en, this message translates to:
  /// **'Deny'**
  String get crossSessionApprovalDeny;

  /// No description provided for @crossSessionApprovalMorePending.
  ///
  /// In en, this message translates to:
  /// **'+{count} more'**
  String crossSessionApprovalMorePending(int count);

  /// No description provided for @settingsTabRelay.
  ///
  /// In en, this message translates to:
  /// **'Remote Relay'**
  String get settingsTabRelay;

  /// No description provided for @settingsSubtitleRelay.
  ///
  /// In en, this message translates to:
  /// **'Pair with a self-hosted polyglot-server Hub for cross-device C2C session mirroring and control'**
  String get settingsSubtitleRelay;

  /// No description provided for @relayConnectionEyebrow.
  ///
  /// In en, this message translates to:
  /// **'HUB CONNECTION'**
  String get relayConnectionEyebrow;

  /// No description provided for @relayConnectionTitle.
  ///
  /// In en, this message translates to:
  /// **'Self-Hosted Relay Server'**
  String get relayConnectionTitle;

  /// No description provided for @relayConnectionDesc.
  ///
  /// In en, this message translates to:
  /// **'Connect outbound over WebSocket to a polyglot-server Hub. No inbound router ports required.'**
  String get relayConnectionDesc;

  /// No description provided for @relayStatusDisconnected.
  ///
  /// In en, this message translates to:
  /// **'Disconnected'**
  String get relayStatusDisconnected;

  /// No description provided for @relayStatusConnecting.
  ///
  /// In en, this message translates to:
  /// **'Connecting'**
  String get relayStatusConnecting;

  /// No description provided for @relayStatusConnected.
  ///
  /// In en, this message translates to:
  /// **'Connected'**
  String get relayStatusConnected;

  /// No description provided for @relayStatusError.
  ///
  /// In en, this message translates to:
  /// **'Error'**
  String get relayStatusError;

  /// No description provided for @relayServerUrlHint.
  ///
  /// In en, this message translates to:
  /// **'http://127.0.0.1:8787'**
  String get relayServerUrlHint;

  /// No description provided for @relayPairingCodeHint.
  ///
  /// In en, this message translates to:
  /// **'Pairing code (e.g. ABCD-1234)'**
  String get relayPairingCodeHint;

  /// No description provided for @relayDeviceNameHint.
  ///
  /// In en, this message translates to:
  /// **'Device name (optional)'**
  String get relayDeviceNameHint;

  /// No description provided for @relayTestButton.
  ///
  /// In en, this message translates to:
  /// **'Test'**
  String get relayTestButton;

  /// No description provided for @relayPairAndConnectButton.
  ///
  /// In en, this message translates to:
  /// **'Pair & Connect'**
  String get relayPairAndConnectButton;

  /// No description provided for @relayConnectButton.
  ///
  /// In en, this message translates to:
  /// **'Connect'**
  String get relayConnectButton;

  /// No description provided for @relayDisconnectButton.
  ///
  /// In en, this message translates to:
  /// **'Disconnect'**
  String get relayDisconnectButton;

  /// No description provided for @relayUnpairButton.
  ///
  /// In en, this message translates to:
  /// **'Unpair'**
  String get relayUnpairButton;

  /// No description provided for @relayShareNodeTitle.
  ///
  /// In en, this message translates to:
  /// **'Share this desktop as a Node'**
  String get relayShareNodeTitle;

  /// No description provided for @relayShareNodeSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Advertise local projects, sessions, and approvals to other paired devices on the Hub.'**
  String get relayShareNodeSubtitle;

  /// No description provided for @relayIrohRelayUrlTitle.
  ///
  /// In en, this message translates to:
  /// **'Direct P2P Relay (iroh, optional)'**
  String get relayIrohRelayUrlTitle;

  /// No description provided for @relayIrohRelayUrlSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Self-hosted https:// iroh-relay URL for direct QUIC UDP hole-punching. Leave empty to disable.'**
  String get relayIrohRelayUrlSubtitle;

  /// No description provided for @relayIrohRelayUrlHint.
  ///
  /// In en, this message translates to:
  /// **'https://relay.example.com'**
  String get relayIrohRelayUrlHint;

  /// No description provided for @relayIrohRelayUrlSaveButton.
  ///
  /// In en, this message translates to:
  /// **'Save'**
  String get relayIrohRelayUrlSaveButton;

  /// No description provided for @relayIrohRelayUrlSavedNotice.
  ///
  /// In en, this message translates to:
  /// **'Direct P2P iroh relay URL updated.'**
  String get relayIrohRelayUrlSavedNotice;

  /// No description provided for @relayIrohRelayUrlInvalidError.
  ///
  /// In en, this message translates to:
  /// **'Enter an https:// URL with a valid host, or leave empty to disable.'**
  String get relayIrohRelayUrlInvalidError;

  /// No description provided for @relayPairedAs.
  ///
  /// In en, this message translates to:
  /// **'Paired as {deviceName} ({deviceId})'**
  String relayPairedAs(String deviceName, String deviceId);

  /// No description provided for @relayHealthOk.
  ///
  /// In en, this message translates to:
  /// **'Hub reachable ({version}, protocol v{protocolVersion}, {onlineNodes} online nodes)'**
  String relayHealthOk(String version, int protocolVersion, int onlineNodes);

  /// No description provided for @relayNodesEyebrow.
  ///
  /// In en, this message translates to:
  /// **'PEER DEVICES'**
  String get relayNodesEyebrow;

  /// No description provided for @relayNodesTitle.
  ///
  /// In en, this message translates to:
  /// **'Connected Peer Devices'**
  String get relayNodesTitle;

  /// No description provided for @relayNodesDesc.
  ///
  /// In en, this message translates to:
  /// **'Online devices connected to your Relay Hub. Create and manage remote sessions directly in the main workspace.'**
  String get relayNodesDesc;

  /// No description provided for @relayRefreshNodesButton.
  ///
  /// In en, this message translates to:
  /// **'Refresh'**
  String get relayRefreshNodesButton;

  /// No description provided for @relayNoRemoteNodes.
  ///
  /// In en, this message translates to:
  /// **'No peer Nodes are online on this Hub yet.'**
  String get relayNoRemoteNodes;

  /// No description provided for @relayNodeSessionsCount.
  ///
  /// In en, this message translates to:
  /// **'{count} sessions'**
  String relayNodeSessionsCount(int count);

  /// No description provided for @relayInspectButton.
  ///
  /// In en, this message translates to:
  /// **'Inspect'**
  String get relayInspectButton;

  /// No description provided for @relayUnsubscribeButton.
  ///
  /// In en, this message translates to:
  /// **'Close'**
  String get relayUnsubscribeButton;

  /// No description provided for @relayRemotePromptHint.
  ///
  /// In en, this message translates to:
  /// **'Send a prompt to this remote session…'**
  String get relayRemotePromptHint;

  /// No description provided for @relaySendPromptButton.
  ///
  /// In en, this message translates to:
  /// **'Send'**
  String get relaySendPromptButton;

  /// No description provided for @relayCancelTurnButton.
  ///
  /// In en, this message translates to:
  /// **'Stop'**
  String get relayCancelTurnButton;

  /// No description provided for @relayPendingApprovalTitle.
  ///
  /// In en, this message translates to:
  /// **'Pending Remote Approval'**
  String get relayPendingApprovalTitle;

  /// No description provided for @relayNoTranscriptEntries.
  ///
  /// In en, this message translates to:
  /// **'Subscribed — waiting for transcript entries…'**
  String get relayNoTranscriptEntries;

  /// No description provided for @relayGenerateCodeButton.
  ///
  /// In en, this message translates to:
  /// **'New Pairing Code'**
  String get relayGenerateCodeButton;

  /// No description provided for @relayCopyCodeButton.
  ///
  /// In en, this message translates to:
  /// **'Copy'**
  String get relayCopyCodeButton;

  /// No description provided for @relayCodeCopiedNotice.
  ///
  /// In en, this message translates to:
  /// **'Pairing code copied to clipboard.'**
  String get relayCodeCopiedNotice;

  /// No description provided for @relayGeneratedCodeLabel.
  ///
  /// In en, this message translates to:
  /// **'Single-use pairing code for another device:'**
  String get relayGeneratedCodeLabel;

  /// No description provided for @sidebarRemoteNodes.
  ///
  /// In en, this message translates to:
  /// **'REMOTE NODES'**
  String get sidebarRemoteNodes;

  /// No description provided for @relayOpenInWorkspaceButton.
  ///
  /// In en, this message translates to:
  /// **'Open'**
  String get relayOpenInWorkspaceButton;

  /// No description provided for @relayNewRemoteSessionButton.
  ///
  /// In en, this message translates to:
  /// **'New Session'**
  String get relayNewRemoteSessionButton;

  /// No description provided for @relayNewRemoteSessionTooltip.
  ///
  /// In en, this message translates to:
  /// **'New session on {nodeName}'**
  String relayNewRemoteSessionTooltip(String nodeName);

  /// No description provided for @relayRemoteOriginTooltip.
  ///
  /// In en, this message translates to:
  /// **'Remote node: {nodeName}'**
  String relayRemoteOriginTooltip(String nodeName);

  /// No description provided for @composerLocalDevice.
  ///
  /// In en, this message translates to:
  /// **'This device'**
  String get composerLocalDevice;

  /// No description provided for @composerTargetDeviceTooltip.
  ///
  /// In en, this message translates to:
  /// **'Choose target device (this device or a remote node)'**
  String get composerTargetDeviceTooltip;

  /// No description provided for @composerRemoteUplinkPill.
  ///
  /// In en, this message translates to:
  /// **'{nodeName}'**
  String composerRemoteUplinkPill(String nodeName);

  /// No description provided for @composerRemoteUplinkSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Creating remote session'**
  String get composerRemoteUplinkSubtitle;

  /// No description provided for @composerExitRemoteTooltip.
  ///
  /// In en, this message translates to:
  /// **'Return to this device'**
  String get composerExitRemoteTooltip;

  /// No description provided for @composerHintRemoteHero.
  ///
  /// In en, this message translates to:
  /// **'Send a prompt to {nodeName} to start a remote session…'**
  String composerHintRemoteHero(String nodeName);

  /// No description provided for @composerSearchWorkspaceHint.
  ///
  /// In en, this message translates to:
  /// **'Search devices, projects, or folders…'**
  String get composerSearchWorkspaceHint;

  /// No description provided for @composerRemoteProjectsHeading.
  ///
  /// In en, this message translates to:
  /// **'REMOTE PROJECTS'**
  String get composerRemoteProjectsHeading;

  /// No description provided for @composerNoMatchingWorkspaces.
  ///
  /// In en, this message translates to:
  /// **'No matching projects or folders'**
  String get composerNoMatchingWorkspaces;

  /// No description provided for @composerRemoteNoProjects.
  ///
  /// In en, this message translates to:
  /// **'No shared projects on this device yet'**
  String get composerRemoteNoProjects;

  /// No description provided for @composerMoreDevicesPill.
  ///
  /// In en, this message translates to:
  /// **'+{count} more'**
  String composerMoreDevicesPill(int count);

  /// No description provided for @composerAllDevicesButton.
  ///
  /// In en, this message translates to:
  /// **'All devices ({count})'**
  String composerAllDevicesButton(int count);

  /// No description provided for @composerMatchingDevicesHeading.
  ///
  /// In en, this message translates to:
  /// **'DEVICES'**
  String get composerMatchingDevicesHeading;

  /// No description provided for @remoteNodesDialogTitle.
  ///
  /// In en, this message translates to:
  /// **'Remote Devices'**
  String get remoteNodesDialogTitle;

  /// No description provided for @remoteNodesDialogSubtitle.
  ///
  /// In en, this message translates to:
  /// **'{onlineCount} online · {totalCount} total'**
  String remoteNodesDialogSubtitle(int onlineCount, int totalCount);

  /// No description provided for @remoteNodesDialogMatching.
  ///
  /// In en, this message translates to:
  /// **'{matchCount} of {totalCount} devices'**
  String remoteNodesDialogMatching(int matchCount, int totalCount);

  /// No description provided for @remoteNodesSearchHint.
  ///
  /// In en, this message translates to:
  /// **'Search devices, platforms, or projects…'**
  String get remoteNodesSearchHint;

  /// No description provided for @remoteNodesNoMatches.
  ///
  /// In en, this message translates to:
  /// **'No matching remote devices'**
  String get remoteNodesNoMatches;

  /// No description provided for @remoteNodesProjectsCount.
  ///
  /// In en, this message translates to:
  /// **'{count} projects'**
  String remoteNodesProjectsCount(int count);

  /// No description provided for @remoteNodesSessionsCount.
  ///
  /// In en, this message translates to:
  /// **'{count} sessions'**
  String remoteNodesSessionsCount(int count);

  /// No description provided for @sidebarAllRemoteNodesCount.
  ///
  /// In en, this message translates to:
  /// **'View all {count} devices…'**
  String sidebarAllRemoteNodesCount(int count);

  /// No description provided for @sidebarMoreRemoteProjectsCount.
  ///
  /// In en, this message translates to:
  /// **'+{count} more remote projects…'**
  String sidebarMoreRemoteProjectsCount(int count);

  /// No description provided for @settingsOpenSourceLicenses.
  ///
  /// In en, this message translates to:
  /// **'Open Source Licenses'**
  String get settingsOpenSourceLicenses;

  /// No description provided for @settingsBranchingHeading.
  ///
  /// In en, this message translates to:
  /// **'MULTI-AGENT & SIDE BRANCHES'**
  String get settingsBranchingHeading;

  /// No description provided for @settingsBranchingDesc.
  ///
  /// In en, this message translates to:
  /// **'Configure default reply handling for parallel dispatch and autonomous side-branch orchestration.'**
  String get settingsBranchingDesc;

  /// No description provided for @settingsBroadcastSingleRoundTitle.
  ///
  /// In en, this message translates to:
  /// **'Default to 1-round broadcast dispatch'**
  String get settingsBroadcastSingleRoundTitle;

  /// No description provided for @settingsBroadcastSingleRoundDesc.
  ///
  /// In en, this message translates to:
  /// **'Automatically exit Broadcast mode back to single-agent mainline chat after sending one round.'**
  String get settingsBroadcastSingleRoundDesc;

  /// No description provided for @settingsDefaultBranchReturnPolicyTitle.
  ///
  /// In en, this message translates to:
  /// **'Default dispatch behavior'**
  String get settingsDefaultBranchReturnPolicyTitle;

  /// No description provided for @settingsDefaultBranchReturnPolicyDesc.
  ///
  /// In en, this message translates to:
  /// **'Choose where parallel replies go by default. Broadcast closes automatically after each send.'**
  String get settingsDefaultBranchReturnPolicyDesc;

  /// No description provided for @settingsAgentAutonomousBranchingTitle.
  ///
  /// In en, this message translates to:
  /// **'Allow agents to fan out & return branches'**
  String get settingsAgentAutonomousBranchingTitle;

  /// No description provided for @settingsAgentAutonomousBranchingDesc.
  ///
  /// In en, this message translates to:
  /// **'Expose polyglot_branch_fanout, polyglot_branch_peek, and polyglot_branch_return MCP tools with protocol guidance.'**
  String get settingsAgentAutonomousBranchingDesc;

  /// No description provided for @branchPolicyDirect.
  ///
  /// In en, this message translates to:
  /// **'Auto-land'**
  String get branchPolicyDirect;

  /// No description provided for @branchPolicyDirectDesc.
  ///
  /// In en, this message translates to:
  /// **'Single-turn direct return onto mainline'**
  String get branchPolicyDirectDesc;

  /// No description provided for @branchPolicyManual.
  ///
  /// In en, this message translates to:
  /// **'Compare'**
  String get branchPolicyManual;

  /// No description provided for @branchPolicyManualDesc.
  ///
  /// In en, this message translates to:
  /// **'Keep open as side branches for multi-select adoption'**
  String get branchPolicyManualDesc;

  /// No description provided for @branchPolicyAgentDecided.
  ///
  /// In en, this message translates to:
  /// **'Agent decides'**
  String get branchPolicyAgentDecided;

  /// No description provided for @branchPolicyAgentDecidedDesc.
  ///
  /// In en, this message translates to:
  /// **'Branch agent explores and calls return when ready'**
  String get branchPolicyAgentDecidedDesc;

  /// No description provided for @composerBroadcastTitle.
  ///
  /// In en, this message translates to:
  /// **'BROADCAST'**
  String get composerBroadcastTitle;

  /// No description provided for @composerBroadcastTooltip.
  ///
  /// In en, this message translates to:
  /// **'Broadcast prompt to multiple agents in parallel'**
  String get composerBroadcastTooltip;

  /// No description provided for @composerBroadcastExitTooltip.
  ///
  /// In en, this message translates to:
  /// **'Exit broadcast mode'**
  String get composerBroadcastExitTooltip;

  /// No description provided for @composerBroadcastTargetsHint.
  ///
  /// In en, this message translates to:
  /// **'Select 1–4 agents'**
  String get composerBroadcastTargetsHint;

  /// No description provided for @composerBroadcastOneRound.
  ///
  /// In en, this message translates to:
  /// **'1-round'**
  String get composerBroadcastOneRound;

  /// No description provided for @composerBroadcastOneRoundTooltip.
  ///
  /// In en, this message translates to:
  /// **'Exit broadcast mode automatically after this turn'**
  String get composerBroadcastOneRoundTooltip;

  /// No description provided for @composerBroadcastSticky.
  ///
  /// In en, this message translates to:
  /// **'Stay on'**
  String get composerBroadcastSticky;

  /// No description provided for @composerBroadcastStickyTooltip.
  ///
  /// In en, this message translates to:
  /// **'Keep broadcast mode active for follow-up turns'**
  String get composerBroadcastStickyTooltip;

  /// No description provided for @composerBroadcastSendToCount.
  ///
  /// In en, this message translates to:
  /// **'Broadcast to {count} agents'**
  String composerBroadcastSendToCount(int count);

  /// No description provided for @branchStripHeaderCount.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 side branch} other{{count} side branches}}'**
  String branchStripHeaderCount(int count);

  /// No description provided for @branchStripCompare.
  ///
  /// In en, this message translates to:
  /// **'Compare'**
  String get branchStripCompare;

  /// No description provided for @branchStripSingleView.
  ///
  /// In en, this message translates to:
  /// **'Single'**
  String get branchStripSingleView;

  /// No description provided for @branchStripAdopt.
  ///
  /// In en, this message translates to:
  /// **'Adopt'**
  String get branchStripAdopt;

  /// No description provided for @branchStripAlsoLand.
  ///
  /// In en, this message translates to:
  /// **'Also land'**
  String get branchStripAlsoLand;

  /// No description provided for @branchStripLandSelected.
  ///
  /// In en, this message translates to:
  /// **'Land selected ({count})'**
  String branchStripLandSelected(int count);

  /// No description provided for @branchStripLandAll.
  ///
  /// In en, this message translates to:
  /// **'Land all ({count})'**
  String branchStripLandAll(int count);

  /// No description provided for @branchStripReplaceAdopted.
  ///
  /// In en, this message translates to:
  /// **'Replace adopted'**
  String get branchStripReplaceAdopted;

  /// No description provided for @branchStripRelandUpdated.
  ///
  /// In en, this message translates to:
  /// **'Update on main'**
  String get branchStripRelandUpdated;

  /// No description provided for @branchStripAdopted.
  ///
  /// In en, this message translates to:
  /// **'Adopted'**
  String get branchStripAdopted;

  /// No description provided for @branchStripAutoLanded.
  ///
  /// In en, this message translates to:
  /// **'Auto-landed'**
  String get branchStripAutoLanded;

  /// No description provided for @branchStripReturnedByAgent.
  ///
  /// In en, this message translates to:
  /// **'Returned by agent'**
  String get branchStripReturnedByAgent;

  /// No description provided for @branchStripAgentManaged.
  ///
  /// In en, this message translates to:
  /// **'Agent decides'**
  String get branchStripAgentManaged;

  /// No description provided for @branchStripAwaitingAgentReturn.
  ///
  /// In en, this message translates to:
  /// **'Awaiting agent return'**
  String get branchStripAwaitingAgentReturn;

  /// No description provided for @branchStripStreaming.
  ///
  /// In en, this message translates to:
  /// **'Streaming…'**
  String get branchStripStreaming;

  /// No description provided for @branchStripUpdated.
  ///
  /// In en, this message translates to:
  /// **'Updated'**
  String get branchStripUpdated;

  /// No description provided for @branchStripPruned.
  ///
  /// In en, this message translates to:
  /// **'Pruned'**
  String get branchStripPruned;

  /// No description provided for @branchStripPruneTooltip.
  ///
  /// In en, this message translates to:
  /// **'Prune branch'**
  String get branchStripPruneTooltip;

  /// No description provided for @branchStripRestoreTooltip.
  ///
  /// In en, this message translates to:
  /// **'Restore branch'**
  String get branchStripRestoreTooltip;

  /// No description provided for @branchStripCancelTooltip.
  ///
  /// In en, this message translates to:
  /// **'Stop branch turn'**
  String get branchStripCancelTooltip;

  /// No description provided for @branchStripFollowUpHint.
  ///
  /// In en, this message translates to:
  /// **'Follow up in this branch…'**
  String get branchStripFollowUpHint;

  /// No description provided for @branchStripSendFollowUpTooltip.
  ///
  /// In en, this message translates to:
  /// **'Send branch follow-up'**
  String get branchStripSendFollowUpTooltip;

  /// No description provided for @branchStripEmptyWaiting.
  ///
  /// In en, this message translates to:
  /// **'Waiting for response…'**
  String get branchStripEmptyWaiting;

  /// No description provided for @branchStripOpenGraphTooltip.
  ///
  /// In en, this message translates to:
  /// **'Inspect in Turn Graph'**
  String get branchStripOpenGraphTooltip;

  /// No description provided for @branchProvenanceLandedFrom.
  ///
  /// In en, this message translates to:
  /// **'Landed from {branchLabel}'**
  String branchProvenanceLandedFrom(String branchLabel);

  /// No description provided for @branchProvenanceInspect.
  ///
  /// In en, this message translates to:
  /// **'Inspect branch'**
  String get branchProvenanceInspect;

  /// No description provided for @turnGraphTabTitle.
  ///
  /// In en, this message translates to:
  /// **'Turn Graph'**
  String get turnGraphTabTitle;

  /// No description provided for @turnGraphOpenTooltip.
  ///
  /// In en, this message translates to:
  /// **'Open Turn Graph'**
  String get turnGraphOpenTooltip;

  /// No description provided for @turnGraphHeading.
  ///
  /// In en, this message translates to:
  /// **'TURN GRAPH'**
  String get turnGraphHeading;

  /// No description provided for @turnGraphEpochLabel.
  ///
  /// In en, this message translates to:
  /// **'EPOCH {epoch}'**
  String turnGraphEpochLabel(int epoch);

  /// No description provided for @turnGraphActiveCount.
  ///
  /// In en, this message translates to:
  /// **'{count} OPEN'**
  String turnGraphActiveCount(int count);

  /// No description provided for @turnGraphShowDetachedTooltip.
  ///
  /// In en, this message translates to:
  /// **'Show detached & pruned history'**
  String get turnGraphShowDetachedTooltip;

  /// No description provided for @turnGraphHideDetachedTooltip.
  ///
  /// In en, this message translates to:
  /// **'Hide detached & pruned history'**
  String get turnGraphHideDetachedTooltip;

  /// No description provided for @turnGraphBroadcastToggleTooltip.
  ///
  /// In en, this message translates to:
  /// **'Broadcast to multiple agents'**
  String get turnGraphBroadcastToggleTooltip;

  /// No description provided for @turnGraphBroadcastPromptHint.
  ///
  /// In en, this message translates to:
  /// **'Broadcast prompt to selected agents…'**
  String get turnGraphBroadcastPromptHint;

  /// No description provided for @turnGraphBroadcastButton.
  ///
  /// In en, this message translates to:
  /// **'Broadcast'**
  String get turnGraphBroadcastButton;

  /// No description provided for @turnGraphSearchHint.
  ///
  /// In en, this message translates to:
  /// **'Search turns, branches, or #tags…'**
  String get turnGraphSearchHint;

  /// No description provided for @turnGraphFilterAll.
  ///
  /// In en, this message translates to:
  /// **'All'**
  String get turnGraphFilterAll;

  /// No description provided for @turnGraphFilterActive.
  ///
  /// In en, this message translates to:
  /// **'Open'**
  String get turnGraphFilterActive;

  /// No description provided for @turnGraphFilterLanded.
  ///
  /// In en, this message translates to:
  /// **'Landed'**
  String get turnGraphFilterLanded;

  /// No description provided for @turnGraphFilterPinned.
  ///
  /// In en, this message translates to:
  /// **'Pinned'**
  String get turnGraphFilterPinned;

  /// No description provided for @turnGraphFilterAllAgents.
  ///
  /// In en, this message translates to:
  /// **'All agents'**
  String get turnGraphFilterAllAgents;

  /// No description provided for @turnGraphSelectedCount.
  ///
  /// In en, this message translates to:
  /// **'{count} selected'**
  String turnGraphSelectedCount(int count);

  /// No description provided for @turnGraphClearSelection.
  ///
  /// In en, this message translates to:
  /// **'Clear'**
  String get turnGraphClearSelection;

  /// No description provided for @turnGraphUndoReset.
  ///
  /// In en, this message translates to:
  /// **'Undo reset'**
  String get turnGraphUndoReset;

  /// No description provided for @turnGraphActionPin.
  ///
  /// In en, this message translates to:
  /// **'Pin branch'**
  String get turnGraphActionPin;

  /// No description provided for @turnGraphActionUnpin.
  ///
  /// In en, this message translates to:
  /// **'Unpin branch'**
  String get turnGraphActionUnpin;

  /// No description provided for @turnGraphActionRenameTag.
  ///
  /// In en, this message translates to:
  /// **'Rename & tag'**
  String get turnGraphActionRenameTag;

  /// No description provided for @turnGraphActionFork.
  ///
  /// In en, this message translates to:
  /// **'Fork side branch'**
  String get turnGraphActionFork;

  /// No description provided for @turnGraphActionPeerPeek.
  ///
  /// In en, this message translates to:
  /// **'Peer peek'**
  String get turnGraphActionPeerPeek;

  /// No description provided for @turnGraphActionResetMainline.
  ///
  /// In en, this message translates to:
  /// **'Reset mainline here'**
  String get turnGraphActionResetMainline;

  /// No description provided for @turnGraphActionJumpToTurn.
  ///
  /// In en, this message translates to:
  /// **'Jump to turn'**
  String get turnGraphActionJumpToTurn;

  /// No description provided for @turnGraphActionMore.
  ///
  /// In en, this message translates to:
  /// **'More actions'**
  String get turnGraphActionMore;

  /// No description provided for @turnGraphEditTitleHint.
  ///
  /// In en, this message translates to:
  /// **'Branch title'**
  String get turnGraphEditTitleHint;

  /// No description provided for @turnGraphEditTagsHint.
  ///
  /// In en, this message translates to:
  /// **'Tags (comma separated)'**
  String get turnGraphEditTagsHint;

  /// No description provided for @turnGraphEditSave.
  ///
  /// In en, this message translates to:
  /// **'Save'**
  String get turnGraphEditSave;

  /// No description provided for @turnGraphEditCancel.
  ///
  /// In en, this message translates to:
  /// **'Cancel'**
  String get turnGraphEditCancel;

  /// No description provided for @turnGraphInspectorTitle.
  ///
  /// In en, this message translates to:
  /// **'Branch Inspector'**
  String get turnGraphInspectorTitle;

  /// No description provided for @turnGraphInspectorCloseTooltip.
  ///
  /// In en, this message translates to:
  /// **'Close inspector'**
  String get turnGraphInspectorCloseTooltip;

  /// No description provided for @turnGraphInspectorStalePill.
  ///
  /// In en, this message translates to:
  /// **'+{count} mainline turns since fork'**
  String turnGraphInspectorStalePill(int count);

  /// No description provided for @turnGraphInspectorWorktreeBadge.
  ///
  /// In en, this message translates to:
  /// **'Worktree'**
  String get turnGraphInspectorWorktreeBadge;

  /// No description provided for @turnGraphInspectorSuppressedQuestions.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 interactive prompt skipped} other{{count} interactive prompts skipped}}'**
  String turnGraphInspectorSuppressedQuestions(int count);

  /// No description provided for @turnGraphInspectorPeerSummary.
  ///
  /// In en, this message translates to:
  /// **'Mainline +{deltaCount} · {siblingCount} sibling(s)'**
  String turnGraphInspectorPeerSummary(int deltaCount, int siblingCount);

  /// No description provided for @turnGraphResetConfirmTitle.
  ///
  /// In en, this message translates to:
  /// **'Reset mainline to this turn?'**
  String get turnGraphResetConfirmTitle;

  /// No description provided for @turnGraphResetConfirmBody.
  ///
  /// In en, this message translates to:
  /// **'Subsequent mainline messages and derived side branches will be marked detached (soft tombstone). You can restore them with Undo reset.'**
  String get turnGraphResetConfirmBody;

  /// No description provided for @turnGraphResetConfirmAction.
  ///
  /// In en, this message translates to:
  /// **'Reset mainline'**
  String get turnGraphResetConfirmAction;

  /// No description provided for @turnGraphEmptyTitle.
  ///
  /// In en, this message translates to:
  /// **'No turns yet'**
  String get turnGraphEmptyTitle;

  /// No description provided for @turnGraphEmptySubtitle.
  ///
  /// In en, this message translates to:
  /// **'Send a prompt or broadcast across agents to build the Turn Graph.'**
  String get turnGraphEmptySubtitle;

  /// No description provided for @turnGraphNoMatchesTitle.
  ///
  /// In en, this message translates to:
  /// **'No matching nodes'**
  String get turnGraphNoMatchesTitle;

  /// No description provided for @turnGraphNoMatchesSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Adjust your filter or search query to view branches.'**
  String get turnGraphNoMatchesSubtitle;

  /// No description provided for @turnGraphEarlierTurnLabel.
  ///
  /// In en, this message translates to:
  /// **'Earlier turn'**
  String get turnGraphEarlierTurnLabel;

  /// No description provided for @turnGraphLoadEarlierAction.
  ///
  /// In en, this message translates to:
  /// **'Load earlier history'**
  String get turnGraphLoadEarlierAction;

  /// No description provided for @turnGraphFollowResume.
  ///
  /// In en, this message translates to:
  /// **'Follow'**
  String get turnGraphFollowResume;

  /// No description provided for @turnGraphCrossPageMarker.
  ///
  /// In en, this message translates to:
  /// **'↑ earlier'**
  String get turnGraphCrossPageMarker;

  /// No description provided for @turnGraphBranchTurnsCount.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 turn} other{{count} turns}}'**
  String turnGraphBranchTurnsCount(int count);

  /// No description provided for @branchToolBadge.
  ///
  /// In en, this message translates to:
  /// **'BRANCH'**
  String get branchToolBadge;

  /// No description provided for @branchToolFanoutTitle.
  ///
  /// In en, this message translates to:
  /// **'Parallel branch fan-out'**
  String get branchToolFanoutTitle;

  /// No description provided for @branchToolReturnTitle.
  ///
  /// In en, this message translates to:
  /// **'Returned branch to mainline'**
  String get branchToolReturnTitle;

  /// No description provided for @branchToolPeekTitle.
  ///
  /// In en, this message translates to:
  /// **'Inspected mainline & sibling branches'**
  String get branchToolPeekTitle;

  /// No description provided for @branchToolTargetsLabel.
  ///
  /// In en, this message translates to:
  /// **'Targets'**
  String get branchToolTargetsLabel;

  /// No description provided for @branchToolReturnPolicyLabel.
  ///
  /// In en, this message translates to:
  /// **'Return mode'**
  String get branchToolReturnPolicyLabel;

  /// No description provided for @branchToolBranchIdLabel.
  ///
  /// In en, this message translates to:
  /// **'Branch'**
  String get branchToolBranchIdLabel;

  /// No description provided for @branchToolSummaryLabel.
  ///
  /// In en, this message translates to:
  /// **'Summary'**
  String get branchToolSummaryLabel;

  /// No description provided for @branchToolPromptLabel.
  ///
  /// In en, this message translates to:
  /// **'Prompt'**
  String get branchToolPromptLabel;

  /// No description provided for @branchToolOpenGraphAction.
  ///
  /// In en, this message translates to:
  /// **'Open in Turn Graph'**
  String get branchToolOpenGraphAction;

  /// No description provided for @branchStripSideBranch.
  ///
  /// In en, this message translates to:
  /// **'Side branch'**
  String get branchStripSideBranch;

  /// No description provided for @branchStripCollapseTooltip.
  ///
  /// In en, this message translates to:
  /// **'Collapse branch card'**
  String get branchStripCollapseTooltip;

  /// No description provided for @branchStripSelectForLandTooltip.
  ///
  /// In en, this message translates to:
  /// **'Select branch to land'**
  String get branchStripSelectForLandTooltip;

  /// No description provided for @turnGraphForkTargetLabel.
  ///
  /// In en, this message translates to:
  /// **'Target agent'**
  String get turnGraphForkTargetLabel;

  /// No description provided for @turnGraphForkPromptHint.
  ///
  /// In en, this message translates to:
  /// **'Optional initial prompt for this branch…'**
  String get turnGraphForkPromptHint;

  /// No description provided for @turnGraphForkSubmit.
  ///
  /// In en, this message translates to:
  /// **'Fork branch'**
  String get turnGraphForkSubmit;

  /// No description provided for @turnGraphBatchLand.
  ///
  /// In en, this message translates to:
  /// **'Land onto main'**
  String get turnGraphBatchLand;

  /// No description provided for @turnGraphBatchPrune.
  ///
  /// In en, this message translates to:
  /// **'Prune'**
  String get turnGraphBatchPrune;

  /// No description provided for @turnGraphNoticeBroadcastLaunched.
  ///
  /// In en, this message translates to:
  /// **'Broadcast launched across {count} branch(es).'**
  String turnGraphNoticeBroadcastLaunched(int count);

  /// No description provided for @turnGraphNoticeLandedBatch.
  ///
  /// In en, this message translates to:
  /// **'Landed {count} branches onto mainline.'**
  String turnGraphNoticeLandedBatch(int count);

  /// No description provided for @turnGraphNoticeLandedSingle.
  ///
  /// In en, this message translates to:
  /// **'Landed branch onto mainline.'**
  String get turnGraphNoticeLandedSingle;

  /// No description provided for @turnGraphNoticeSwitchedAdopted.
  ///
  /// In en, this message translates to:
  /// **'Replaced adopted reply on mainline.'**
  String get turnGraphNoticeSwitchedAdopted;

  /// No description provided for @turnGraphNoticeUpdatedMainline.
  ///
  /// In en, this message translates to:
  /// **'Updated landed reply on mainline.'**
  String get turnGraphNoticeUpdatedMainline;

  /// No description provided for @turnGraphNoticeResetMainline.
  ///
  /// In en, this message translates to:
  /// **'Reset mainline to epoch {epoch}.'**
  String turnGraphNoticeResetMainline(int epoch);

  /// No description provided for @turnGraphNoticeUndidReset.
  ///
  /// In en, this message translates to:
  /// **'Restored previous mainline epoch.'**
  String get turnGraphNoticeUndidReset;

  /// No description provided for @turnGraphNoticePruned.
  ///
  /// In en, this message translates to:
  /// **'Pruned side branch.'**
  String get turnGraphNoticePruned;

  /// No description provided for @turnGraphNoticeRestored.
  ///
  /// In en, this message translates to:
  /// **'Restored side branch.'**
  String get turnGraphNoticeRestored;

  /// No description provided for @turnGraphNoticeUpdatedMeta.
  ///
  /// In en, this message translates to:
  /// **'Updated branch metadata.'**
  String get turnGraphNoticeUpdatedMeta;

  /// No description provided for @turnGraphNoticeForked.
  ///
  /// In en, this message translates to:
  /// **'Forked branch with {agent}.'**
  String turnGraphNoticeForked(String agent);

  /// No description provided for @turnGraphNoticeNoSession.
  ///
  /// In en, this message translates to:
  /// **'Open a session to inspect its Turn Graph.'**
  String get turnGraphNoticeNoSession;

  /// No description provided for @turnGraphExpandInspectorTooltip.
  ///
  /// In en, this message translates to:
  /// **'Expand inspector'**
  String get turnGraphExpandInspectorTooltip;

  /// No description provided for @turnGraphCollapseInspectorTooltip.
  ///
  /// In en, this message translates to:
  /// **'Compact inspector'**
  String get turnGraphCollapseInspectorTooltip;

  /// No description provided for @turnGraphNodeLandedPrefix.
  ///
  /// In en, this message translates to:
  /// **'Landed · {agent}'**
  String turnGraphNodeLandedPrefix(String agent);

  /// No description provided for @branchModeDirect.
  ///
  /// In en, this message translates to:
  /// **'Merge to mainline'**
  String get branchModeDirect;

  /// No description provided for @branchModeDirectDesc.
  ///
  /// In en, this message translates to:
  /// **'One reply each, auto-merged into mainline'**
  String get branchModeDirectDesc;

  /// No description provided for @branchModeSideBranches.
  ///
  /// In en, this message translates to:
  /// **'Open side branches'**
  String get branchModeSideBranches;

  /// No description provided for @branchModeSideBranchesDesc.
  ///
  /// In en, this message translates to:
  /// **'Isolated multi-turn threads; merge manually or let agents return'**
  String get branchModeSideBranchesDesc;

  /// No description provided for @broadcastAddSlot.
  ///
  /// In en, this message translates to:
  /// **'Add model slot'**
  String get broadcastAddSlot;

  /// No description provided for @broadcastSlotCountHint.
  ///
  /// In en, this message translates to:
  /// **'Select 1–10 model slots'**
  String get broadcastSlotCountHint;

  /// No description provided for @broadcastHighConcurrencyWarning.
  ///
  /// In en, this message translates to:
  /// **'Running {count} models concurrently may increase local CPU and API quota usage.'**
  String broadcastHighConcurrencyWarning(int count);

  /// No description provided for @broadcastSlotDefaultModel.
  ///
  /// In en, this message translates to:
  /// **'Default model'**
  String get broadcastSlotDefaultModel;

  /// No description provided for @broadcastSlotDefaultEffort.
  ///
  /// In en, this message translates to:
  /// **'Default effort'**
  String get broadcastSlotDefaultEffort;

  /// No description provided for @broadcastSlotRemoveTooltip.
  ///
  /// In en, this message translates to:
  /// **'Remove model slot'**
  String get broadcastSlotRemoveTooltip;

  /// No description provided for @broadcastNoAvailableProviders.
  ///
  /// In en, this message translates to:
  /// **'No installed providers available'**
  String get broadcastNoAvailableProviders;

  /// No description provided for @composerForkFromTurn.
  ///
  /// In en, this message translates to:
  /// **'Forking from Turn {turn}'**
  String composerForkFromTurn(int turn);

  /// No description provided for @composerForkCreateIdle.
  ///
  /// In en, this message translates to:
  /// **'Create idle branch'**
  String get composerForkCreateIdle;

  /// No description provided for @composerForkExitTooltip.
  ///
  /// In en, this message translates to:
  /// **'Cancel fork'**
  String get composerForkExitTooltip;

  /// No description provided for @composerForkSubmitCount.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{Fork 1 branch} other{Fork {count} branches}}'**
  String composerForkSubmitCount(int count);

  /// No description provided for @branchBypassConsentTitle.
  ///
  /// In en, this message translates to:
  /// **'Parallel Branch Permissions'**
  String get branchBypassConsentTitle;

  /// No description provided for @branchBypassConsentBody.
  ///
  /// In en, this message translates to:
  /// **'Parallel side branches run non-interactively without blocking permission prompts:\n• Read-only branches automatically block file writes and mutating shell commands at the host boundary.\n• Write-enabled branches run strictly inside isolated Git worktrees so your main workspace stays untouched.'**
  String get branchBypassConsentBody;

  /// No description provided for @branchBypassConsentDontShowAgain.
  ///
  /// In en, this message translates to:
  /// **'Don\'t show again'**
  String get branchBypassConsentDontShowAgain;

  /// No description provided for @branchBypassConsentConfirm.
  ///
  /// In en, this message translates to:
  /// **'Continue'**
  String get branchBypassConsentConfirm;

  /// No description provided for @branchBypassConsentCancel.
  ///
  /// In en, this message translates to:
  /// **'Cancel'**
  String get branchBypassConsentCancel;

  /// No description provided for @branchMergedGroupTitle.
  ///
  /// In en, this message translates to:
  /// **'Merged · {names}'**
  String branchMergedGroupTitle(String names);

  /// No description provided for @branchMergedViewSideBySide.
  ///
  /// In en, this message translates to:
  /// **'Side by side'**
  String get branchMergedViewSideBySide;

  /// No description provided for @branchMergedViewStacked.
  ///
  /// In en, this message translates to:
  /// **'Stacked'**
  String get branchMergedViewStacked;

  /// No description provided for @branchMergedInspectSource.
  ///
  /// In en, this message translates to:
  /// **'View original branch'**
  String get branchMergedInspectSource;

  /// No description provided for @branchArchivedReadOnlyBadge.
  ///
  /// In en, this message translates to:
  /// **'Merged to mainline · Read-only'**
  String get branchArchivedReadOnlyBadge;

  /// No description provided for @branchActionReopen.
  ///
  /// In en, this message translates to:
  /// **'Reopen branch'**
  String get branchActionReopen;

  /// No description provided for @branchLandSummarizing.
  ///
  /// In en, this message translates to:
  /// **'Summarizing…'**
  String get branchLandSummarizing;

  /// No description provided for @turnGraphSkippedTurnsPill.
  ///
  /// In en, this message translates to:
  /// **'{count, plural, =1{1 turn hidden} other{{count} turns hidden}}'**
  String turnGraphSkippedTurnsPill(int count);

  /// No description provided for @branchToolPeekTargetLabel.
  ///
  /// In en, this message translates to:
  /// **'Peeked peer · {target}'**
  String branchToolPeekTargetLabel(String target);

  /// No description provided for @branchToolPeekSessionLabel.
  ///
  /// In en, this message translates to:
  /// **'Target session'**
  String get branchToolPeekSessionLabel;

  /// No description provided for @turnGraphResetUserConfirmBody.
  ///
  /// In en, this message translates to:
  /// **'This prompt and all subsequent mainline turns and derived branches will be detached (soft tombstone), and the prompt text will be restored into the composer for editing. You can restore everything with Undo reset.'**
  String get turnGraphResetUserConfirmBody;

  /// No description provided for @settingsTelemetryStatusBarTitle.
  ///
  /// In en, this message translates to:
  /// **'Bottom telemetry status bar'**
  String get settingsTelemetryStatusBarTitle;

  /// No description provided for @settingsTelemetryStatusBarSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Show workspace, context budget, cache hit rate, live TPS, and Compact controls along the bottom edge.'**
  String get settingsTelemetryStatusBarSubtitle;

  /// No description provided for @settingsShowChainOfThoughtTitle.
  ///
  /// In en, this message translates to:
  /// **'Show chain of thought'**
  String get settingsShowChainOfThoughtTitle;

  /// No description provided for @settingsShowChainOfThoughtSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Display model reasoning blocks in transcripts and side branches. Underlying traces stay stored when hidden.'**
  String get settingsShowChainOfThoughtSubtitle;

  /// No description provided for @toggleChainOfThoughtHideTooltip.
  ///
  /// In en, this message translates to:
  /// **'Hide chain of thought'**
  String get toggleChainOfThoughtHideTooltip;

  /// No description provided for @toggleChainOfThoughtShowTooltip.
  ///
  /// In en, this message translates to:
  /// **'Show chain of thought'**
  String get toggleChainOfThoughtShowTooltip;

  /// No description provided for @cmdToggleChainOfThought.
  ///
  /// In en, this message translates to:
  /// **'Toggle Chain of Thought'**
  String get cmdToggleChainOfThought;

  /// No description provided for @statusBarNoWorkspace.
  ///
  /// In en, this message translates to:
  /// **'No workspace'**
  String get statusBarNoWorkspace;

  /// No description provided for @statusBarSelectWorkspace.
  ///
  /// In en, this message translates to:
  /// **'Select workspace'**
  String get statusBarSelectWorkspace;

  /// No description provided for @statusBarCompacting.
  ///
  /// In en, this message translates to:
  /// **'Compacting…'**
  String get statusBarCompacting;

  /// No description provided for @statusBarCompactAction.
  ///
  /// In en, this message translates to:
  /// **'Compact'**
  String get statusBarCompactAction;

  /// No description provided for @statusBarCompactTooltipRunning.
  ///
  /// In en, this message translates to:
  /// **'Compaction in progress…'**
  String get statusBarCompactTooltipRunning;

  /// No description provided for @statusBarCompactTooltipReady.
  ///
  /// In en, this message translates to:
  /// **'Compact conversation context now'**
  String get statusBarCompactTooltipReady;

  /// No description provided for @statusBarCompactTooltipBusy.
  ///
  /// In en, this message translates to:
  /// **'Wait for active turn to finish before compacting'**
  String get statusBarCompactTooltipBusy;

  /// No description provided for @statusBarCacheLabel.
  ///
  /// In en, this message translates to:
  /// **'Cache {value}'**
  String statusBarCacheLabel(String value);

  /// No description provided for @compactionStatusRunning.
  ///
  /// In en, this message translates to:
  /// **'Compacting context…'**
  String get compactionStatusRunning;

  /// No description provided for @compactionStatusCompleted.
  ///
  /// In en, this message translates to:
  /// **'Context compacted'**
  String get compactionStatusCompleted;

  /// No description provided for @compactionStatusFailed.
  ///
  /// In en, this message translates to:
  /// **'Compaction failed'**
  String get compactionStatusFailed;

  /// No description provided for @compactionStatusCancelled.
  ///
  /// In en, this message translates to:
  /// **'Compaction cancelled'**
  String get compactionStatusCancelled;

  /// No description provided for @compactionTriggerAuto.
  ///
  /// In en, this message translates to:
  /// **'Auto'**
  String get compactionTriggerAuto;

  /// No description provided for @compactionTriggerManual.
  ///
  /// In en, this message translates to:
  /// **'Manual'**
  String get compactionTriggerManual;

  /// No description provided for @compactionTriggerIdle.
  ///
  /// In en, this message translates to:
  /// **'Idle'**
  String get compactionTriggerIdle;

  /// No description provided for @compactionShowSummary.
  ///
  /// In en, this message translates to:
  /// **'Summary'**
  String get compactionShowSummary;

  /// No description provided for @compactionHideSummary.
  ///
  /// In en, this message translates to:
  /// **'Hide summary'**
  String get compactionHideSummary;

  /// No description provided for @usageAutoCompactTitle.
  ///
  /// In en, this message translates to:
  /// **'Auto-compact limit'**
  String get usageAutoCompactTitle;

  /// No description provided for @usageAutoCompactSubtitleModel.
  ///
  /// In en, this message translates to:
  /// **'Saved per model ({model}). Automatically summarizes older turns once reached.'**
  String usageAutoCompactSubtitleModel(String model);

  /// No description provided for @usageAutoCompactPresetCustom.
  ///
  /// In en, this message translates to:
  /// **'Custom'**
  String get usageAutoCompactPresetCustom;

  /// No description provided for @usageAutoCompactPresetCustomActive.
  ///
  /// In en, this message translates to:
  /// **'Custom · {value}'**
  String usageAutoCompactPresetCustomActive(String value);

  /// No description provided for @statusBarCompactedPendingRefresh.
  ///
  /// In en, this message translates to:
  /// **'Compacted · refreshes on next turn'**
  String get statusBarCompactedPendingRefresh;

  /// No description provided for @usageAutoCompactCustomHint.
  ///
  /// In en, this message translates to:
  /// **'e.g. 180k, 0.5m, or 35%'**
  String get usageAutoCompactCustomHint;

  /// No description provided for @usageAutoCompactCustomApply.
  ///
  /// In en, this message translates to:
  /// **'Apply'**
  String get usageAutoCompactCustomApply;

  /// No description provided for @usageAutoCompactCustomInvalid.
  ///
  /// In en, this message translates to:
  /// **'Enter tokens (≥ 4k, e.g. 180k) or percentage (5%–99%)'**
  String get usageAutoCompactCustomInvalid;

  /// No description provided for @usageAutoCompactNativeBadge.
  ///
  /// In en, this message translates to:
  /// **'Native support'**
  String get usageAutoCompactNativeBadge;

  /// No description provided for @usageAutoCompactNativeTooltip.
  ///
  /// In en, this message translates to:
  /// **'{provider} honors this threshold via {envVar} on fresh connections; post-turn auto-compaction applies immediately.'**
  String usageAutoCompactNativeTooltip(String provider, String envVar);

  /// No description provided for @statusBarTooltipBudget.
  ///
  /// In en, this message translates to:
  /// **'Auto-compact budget: {used} / {limit} ({pct}%)'**
  String statusBarTooltipBudget(String used, String limit, String pct);

  /// No description provided for @statusBarTooltipBudgetPending.
  ///
  /// In en, this message translates to:
  /// **'Auto-compact budget: {limit}'**
  String statusBarTooltipBudgetPending(String limit);

  /// No description provided for @statusBarTooltipCapacity.
  ///
  /// In en, this message translates to:
  /// **'Model capacity: {used} / {capacity} ({pct}%)'**
  String statusBarTooltipCapacity(String used, String capacity, String pct);

  /// No description provided for @statusBarTooltipCapacityPending.
  ///
  /// In en, this message translates to:
  /// **'Model capacity: {capacity}'**
  String statusBarTooltipCapacityPending(String capacity);

  /// No description provided for @statusBarTooltipAwaitingUsage.
  ///
  /// In en, this message translates to:
  /// **'Context window: awaiting usage report'**
  String get statusBarTooltipAwaitingUsage;

  /// No description provided for @statusBarTooltipCost.
  ///
  /// In en, this message translates to:
  /// **'Session cost: {currency} {amount}'**
  String statusBarTooltipCost(String currency, String amount);

  /// No description provided for @statusBarTooltipOpenUsage.
  ///
  /// In en, this message translates to:
  /// **'Click to open Usage panel'**
  String get statusBarTooltipOpenUsage;

  /// No description provided for @statusBarTooltipCacheLastTurn.
  ///
  /// In en, this message translates to:
  /// **'Last turn cache hit: {pct}%'**
  String statusBarTooltipCacheLastTurn(String pct);

  /// No description provided for @statusBarTooltipCacheSession.
  ///
  /// In en, this message translates to:
  /// **'Session cache hit: {pct}% ({cached} / {prompt})'**
  String statusBarTooltipCacheSession(String pct, String cached, String prompt);

  /// No description provided for @statusBarTooltipCacheUnavailable.
  ///
  /// In en, this message translates to:
  /// **'Prompt cache hit rate: not reported by provider yet'**
  String get statusBarTooltipCacheUnavailable;

  /// No description provided for @statusBarTooltipTpsLive.
  ///
  /// In en, this message translates to:
  /// **'Live streaming estimate (excluding tool-call pauses)'**
  String get statusBarTooltipTpsLive;

  /// No description provided for @statusBarTooltipTpsSettled.
  ///
  /// In en, this message translates to:
  /// **'Last turn decode throughput (excluding TTFT & tool waits)'**
  String get statusBarTooltipTpsSettled;

  /// No description provided for @statusBarTooltipTpsAwaiting.
  ///
  /// In en, this message translates to:
  /// **'Output throughput: awaiting generation turn'**
  String get statusBarTooltipTpsAwaiting;

  /// No description provided for @statusBarTooltipTtft.
  ///
  /// In en, this message translates to:
  /// **'TTFT: {duration}'**
  String statusBarTooltipTtft(String duration);

  /// No description provided for @statusBarTooltipGenTime.
  ///
  /// In en, this message translates to:
  /// **'Generation time: {duration}'**
  String statusBarTooltipGenTime(String duration);

  /// No description provided for @compactPopoverTitle.
  ///
  /// In en, this message translates to:
  /// **'Compact conversation context?'**
  String get compactPopoverTitle;

  /// No description provided for @compactPopoverSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Summarizes earlier turns to free context window. Optional focus instructions guide what to preserve.'**
  String get compactPopoverSubtitle;

  /// No description provided for @compactPopoverInstructionsHint.
  ///
  /// In en, this message translates to:
  /// **'Optional focus (e.g. keep API contracts and open TODOs)'**
  String get compactPopoverInstructionsHint;

  /// No description provided for @compactPopoverConfirm.
  ///
  /// In en, this message translates to:
  /// **'Compact now'**
  String get compactPopoverConfirm;

  /// No description provided for @usageContextBudgetLabel.
  ///
  /// In en, this message translates to:
  /// **'Context budget'**
  String get usageContextBudgetLabel;

  /// No description provided for @usageContextWindowLabel.
  ///
  /// In en, this message translates to:
  /// **'Context window'**
  String get usageContextWindowLabel;

  /// No description provided for @usageAwaitingPrompt.
  ///
  /// In en, this message translates to:
  /// **'{model} · awaiting prompt'**
  String usageAwaitingPrompt(String model);

  /// No description provided for @usageNoTokensYet.
  ///
  /// In en, this message translates to:
  /// **'No tokens recorded yet'**
  String get usageNoTokensYet;

  /// No description provided for @usageMetricCacheHit.
  ///
  /// In en, this message translates to:
  /// **'Cache hit'**
  String get usageMetricCacheHit;

  /// No description provided for @usageMetricLiveTps.
  ///
  /// In en, this message translates to:
  /// **'Live TPS'**
  String get usageMetricLiveTps;

  /// No description provided for @usageMetricTps.
  ///
  /// In en, this message translates to:
  /// **'TPS'**
  String get usageMetricTps;

  /// No description provided for @usageMetricTtft.
  ///
  /// In en, this message translates to:
  /// **'TTFT'**
  String get usageMetricTtft;

  /// No description provided for @usageAutoCompactRemoteHint.
  ///
  /// In en, this message translates to:
  /// **'Managed by remote node'**
  String get usageAutoCompactRemoteHint;

  /// No description provided for @usageAutoCompactManageAction.
  ///
  /// In en, this message translates to:
  /// **'Manage in Settings'**
  String get usageAutoCompactManageAction;

  /// No description provided for @usageAutoCompactModeNative.
  ///
  /// In en, this message translates to:
  /// **'Provider native'**
  String get usageAutoCompactModeNative;

  /// No description provided for @usageAutoCompactModeCustom.
  ///
  /// In en, this message translates to:
  /// **'Custom budget'**
  String get usageAutoCompactModeCustom;

  /// No description provided for @usageAutoCompactSettingsHeading.
  ///
  /// In en, this message translates to:
  /// **'AUTO-COMPACT BUDGETS'**
  String get usageAutoCompactSettingsHeading;

  /// No description provided for @usageAutoCompactSettingsSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Configure per-model context ceilings. Switching back to Provider native preserves your saved custom threshold; native env overrides apply on the next fresh connection while post-turn compaction enforces immediately.'**
  String get usageAutoCompactSettingsSubtitle;

  /// No description provided for @usageAutoCompactSettingsEmpty.
  ///
  /// In en, this message translates to:
  /// **'No per-model budgets configured yet. All models use provider native defaults.'**
  String get usageAutoCompactSettingsEmpty;

  /// No description provided for @usageAutoCompactSettingsAddModel.
  ///
  /// In en, this message translates to:
  /// **'Add model budget'**
  String get usageAutoCompactSettingsAddModel;

  /// No description provided for @usageAutoCompactSettingsRemove.
  ///
  /// In en, this message translates to:
  /// **'Remove'**
  String get usageAutoCompactSettingsRemove;

  /// No description provided for @settingsTabHooks.
  ///
  /// In en, this message translates to:
  /// **'Hooks'**
  String get settingsTabHooks;

  /// No description provided for @settingsSubtitleHooks.
  ///
  /// In en, this message translates to:
  /// **'Built-in and custom lifecycle hooks, workspace trust, and redacted execution diagnostics.'**
  String get settingsSubtitleHooks;

  /// No description provided for @hooksSectionBuiltinEyebrow.
  ///
  /// In en, this message translates to:
  /// **'BUILT-IN PLUGINS'**
  String get hooksSectionBuiltinEyebrow;

  /// No description provided for @hooksSectionBuiltinTitle.
  ///
  /// In en, this message translates to:
  /// **'Host-native lifecycle plugins'**
  String get hooksSectionBuiltinTitle;

  /// No description provided for @hooksSectionBuiltinDescription.
  ///
  /// In en, this message translates to:
  /// **'In-process plugins with direct read access to local session history and zero subprocess overhead.'**
  String get hooksSectionBuiltinDescription;

  /// No description provided for @hooksBuiltinDigestTitle.
  ///
  /// In en, this message translates to:
  /// **'Recent session digest'**
  String get hooksBuiltinDigestTitle;

  /// No description provided for @hooksBuiltinDigestSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Inject a bounded (8 KB) mainline summary from recent same-workspace sessions on SessionStart.'**
  String get hooksBuiltinDigestSubtitle;

  /// No description provided for @hooksSectionCustomEyebrow.
  ///
  /// In en, this message translates to:
  /// **'DECLARATIVE CONFIG'**
  String get hooksSectionCustomEyebrow;

  /// No description provided for @hooksSectionCustomTitle.
  ///
  /// In en, this message translates to:
  /// **'User hooks (hooks.json)'**
  String get hooksSectionCustomTitle;

  /// No description provided for @hooksSectionCustomDescription.
  ///
  /// In en, this message translates to:
  /// **'Run local commands or signed HTTP webhooks at session, prompt, permission, and tool boundaries.'**
  String get hooksSectionCustomDescription;

  /// No description provided for @hooksEmptyUserRules.
  ///
  /// In en, this message translates to:
  /// **'No custom hooks configured yet. Click Add Hook or open hooks.json to create one.'**
  String get hooksEmptyUserRules;

  /// No description provided for @hooksActionAdd.
  ///
  /// In en, this message translates to:
  /// **'Add hook'**
  String get hooksActionAdd;

  /// No description provided for @hooksActionReload.
  ///
  /// In en, this message translates to:
  /// **'Reload'**
  String get hooksActionReload;

  /// No description provided for @hooksActionOpenFile.
  ///
  /// In en, this message translates to:
  /// **'Open hooks.json'**
  String get hooksActionOpenFile;

  /// No description provided for @hooksActionTest.
  ///
  /// In en, this message translates to:
  /// **'Test'**
  String get hooksActionTest;

  /// No description provided for @hooksActionEdit.
  ///
  /// In en, this message translates to:
  /// **'Edit hook'**
  String get hooksActionEdit;

  /// No description provided for @hooksActionDelete.
  ///
  /// In en, this message translates to:
  /// **'Delete hook'**
  String get hooksActionDelete;

  /// No description provided for @hooksActionClearLogs.
  ///
  /// In en, this message translates to:
  /// **'Clear'**
  String get hooksActionClearLogs;

  /// No description provided for @hooksWorkspaceEyebrow.
  ///
  /// In en, this message translates to:
  /// **'WORKSPACE HOOKS'**
  String get hooksWorkspaceEyebrow;

  /// No description provided for @hooksWorkspaceTrustedTitle.
  ///
  /// In en, this message translates to:
  /// **'Workspace .polyglot/hooks.json (Trusted)'**
  String get hooksWorkspaceTrustedTitle;

  /// No description provided for @hooksWorkspaceUntrustedTitle.
  ///
  /// In en, this message translates to:
  /// **'Workspace .polyglot/hooks.json (Approval Required)'**
  String get hooksWorkspaceUntrustedTitle;

  /// No description provided for @hooksWorkspaceUntrustedWarning.
  ///
  /// In en, this message translates to:
  /// **'All repository hooks (local commands and HTTP webhooks) in this workspace are blocked until you review and trust this exact hooks.json revision.'**
  String get hooksWorkspaceUntrustedWarning;

  /// No description provided for @hooksWorkspaceTrustAction.
  ///
  /// In en, this message translates to:
  /// **'Trust workspace hooks'**
  String get hooksWorkspaceTrustAction;

  /// No description provided for @hooksWorkspaceRevokeAction.
  ///
  /// In en, this message translates to:
  /// **'Revoke trust'**
  String get hooksWorkspaceRevokeAction;

  /// No description provided for @hooksBadgeUntrusted.
  ///
  /// In en, this message translates to:
  /// **'untrusted'**
  String get hooksBadgeUntrusted;

  /// No description provided for @hooksSectionDiagnosticsEyebrow.
  ///
  /// In en, this message translates to:
  /// **'DIAGNOSTICS'**
  String get hooksSectionDiagnosticsEyebrow;

  /// No description provided for @hooksSectionDiagnosticsTitle.
  ///
  /// In en, this message translates to:
  /// **'Recent hook executions'**
  String get hooksSectionDiagnosticsTitle;

  /// No description provided for @hooksSectionDiagnosticsDescription.
  ///
  /// In en, this message translates to:
  /// **'Redacted execution traces (also mirrored to the Log tab under [APP:hook]).'**
  String get hooksSectionDiagnosticsDescription;

  /// No description provided for @hooksDiagnosticsEmpty.
  ///
  /// In en, this message translates to:
  /// **'No hook executions recorded in this session yet.'**
  String get hooksDiagnosticsEmpty;

  /// No description provided for @hooksRuleSaved.
  ///
  /// In en, this message translates to:
  /// **'Saved hook \"{name}\".'**
  String hooksRuleSaved(String name);

  /// No description provided for @hooksReloadedNotice.
  ///
  /// In en, this message translates to:
  /// **'Reloaded hooks.json configuration.'**
  String get hooksReloadedNotice;

  /// No description provided for @hooksEditorCreateTitle.
  ///
  /// In en, this message translates to:
  /// **'Add lifecycle hook'**
  String get hooksEditorCreateTitle;

  /// No description provided for @hooksEditorEditTitle.
  ///
  /// In en, this message translates to:
  /// **'Edit lifecycle hook'**
  String get hooksEditorEditTitle;

  /// No description provided for @hooksEditorTypeHttp.
  ///
  /// In en, this message translates to:
  /// **'HTTP Webhook'**
  String get hooksEditorTypeHttp;

  /// No description provided for @hooksEditorTypeCommand.
  ///
  /// In en, this message translates to:
  /// **'Local Command'**
  String get hooksEditorTypeCommand;

  /// No description provided for @hooksEditorIdLabel.
  ///
  /// In en, this message translates to:
  /// **'Hook ID'**
  String get hooksEditorIdLabel;

  /// No description provided for @hooksEditorNameLabel.
  ///
  /// In en, this message translates to:
  /// **'Display name'**
  String get hooksEditorNameLabel;

  /// No description provided for @hooksEditorNameHint.
  ///
  /// In en, this message translates to:
  /// **'Display name'**
  String get hooksEditorNameHint;

  /// No description provided for @hooksEditorEventsLabel.
  ///
  /// In en, this message translates to:
  /// **'Trigger events'**
  String get hooksEditorEventsLabel;

  /// No description provided for @hooksEditorUrlLabel.
  ///
  /// In en, this message translates to:
  /// **'Webhook URL'**
  String get hooksEditorUrlLabel;

  /// No description provided for @hooksEditorSecretEnvLabel.
  ///
  /// In en, this message translates to:
  /// **'HMAC secret env var (optional)'**
  String get hooksEditorSecretEnvLabel;

  /// No description provided for @hooksEditorCommandLabel.
  ///
  /// In en, this message translates to:
  /// **'Command executable'**
  String get hooksEditorCommandLabel;

  /// No description provided for @hooksEditorArgsLabel.
  ///
  /// In en, this message translates to:
  /// **'Arguments (space-separated)'**
  String get hooksEditorArgsLabel;

  /// No description provided for @hooksEditorTimeoutLabel.
  ///
  /// In en, this message translates to:
  /// **'Timeout (ms, 50–30000)'**
  String get hooksEditorTimeoutLabel;

  /// No description provided for @hooksEditorFailurePolicyLabel.
  ///
  /// In en, this message translates to:
  /// **'Failure policy'**
  String get hooksEditorFailurePolicyLabel;

  /// No description provided for @hooksEditorAgentFilterLabel.
  ///
  /// In en, this message translates to:
  /// **'Agent filter (optional)'**
  String get hooksEditorAgentFilterLabel;

  /// No description provided for @hooksEditorAgentFilterHint.
  ///
  /// In en, this message translates to:
  /// **'e.g. agy, codex'**
  String get hooksEditorAgentFilterHint;

  /// No description provided for @hooksEditorWorkspaceGlobsLabel.
  ///
  /// In en, this message translates to:
  /// **'Workspace globs (optional)'**
  String get hooksEditorWorkspaceGlobsLabel;

  /// No description provided for @hooksEditorWorkspaceGlobsHint.
  ///
  /// In en, this message translates to:
  /// **'e.g. **/polyglot*'**
  String get hooksEditorWorkspaceGlobsHint;

  /// No description provided for @hooksEditorSaveAction.
  ///
  /// In en, this message translates to:
  /// **'Save hook'**
  String get hooksEditorSaveAction;

  /// No description provided for @childCompletionStatusCompleted.
  ///
  /// In en, this message translates to:
  /// **'Child completed'**
  String get childCompletionStatusCompleted;

  /// No description provided for @childCompletionStatusFailed.
  ///
  /// In en, this message translates to:
  /// **'Child failed'**
  String get childCompletionStatusFailed;

  /// No description provided for @childCompletionStatusCancelled.
  ///
  /// In en, this message translates to:
  /// **'Child cancelled'**
  String get childCompletionStatusCancelled;

  /// No description provided for @childCompletionShowSummary.
  ///
  /// In en, this message translates to:
  /// **'Summary'**
  String get childCompletionShowSummary;

  /// No description provided for @childCompletionHideSummary.
  ///
  /// In en, this message translates to:
  /// **'Hide summary'**
  String get childCompletionHideSummary;

  /// No description provided for @childCompletionShowError.
  ///
  /// In en, this message translates to:
  /// **'Error'**
  String get childCompletionShowError;

  /// No description provided for @childCompletionHideError.
  ///
  /// In en, this message translates to:
  /// **'Hide error'**
  String get childCompletionHideError;

  /// No description provided for @childCompletionOpenSessionTooltip.
  ///
  /// In en, this message translates to:
  /// **'Open child session'**
  String get childCompletionOpenSessionTooltip;

  /// No description provided for @promptQueueChildWakeupLabel.
  ///
  /// In en, this message translates to:
  /// **'Child update · {title}'**
  String promptQueueChildWakeupLabel(String title);

  /// No description provided for @settingsTabExternalMcp.
  ///
  /// In en, this message translates to:
  /// **'External MCP'**
  String get settingsTabExternalMcp;

  /// No description provided for @settingsSubtitleExternalMcp.
  ///
  /// In en, this message translates to:
  /// **'Local keyring-isolated external MCP connectors, OAuth 2.1 / API keys, and tool policies'**
  String get settingsSubtitleExternalMcp;
}

class _AppLocalizationsDelegate
    extends LocalizationsDelegate<AppLocalizations> {
  const _AppLocalizationsDelegate();

  @override
  Future<AppLocalizations> load(Locale locale) {
    return SynchronousFuture<AppLocalizations>(lookupAppLocalizations(locale));
  }

  @override
  bool isSupported(Locale locale) =>
      <String>['en', 'zh'].contains(locale.languageCode);

  @override
  bool shouldReload(_AppLocalizationsDelegate old) => false;
}

AppLocalizations lookupAppLocalizations(Locale locale) {
  // Lookup logic when only language code is specified.
  switch (locale.languageCode) {
    case 'en':
      return AppLocalizationsEn();
    case 'zh':
      return AppLocalizationsZh();
  }

  throw FlutterError(
    'AppLocalizations.delegate failed to load unsupported locale "$locale". This is likely '
    'an issue with the localizations generation tool. Please file an issue '
    'on GitHub with a reproducible sample app and the gen-l10n configuration '
    'that was used.',
  );
}
