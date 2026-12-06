import 'dart:io';
import 'dart:ui' as ui;

import 'package:acp/acp.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot/agents/agent_adapter.dart';
import 'package:polyglot/agents/agent_profile.dart';
import 'package:polyglot/agents/agent_quota.dart';
import 'package:polyglot/agents/agent_registry.dart';
import 'package:polyglot/agents/composer_attachment.dart';
import 'package:polyglot/infra/json_store.dart';
import 'package:polyglot/infra/log_buffer.dart';
import 'package:polyglot/infra/polyglot_db.dart';
import 'package:polyglot/infra/process_runner.dart';
import 'package:polyglot/services/app_settings.dart';
import 'package:polyglot/services/command_registry.dart';
import 'package:polyglot/services/workspace_service.dart';
import 'package:polyglot/session/agent_state_event.dart';
import 'package:polyglot/session/session_controller.dart';
import 'package:polyglot/session/transcript_models.dart';
import 'package:polyglot/session/user_question.dart';
import 'package:polyglot/ui/design/polyglot_theme.dart';
import 'package:polyglot/ui/features/composer/composer_bar.dart';
import 'package:polyglot/ui/features/question/question_prompt_card.dart';
import 'package:polyglot/ui/features/review/fork_review_dialog.dart';
import 'package:polyglot/ui/features/settings/agent_auth_dialog.dart';
import 'package:polyglot/ui/features/settings/custom_agent_dialog.dart';
import 'package:polyglot/ui/features/settings/settings_dialog.dart';
import 'package:polyglot/ui/features/transcript/transcript_view.dart';
import 'package:polyglot/ui/shell/app_shell.dart';
import 'package:polyglot/ui/shell/context_panel.dart';

final class _QaStubProcessRunner implements ProcessRunner {
  @override
  Future<String?> findExecutable(
    String command, {
    List<String> extraSearchPaths = const [],
  }) async => '/usr/bin/$command';

  @override
  Future<CommandOutput> run(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
    Duration? timeout,
  }) async => const CommandOutput(exitCode: 0, stdout: '1.5.25', stderr: '');

  @override
  Future<ManagedProcess> start(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
  }) => throw UnimplementedError();
}

Future<void> _captureIfRequested(
  WidgetTester tester,
  GlobalKey boundaryKey,
  String filename,
) async {
  if (Platform.environment['POLYGLOT_CAPTURE_M3_QA'] != '1') return;
  final outDir =
      Platform.environment['POLYGLOT_QA_OUT_DIR'] ??
      p.join(Directory.systemTemp.path, 'polyglot_m3_qa');
  Directory(outDir).createSync(recursive: true);

  await tester.runAsync(() async {
    final boundary =
        boundaryKey.currentContext!.findRenderObject()!
            as RenderRepaintBoundary;
    final image = await boundary.toImage(pixelRatio: 2.0);
    final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    if (byteData != null) {
      File(p.join(outDir, filename)).writeAsBytesSync(
        byteData.buffer.asUint8List(),
      );
    }
  });
}

Future<void> _loadAppFontsForQa() async {
  Future<void> loadFamily(String family, List<String> files) async {
    final loader = FontLoader(family);
    for (final rel in files) {
      final file = File(rel);
      if (file.existsSync()) {
        final bytes = file.readAsBytesSync();
        loader.addFont(
          Future.value(ByteData.view(bytes.buffer, bytes.offsetInBytes, bytes.length)),
        );
      }
    }
    await loader.load();
  }

  await loadFamily('Inter', const [
    'assets/fonts/Inter-400.ttf',
    'assets/fonts/Inter-500.ttf',
    'assets/fonts/Inter-600.ttf',
  ]);
  await loadFamily('Newsreader', const [
    'assets/fonts/Newsreader-400.ttf',
    'assets/fonts/Newsreader-400Italic.ttf',
    'assets/fonts/Newsreader-500.ttf',
    'assets/fonts/Newsreader-600.ttf',
  ]);
  await loadFamily('JetBrainsMono', const [
    'assets/fonts/JetBrainsMono-400.ttf',
    'assets/fonts/JetBrainsMono-500.ttf',
  ]);

  // Also load MaterialIcons font from Flutter SDK if available for crisp icons
  final flutterRoot = Platform.environment['FLUTTER_ROOT'];
  final candidates = <String>[
    if (flutterRoot != null)
      p.join(
        flutterRoot,
        'bin',
        'cache',
        'artifacts',
        'material_fonts',
        'MaterialIcons-Regular.otf',
      ),
    r'C:\Users\chen\flutter\bin\cache\artifacts\material_fonts\MaterialIcons-Regular.otf',
    r'C:\src\flutter\bin\cache\artifacts\material_fonts\MaterialIcons-Regular.otf',
  ];
  for (final cand in candidates) {
    final f = File(cand);
    if (f.existsSync()) {
      final loader = FontLoader('MaterialIcons');
      final bytes = f.readAsBytesSync();
      loader.addFont(
        Future.value(
          ByteData.view(bytes.buffer, bytes.offsetInBytes, bytes.length),
        ),
      );
      await loader.load();
      break;
    }
  }
}

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await _loadAppFontsForQa();
  });

  group('M3 Polyglot UI & 2x DPI Visual QA', () {
    late Directory tempDir;
    late PolyglotDatabase db;
    late SettingsService settings;
    late WorkspaceService workspaces;
    late LogBuffer logBuffer;
    late AgentRegistry registry;
    late AgentStateEventBus eventBus;
    late SessionManager sessionManager;
    late CommandRegistry commandRegistry;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('polyglot_ui_qa_');
      db = PolyglotDatabase.inMemory();
      settings = SettingsService(
        store: JsonStore(filePath: p.join(tempDir.path, 'settings.json')),
      );
      await settings.setDefaultWorkspace(r'C:\Users\chen\Documents\Code\polyglot');
      workspaces = WorkspaceService(settingsService: settings);
      logBuffer = LogBuffer();
      registry = AgentRegistry(
        processRunner: _QaStubProcessRunner(),
        settingsService: settings,
        database: db,
      );
      await registry.detectAll(checkAuth: false);
      // Seed realistic tier labels symmetrically (Antigravity + Codex)
      registry.recordLiveCapabilities(
        agentId: 'agy',
        initResult: const InitializeResult(
          protocolVersion: 1,
          agentInfo: AgentInfo(name: 'Antigravity', version: '1.5.25'),
          agentCapabilities: AgentCapabilities(loadSession: true),
        ),
        sessionResult: const SessionNewResult(
          sessionId: 'seed-agy',
          meta: {
            'antigravity': {
              'tier': {'name': 'Google AI Ultra'},
            },
          },
        ),
      );
      db.saveCapabilityProfile(
        registry.capabilitiesFor('codex')!.copyWith(
          agentVersion: '2.13.0',
          tierLabel: 'ChatGPT Plus',
        ),
      );
      registry.dispose();
      registry = AgentRegistry(
        processRunner: _QaStubProcessRunner(),
        settingsService: settings,
        database: db,
      );
      await registry.detectAll(checkAuth: false);

      eventBus = AgentStateEventBus();
      sessionManager = SessionManager(
        processRunner: _QaStubProcessRunner(),
        eventBus: eventBus,
        logBuffer: logBuffer,
        database: db,
        agentRegistry: registry,
      );
      commandRegistry = CommandRegistry();
    });

    tearDown(() async {
      await sessionManager.closeAll();
      sessionManager.dispose();
      await eventBus.dispose();
      registry.dispose();
      workspaces.dispose();
      logBuffer.dispose();
      commandRegistry.dispose();
      settings.dispose();
      db.close();
      await tempDir.delete(recursive: true);
    });

    testWidgets(
      '01 Dark Empty State renders Hero Composer & icon-only agent status bar',
      (tester) async {
        tester.view.physicalSize = const Size(2560, 1600);
        tester.view.devicePixelRatio = 2.0;
        addTearDown(tester.view.reset);

        final boundaryKey = GlobalKey();
        await tester.pumpWidget(
          RepaintBoundary(
            key: boundaryKey,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: buildPolyglotTheme(
                brightness: Brightness.dark,
                accentId: 'mercury',
              ),
              home: AppShell(
                settingsService: settings,
                workspaceService: workspaces,
                sessionManager: sessionManager,
                commandRegistry: commandRegistry,
                agentRegistry: registry,
                logBuffer: logBuffer,
                autoDetectOnInit: false,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Polyglot'), findsOneWidget);
        expect(find.text('Gemini 4 Neon'), findsOneWidget);
        // Empty state bottom status bar is ICONS ONLY — no verbose agent status text
        expect(find.textContaining('0% idle CPU'), findsNothing);
        expect(find.textContaining('SQLite'), findsNothing);

        await _captureIfRequested(tester, boundaryKey, '01_dark_empty_state.png');
      },
    );

    testWidgets(
      '02 Dark Cross-Provider Relay Workbench with Sidebar & Context Panel (Log hidden by default)',
      (tester) async {
        tester.view.physicalSize = const Size(2880, 1720);
        tester.view.devicePixelRatio = 2.0;
        addTearDown(tester.view.reset);

        final now = DateTime.now();
        // Seed pinned cross-provider relay session + cold-restored older session
        db.saveSession(
          SessionSnapshot(
            id: 'qa-relay-1',
            agentProfileId: 'codex',
            workspacePath: r'C:\Users\chen\Documents\Code\polyglot',
            acpSessionId: 'acp-codex-1',
            title: 'Refactor unified ACP adapter',
            pinned: true,
            participatingAgentIds: const ['agy', 'codex'],
            activeTierLabel: 'ChatGPT Plus',
            createdAt: now.subtract(const Duration(minutes: 12)),
            updatedAt: now.subtract(const Duration(minutes: 2)),
            plan: const [
              PlanEntry(
                content: 'Design AgentAdapter slot unification',
                status: 'completed',
              ),
              PlanEntry(
                content: 'Implement WAL SQLite persistence',
                status: 'completed',
              ),
              PlanEntry(
                content: 'Verify Codex & Antigravity relay',
                status: 'in_progress',
              ),
            ],
            configOptions: registry.capabilitiesFor('codex')!.configOptions,
            availableCommands: registry.capabilitiesFor('codex')!.commands,
            entries: [
              UserPromptEntry(
                id: 'u1',
                timestamp: now.subtract(const Duration(minutes: 10)),
                text:
                    'Unify Antigravity and Codex behind a single AgentAdapter abstraction with WAL SQLite cold restore.',
                attachments: const [
                  PromptAttachmentSummary(
                    displayName: 'agent_adapter.dart',
                    kind: ComposerAttachmentKind.file,
                  ),
                ],
              ),
              AssistantMessageEntry(
                id: 'a1',
                timestamp: now.subtract(const Duration(minutes: 8)),
                text:
                    'Implemented `AgentAdapter` with canonical capability slots (`model`, `thoughtLevel`, `speed`, `mode`, `collaborationMode`) and WAL-mode `polyglot.db` cold restore.',
                isStreaming: false,
                agentId: 'agy',
                modelId: 'gemini-4-neon',
                modelLabel: 'Gemini 4 Neon',
              ),
              ProviderHandoffEntry(
                id: 'h1',
                timestamp: now.subtract(const Duration(minutes: 4)),
                fromAgentId: 'agy',
                toAgentId: 'codex',
                toAgentName: 'Codex',
                toModelLabel: '6.2 Astra',
              ),
              UserPromptEntry(
                id: 'u2',
                timestamp: now.subtract(const Duration(minutes: 3)),
                text: 'Review the SQLite schema and 3-tier resume fallback for edge cases.',
              ),
              AssistantMessageEntry(
                id: 'a2',
                timestamp: now.subtract(const Duration(minutes: 2)),
                text:
                    'Checked WAL concurrency (`busy_timeout = 5000`) and `session/load` history deduplication — zero duplicate entries on replay and clean Tier-3 fallback.',
                isStreaming: false,
                agentId: 'codex',
                modelId: '6.2-astra',
                modelLabel: '6.2 Astra',
              ),
            ],
          ),
        );
        db.saveSession(
          SessionSnapshot(
            id: 'qa-cold-2',
            agentProfileId: 'agy',
            workspacePath: r'C:\Users\chen\Documents\Code\polyglot',
            title: 'Polish M2 aerospace diff viewer',
            pinned: false,
            participatingAgentIds: const ['agy'],
            createdAt: now.subtract(const Duration(hours: 26)),
            updatedAt: now.subtract(const Duration(hours: 25)),
          ),
        );

        final boundaryKey = GlobalKey();
        await tester.pumpWidget(
          RepaintBoundary(
            key: boundaryKey,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: buildPolyglotTheme(
                brightness: Brightness.dark,
                accentId: 'mercury',
              ),
              home: AppShell(
                settingsService: settings,
                workspaceService: workspaces,
                sessionManager: sessionManager,
                commandRegistry: commandRegistry,
                agentRegistry: registry,
                logBuffer: logBuffer,
                autoDetectOnInit: false,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        sessionManager.selectSession('qa-relay-1');
        await tester.pump(const Duration(milliseconds: 350));

        // Open Sidebar and Context Panel via title bar icons
        await tester.tap(
          find.byTooltip(
            'Toggle sidebar (${DefaultShortcuts.toggleSidebar.platformLabel})',
          ),
        );
        await tester.tap(
          find.byTooltip(
            'Toggle context panel (${DefaultShortcuts.toggleContextPanel.platformLabel})',
          ),
        );
        await tester.pump(const Duration(milliseconds: 350));
        await tester.pump(const Duration(milliseconds: 350));

        expect(find.text('PINNED'), findsOneWidget);
        expect(find.text('EARLIER'), findsOneWidget);
        expect(find.text('Review with…'), findsOneWidget);
        expect(find.text('Plan'), findsOneWidget);
        // Developer diagnostics is OFF by default -> Log tab MUST NOT appear!
        expect(find.text('Log'), findsNothing);
        // Diff-only headers show Antigravity -> Codex handoff clearly
        expect(find.textContaining('Gemini 4 Neon'), findsOneWidget);
        expect(find.textContaining('Switched provider'), findsOneWidget);

        await _captureIfRequested(
          tester,
          boundaryKey,
          '02_dark_relay_workbench.png',
        );
      },
    );

    testWidgets(
      '03 Light Composer Attachment Strip (+2 more overflow) & Fast Bolt glyph',
      (tester) async {
        tester.view.physicalSize = const Size(2000, 900);
        tester.view.devicePixelRatio = 2.0;
        addTearDown(tester.view.reset);

        final ctrl = TextEditingController(
          text: 'Compare the refactored adapter against the M2 baseline',
        );
        final focus = FocusNode();
        addTearDown(() {
          ctrl.dispose();
          focus.dispose();
        });

        final codexCaps = registry.capabilitiesFor('codex')!;
        final fastOnOptions = codexCaps.configOptions
            .map(
              (o) => o.id == 'fast-mode' ? o.copyWith(currentValue: 'on') : o,
            )
            .toList(growable: false);

        final boundaryKey = GlobalKey();
        await tester.pumpWidget(
          RepaintBoundary(
            key: boundaryKey,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: buildPolyglotTheme(
                brightness: Brightness.light,
                accentId: 'mercury',
              ),
              home: Scaffold(
                body: Center(
                  child: SizedBox(
                    width: 780,
                    child: ComposerBar(
                      controller: ctrl,
                      focusNode: focus,
                      heroMode: false,
                      agentId: 'codex',
                      agentName: 'Codex',
                      providerKind: AgentProviderKind.codex,
                      isAgentReady: true,
                      isBusy: false,
                      workspacePath: r'C:\Users\chen\Documents\Code\polyglot',
                      recentWorkspaces: const [],
                      agentRegistry: registry,
                      modelConfigOption: AgentAdapter.findOptionForSlot(
                        fastOnOptions,
                        AgentConfigSlot.model,
                      ),
                      thoughtLevelConfigOption: AgentAdapter.findOptionForSlot(
                        fastOnOptions,
                        AgentConfigSlot.thoughtLevel,
                      ),
                      speedConfigOption: AgentAdapter.findOptionForSlot(
                        fastOnOptions,
                        AgentConfigSlot.speed,
                      ),
                      isFastModeEnabled: true,
                      availableModes: const [
                        ModeInfo(id: 'auto-review', name: 'Auto review'),
                      ],
                      currentModeId: 'auto-review',
                      collaborationModeConfigOption:
                          AgentAdapter.findOptionForSlot(
                            fastOnOptions,
                            AgentConfigSlot.collaborationMode,
                          ),
                      isCollaborationPlanEnabled: false,
                      initialAttachments: const [
                        ComposerAttachment(
                          id: '1',
                          kind: ComposerAttachmentKind.file,
                          path: r'C:\repo\lib\agents\agent_adapter.dart',
                          displayName: 'agent_adapter.dart',
                        ),
                        ComposerAttachment(
                          id: '2',
                          kind: ComposerAttachmentKind.folder,
                          path: r'C:\repo\lib\session',
                          displayName: 'session',
                        ),
                        ComposerAttachment(
                          id: '3',
                          kind: ComposerAttachmentKind.file,
                          path: r'C:\repo\lib\infra\polyglot_db.dart',
                          displayName: 'polyglot_db.dart',
                        ),
                        ComposerAttachment(
                          id: '4',
                          kind: ComposerAttachmentKind.file,
                          path: r'C:\repo\pubspec.yaml',
                          displayName: 'pubspec.yaml',
                        ),
                        ComposerAttachment(
                          id: '5',
                          kind: ComposerAttachmentKind.file,
                          path: r'C:\repo\README.md',
                          displayName: 'README.md',
                        ),
                      ],
                      onSelectWorkspace: (_) {},
                      onSubmit: (_, _) {},
                      onStop: () {},
                      onSelectModel: (_) {},
                      onSelectThoughtLevel: (_) {},
                      onToggleFastMode: (_) {},
                      onSelectMode: (_) {},
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('+2 more'), findsOneWidget);
        expect(find.text('6.2 Astra'), findsOneWidget);
        expect(find.text('Xhigh'), findsOneWidget);

        await _captureIfRequested(
          tester,
          boundaryKey,
          '03_light_composer_attachments.png',
        );
      },
    );

    testWidgets(
      '04 Settings Agents Tab (Dev diagnostics OFF by default, symmetric tiers)',
      (tester) async {
        tester.view.physicalSize = const Size(1800, 1480);
        tester.view.devicePixelRatio = 2.0;
        addTearDown(tester.view.reset);

        await registry.upsertCustomProfile(
          const AgentProfile(
            id: 'custom-goose',
            name: 'Goose ACP',
            command: 'goose',
            args: ['acp'],
            providerKind: AgentProviderKind.custom,
            isBuiltIn: false,
          ),
        );

        final boundaryKey = GlobalKey();
        await tester.pumpWidget(
          RepaintBoundary(
            key: boundaryKey,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: buildPolyglotTheme(
                brightness: Brightness.dark,
                accentId: 'mercury',
              ),
              home: Scaffold(
                body: Center(
                  child: SettingsDialog(
                    settingsService: settings,
                    agentRegistry: registry,
                    initialTab: SettingsTab.agents,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Antigravity'), findsOneWidget);
        expect(find.textContaining('Google AI Ultra'), findsOneWidget);
        expect(find.text('Codex'), findsOneWidget);
        expect(find.textContaining('ChatGPT Plus'), findsOneWidget);
        expect(find.text('Goose ACP'), findsOneWidget);
        expect(find.text('Developer diagnostics'), findsOneWidget);
        // SQLite telemetry strictly hidden when Developer diagnostics is OFF!
        expect(find.textContaining('polyglot.db'), findsNothing);

        await _captureIfRequested(
          tester,
          boundaryKey,
          '04_dark_settings_agents.png',
        );
      },
    );

    testWidgets(
      '05 Neutral Auth Sheet & 06 Light Custom ACP Dialog & 07/08 Fork & Review',
      (tester) async {
        tester.view.physicalSize = const Size(1600, 1280);
        tester.view.devicePixelRatio = 2.0;
        addTearDown(tester.view.reset);

        // 05 Neutral Auth Dialog (NO "Recommended" badge!)
        final authKey = GlobalKey();
        await tester.pumpWidget(
          RepaintBoundary(
            key: authKey,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: buildPolyglotTheme(
                brightness: Brightness.dark,
                accentId: 'mercury',
              ),
              home: Scaffold(
                body: Center(
                  child: AgentAuthDialog(
                    adapter: registry.adapterById('codex')!,
                    agentRegistry: registry,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('ChatGPT'), findsOneWidget);
        expect(find.text('ChatGPT (device code)'), findsOneWidget);
        expect(find.text('OpenAI API Key'), findsOneWidget);
        expect(find.textContaining('Recommended'), findsNothing);
        await _captureIfRequested(tester, authKey, '05_dark_auth_neutral.png');

        // 06 Light Custom ACP Dialog
        final customKey = GlobalKey();
        await tester.pumpWidget(
          RepaintBoundary(
            key: customKey,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: buildPolyglotTheme(
                brightness: Brightness.light,
                accentId: 'mercury',
              ),
              home: Scaffold(
                body: Center(
                  child: CustomAgentDialog(agentRegistry: registry),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Test handshake'), findsOneWidget);
        await _captureIfRequested(tester, customKey, '06_light_custom_acp.png');

        // 07 Fork & Review collapsed (1-click progressive disclosure + editable prompt)
        final forkKey = GlobalKey();
        await tester.pumpWidget(
          RepaintBoundary(
            key: forkKey,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: buildPolyglotTheme(
                brightness: Brightness.dark,
                accentId: 'mercury',
              ),
              home: Scaffold(
                body: Center(
                  child: ForkReviewDialog(
                    agentRegistry: registry,
                    settingsService: settings,
                    sourceAgentId: 'agy',
                    sourceTitle: 'Refactor unified ACP adapter',
                    diffCount: 3,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Fork & Review'), findsOneWidget);
        expect(find.text('REVIEW PROMPT'), findsOneWidget);
        expect(find.text('Options'), findsOneWidget);
        await _captureIfRequested(
          tester,
          forkKey,
          '07_dark_fork_review_collapsed.png',
        );

        // 08 Fork & Review with expanded structured Model list & Effort + customized prompt
        await tester.tap(find.text('6.2 Astra'));
        await tester.pumpAndSettle();
        expect(find.text('MODEL'), findsOneWidget);
        expect(find.text('EFFORT'), findsOneWidget);
        await tester.enterText(
          find.byType(TextField),
          'Focus on Windows path handling, SQLite WAL locking, and edge cases.',
        );
        await tester.pumpAndSettle();
        expect(find.text('Save as default'), findsOneWidget);
        expect(find.text('Reset'), findsOneWidget);
        await _captureIfRequested(
          tester,
          forkKey,
          '08_dark_fork_review_expanded.png',
        );

        // Collapse picker & expand Options to verify context checkboxes too
        await tester.tap(find.text('6.2 Astra').first);
        await tester.tap(find.text('Options'));
        await tester.pumpAndSettle();
        expect(find.text('Condensed turn summary'), findsOneWidget);
        expect(find.text('Workspace diffs (3)'), findsOneWidget);
      },
    );

    testWidgets(
      '09 Dark Settings Usage Tab & 10 Light Context Panel Usage Tab',
      (tester) async {
        tester.view.physicalSize = const Size(1800, 1520);
        tester.view.devicePixelRatio = 2.0;
        addTearDown(tester.view.reset);

        final now = DateTime.now();
        await registry.upsertCustomProfile(
          const AgentProfile(
            id: 'custom-goose',
            name: 'Goose ACP',
            command: 'goose',
            args: ['acp'],
            isBuiltIn: false,
            providerKind: AgentProviderKind.custom,
          ),
        );
        registry.recordQuotaSnapshot(
          AgentQuotaSnapshot(
            agentId: 'agy',
            tierLabel: 'Google AI Ultra',
            fetchedAt: now.subtract(const Duration(minutes: 1)),
            groups: [
              AgentQuotaGroup(
                name: 'Gemini Models',
                modelsSummary:
                    'Gemini 4 Neon, Gemini 4 Carbon, Gemini 4 Hydrogen',
                buckets: [
                  AgentQuotaBucket(
                    id: 'gemini-5h',
                    label: '5-hour limit',
                    window: '5h',
                    remainingFraction: 0.84,
                    resetAt: now.toUtc().add(const Duration(hours: 3, minutes: 42)),
                  ),
                  AgentQuotaBucket(
                    id: 'gemini-weekly',
                    label: 'Weekly limit',
                    window: 'weekly',
                    remainingFraction: 0.94,
                    resetAt: now.toUtc().add(const Duration(days: 5, hours: 11)),
                  ),
                ],
              ),
              AgentQuotaGroup(
                name: 'Claude and GPT models',
                modelsSummary: 'Claude Opus 5.5, Claude Sonnet 5.5',
                buckets: [
                  AgentQuotaBucket(
                    id: 'third-5h',
                    label: '5-hour limit',
                    window: '5h',
                    remainingFraction: 0.28,
                    resetAt: now.toUtc().add(const Duration(hours: 1, minutes: 18)),
                  ),
                  AgentQuotaBucket(
                    id: 'third-weekly',
                    label: 'Weekly limit',
                    window: 'weekly',
                    remainingFraction: 0.72,
                    resetAt: now.toUtc().add(const Duration(days: 4, hours: 6)),
                  ),
                ],
              ),
            ],
          ),
        );
        registry.recordQuotaSnapshot(
          AgentQuotaSnapshot(
            agentId: 'codex',
            tierLabel: 'ChatGPT Plus',
            accountEmail: 'builder@polyglot.dev',
            creditsLabel: '0',
            fetchedAt: now.subtract(const Duration(minutes: 2)),
            groups: const [
              AgentQuotaGroup(
                name: 'Codex Models',
                buckets: [
                  AgentQuotaBucket(
                    id: 'codex-5h',
                    label: '5-hour limit',
                    window: '5h',
                    remainingFraction: 1.0,
                    resetLabel: 'resets 14:24',
                  ),
                  AgentQuotaBucket(
                    id: 'codex-weekly',
                    label: 'Weekly limit',
                    window: 'weekly',
                    remainingFraction: 0.98,
                    resetLabel: 'resets 13:06 on Dec 11',
                  ),
                ],
              ),
            ],
          ),
        );
        registry.recordQuotaSnapshot(
          AgentQuotaSnapshot(
            agentId: 'grok',
            tierLabel: 'SuperGrok',
            accountEmail: 'builder@polyglot.dev',
            fetchedAt: now.subtract(const Duration(minutes: 1)),
            groups: [
              AgentQuotaGroup(
                name: 'Grok Models',
                buckets: [
                  AgentQuotaBucket(
                    id: 'grok-weekly',
                    label: 'Weekly limit',
                    window: 'weekly',
                    remainingFraction: 0.91,
                    resetAt: now.toUtc().add(const Duration(days: 1, hours: 2)),
                  ),
                ],
              ),
            ],
          ),
        );

        // 09 Dark Settings -> Usage tab
        final settingsUsageKey = GlobalKey();
        await tester.pumpWidget(
          RepaintBoundary(
            key: settingsUsageKey,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: buildPolyglotTheme(
                brightness: Brightness.dark,
                accentId: 'supernova',
              ),
              home: Scaffold(
                body: Center(
                  child: SettingsDialog(
                    settingsService: settings,
                    agentRegistry: registry,
                    initialTab: SettingsTab.usage,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('SUBSCRIPTION LIMITS'), findsOneWidget);
        expect(find.text('Gemini Models'), findsOneWidget);
        expect(find.text('Claude and GPT models'), findsOneWidget);
        expect(find.text('SuperGrok'), findsOneWidget);
        expect(find.text('84% left'), findsOneWidget);
        expect(find.text('28% left'), findsOneWidget);
        expect(find.text('98% left'), findsOneWidget);
        expect(find.text('91% left'), findsOneWidget);
        expect(find.text('Goose ACP'), findsOneWidget);

        await _captureIfRequested(
          tester,
          settingsUsageKey,
          '09_dark_settings_usage.png',
        );

        // 10 Light Context Panel -> Usage tab (session tokens + active provider quota)
        final sessionSnap = SessionSnapshot(
          id: 'qa-usage-session',
          agentProfileId: 'codex',
          workspacePath: r'C:\Users\chen\Documents\Code\polyglot',
          acpSessionId: 'acp-codex-usage',
          title: 'Usage inspection session',
          activeTierLabel: 'ChatGPT Plus',
          configOptions: registry.capabilitiesFor('codex')!.configOptions,
          usage: const SessionUsage(
            contextUsed: 42800,
            contextSize: 200000,
            lastTurnUsage: TokenUsage(
              inputTokens: 18400,
              outputTokens: 2150,
              cachedReadTokens: 12000,
              thoughtTokens: 960,
              totalTokens: 21510,
            ),
          ),
        );
        db.saveSession(sessionSnap);
        sessionManager.restoreFromDatabase();
        final sessionCtrl = sessionManager.sessions.firstWhere(
          (s) => s.state.id == 'qa-usage-session',
        );

        tester.view.physicalSize = const Size(960, 1440);
        final contextUsageKey = GlobalKey();
        await tester.pumpWidget(
          RepaintBoundary(
            key: contextUsageKey,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: buildPolyglotTheme(
                brightness: Brightness.light,
                accentId: 'orbit',
              ),
              home: Scaffold(
                body: Align(
                  alignment: Alignment.centerRight,
                  child: ContextPanel(
                    isOpen: true,
                    activeTab: ContextPanelTab.usage,
                    onSelectTab: (_) {},
                    logBuffer: logBuffer,
                    agentRegistry: registry,
                    activeSession: sessionCtrl,
                    onOpenAllUsage: () {},
                    width: 390,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('CURRENT SESSION'), findsOneWidget);
        expect(find.text('ACCOUNT LIMITS'), findsOneWidget);
        expect(find.text('42.8k / 200k tokens'), findsOneWidget);
        expect(find.text('100% left'), findsOneWidget);
        expect(find.text('View all providers in Settings'), findsOneWidget);

        await _captureIfRequested(
          tester,
          contextUsageKey,
          '10_light_context_usage.png',
        );
      },
    );

    testWidgets(
      '11 Light QuestionPromptCard (ask_question) & 12 Dark Multi-Question Card',
      (tester) async {
        tester.view.physicalSize = const Size(1440, 1080);
        tester.view.devicePixelRatio = 2.0;
        addTearDown(tester.view.reset);

        final now = DateTime.now();
        final lightPrompt = PendingQuestionPrompt.tryFromAskQuestionTool(
          toolCallId: 'qa-ask-1',
          name: 'ask_question',
          title: 'Run ask_question',
          rawInput: const {
            'questions': [
              {
                'question': 'Which one would you like me to install?',
                'is_multi_select': false,
                'options': [
                  '(Recommended) Microsoft PowerToys — official Microsoft suite with Light Switch',
                  'Auto Dark Mode — lightweight, dedicated app with wallpaper/cursor/Office theme switching',
                ],
              },
            ],
          },
          now: now,
        )!;

        Map<String, UserQuestionAnswer>? submitted;
        final lightKey = GlobalKey();
        await tester.pumpWidget(
          RepaintBoundary(
            key: lightKey,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: buildPolyglotTheme(
                brightness: Brightness.light,
                accentId: 'supernova',
              ),
              home: Scaffold(
                body: Center(
                  child: SizedBox(
                    width: 620,
                    child: QuestionPromptCard(
                      prompt: lightPrompt,
                      onSubmit: (ans) => submitted = ans,
                      onDismiss: () {},
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Which one would you like me to install?'), findsOneWidget);
        expect(find.text('Recommended'), findsOneWidget);
        expect(find.text('Other — type your own answer…'), findsOneWidget);
        expect(find.text('Decline'), findsOneWidget);

        // Select the recommended option and verify submit works cleanly
        await tester.tap(find.textContaining('Microsoft PowerToys'));
        await tester.pumpAndSettle();
        await _captureIfRequested(
          tester,
          lightKey,
          '11_light_question_card.png',
        );
        await tester.tap(find.text('Send answer →'));
        await tester.pumpAndSettle();
        expect(submitted, isNotNull);
        expect(submitted!.values.first.selectedValues, hasLength(1));

        // 12 Dark Multi-Question + Multi-Select Card with Other expanded
        final darkPrompt = PendingQuestionPrompt.tryFromAskQuestionTool(
          toolCallId: 'qa-ask-2',
          name: 'ask_question',
          title: 'Run ask_question',
          rawInput: const {
            'questions': [
              {
                'header': 'Deployment',
                'question': 'Which targets should the release build include?',
                'is_multi_select': true,
                'options': [
                  '(Recommended) Windows x64 installer',
                  'macOS Universal DMG',
                  'Linux AppImage',
                ],
              },
              {
                'header': 'Signing',
                'question': 'Should we sign the artifacts automatically?',
                'is_multi_select': false,
                'options': ['Yes, use CI certificate', 'No, unsigned preview'],
              },
            ],
          },
          now: now,
        )!;

        final darkKey = GlobalKey();
        await tester.pumpWidget(
          RepaintBoundary(
            key: darkKey,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: buildPolyglotTheme(
                brightness: Brightness.dark,
                accentId: 'orbit',
              ),
              home: Scaffold(
                body: Center(
                  child: SizedBox(
                    width: 620,
                    child: QuestionPromptCard(
                      prompt: darkPrompt,
                      onSubmit: (_) {},
                      onDismiss: () {},
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.textContaining('Windows x64 installer'));
        await tester.tap(find.text('Other — type your own answer…'));
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField), 'Windows ARM64 ZIP');
        await tester.pumpAndSettle();

        expect(find.text('Question 1 of 2'), findsOneWidget);
        expect(find.text('Next →'), findsOneWidget);
        await _captureIfRequested(
          tester,
          darkKey,
          '12_dark_multi_question_card.png',
        );

        // 13 Light Standalone Free-Text Question (single clean tonal input, no nested frame)
        final freePrompt = PendingQuestionPrompt(
          id: 'qa-free-1',
          mode: QuestionReplyMode.elicitationForm,
          receivedAt: now,
          questions: const [
            UserQuestionItem(
              id: 'reason',
              header:
                  'Optional context to help the agent tailor the implementation.',
              question: 'What target release version should we stamp?',
              allowOther: true,
            ),
          ],
        );
        final freeKey = GlobalKey();
        await tester.pumpWidget(
          RepaintBoundary(
            key: freeKey,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: buildPolyglotTheme(
                brightness: Brightness.light,
                accentId: 'orbit',
              ),
              home: Scaffold(
                body: Center(
                  child: SizedBox(
                    width: 620,
                    child: QuestionPromptCard(
                      prompt: freePrompt,
                      onSubmit: (_) {},
                      onDismiss: () {},
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await _captureIfRequested(
          tester,
          freeKey,
          '13_light_freetext_question.png',
        );
      },
    );

    testWidgets(
      '14 Light Goal Mode Composer & Completed Goal Transcript (no raw HTML comments)',
      (tester) async {
        tester.view.physicalSize = const Size(1440, 1080);
        tester.view.devicePixelRatio = 2.0;
        addTearDown(tester.view.reset);

        final now = DateTime.now();
        db.saveSession(
          SessionSnapshot(
            id: 'qa-goal-1',
            agentProfileId: 'agy',
            workspacePath: '',
            title: 'Autonomous Goal Test',
            status: SessionStatus.idle,
            activityState: AgentActivityState.done,
            createdAt: now.subtract(const Duration(minutes: 3)),
            updatedAt: now.subtract(const Duration(minutes: 1)),
            configOptions: registry.capabilitiesFor('agy')!.configOptions,
            availableCommands: const [
              AvailableCommand(
                name: 'goal',
                description:
                    'Run until the specified goal is completely finished.',
                inputHint: '<task>',
              ),
              AvailableCommand(
                name: 'compact',
                description: 'Compact the conversation now.',
              ),
            ],
            entries: [
              UserPromptEntry(
                id: 'u-goal-1',
                timestamp: now.subtract(const Duration(minutes: 2)),
                text:
                    '/goal Fix all failing unit tests and verify Windows release build',
              ),
              AssistantMessageEntry(
                id: 'a-goal-1',
                timestamp: now.subtract(const Duration(minutes: 1)),
                text:
                    'All 54 unit tests pass and the Windows Release build succeeded with 0 analyzer issues.\n\n<!-- GOAL_COMPLETE -->',
                isStreaming: false,
                agentId: 'agy',
                modelId: 'gemini-4-neon',
                modelLabel: 'Gemini 4 Neon',
              ),
            ],
          ),
        );
        sessionManager.restoreFromDatabase();
        final goalSession = sessionManager.sessions.first;
        final composerController = TextEditingController();
        final composerFocus = FocusNode();
        addTearDown(() {
          composerController.dispose();
          composerFocus.dispose();
        });

        final key = GlobalKey();
        await tester.pumpWidget(
          RepaintBoundary(
            key: key,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: buildPolyglotTheme(
                brightness: Brightness.light,
                accentId: 'orbit',
              ),
              home: Scaffold(
                body: TranscriptView(
                  controller: goalSession,
                  composerController: composerController,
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

        // Enter Goal mode via `/goal ` so the screenshot shows BOTH the
        // transcript GOAL card + Goal completed badge AND the active Goal mode pill.
        await tester.tap(find.byType(TextField));
        await tester.enterText(find.byType(TextField), '/goal ');
        await tester.pumpAndSettle();

        expect(find.text('GOAL'), findsOneWidget);
        expect(find.text('Goal completed'), findsOneWidget);
        expect(find.text('Goal mode'), findsOneWidget);
        expect(find.textContaining('GOAL_COMPLETE'), findsNothing);

        await _captureIfRequested(
          tester,
          key,
          '14_light_goal_mode_transcript.png',
        );
      },
    );
  });
}
