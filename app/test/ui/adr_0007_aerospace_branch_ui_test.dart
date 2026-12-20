import 'dart:io';

import 'package:acp/acp.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot/agents/agent_profile.dart';
import 'package:polyglot/agents/agent_registry.dart';
import 'package:polyglot/agents/composer_attachment.dart';
import 'package:polyglot/infra/app_paths.dart';
import 'package:polyglot/infra/computer_use_engine.dart';
import 'package:polyglot/infra/json_store.dart';
import 'package:polyglot/infra/process_runner.dart';
import 'package:polyglot/l10n/l10n.dart';
import 'package:polyglot/services/app_settings.dart';
import 'package:polyglot/services/built_in_browser_service.dart';
import 'package:polyglot/services/computer_use_service.dart';
import 'package:polyglot/services/web_chip_yaml_plugin.dart';
import 'package:polyglot/session/agent_state_event.dart';
import 'package:polyglot/session/polyglot_db.dart';
import 'package:polyglot/session/session_controller.dart';
import 'package:polyglot/session/transcript_models.dart';
import 'package:polyglot/ui/design/polyglot_theme.dart';
import 'package:polyglot/ui/features/composer/composer_bar.dart';
import 'package:polyglot/ui/features/graph/turn_graph_tab.dart';
import 'package:polyglot/ui/features/settings/settings_dialog.dart';
import 'package:polyglot/ui/features/transcript/anchor_side_branches_strip.dart';
import 'package:polyglot/ui/features/transcript/tool_call_row.dart';

final class _NoopProcessRunner implements ProcessRunner {
  const _NoopProcessRunner();

  @override
  Future<String?> findExecutable(
    String command, {
    List<String> extraSearchPaths = const <String>[],
  }) async => '/bin/$command';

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

AgentProfile _profile(String id, String name, AgentProviderKind kind) =>
    AgentProfile(id: id, name: name, command: '$id-acp', providerKind: kind);

Widget _wrapApp(
  Widget child, {
  Brightness brightness = Brightness.dark,
  Locale locale = const Locale('en'),
}) => MaterialApp(
  locale: locale,
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
  theme: buildPolyglotTheme(brightness: brightness, accentId: 'supernova'),
  home: Scaffold(body: child),
);

void main() {
  final t0 = DateTime.utc(2026, 12, 16, 18, 0, 0);

  group('ADR 0007 Wave 2 Aerospace Branch UI Contracts', () {
    testWidgets(
      'AnchorSideBranchesStrip supports additive multi-branch adopt, batch land selected, side-by-side compare, and per-branch follow-up drafts',
      (tester) async {
        final adoptedCalls = <(String, bool)>[];
        List<String>? batchLandedIds;

        final branches = <SideBranch>[
          SideBranch(
            branchId: 'br-codex',
            anchorEntryId: 'u1',
            agentProfileId: 'codex',
            status: SideBranchStatus.active,
            mainlineEpoch: 0,
            createdAt: t0,
          ),
          SideBranch(
            branchId: 'br-agy',
            anchorEntryId: 'u1',
            agentProfileId: 'agy',
            status: SideBranchStatus.active,
            returnPolicy: BranchReturnPolicy.agentDecided,
            mainlineEpoch: 0,
            createdAt: t0,
          ),
        ];
        final entries = <TranscriptEntry>[
          UserPromptEntry(id: 'u1', timestamp: t0, text: 'Compare solutions'),
          AssistantMessageEntry(
            id: 'a-codex',
            timestamp: t0.add(const Duration(seconds: 1)),
            text: 'Codex modular proposal',
            isStreaming: false,
            agentId: 'codex',
            branchId: 'br-codex',
          ),
          AssistantMessageEntry(
            id: 'a-agy',
            timestamp: t0.add(const Duration(seconds: 2)),
            text: 'Antigravity zero-copy proposal',
            isStreaming: false,
            agentId: 'agy',
            branchId: 'br-agy',
          ),
        ];

        await tester.pumpWidget(
          _wrapApp(
            SizedBox(
              width: 720,
              child: SingleChildScrollView(
                child: AnchorSideBranchesStrip(
                  anchorEntryId: 'u1',
                  branches: branches,
                  allEntries: entries,
                  onAdopt: (id, {required switchAdopted}) =>
                      adoptedCalls.add((id, switchAdopted)),
                  onLandSelected: (ids) => batchLandedIds = ids,
                  onSendFollowup: (_, _) {},
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // 1. Per-branch follow-up drafts remain isolated across pill switches.
        await tester.enterText(
          find.byKey(const ValueKey<String>('anchor-branch-followup-br-codex')),
          'Codex-only draft',
        );
        await tester.tap(
          find.byKey(const ValueKey<String>('anchor-branch-pill-br-agy')),
        );
        await tester.pumpAndSettle();
        final agyField = tester.widget<TextField>(
          find.descendant(
            of: find.byKey(
              const ValueKey<String>('anchor-branch-followup-br-agy'),
            ),
            matching: find.byType(TextField),
          ),
        );
        expect(agyField.controller!.text, isEmpty);

        // 2. Side-by-side Compare renders both competing cards simultaneously.
        await tester.tap(
          find.byKey(const ValueKey<String>('anchor-branch-compare-toggle')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey<String>('anchor-branch-card-br-codex')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey<String>('anchor-branch-card-br-agy')),
          findsOneWidget,
        );

        // 3. Multi-select checkboxes + Land selected invokes batch land with both IDs.
        await tester.tap(
          find.byKey(const ValueKey<String>('anchor-branch-check-br-codex')),
        );
        await tester.tap(
          find.byKey(const ValueKey<String>('anchor-branch-check-br-agy')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey<String>('anchor-branches-land-selected')),
        );
        await tester.pumpAndSettle();
        expect(batchLandedIds, <String>['br-codex', 'br-agy']);

        // 4. Even when one sibling is already landed, primary action on the other
        //    is additive (`switchAdopted: false`), while overflow holds Replace adopted.
        final oneLanded = <SideBranch>[
          branches[0].copyWith(
            status: SideBranchStatus.landed,
            summaryEntryId: 'land-1',
          ),
          branches[1],
        ];
        await tester.pumpWidget(
          _wrapApp(
            SizedBox(
              width: 720,
              child: SingleChildScrollView(
                child: AnchorSideBranchesStrip(
                  anchorEntryId: 'u1',
                  branches: oneLanded,
                  allEntries: entries,
                  onAdopt: (id, {required switchAdopted}) =>
                      adoptedCalls.add((id, switchAdopted)),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(
          find.byKey(const ValueKey<String>('anchor-branch-adopt-br-agy')),
        );
        await tester.pumpAndSettle();
        expect(adoptedCalls.last, ('br-agy', false));

        await tester.tap(
          find.byKey(const ValueKey<String>('anchor-branch-more-br-agy')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Replace adopted'));
        await tester.pumpAndSettle();
        expect(adoptedCalls.last, ('br-agy', true));
      },
    );

    testWidgets(
      'ComposerBar BroadcastConfigTray supports Hero mode, 2-mode BranchReturnPolicy, and 1-round auto-exit vs sticky mode',
      (tester) async {
        final tmp = Directory.systemTemp.createTempSync('polyglot_bc_ui_');
        addTearDown(() {
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });
        final settings = SettingsService(
          store: JsonStore(filePath: p.join(tmp.path, 'settings.json')),
        );
        final db = PolyglotDatabase.inMemory();
        final registry = AgentRegistry(
          settingsService: settings,
          database: db,
          processRunner: const _NoopProcessRunner(),
        );
        final textCtrl = TextEditingController();
        final focusNode = FocusNode();
        addTearDown(() {
          textCtrl.dispose();
          focusNode.dispose();
          registry.dispose();
          settings.dispose();
          db.close();
        });

        final dispatches =
            <({
              String text,
              List<BroadcastTargetSlot> targets,
              bool autoLand,
              BranchReturnPolicy policy,
              bool singleRound,
              List<ComposerAttachment> attachments,
            })>[];

        await tester.pumpWidget(
          _wrapApp(
            SizedBox(
              width: 680,
              child: ComposerBar(
                controller: textCtrl,
                focusNode: focusNode,
                heroMode: true,
                agentId: 'agy',
                agentName: 'Antigravity',
                providerKind: AgentProviderKind.antigravity,
                agentRegistry: registry,
                isAgentReady: true,
                isBusy: false,
                workspacePath: '/tmp/acme/demo-app',
                recentWorkspaces: const [],
                defaultBroadcastSingleRound: true,
                defaultBranchReturnPolicy: BranchReturnPolicy.direct,
                onSubmit: (_, _) {},
                onStop: () {},
                onBroadcast:
                    (
                      text,
                      targets, {
                      required autoLand,
                      required returnPolicy,
                      required singleRound,
                      attachments = const <ComposerAttachment>[],
                    }) {
                      dispatches.add((
                        text: text,
                        targets: targets,
                        autoLand: autoLand,
                        policy: returnPolicy,
                        singleRound: singleRound,
                        attachments: attachments,
                      ));
                    },
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Broadcast toggle is available in Hero mode.
        await tester.tap(
          find.byKey(const ValueKey<String>('composer-broadcast-toggle')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey<String>('composer-broadcast-strip')),
          findsOneWidget,
        );

        // Only 2 modes are exposed: Merge to mainline & Open side branches, with inline description and no sticky toggle.
        expect(find.text('Merge to mainline'), findsOneWidget);
        expect(find.text('Open side branches'), findsOneWidget);
        expect(find.text('Agent decides'), findsNothing);
        expect(
          find.byKey(const ValueKey<String>('composer-broadcast-one-round')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey<String>('composer-broadcast-mode-hint')),
          findsOneWidget,
        );

        // Select "Open side branches" policy and submit -> always auto-exits broadcast mode (one-shot).
        await tester.tap(find.text('Open side branches'));
        await tester.pumpAndSettle();
        expect(
          find.text(
            'Isolated multi-turn threads; merge manually or let agents return',
          ),
          findsOneWidget,
        );
        textCtrl.text = 'Investigate memory layout';
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey<String>('composer-send-button')),
        );
        await tester.pumpAndSettle();

        expect(dispatches, hasLength(1));
        expect(dispatches.single.policy, BranchReturnPolicy.manual);
        expect(dispatches.single.autoLand, isFalse);
        expect(dispatches.single.singleRound, isTrue);
        expect(
          find.byKey(const ValueKey<String>('composer-broadcast-strip')),
          findsNothing,
        );

        // Re-open broadcast and submit a second round -> still auto-exits cleanly after sending.
        await tester.tap(
          find.byKey(const ValueKey<String>('composer-broadcast-toggle')),
        );
        await tester.pumpAndSettle();
        textCtrl.text = 'Second round broadcast';
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey<String>('composer-send-button')),
        );
        await tester.pumpAndSettle();

        expect(dispatches, hasLength(2));
        expect(dispatches.last.singleRound, isTrue);
        expect(
          find.byKey(const ValueKey<String>('composer-broadcast-strip')),
          findsNothing,
        );
      },
    );

    testWidgets(
      'SettingsDialog persists broadcastSingleRoundDefault, defaultBranchReturnPolicy, and agentAutonomousBranchingEnabled',
      (tester) async {
        tester.view.physicalSize = const Size(1440, 1000);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final tmp = Directory.systemTemp.createTempSync('polyglot_set_br_');
        addTearDown(() {
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });
        final settingsService = SettingsService(
          store: JsonStore(filePath: p.join(tmp.path, 'settings.json')),
        );
        final db = PolyglotDatabase.inMemory();
        const runner = _NoopProcessRunner();
        final registry = AgentRegistry(
          settingsService: settingsService,
          database: db,
          processRunner: runner,
        );
        final paths = AppPaths(appDataDir: tmp.path);
        final browserService = BuiltInBrowserService(
          settingsService: settingsService,
          paths: paths,
        );
        final cuService = ComputerUseService(
          settingsService: settingsService,
          paths: paths,
          processRunner: runner,
          engine: ComputerUseEngine(
            processRunner: runner,
            platformOverride: 'windows',
            windowsHelperPathOverride: p.join(tmp.path, 'none.exe'),
          ),
          isMacOverride: false,
        );
        final yamlManager = WebChipYamlPluginManager(
          pluginsDirPath: p.join(tmp.path, 'web-chips'),
        );
        addTearDown(() {
          yamlManager.dispose();
          cuService.dispose();
          browserService.dispose();
          registry.dispose();
          settingsService.dispose();
          db.close();
        });

        await tester.pumpWidget(
          _wrapApp(
            SettingsDialog(
              settingsService: settingsService,
              agentRegistry: registry,
              browserService: browserService,
              computerUseService: cuService,
              webChipYamlPluginManager: yamlManager,
              initialTab: SettingsTab.workspace,
            ),
          ),
        );
        await tester.pumpAndSettle();

        final section = find.byKey(
          const ValueKey<String>('settings-branching-section'),
        );
        await tester.scrollUntilVisible(
          section,
          300,
          scrollable: find.byType(Scrollable).last,
        );
        await tester.pumpAndSettle();
        expect(section, findsOneWidget);

        // Broadcast is always one-shot (no single-round toggle clutter in Settings)
        expect(
          find.byKey(const ValueKey<String>('settings-broadcast-single-round')),
          findsNothing,
        );

        // Switch default return policy -> Open side branches (2-mode UI #9)
        expect(find.text('Merge to mainline'), findsOneWidget);
        expect(find.text('Agent decides'), findsNothing);
        await tester.tap(find.text('Open side branches'));
        await tester.pumpAndSettle();
        expect(
          settingsService.settings.defaultBranchReturnPolicy,
          BranchReturnPolicy.manual,
        );

        // Toggle autonomous agent branching -> false
        await tester.tap(
          find.descendant(
            of: find.byKey(
              const ValueKey<String>('settings-agent-autonomous-branching'),
            ),
            matching: find.byType(GestureDetector),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          settingsService.settings.agentAutonomousBranchingEnabled,
          isFalse,
        );
      },
    );

    testWidgets(
      'TurnGraphTab supports click-to-jump, multi-select batch land, reset confirmation cancel, session switch reset, and Light/zh rendering',
      (tester) async {
        final bus = AgentStateEventBus();
        addTearDown(bus.dispose);

        final snap1 = SessionSnapshot(
          id: 'sess-ui-1',
          agentProfileId: 'codex',
          workspacePath: '/tmp/acme/demo-app',
          title: 'Session One',
          entries: <TranscriptEntry>[
            UserPromptEntry(id: 'u1', timestamp: t0, text: 'First anchor'),
            AssistantMessageEntry(
              id: 'b1-a',
              timestamp: t0.add(const Duration(seconds: 1)),
              text: 'Codex insight',
              isStreaming: false,
              agentId: 'codex',
              branchId: 'br-1',
            ),
            AssistantMessageEntry(
              id: 'b2-a',
              timestamp: t0.add(const Duration(seconds: 2)),
              text: 'Agy insight',
              isStreaming: false,
              agentId: 'agy',
              branchId: 'br-2',
            ),
            UserPromptEntry(
              id: 'u2',
              timestamp: t0.add(const Duration(seconds: 3)),
              text: 'Second turn',
            ),
          ],
          entriesLoaded: true,
          sideBranches: <SideBranch>[
            SideBranch(
              branchId: 'br-1',
              anchorEntryId: 'u1',
              agentProfileId: 'codex',
              status: SideBranchStatus.active,
              mainlineEpoch: 0,
              createdAt: t0,
            ),
            SideBranch(
              branchId: 'br-2',
              anchorEntryId: 'u1',
              agentProfileId: 'agy',
              status: SideBranchStatus.active,
              mainlineEpoch: 0,
              createdAt: t0,
            ),
          ],
          createdAt: t0,
          updatedAt: t0,
        );
        final snap2 = SessionSnapshot(
          id: 'sess-ui-2',
          agentProfileId: 'agy',
          workspacePath: '/tmp/acme/demo-app',
          title: 'Session Two',
          entries: <TranscriptEntry>[
            UserPromptEntry(id: 'u-other', timestamp: t0, text: 'Other thread'),
          ],
          entriesLoaded: true,
          createdAt: t0,
          updatedAt: t0,
        );

        final ctrl1 = SessionController.restored(
          snapshot: snap1,
          profile: _profile('codex', 'Codex', AgentProviderKind.codex),
          processRunner: const _NoopProcessRunner(),
          eventBus: bus,
        );
        final ctrl2 = SessionController.restored(
          snapshot: snap2,
          profile: _profile('agy', 'Antigravity', AgentProviderKind.antigravity),
          processRunner: const _NoopProcessRunner(),
          eventBus: bus,
        );
        addTearDown(() {
          ctrl1.dispose();
          ctrl2.dispose();
        });

        String? jumpedEntryId;

        await tester.pumpWidget(
          _wrapApp(
            SizedBox(
              width: 360,
              height: 680,
              child: TurnGraphTab(
                session: ctrl1,
                onSelectEntry: (id) => jumpedEntryId = id,
              ),
            ),
            brightness: Brightness.light,
          ),
        );
        await tester.pumpAndSettle();

        // 1. Clicking a mainline row invokes onSelectEntry jump callback.
        await tester.tap(find.byKey(const ValueKey<String>('tg-row-u1')));
        await tester.pumpAndSettle();
        expect(jumpedEntryId, 'u1');

        // 2. Turn 1 (u1) hides Reset completely (#16), while Turn 2 (u2) shows
        //    Reset and cancels cleanly when Cancel is tapped.
        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        await mouse.addPointer(location: Offset.zero);
        addTearDown(mouse.removePointer);
        await mouse.moveTo(
          tester.getCenter(find.byKey(const ValueKey<String>('tg-row-u1'))),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey<String>('tg-row-reset-u1')), findsNothing);

        await mouse.moveTo(
          tester.getCenter(find.byKey(const ValueKey<String>('tg-row-u2'))),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey<String>('tg-row-reset-u2')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey<String>('reset-confirm-cancel')),
        );
        await tester.pumpAndSettle();
        expect(ctrl1.state.mainlineEpoch, 0);

        // 3. Multi-select checkboxes + batch Land onto main lands BOTH branches atomically.
        await mouse.moveTo(
          tester.getCenter(
            find.byKey(const ValueKey<String>('tg-row-branch:br-1')),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey<String>('tg-check-br-1')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey<String>('tg-check-br-2')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey<String>('tg-batch-toolbar')),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const ValueKey<String>('tg-batch-land')));
        await tester.pumpAndSettle();

        expect(
          ctrl1.state.sideBranches
              .where((b) => b.status == SideBranchStatus.landed)
              .length,
          2,
        );

        // 4. Open inspector on br-1, then switch session -> inspector resets cleanly!
        await tester.tap(
          find.byKey(const ValueKey<String>('tg-row-branch:br-1')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey<String>('tg-branch-checkout')),
          findsOneWidget,
        );

        await tester.pumpWidget(
          _wrapApp(
            SizedBox(
              width: 360,
              height: 680,
              child: TurnGraphTab(session: ctrl2),
            ),
            brightness: Brightness.light,
            locale: const Locale('zh'),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey<String>('tg-branch-checkout')),
          findsNothing,
        );
        expect(find.textContaining('对话图'), findsOneWidget);
      },
    );

    testWidgets(
      'ToolCallRow renders bespoke Aerospace card for polyglot_branch_fanout with Open in Turn Graph action',
      (tester) async {
        String? openedBranchId;
        var openCount = 0;

        final entry = ToolCallEntry(
          id: 'tc-branch-1',
          toolCallId: 'call-branch-fanout',
          title: 'polyglot_app__polyglot_branch_fanout',
          kind: 'other',
          status: ToolCallStatus.completed,
          rawInput: const <String, Object?>{
            'targets': <Object?>[
              <String, Object?>{'agentProfileId': 'codex'},
              <String, Object?>{'agentProfileId': 'agy'},
            ],
            'returnPolicy': 'agent_decided',
            'prompt': 'Compare lock-free ring buffers',
          },
          rawOutput: const <String, Object?>{
            'branches': <Object?>[
              <String, Object?>{'branchId': 'br-fan-1'},
            ],
          },
          timestamp: t0,
        );

        await tester.pumpWidget(
          _wrapApp(
            SizedBox(
              width: 600,
              child: ToolCallRow(
                entry: entry,
                workspacePath: '/tmp/acme/demo-app',
                initialExpanded: true,
                onOpenTurnGraph: (_, branchId) {
                  openCount++;
                  openedBranchId = branchId;
                },
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('BRANCH'), findsOneWidget);
        expect(
          find.byKey(const ValueKey<String>('branch-tool-card-fanout')),
          findsOneWidget,
        );
        expect(find.text('codex'), findsOneWidget);
        expect(find.text('agy'), findsOneWidget);

        await tester.tap(
          find.byKey(const ValueKey<String>('branch-tool-open-graph')),
        );
        await tester.pumpAndSettle();
        expect(openCount, 1);
        expect(openedBranchId, 'br-fan-1');
      },
    );

    testWidgets(
      'TurnGraphTab renders 8 concurrent lanes with long titles and tags at ContextPanel.minWidth (280px) without overflow',
      (tester) async {
        final bus = AgentStateEventBus();
        addTearDown(bus.dispose);

        final branches = <SideBranch>[
          for (var i = 0; i < 8; i++)
            SideBranch(
              branchId: 'br-lane-$i',
              anchorEntryId: 'u1',
              agentProfileId: i.isEven ? 'codex' : 'agy',
              title: 'Security & Architecture Deep Audit #$i',
              tags: const <String>['architecture', 'performance'],
              status: i == 0
                  ? SideBranchStatus.landed
                  : SideBranchStatus.active,
              landedBy: i == 0 ? BranchLandedBy.agent : null,
              summaryEntryId: i == 0 ? 'land-0' : null,
              mainlineEpoch: 0,
              createdAt: t0,
            ),
        ];
        final entries = <TranscriptEntry>[
          UserPromptEntry(id: 'u1', timestamp: t0, text: 'Stress test 8 lanes'),
          for (var i = 0; i < 8; i++)
            AssistantMessageEntry(
              id: 'b-msg-$i',
              timestamp: t0.add(Duration(seconds: i + 1)),
              text: '### Proposal $i\n**Bold** summary with `code`',
              isStreaming: false,
              agentId: i.isEven ? 'codex' : 'agy',
              branchId: 'br-lane-$i',
            ),
          AssistantMessageEntry(
            id: 'land-0',
            timestamp: t0.add(const Duration(seconds: 20)),
            text: 'Landed proposal 0',
            isStreaming: false,
            agentId: 'codex',
            summaryOfBranchId: 'br-lane-0',
            landedBy: BranchLandedBy.agent,
          ),
        ];
        final ctrl = SessionController.restored(
          snapshot: SessionSnapshot(
            id: 'sess-narrow-8',
            agentProfileId: 'codex',
            workspacePath: '/tmp/acme/demo-app',
            title: 'Narrow 280px',
            entries: entries,
            entriesLoaded: true,
            sideBranches: branches,
            createdAt: t0,
            updatedAt: t0,
          ),
          profile: _profile('codex', 'Codex', AgentProviderKind.codex),
          processRunner: const _NoopProcessRunner(),
          eventBus: bus,
        );
        addTearDown(ctrl.dispose);

        await tester.pumpWidget(
          _wrapApp(
            SizedBox(
              width: 280,
              height: 600,
              child: TurnGraphTab(session: ctrl),
            ),
            brightness: Brightness.light,
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byType(TurnGraphTab), findsOneWidget);
        expect(find.textContaining('Proposal 0'), findsWidgets);
        expect(find.textContaining('###'), findsNothing);
      },
    );

    testWidgets(
      'ToolCallRow does not misclassify MCP schema JSON file reads as BRANCH cards',
      (tester) async {
        final readSchemaEntry = ToolCallEntry(
          id: 'tc-schema-read',
          toolCallId: 'call-read-schema',
          title: 'File /tmp/acme/mcp/polyglot_app/polyglot_branch_fanout.json',
          kind: 'read',
          status: ToolCallStatus.completed,
          locations: const <ToolCallLocation>[
            ToolCallLocation(
              path: '/tmp/acme/mcp/polyglot_app/polyglot_branch_fanout.json',
            ),
          ],
          timestamp: t0,
        );
        final jsonTitleOnlyEntry = ToolCallEntry(
          id: 'tc-schema-other',
          toolCallId: 'call-read-return',
          title: 'File /tmp/acme/mcp/polyglot_app/polyglot_branch_return.json',
          kind: 'other',
          status: ToolCallStatus.completed,
          timestamp: t0,
        );

        await tester.pumpWidget(
          _wrapApp(
            SizedBox(
              width: 600,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  ToolCallRow(
                    entry: readSchemaEntry,
                    workspacePath: '/tmp/acme/demo-app',
                    onPreviewFile: (_) {},
                  ),
                  ToolCallRow(
                    entry: jsonTitleOnlyEntry,
                    workspacePath: '/tmp/acme/demo-app',
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('BRANCH'), findsNothing);
        expect(
          find.byKey(const ValueKey<String>('branch-tool-card-fanout')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey<String>('branch-tool-card-returnBranch')),
          findsNothing,
        );
        expect(find.text('READ'), findsOneWidget);
      },
    );

    testWidgets(
      'TurnGraphTab localizes untitled side-branch labels (EN & ZH), preserves preview underscores, and renders Returned by agent without clipping at 420px',
      (tester) async {
        final bus = AgentStateEventBus();
        addTearDown(bus.dispose);

        final tmp = Directory.systemTemp.createTempSync('polyglot_tg_loc_');
        addTearDown(() {
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });
        final settingsService = SettingsService(
          store: JsonStore(filePath: p.join(tmp.path, 'settings.json')),
        );
        final db = PolyglotDatabase.inMemory();
        db.saveCustomAgentProfile(
          _profile('custom-deepseek', 'DeepSeek', AgentProviderKind.custom),
        );
        final reg = AgentRegistry(
          settingsService: settingsService,
          database: db,
          processRunner: const _NoopProcessRunner(),
        );
        addTearDown(() {
          reg.dispose();
          settingsService.dispose();
          db.close();
        });

        final ctrl = SessionController.restored(
          snapshot: SessionSnapshot(
            id: 'sess-loc-qa',
            agentProfileId: 'agy',
            workspacePath: '/tmp/acme/demo-app',
            title: 'Loc QA',
            entries: <TranscriptEntry>[
              UserPromptEntry(
                id: 'u1',
                timestamp: t0,
                text: 'Call `polyglot_branch_fanout` on this session',
              ),
              AssistantMessageEntry(
                id: 'b-agy-1',
                timestamp: t0.add(const Duration(seconds: 2)),
                text: 'Rust prevents data races.',
                isStreaming: false,
                agentId: 'agy',
                branchId: 'br-agy',
              ),
              AssistantMessageEntry(
                id: 'b-ds-1',
                timestamp: t0.add(const Duration(seconds: 3)),
                text: 'Ownership enforces memory safety.',
                isStreaming: false,
                agentId: 'custom-deepseek',
                branchId: 'br-ds',
              ),
              AssistantMessageEntry(
                id: 'land-1',
                timestamp: t0.add(const Duration(seconds: 4)),
                text: 'Merged Rust summary.',
                isStreaming: false,
                agentId: 'agy',
                summaryOfBranchId: 'br-agy',
                landedBy: BranchLandedBy.agent,
              ),
            ],
            entriesLoaded: true,
            sideBranches: <SideBranch>[
              SideBranch(
                branchId: 'br-agy',
                anchorEntryId: 'u1',
                agentProfileId: 'agy',
                status: SideBranchStatus.landed,
                landedBy: BranchLandedBy.agent,
                summaryEntryId: 'land-1',
                mainlineEpoch: 0,
                createdAt: t0,
              ),
              SideBranch(
                branchId: 'br-ds',
                anchorEntryId: 'u1',
                agentProfileId: 'custom-deepseek',
                status: SideBranchStatus.active,
                mainlineEpoch: 0,
                createdAt: t0.add(const Duration(seconds: 1)),
              ),
            ],
            createdAt: t0,
            updatedAt: t0,
          ),
          profile: _profile('agy', 'Antigravity', AgentProviderKind.antigravity),
          processRunner: const _NoopProcessRunner(),
          eventBus: bus,
        );
        addTearDown(ctrl.dispose);

        // 1. Dark EN at 420px: friendly localized names, no raw IDs, snake_case
        //    underscores intact, and full `Returned by agent` pill without clipping.
        await tester.pumpWidget(
          _wrapApp(
            SizedBox(
              width: 420,
              height: 600,
              child: TurnGraphTab(session: ctrl, agentRegistry: reg),
            ),
            brightness: Brightness.dark,
            locale: const Locale('en'),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.textContaining('Antigravity · Side branch'), findsOneWidget);
        expect(find.textContaining('DeepSeek · Side branch'), findsOneWidget);
        expect(find.textContaining('agy branch'), findsNothing);
        expect(find.textContaining('custom-deepseek branch'), findsNothing);
        expect(find.textContaining('polyglot_branch_fanout'), findsOneWidget);

        final returnedPill = find.text('Returned by agent');
        expect(returnedPill, findsWidgets);
        final pillRender = tester.renderObject<RenderParagraph>(
          returnedPill.first,
        );
        expect(pillRender.didExceedMaxLines, isFalse);

        // 2. Light ZH at 420px: zero untranslated English `branch` strings.
        await tester.pumpWidget(
          _wrapApp(
            SizedBox(
              width: 420,
              height: 600,
              child: TurnGraphTab(session: ctrl, agentRegistry: reg),
            ),
            brightness: Brightness.light,
            locale: const Locale('zh'),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.textContaining('Antigravity · 侧分支'), findsOneWidget);
        expect(find.textContaining('DeepSeek · 侧分支'), findsOneWidget);
        expect(find.textContaining('agy branch'), findsNothing);
        expect(find.textContaining('custom-deepseek branch'), findsNothing);
      },
    );
  });
}
