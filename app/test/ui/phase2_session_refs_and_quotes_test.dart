import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot/agents/agent_profile.dart';
import 'package:polyglot/agents/agent_registry.dart';
import 'package:polyglot/agents/composer_attachment.dart';
import 'package:polyglot/infra/json_store.dart';
import 'package:polyglot/infra/log_buffer.dart';
import 'package:polyglot/infra/process_runner.dart';
import 'package:polyglot/l10n/l10n.dart';
import 'package:polyglot/services/app_settings.dart';
import 'package:polyglot/services/command_registry.dart';
import 'package:polyglot/services/workspace_service.dart';
import 'package:polyglot/session/agent_state_event.dart';
import 'package:polyglot/session/polyglot_db.dart';
import 'package:polyglot/session/session_controller.dart';
import 'package:polyglot/session/transcript_models.dart';
import 'package:polyglot/ui/design/file_icon_theme.dart';
import 'package:polyglot/ui/design/glow_layer.dart';
import 'package:polyglot/ui/design/polyglot_icons.dart';
import 'package:polyglot/ui/design/polyglot_theme.dart';
import 'package:polyglot/ui/features/composer/composer_bar.dart';
import 'package:polyglot/ui/features/composer/composer_overlays.dart';
import 'package:polyglot/ui/features/transcript/markdown_view.dart';
import 'package:polyglot/ui/features/transcript/transcript_view.dart';
import 'package:polyglot/ui/shell/app_shell.dart';
import 'package:polyglot/ui/shell/sidebar_panel.dart';

final class _NoopProcessRunner implements ProcessRunner {
  const _NoopProcessRunner();

  @override
  Future<String?> findExecutable(
    String command, {
    List<String> extraSearchPaths = const <String>[],
  }) async => null;

  @override
  Future<CommandOutput> run(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
    Duration? timeout,
  }) async => const CommandOutput(exitCode: 0, stdout: '', stderr: '');

  @override
  Future<ManagedProcess> start(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
  }) => throw UnimplementedError();
}

void main() {
  testWidgets(
    '@ mention picker in ComposerBar searches and attaches SessionReferenceOption even without a workspace folder',
    (tester) async {
      final controller = TextEditingController();
      final focusNode = FocusNode();
      addTearDown(() {
        controller.dispose();
        focusNode.dispose();
      });

      String? submittedText;
      List<ComposerAttachment> submittedAttachments = const [];

      await tester.pumpWidget(
        MaterialApp(
          theme: buildPolyglotTheme(
            brightness: Brightness.light,
            accentId: 'supernova',
          ),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: PolyglotWindowScope(
              isWindowFocused: true,
              glowEnabled: false,
              fileIconThemeId: 'catppuccin',
              accentId: 'supernova',
              child: Center(
                child: SizedBox(
                  width: 660,
                  child: ComposerBar(
                    controller: controller,
                    focusNode: focusNode,
                    heroMode: true,
                    agentId: 'agy',
                    agentName: 'Antigravity',
                    providerKind: AgentProviderKind.antigravity,
                    isAgentReady: true,
                    isBusy: false,
                    workspacePath: null,
                    recentWorkspaces: const [],
                    availableSessions: const <SessionReferenceOption>[
                      SessionReferenceOption(
                        id: 'sess-alpha',
                        title: 'Auth Token Debugging',
                        projectName: 'Managed Agents',
                        worktreeBranch: 'fix/auth-skew',
                      ),
                      SessionReferenceOption(
                        id: 'sess-beta',
                        title: 'UI Theme Polish',
                        projectName: 'Polyglot',
                      ),
                    ],
                    onSubmit: (text, atts) {
                      submittedText = text;
                      submittedAttachments = atts;
                    },
                    onStop: () {},
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Type `@auth` -> popover shows matching Session option.
      await tester.tap(find.byType(TextField));
      await tester.pump();
      await tester.enterText(find.byType(TextField), '@auth');
      await tester.pumpAndSettle();

      expect(find.text('Auth Token Debugging'), findsOneWidget);
      expect(find.text('Session'), findsOneWidget);
      expect(find.text('UI Theme Polish'), findsNothing);

      // Tap the session option -> attaches `.session` chip and clears `@auth`.
      await tester.tap(find.text('Auth Token Debugging'));
      await tester.pumpAndSettle();

      expect(controller.text, isEmpty);
      expect(find.text('Auth Token Debugging'), findsOneWidget);

      // Type follow-up comment and submit.
      await tester.enterText(
        find.byType(TextField),
        'Compare this with the previous findings.',
      );
      await tester.pump();
      await tester.tap(find.byIcon(PolyglotIcons.send));
      await tester.pumpAndSettle();

      expect(submittedText, 'Compare this with the previous findings.');
      expect(submittedAttachments.length, 1);
      expect(submittedAttachments.first.kind, ComposerAttachmentKind.session);
      expect(submittedAttachments.first.sourceSessionId, 'sess-alpha');
    },
  );

  testWidgets(
    'TranscriptView quotes assistant turns & code blocks into ComposerBar and renders clickable session/quote chips',
    (tester) async {
      final db = PolyglotDatabase.inMemory();
      final eventBus = AgentStateEventBus();
      final manager = SessionManager(
        processRunner: const _NoopProcessRunner(),
        eventBus: eventBus,
        database: db,
      );
      final composerCtrl = TextEditingController();
      final composerFocus = FocusNode();
      addTearDown(() async {
        composerCtrl.dispose();
        composerFocus.dispose();
        await manager.closeAll();
        manager.dispose();
        await eventBus.dispose();
        db.close();
      });

      final now = DateTime.now().toUtc();
      db.saveSession(
        SessionSnapshot(
          id: 'sess-quote-ui',
          agentProfileId: AgentPresets.agy().id,
          workspacePath: '',
          title: 'Review Session',
          status: SessionStatus.idle,
          activityState: AgentActivityState.done,
          entries: <TranscriptEntry>[
            UserPromptEntry(
              id: 'u-1',
              timestamp: now.subtract(const Duration(minutes: 2)),
              text: 'Check auth logic',
              attachments: const <PromptAttachmentSummary>[
                PromptAttachmentSummary(
                  kind: ComposerAttachmentKind.session,
                  displayName: 'Sibling Auth Thread',
                  sourceSessionId: 'sess-sibling-99',
                  projectName: 'Backend',
                ),
              ],
            ),
            AssistantMessageEntry(
              id: 'a-1',
              timestamp: now.subtract(const Duration(minutes: 1)),
              text:
                  'Here is the proposed verifier:\n\n```dart\nfinal skew = Duration(seconds: 30);\n```',
              isStreaming: false,
              agentId: AgentPresets.agy().id,
              modelLabel: 'Gemini 4 Neon',
            ),
          ],
          createdAt: now.subtract(const Duration(minutes: 2)),
          updatedAt: now,
        ),
      );
      manager.restoreFromDatabase();
      final sessionCtrl = manager.sessionById('sess-quote-ui')!;
      sessionCtrl.ensureEntriesLoaded();

      String? openedSessionId;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildPolyglotTheme(
            brightness: Brightness.light,
            accentId: 'supernova',
          ),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: PolyglotWindowScope(
              isWindowFocused: true,
              glowEnabled: false,
              fileIconThemeId: 'catppuccin',
              accentId: 'supernova',
              child: TranscriptView(
                controller: sessionCtrl,
                composerController: composerCtrl,
                composerFocusNode: composerFocus,
                recentWorkspaces: const [],
                onOpenLog: () {},
                onOpenDiffInReview: (_) {},
                onRetryConnect: () {},
                onOpenSession: (id) => openedSessionId = id,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 1. Sent session reference chip is clickable and opens referenced session.
      expect(find.text('Sibling Auth Thread'), findsOneWidget);
      await tester.tap(find.text('Sibling Auth Thread'));
      await tester.pump();
      expect(openedSessionId, 'sess-sibling-99');

      // 2. Clicking Quote on the fenced code block attaches a quote pill to composer.
      expect(find.text('Quote'), findsOneWidget);
      await tester.tap(find.text('Quote'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Turn 1: ```dart'), findsOneWidget);

      // 3. Clicking the turn footer Quote button attaches a second quote pill.
      await tester.tap(find.byTooltip('Quote & comment on this turn'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('Turn 1: Here is the proposed verifier'),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'SidebarPanel reveals Reference in active session button on hovered sibling session',
    (tester) async {
      late Directory tempRoot;
      late SettingsService settingsService;
      late WorkspaceService workspaceService;
      late PolyglotDatabase db;
      late AgentStateEventBus eventBus;
      late SessionManager manager;

      await tester.runAsync(() async {
        tempRoot = await Directory.systemTemp.createTemp('polyglot_ref_sb_');
        settingsService = SettingsService(
          store: JsonStore(filePath: p.join(tempRoot.path, 'settings.json')),
        );
        await settingsService.load();
        workspaceService = WorkspaceService(
          settingsService: settingsService,
          enableWorktreeWatchers: false,
        );
      });
      db = PolyglotDatabase.inMemory();
      eventBus = AgentStateEventBus();
      manager = SessionManager(
        processRunner: const _NoopProcessRunner(),
        eventBus: eventBus,
        database: db,
      );
      addTearDown(() async {
        await manager.closeAll();
        manager.dispose();
        await eventBus.dispose();
        db.close();
        workspaceService.dispose();
        settingsService.dispose();
        if (tempRoot.existsSync()) {
          await tempRoot.delete(recursive: true);
        }
      });

      final s1 = manager.createSession(
        profile: AgentPresets.agy(),
        workspacePath: '',
        initialTitle: 'Primary Active Session',
        select: true,
      );
      final s2 = manager.createSession(
        profile: AgentPresets.agy(),
        workspacePath: '',
        initialTitle: 'Sibling Research Thread',
        select: false,
      );
      expect(manager.activeSessionId, s1.state.id);

      String? referencedId;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildPolyglotTheme(
            brightness: Brightness.light,
            accentId: 'supernova',
          ),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: PolyglotWindowScope(
              isWindowFocused: true,
              glowEnabled: false,
              fileIconThemeId: 'catppuccin',
              accentId: 'supernova',
              child: SidebarPanel(
                isOpen: true,
                sessionManager: manager,
                workspaceService: workspaceService,
                onNewSession: () {},
                onSelectSession: (_) {},
                onCloseSession: (_) {},
                onReferenceSession: (id) => referencedId = id,
                onOpenSettings: () {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Hover over the non-selected sibling session row.
      final gesture = await tester.createGesture(
        kind: PointerDeviceKind.mouse,
      );
      await gesture.addPointer(location: Offset.zero);
      addTearDown(gesture.removePointer);
      await gesture.moveTo(tester.getCenter(find.text('Sibling Research Thread')));
      await tester.pumpAndSettle();

      final refButton = find.byTooltip('Reference in active session');
      expect(refButton, findsOneWidget);
      await tester.tap(refButton);
      await tester.pump();
      expect(referencedId, s2.state.id);
    },
  );

  testWidgets(
    'Deleted referenced session shows Deleted state, disables jump in TranscriptView & draft strip, and SessionManager.selectSession refuses deleted IDs',
    (tester) async {
      final db = PolyglotDatabase.inMemory();
      final eventBus = AgentStateEventBus();
      final manager = SessionManager(
        processRunner: const _NoopProcessRunner(),
        eventBus: eventBus,
        database: db,
      );
      addTearDown(() async {
        await manager.closeAll();
        manager.dispose();
        await eventBus.dispose();
        db.close();
      });

      final sessionA = manager.createSession(
        profile: AgentPresets.agy(),
        workspacePath: '',
        initialTitle: 'Session A (Deleted)',
        select: false,
      );
      final sessionB = manager.createSession(
        profile: AgentPresets.agy(),
        workspacePath: '',
        initialTitle: 'Session B (Active)',
        select: true,
      );
      final deletedId = sessionA.state.id;
      await manager.closeSession(deletedId);

      // Selecting a deleted session ID must NOT kick user out of Session B.
      expect(manager.selectSession(deletedId), isFalse);
      expect(manager.activeSessionId, sessionB.state.id);

      final composerCtrl = TextEditingController();
      final composerFocus = FocusNode();
      final inbox = ComposerAttachmentInbox();
      addTearDown(composerCtrl.dispose);
      addTearDown(composerFocus.dispose);
      addTearDown(inbox.dispose);

      // Populate Session B with a prompt referencing deleted Session A.
      final now = DateTime.utc(2026, 12, 8, 17, 28);
      db.saveSession(
        SessionSnapshot(
          id: 'sess-b-seeded',
          agentProfileId: AgentPresets.agy().id,
          workspacePath: '',
          title: 'Session B (Seeded)',
          status: SessionStatus.idle,
          entries: <TranscriptEntry>[
            UserPromptEntry(
              id: 'u-del',
              timestamp: now,
              text: 'Check what happened in Session A',
              attachments: <PromptAttachmentSummary>[
                PromptAttachmentSummary(
                  kind: ComposerAttachmentKind.session,
                  displayName: 'Session A (Deleted)',
                  sourceSessionId: deletedId,
                  projectName: 'managed-agents',
                ),
              ],
            ),
          ],
          createdAt: now,
          updatedAt: now,
        ),
      );
      manager.restoreFromDatabase();
      final seededCtrl = manager.sessionById('sess-b-seeded')!;
      seededCtrl.ensureEntriesLoaded();

      String? openedSessionId;
      final liveIds = <String>{sessionB.state.id, seededCtrl.state.id};
      await tester.pumpWidget(
        MaterialApp(
          theme: buildPolyglotTheme(
            brightness: Brightness.light,
            accentId: 'supernova',
          ),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: PolyglotWindowScope(
              isWindowFocused: true,
              glowEnabled: false,
              fileIconThemeId: 'catppuccin',
              accentId: 'supernova',
              child: TranscriptView(
                controller: seededCtrl,
                composerController: composerCtrl,
                composerFocusNode: composerFocus,
                recentWorkspaces: const [],
                showLogButton: false,
                onOpenLog: () {},
                onOpenDiffInReview: (_) {},
                onRetryConnect: () {},
                existingSessionIds: liveIds,
                attachmentInbox: inbox,
                onOpenSession: (id) => openedSessionId = id,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Historical reference chip shows Deleted indicator and ignores taps.
      expect(find.text('Session A (Deleted)'), findsOneWidget);
      expect(find.text('Deleted'), findsOneWidget);
      await tester.tap(find.text('Session A (Deleted)'));
      await tester.pump();
      expect(openedSessionId, isNull);

      // Draft attachment referencing deleted Session A also shows Deleted badge.
      inbox.enqueue(
        ComposerAttachment.session(
          id: 'draft-del-1',
          sessionId: deletedId,
          title: 'Draft Deleted Ref',
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Draft Deleted Ref'), findsOneWidget);
      expect(find.text('Deleted'), findsNWidgets(2));
    },
  );

  testWidgets(
    'AppShell Cmd/Ctrl+B toggles sidebar even after composer unfocuses via tap outside',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      late Directory tempRoot;
      late SettingsService settingsService;
      late WorkspaceService workspaceService;
      late PolyglotDatabase db;
      late AgentStateEventBus eventBus;
      late SessionManager manager;
      late AgentRegistry agentRegistry;
      late CommandRegistry commandRegistry;
      late LogBuffer logBuffer;

      await tester.runAsync(() async {
        tempRoot = await Directory.systemTemp.createTemp('polyglot_cmdb_');
        settingsService = SettingsService(
          store: JsonStore(filePath: p.join(tempRoot.path, 'settings.json')),
        );
        await settingsService.load();
        workspaceService = WorkspaceService(
          settingsService: settingsService,
          enableWorktreeWatchers: false,
        );
      });
      db = PolyglotDatabase.inMemory();
      eventBus = AgentStateEventBus();
      manager = SessionManager(
        processRunner: const _NoopProcessRunner(),
        eventBus: eventBus,
        database: db,
      );
      agentRegistry = AgentRegistry(
        processRunner: const _NoopProcessRunner(),
        settingsService: settingsService,
      );
      commandRegistry = CommandRegistry();
      logBuffer = LogBuffer();

      addTearDown(() async {
        await manager.closeAll();
        manager.dispose();
        await eventBus.dispose();
        db.close();
        agentRegistry.dispose();
        commandRegistry.dispose();
        logBuffer.dispose();
        workspaceService.dispose();
        settingsService.dispose();
        if (tempRoot.existsSync()) {
          await tempRoot.delete(recursive: true);
        }
      });

      await tester.pumpWidget(
        MaterialApp(
          theme: buildPolyglotTheme(
            brightness: Brightness.light,
            accentId: 'supernova',
          ),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: AppShell(
            settingsService: settingsService,
            workspaceService: workspaceService,
            sessionManager: manager,
            commandRegistry: commandRegistry,
            agentRegistry: agentRegistry,
            logBuffer: logBuffer,
            autoDetectOnInit: false,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Tap outside the composer onto the empty background so TextField unfocuses.
      await tester.tapAt(const Offset(40, 200));
      await tester.pumpAndSettle();

      final sidebarBefore = tester.widget<SidebarPanel>(
        find.byType(SidebarPanel),
      );
      expect(sidebarBefore.isOpen, isFalse);

      // Press Cmd+B on macOS (or Ctrl+B elsewhere).
      final modifier = Platform.isMacOS
          ? LogicalKeyboardKey.metaLeft
          : LogicalKeyboardKey.controlLeft;
      await tester.sendKeyDownEvent(modifier);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyB);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyB);
      await tester.sendKeyUpEvent(modifier);
      await tester.pumpAndSettle();

      final sidebarAfter = tester.widget<SidebarPanel>(
        find.byType(SidebarPanel),
      );
      expect(sidebarAfter.isOpen, isTrue);
    },
  );

  testWidgets(
    'ComposerBar ! and !! shell command mode switches to monospace, steps down on Backspace/Esc, and dispatches shared vs private commands',
    (tester) async {
      final ctrl = TextEditingController();
      final focusNode = FocusNode();
      addTearDown(ctrl.dispose);
      addTearDown(focusNode.dispose);

      final calls = <(String cmd, bool shared)>[];

      await tester.pumpWidget(
        MaterialApp(
          theme: buildPolyglotTheme(
            brightness: Brightness.dark,
            accentId: 'supernova',
          ),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 680,
                child: ComposerBar(
                  controller: ctrl,
                  focusNode: focusNode,
                  heroMode: false,
                  agentId: 'agy',
                  agentName: 'Antigravity',
                  providerKind: AgentProviderKind.antigravity,
                  isAgentReady: true,
                  isBusy: false,
                  workspacePath: '',
                  recentWorkspaces: const [],
                  onSubmit: (_, _) {},
                  onStop: () {},
                  onRunShellCommand: (cmd, {required sharedWithAgent}) {
                    calls.add((cmd, sharedWithAgent));
                  },
                ),
              ),
            ),
          ),
        ),
      );

      final monoFamily = PolyglotTypography.mono(Colors.white).fontFamily;
      final tfFinder = find.byType(TextField);
      // Normal mode uses body font (not mono).
      expect(
        tester.widget<TextField>(tfFinder).style?.fontFamily,
        isNot(monoFamily),
      );

      // 1. Typing `!` enters agent-aware shell mode with monospace font & `! $` prefix
      //    while preserving the exact same EditableTextState & FocusNode (zero unmount).
      await tester.tap(tfFinder);
      await tester.pump();
      final editableBefore = tester.state<EditableTextState>(
        find.byType(EditableText),
      );
      await tester.enterText(tfFinder, '!');
      await tester.pumpAndSettle();

      expect(focusNode.hasFocus, isTrue);
      expect(
        identical(
          tester.state<EditableTextState>(find.byType(EditableText)),
          editableBefore,
        ),
        isTrue,
      );
      expect(find.text('! Shell'), findsOneWidget);
      expect(find.text('! \$'), findsOneWidget);
      expect(ctrl.text, isEmpty);
      expect(
        tester.widget<TextField>(tfFinder).style?.fontFamily,
        monoFamily,
      );

      // 2. Typing a second `!` upgrades smoothly to `!! Local shell` (private).
      await tester.enterText(tfFinder, '!');
      await tester.pumpAndSettle();
      expect(focusNode.hasFocus, isTrue);
      expect(
        identical(
          tester.state<EditableTextState>(find.byType(EditableText)),
          editableBefore,
        ),
        isTrue,
      );
      expect(find.text('!! Local shell'), findsOneWidget);
      expect(find.text('!! \$'), findsOneWidget);

      // 3. Backspace on empty input steps down `!!` -> `!` -> normal mode without losing focus.
      await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
      await tester.pumpAndSettle();
      expect(focusNode.hasFocus, isTrue);
      expect(find.text('! Shell'), findsOneWidget);

      await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
      await tester.pumpAndSettle();
      expect(focusNode.hasFocus, isTrue);
      expect(
        identical(
          tester.state<EditableTextState>(find.byType(EditableText)),
          editableBefore,
        ),
        isTrue,
      );
      expect(find.text('! Shell'), findsNothing);
      expect(find.text('!! Local shell'), findsNothing);
      expect(
        tester.widget<TextField>(tfFinder).style?.fontFamily,
        isNot(monoFamily),
      );

      // 4. Entering `!git status` and tapping run invokes sharedWithAgent: true.
      await tester.enterText(tfFinder, '!git status');
      await tester.pumpAndSettle();
      expect(find.text('! Shell'), findsOneWidget);
      expect(ctrl.text, 'git status');
      await tester.tap(find.byKey(const ValueKey<String>('composer-shell-run-button')));
      await tester.pumpAndSettle();
      expect(calls, [('git status', true)]);
      expect(find.text('! Shell'), findsNothing);

      // 5. Entering `!!pwd` and hitting Enter invokes sharedWithAgent: false.
      await tester.enterText(tfFinder, '!!pwd');
      await tester.pumpAndSettle();
      expect(find.text('!! Local shell'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(calls, [('git status', true), ('pwd', false)]);

      // 6. Esc exits shell mode cleanly.
      await tester.enterText(tfFinder, '!!ls');
      await tester.pumpAndSettle();
      expect(find.text('!! Local shell'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.text('!! Local shell'), findsNothing);
    },
  );

  testWidgets(
    'SessionController.runLocalShellCommand buffers !cmd for agent context while keeping !!cmd strictly private and persisted',
    (tester) async {
      final db = PolyglotDatabase.inMemory();
      final eventBus = AgentStateEventBus();
      final fakeRunner = _ShellFakeProcessRunner();
      final manager = SessionManager(
        processRunner: fakeRunner,
        eventBus: eventBus,
        database: db,
      );
      addTearDown(() async {
        await manager.closeAll();
        manager.dispose();
        await eventBus.dispose();
        db.close();
      });

      final ctrl = manager.createSession(
        profile: AgentPresets.agy(),
        workspacePath: '',
        initialTitle: 'Shell Test',
        select: true,
      );

      // `!cmd` (agent-aware) buffers into pendingShellContextCount and handoff context.
      final shared = await ctrl.runLocalShellCommand(
        'git status -sb',
        sharedWithAgent: true,
      );
      expect(shared, isNotNull);
      expect(shared!.sharedWithAgent, isTrue);
      expect(shared.stdout, contains('ran: git status -sb'));
      expect(ctrl.pendingShellContextCount, 1);

      // `!!cmd` (private) executes locally without touching agent context buffer.
      final priv = await ctrl.runLocalShellCommand(
        'cat ~/.secret',
        sharedWithAgent: false,
      );
      expect(priv, isNotNull);
      expect(priv!.sharedWithAgent, isFalse);
      expect(ctrl.pendingShellContextCount, 1);

      // Handoff summary includes `!cmd` and strictly excludes `!!cmd`.
      final handoff = ctrl.state.buildHandoffContext(
        includeSummary: true,
        includeDiffs: false,
        includeTerminalOutput: true,
      );
      expect(handoff, contains('git status -sb'));
      expect(handoff, isNot(contains('cat ~/.secret')));

      // SQLite round-trip preserves both entries with their visibility flags.
      final loaded = db.loadAllSessions().single;
      final shellEntries = loaded.entries.whereType<LocalShellEntry>().toList();
      expect(shellEntries.length, 2);
      expect(shellEntries[0].command, 'git status -sb');
      expect(shellEntries[0].sharedWithAgent, isTrue);
      expect(shellEntries[1].command, 'cat ~/.secret');
      expect(shellEntries[1].sharedWithAgent, isFalse);

      // Render TranscriptView and verify both cards display their visibility pills.
      final composerCtrl = TextEditingController();
      final composerFocus = FocusNode();
      addTearDown(composerCtrl.dispose);
      addTearDown(composerFocus.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildPolyglotTheme(
            brightness: Brightness.dark,
            accentId: 'supernova',
          ),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: PolyglotWindowScope(
              isWindowFocused: true,
              glowEnabled: false,
              fileIconThemeId: 'catppuccin',
              accentId: 'supernova',
              child: TranscriptView(
                controller: ctrl,
                composerController: composerCtrl,
                composerFocusNode: composerFocus,
                recentWorkspaces: const [],
                onOpenLog: () {},
                onOpenDiffInReview: (_) {},
                onRetryConnect: () {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('! Queued for agent'), findsOneWidget);
      expect(find.text('!! Local only'), findsOneWidget);
    },
  );

  testWidgets(
    'Free drag-selecting partial agent output shows floating Quote pill and quotes only the selected excerpt',
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
    (tester) async {
      final db = PolyglotDatabase.inMemory();
      final eventBus = AgentStateEventBus();
      final manager = SessionManager(
        processRunner: const _NoopProcessRunner(),
        eventBus: eventBus,
        database: db,
      );
      final composerCtrl = TextEditingController();
      final composerFocus = FocusNode();
      addTearDown(() async {
        composerCtrl.dispose();
        composerFocus.dispose();
        await manager.closeAll();
        manager.dispose();
        await eventBus.dispose();
        db.close();
      });

      final now = DateTime.utc(2026, 12, 8, 17, 40);
      db.saveSession(
        SessionSnapshot(
          id: 'sess-drag-quote',
          agentProfileId: AgentPresets.agy().id,
          workspacePath: '',
          title: 'Free Quote Session',
          status: SessionStatus.idle,
          entries: <TranscriptEntry>[
            UserPromptEntry(
              id: 'u-q1',
              timestamp: now.subtract(const Duration(minutes: 1)),
              text: 'Explain token refresh',
            ),
            AssistantMessageEntry(
              id: 'a-q1',
              timestamp: now,
              text:
                  'Alpha paragraph first line here.\n\nTargetUniqueSnippet for partial quote test.\n\nOmega trailing paragraph.',
              isStreaming: false,
              agentId: AgentPresets.agy().id,
            ),
          ],
          createdAt: now.subtract(const Duration(minutes: 1)),
          updatedAt: now,
        ),
      );
      manager.restoreFromDatabase();
      final ctrl = manager.sessionById('sess-drag-quote')!;
      ctrl.ensureEntriesLoaded();

      await tester.pumpWidget(
        MaterialApp(
          theme: buildPolyglotTheme(
            brightness: Brightness.light,
            accentId: 'supernova',
          ),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: PolyglotWindowScope(
              isWindowFocused: true,
              glowEnabled: false,
              fileIconThemeId: 'catppuccin',
              accentId: 'supernova',
              child: TranscriptView(
                controller: ctrl,
                composerController: composerCtrl,
                composerFocusNode: composerFocus,
                recentWorkspaces: const [],
                onOpenLog: () {},
                onOpenDiffInReview: (_) {},
                onRetryConnect: () {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Drag-select across the middle paragraph only.
      final targetFinder = find.textContaining('TargetUniqueSnippet');
      expect(targetFinder, findsOneWidget);
      final rect = tester.getRect(targetFinder);
      final gesture = await tester.createGesture(
        kind: PointerDeviceKind.mouse,
      );
      await gesture.addPointer(location: Offset(rect.left + 1, rect.center.dy));
      addTearDown(gesture.removePointer);
      await gesture.down(Offset(rect.left + 1, rect.center.dy));
      await tester.pump(const Duration(milliseconds: 50));
      await gesture.moveTo(Offset(rect.left + 120, rect.center.dy));
      await tester.pump(const Duration(milliseconds: 50));
      await gesture.moveTo(Offset(rect.left + 280, rect.center.dy));
      await tester.pump(const Duration(milliseconds: 50));
      await gesture.up();
      await tester.pumpAndSettle();

      // Floating Quote pill appears immediately after drag-selection.
      final quoteBtn = find.byKey(
        const ValueKey<String>('floating-selection-quote-button'),
      );
      expect(quoteBtn, findsOneWidget);

      await tester.tap(quoteBtn);
      await tester.pumpAndSettle();

      // Quoted pill contains the selected excerpt and NOT the unselected Omega paragraph.
      expect(find.textContaining('Turn 1: TargetUnique'), findsOneWidget);
      expect(find.textContaining('Omega trailing'), findsOneWidget); // only in transcript, not in quote pill
      expect(quoteBtn, findsNothing);
    },
  );

  testWidgets(
    'Directory file:// links in Markdown render PolyglotFolderIcon instead of file icon',
    (tester) async {
      late Directory tempDir;
      await tester.runAsync(() async {
        tempDir = await Directory.systemTemp.createTemp('polyglot_dir_link_');
      });
      addTearDown(() async {
        if (tempDir.existsSync()) {
          await tempDir.delete(recursive: true);
        }
      });

      final dirUri = Uri.directory(tempDir.path).toString();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildPolyglotTheme(
            brightness: Brightness.light,
            accentId: 'supernova',
          ),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: PolyglotWindowScope(
              isWindowFocused: true,
              glowEnabled: false,
              fileIconThemeId: 'catppuccin',
              accentId: 'supernova',
              child: PolyglotMarkdownView(
                data: 'Open [my-folder]($dirUri) now.',
                workspacePath: tempDir.path,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('my-folder'), findsOneWidget);
      expect(find.byType(PolyglotFolderIcon), findsOneWidget);
    },
  );

  testWidgets(
    'Local shell command closes stdin immediately (no hang on stdin readers), streams output live, and stops cleanly via Stop button',
    (tester) async {
      // 1. Real IoProcessRunner with a stdin-reading command (`cat` on Unix)
      //    receives immediate EOF and exits quickly instead of hanging.
      if (!Platform.isWindows) {
        final dbReal = PolyglotDatabase.inMemory();
        final busReal = AgentStateEventBus();
        final mgrReal = SessionManager(
          processRunner: const IoProcessRunner(),
          eventBus: busReal,
          database: dbReal,
        );
        addTearDown(() async {
          await mgrReal.closeAll();
          mgrReal.dispose();
          await busReal.dispose();
          dbReal.close();
        });
        final realCtrl = mgrReal.createSession(
          profile: AgentPresets.agy(),
          workspacePath: '',
          initialTitle: 'EOF Test',
          select: true,
        );
        await tester.runAsync(() async {
          final entry = await realCtrl.runLocalShellCommand(
            'cat',
            sharedWithAgent: false,
            timeout: const Duration(seconds: 5),
          );
          expect(entry, isNotNull);
          expect(entry!.exitCode, 0);
          expect(entry.isRunning, isFalse);
        });
      }

      // 2. Streaming ManagedProcess verifies immediate stdin close, live
      //    stdout rendering, non-interactive env vars, and 1-click Stop button.
      final db = PolyglotDatabase.inMemory();
      final eventBus = AgentStateEventBus();
      final streamingRunner = _StreamingFakeProcessRunner();
      final manager = SessionManager(
        processRunner: streamingRunner,
        eventBus: eventBus,
        database: db,
      );
      final composerCtrl = TextEditingController();
      final composerFocus = FocusNode();
      addTearDown(() async {
        composerCtrl.dispose();
        composerFocus.dispose();
        await manager.closeAll();
        manager.dispose();
        await eventBus.dispose();
        db.close();
      });

      final ctrl = manager.createSession(
        profile: AgentPresets.agy(),
        workspacePath: '',
        initialTitle: 'Streaming Shell',
        select: true,
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: buildPolyglotTheme(
            brightness: Brightness.dark,
            accentId: 'supernova',
          ),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: PolyglotWindowScope(
              isWindowFocused: true,
              glowEnabled: false,
              fileIconThemeId: 'catppuccin',
              accentId: 'supernova',
              child: TranscriptView(
                controller: ctrl,
                composerController: composerCtrl,
                composerFocusNode: composerFocus,
                recentWorkspaces: const [],
                onOpenLog: () {},
                onOpenDiffInReview: (_) {},
                onRetryConnect: () {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final runFuture = ctrl.runLocalShellCommand(
        'tail -f app.log',
        sharedWithAgent: true,
      );
      await tester.pump(const Duration(milliseconds: 20));

      expect(streamingRunner.lastEnv?['PAGER'], 'cat');
      expect(streamingRunner.lastEnv?['GIT_PAGER'], 'cat');
      expect(streamingRunner.lastEnv?['GIT_TERMINAL_PROMPT'], '0');
      expect(streamingRunner.lastProc!.stdinClosed, isTrue);

      // Push live stdout chunk while still running.
      streamingRunner.lastProc!.emitStdout('line-1-live\n');
      await tester.pump(const Duration(milliseconds: 80));

      expect(find.textContaining('line-1-live'), findsOneWidget);
      final stopBtn = find.byKey(
        const ValueKey<String>('local-shell-stop-button'),
      );
      expect(stopBtn, findsOneWidget);

      // Tap Stop button to terminate cleanly.
      await tester.tap(stopBtn);
      await tester.pumpAndSettle();
      final finished = await runFuture;

      expect(streamingRunner.lastProc!.killed, isTrue);
      expect(finished, isNotNull);
      expect(finished!.isRunning, isFalse);
      expect(finished.stdout, contains('line-1-live'));
      expect(finished.stderr, contains('[Stopped by user]'));
      expect(stopBtn, findsNothing);
    },
  );
}

final class _StreamingFakeManagedProcess implements ManagedProcess {
  final StreamController<List<int>> _stdout = StreamController<List<int>>();
  final StreamController<List<int>> _stderr = StreamController<List<int>>();
  final StreamController<List<int>> _stdin = StreamController<List<int>>();
  final Completer<int> _exitCode = Completer<int>();
  bool get stdinClosed => _stdin.isClosed;
  bool killed = false;

  void emitStdout(String text) => _stdout.add(utf8.encode(text));

  @override
  int get pid => 4242;

  @override
  Stream<List<int>> get stdout => _stdout.stream;

  @override
  Stream<List<int>> get stderr => _stderr.stream;

  @override
  StreamSink<List<int>> get stdin => _stdin.sink;

  @override
  Future<int> get exitCode => _exitCode.future;

  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    killed = true;
    if (!_exitCode.isCompleted) {
      _exitCode.complete(143);
    }
    if (!_stdout.isClosed) unawaited(_stdout.close());
    if (!_stderr.isClosed) unawaited(_stderr.close());
    return true;
  }
}

final class _StreamingFakeProcessRunner extends _NoopProcessRunner {
  Map<String, String>? lastEnv;
  _StreamingFakeManagedProcess? lastProc;

  @override
  Future<ManagedProcess> start(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
  }) async {
    lastEnv = environment;
    final proc = _StreamingFakeManagedProcess();
    lastProc = proc;
    return proc;
  }
}

final class _ShellFakeProcessRunner extends _NoopProcessRunner {
  @override
  Future<CommandOutput> run(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
    Duration? timeout,
  }) async {
    final cmd = arguments.isNotEmpty ? arguments.last : executable;
    return CommandOutput(
      exitCode: 0,
      stdout: 'ran: $cmd\n',
      stderr: '',
    );
  }
}
