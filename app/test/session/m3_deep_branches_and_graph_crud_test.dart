import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot/agents/agent_profile.dart';
import 'package:polyglot/infra/process_runner.dart';
import 'package:polyglot/session/agent_state_event.dart';
import 'package:polyglot/session/polyglot_db.dart';
import 'package:polyglot/session/session_controller.dart';
import 'package:polyglot/session/transcript_models.dart';
import 'package:polyglot/ui/design/polyglot_theme.dart';
import 'package:polyglot/ui/features/graph/turn_graph_tab.dart';
import 'package:polyglot/ui/features/transcript/anchor_side_branches_strip.dart';

final class _NoopProcessRunner implements ProcessRunner {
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

AgentProfile _demoProfile() => const AgentProfile(
  id: 'codex',
  name: 'Codex',
  command: 'codex-acp',
  providerKind: AgentProviderKind.codex,
);

void main() {
  final baseTs = DateTime.utc(2026, 12, 17, 0, 15, 0);

  group('ADR 0007 M3: Deep Side Branches, Peer Reads & Full Turn Graph CRUD', () {
    test(
      'SessionController supports multi-turn follow-ups, re-landing in place, switch-adopted, peer peek, curation, and restore',
      () async {
        final dir = await Directory.systemTemp.createTemp('polyglot_m3_ctrl_');
        addTearDown(() async {
          if (await dir.exists()) await dir.delete(recursive: true);
        });
        final db = PolyglotDatabase.open(p.join(dir.path, 'polyglot.db'));
        addTearDown(db.close);

        final bus = AgentStateEventBus();
        addTearDown(bus.dispose);

        final snapshot = SessionSnapshot(
          id: 'sess-m3-ctrl',
          agentProfileId: 'codex',
          workspacePath: '/tmp/acme/demo-app',
          title: 'M3 Controller',
          entries: <TranscriptEntry>[
            UserPromptEntry(
              id: 'u1',
              timestamp: baseTs,
              text: 'Design cache eviction for acme/demo-app',
            ),
            AssistantMessageEntry(
              id: 'b-codex-1',
              timestamp: baseTs.add(const Duration(seconds: 1)),
              text: 'Codex LRU plan',
              isStreaming: false,
              agentId: 'codex',
              branchId: 'br-codex',
            ),
            AssistantMessageEntry(
              id: 'b-agy-1',
              timestamp: baseTs.add(const Duration(seconds: 2)),
              text: 'Agy W-TinyLFU plan',
              isStreaming: false,
              agentId: 'agy',
              branchId: 'br-agy',
            ),
          ],
          entriesLoaded: true,
          sideBranches: <SideBranch>[
            SideBranch(
              branchId: 'br-codex',
              anchorEntryId: 'u1',
              agentProfileId: 'codex',
              status: SideBranchStatus.active,
              mainlineEpoch: 0,
              createdAt: baseTs,
            ),
            SideBranch(
              branchId: 'br-agy',
              anchorEntryId: 'u1',
              agentProfileId: 'agy',
              status: SideBranchStatus.active,
              mainlineEpoch: 0,
              createdAt: baseTs,
            ),
          ],
          createdAt: baseTs,
          updatedAt: baseTs,
        );
        db.saveSession(snapshot);

        final ctrl = SessionController.restored(
          snapshot: snapshot,
          profile: _demoProfile(),
          processRunner: _NoopProcessRunner(),
          eventBus: bus,
          database: db,
        );
        addTearDown(ctrl.dispose);

        // 1. Multi-turn follow-up inside br-codex.
        final sent = await ctrl.sendBranchPrompt(
          branchId: 'br-codex',
          prompt: 'Analyze memory overhead',
        );
        expect(sent, isTrue);

        // 2. Peer-awareness read from br-agy inspecting br-codex entries.
        final peerPeek = await ctrl.peekBranch(
          branchId: 'br-agy',
          readBranchId: 'br-codex',
        );
        expect(peerPeek.peerEntries, hasLength(2));
        expect(
          peerPeek.peerEntries.last,
          isA<UserPromptEntry>().having(
            (e) => e.text,
            'text',
            'Analyze memory overhead',
          ),
        );

        // 3. Land br-codex, then re-land in place.
        final land1 = await ctrl.landBranch(
          branchId: 'br-codex',
          summaryText: 'Codex LRU v1',
          disposeUpstream: false,
        );
        expect(land1, isNotNull);
        expect(land1!.replacedExisting, isFalse);

        final reland = await ctrl.landBranch(
          branchId: 'br-codex',
          summaryText: 'Codex LRU v2 refined',
          disposeUpstream: false,
        );
        expect(reland, isNotNull);
        expect(reland!.summaryEntryId, land1.summaryEntryId);
        expect(reland.replacedExisting, isTrue);

        // 4. Switch adopted to sibling br-agy -> replaces mainline entry & reactivates br-codex.
        final sw = await ctrl.landBranch(
          branchId: 'br-agy',
          summaryText: 'Switched to Agy W-TinyLFU',
          switchAdopted: true,
          disposeUpstream: false,
        );
        expect(sw, isNotNull);
        expect(sw!.summaryEntryId, land1.summaryEntryId);
        expect(sw.replacedExisting, isTrue);
        expect(
          ctrl.state.sideBranches
              .firstWhere((b) => b.branchId == 'br-codex')
              .status,
          SideBranchStatus.active,
        );
        expect(
          ctrl.state.sideBranches
              .firstWhere((b) => b.branchId == 'br-agy')
              .status,
          SideBranchStatus.landed,
        );

        // 5. Curate br-agy (rename, pin, tags) and verify SQLite round-trip.
        await ctrl.updateBranch(
          branchId: 'br-agy',
          title: 'TinyLFU Winner',
          pinned: true,
          tags: const <String>['perf', 'adopted'],
        );
        final reloaded = db.loadAllSessions().single;
        final agySaved = reloaded.sideBranches.firstWhere(
          (b) => b.branchId == 'br-agy',
        );
        expect(agySaved.title, 'TinyLFU Winner');
        expect(agySaved.pinned, isTrue);
        expect(agySaved.tags, const <String>['perf', 'adopted']);

        // 6. Prune br-codex, then Restore (Undo prune).
        expect(await ctrl.pruneBranch(branchId: 'br-codex'), isTrue);
        expect(
          ctrl.state.sideBranches
              .firstWhere((b) => b.branchId == 'br-codex')
              .status,
          SideBranchStatus.detached,
        );
        expect(await ctrl.restoreBranch(branchId: 'br-codex'), isTrue);
        expect(
          ctrl.state.sideBranches
              .firstWhere((b) => b.branchId == 'br-codex')
              .status,
          SideBranchStatus.active,
        );
      },
    );

    testWidgets(
      'TurnGraphTab supports M3 filtering, pin/rename/tag curation, checkout follow-up, switch-adopted, and restore',
      (tester) async {
        final bus = AgentStateEventBus();
        addTearDown(bus.dispose);

        final snapshot = SessionSnapshot(
          id: 'sess-m3-ui',
          agentProfileId: 'codex',
          workspacePath: '/tmp/acme/demo-app',
          title: 'M3 Widget',
          entries: <TranscriptEntry>[
            UserPromptEntry(
              id: 'u1',
              timestamp: baseTs,
              text: 'Choose storage layout',
            ),
            AssistantMessageEntry(
              id: 'b-codex-1',
              timestamp: baseTs.add(const Duration(seconds: 1)),
              text: 'Codex SQLite layout',
              isStreaming: false,
              agentId: 'codex',
              branchId: 'br-codex',
            ),
            AssistantMessageEntry(
              id: 'b-agy-1',
              timestamp: baseTs.add(const Duration(seconds: 2)),
              text: 'Agy WAL layout',
              isStreaming: false,
              agentId: 'agy',
              branchId: 'br-agy',
            ),
            AssistantMessageEntry(
              id: 'land-1',
              timestamp: baseTs.add(const Duration(seconds: 3)),
              text: 'Codex SQLite layout',
              isStreaming: false,
              agentId: 'codex',
              summaryOfBranchId: 'br-codex',
            ),
          ],
          entriesLoaded: true,
          sideBranches: <SideBranch>[
            SideBranch(
              branchId: 'br-codex',
              anchorEntryId: 'u1',
              agentProfileId: 'codex',
              status: SideBranchStatus.landed,
              summaryEntryId: 'land-1',
              mainlineEpoch: 0,
              createdAt: baseTs,
            ),
            SideBranch(
              branchId: 'br-agy',
              anchorEntryId: 'u1',
              agentProfileId: 'agy',
              status: SideBranchStatus.active,
              mainlineEpoch: 0,
              createdAt: baseTs,
            ),
          ],
          createdAt: baseTs,
          updatedAt: baseTs,
        );

        final ctrl = SessionController.restored(
          snapshot: snapshot,
          profile: _demoProfile(),
          processRunner: _NoopProcessRunner(),
          eventBus: bus,
        );
        addTearDown(ctrl.dispose);

        await tester.pumpWidget(
          MaterialApp(
            theme: buildPolyglotTheme(
              brightness: Brightness.dark,
              accentId: 'supernova',
            ),
            home: Scaffold(
              body: SizedBox(
                width: 440,
                height: 760,
                child: TurnGraphTab(session: ctrl),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Select br-agy row to open inspector & reveal row overflow menu.
        await tester.tap(
          find.byKey(const ValueKey<String>('tg-row-branch:br-agy')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey<String>('tg-branch-checkout')),
          findsOneWidget,
        );

        // Pin + Rename/Tag agy branch via row More menu.
        await tester.tap(
          find.byKey(const ValueKey<String>('tg-row-more-br-agy')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Pin branch'));
        await tester.pumpAndSettle();
        expect(
          ctrl.state.sideBranches
              .firstWhere((b) => b.branchId == 'br-agy')
              .pinned,
          isTrue,
        );

        await tester.tap(
          find.byKey(const ValueKey<String>('tg-row-more-br-agy')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Rename & tag'));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const ValueKey<String>('tg-edit-title')),
          'WAL Proposal',
        );
        await tester.enterText(
          find.byKey(const ValueKey<String>('tg-edit-tags')),
          'storage, wal',
        );
        await tester.tap(find.byKey(const ValueKey<String>('tg-edit-save')));
        await tester.pumpAndSettle();
        expect(find.textContaining('WAL Proposal'), findsWidgets);
        expect(find.textContaining('#storage'), findsOneWidget);

        // Send multi-turn follow-up inside the checked-out WAL Proposal inspector.
        await tester.enterText(
          find.byKey(const ValueKey<String>('tg-followup-input')),
          'Check checkpoint latency',
        );
        await tester.tap(find.byKey(const ValueKey<String>('tg-followup-send')));
        await tester.pumpAndSettle();
        expect(
          ctrl.state.entries.any(
            (e) =>
                e is UserPromptEntry &&
                e.branchId == 'br-agy' &&
                e.text == 'Check checkpoint latency',
          ),
          isTrue,
        );

        // Explicitly replace adopted sibling br-codex with br-agy via overflow menu.
        await tester.tap(
          find.byKey(const ValueKey<String>('tg-row-more-br-agy')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Replace adopted'));
        await tester.pumpAndSettle();
        expect(
          ctrl.state.sideBranches
              .firstWhere((b) => b.branchId == 'br-agy')
              .status,
          SideBranchStatus.landed,
        );
        expect(
          ctrl.state.sideBranches
              .firstWhere((b) => b.branchId == 'br-codex')
              .status,
          SideBranchStatus.active,
        );

        // Filter to Pinned-only hides unpinned codex branch.
        await tester.tap(find.text('Pinned'));
        await tester.pumpAndSettle();
        expect(find.textContaining('WAL Proposal'), findsWidgets);
        expect(find.textContaining('Codex · Side branch'), findsNothing);
      },
    );

    testWidgets(
      'AnchorSideBranchesStrip keeps ThoughtEntry collapsed by default and adopts cleanly',
      (tester) async {
        final t0 = DateTime.utc(2026, 12, 17, 2, 0);
        String? adoptedId;
        bool? adoptedSwitch;

        final branches = <SideBranch>[
          SideBranch(
            branchId: 'br-ds',
            anchorEntryId: 'u1',
            agentProfileId: 'custom-deepseek',
            status: SideBranchStatus.active,
            mainlineEpoch: 0,
            createdAt: t0,
            updatedAt: t0,
          ),
        ];
        final entries = <TranscriptEntry>[
          UserPromptEntry(id: 'u1', timestamp: t0, text: 'hi'),
          ThoughtEntry(
            id: 'th-1',
            timestamp: t0,
            startedAt: t0,
            text: 'SECRET_INTERNAL_REASONING_SHOULD_STAY_COLLAPSED',
            completedAt: t0,
            branchId: 'br-ds',
          ),
          AssistantMessageEntry(
            id: 'a-1',
            timestamp: t0,
            text: 'Visible branch reply text',
            isStreaming: false,
            agentId: 'custom-deepseek',
            branchId: 'br-ds',
          ),
        ];

        await tester.pumpWidget(
          MaterialApp(
            theme: buildPolyglotTheme(
              brightness: Brightness.dark,
              accentId: 'supernova',
            ),
            home: Scaffold(
              body: SizedBox(
                width: 600,
                child: AnchorSideBranchesStrip(
                  anchorEntryId: 'u1',
                  branches: branches,
                  allEntries: entries,
                  onAdopt: (id, {required switchAdopted}) {
                    adoptedId = id;
                    adoptedSwitch = switchAdopted;
                  },
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Reply is visible in the isolated card, while ThoughtEntry stays collapsed.
        expect(find.text('Visible branch reply text'), findsOneWidget);
        expect(
          find.textContaining('SECRET_INTERNAL_REASONING_SHOULD_STAY_COLLAPSED'),
          findsNothing,
        );

        // Expanding Thought reveals it on demand.
        await tester.tap(
          find.byKey(const ValueKey<String>('branch-thought-toggle-th-1')),
        );
        await tester.pumpAndSettle();
        expect(
          find.textContaining('SECRET_INTERNAL_REASONING_SHOULD_STAY_COLLAPSED'),
          findsOneWidget,
        );

        // Clicking Adopt invokes onAdopt with switchAdopted=false.
        await tester.tap(
          find.byKey(const ValueKey<String>('anchor-branch-adopt-br-ds')),
        );
        await tester.pumpAndSettle();
        expect(adoptedId, 'br-ds');
        expect(adoptedSwitch, isFalse);
      },
    );
  });
}
