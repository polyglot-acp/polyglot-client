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
  /// **'Theme: Dark (\"Deep Field\")'**
  String get cmdThemeDark;

  /// No description provided for @cmdThemeLight.
  ///
  /// In en, this message translates to:
  /// **'Theme: Light (\"Flight Manual\")'**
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
  /// **'Theme & Aerospace Accent'**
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
