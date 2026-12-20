import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot/agents/agent_profile.dart';
import 'package:polyglot/infra/process_runner.dart';
import 'package:polyglot/session/agent_state_event.dart';
import 'package:polyglot/session/polyglot_db.dart';
import 'package:polyglot/session/session_controller.dart';
import 'package:polyglot/session/transcript_models.dart';
import 'package:polyglot/session/turn_graph_layout.dart';
import 'package:polyglot/ui/design/polyglot_theme.dart';
import 'package:polyglot/ui/features/graph/turn_graph_tab.dart';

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
  final baseTs = DateTime.utc(2026, 12, 16, 14, 0, 0);

  group('ADR 0007 M2: Broadcast, Landing, Peek & Flutter Turn Graph V1', () {
    test(
      'SessionController enforces max_fanout_depth=1, worktree bypass guard, and supports broadcast, land, prune, and peek',
      () async {
        final dir = await Directory.systemTemp.createTemp('polyglot_m2_ctrl_');
        addTearDown(() async {
          if (await dir.exists()) await dir.delete(recursive: true);
        });
        final db = PolyglotDatabase.open(p.join(dir.path, 'polyglot.db'));
        addTearDown(db.close);

        final bus = AgentStateEventBus();
        addTearDown(bus.dispose);

        final initial = SessionSnapshot(
          id: 'sess-m2-ctrl',
          agentProfileId: 'codex',
          workspacePath: '/tmp/acme/demo-app',
          title: 'M2 Session',
          entries: <TranscriptEntry>[
            UserPromptEntry(
              id: 'u0',
              timestamp: baseTs,
              text: 'Initial prompt for acme/demo-app',
            ),
          ],
          entriesLoaded: true,
          createdAt: baseTs,
          updatedAt: baseTs,
        );
        db.saveSession(initial);

        final ctrl = SessionController.restored(
          snapshot: initial,
          profile: _demoProfile(),
          processRunner: _NoopProcessRunner(),
          eventBus: bus,
          database: db,
        );
        addTearDown(ctrl.dispose);

        // Guard 1: max_fanout_depth = 1.
        await expectLater(
          ctrl.broadcastPrompt(
            prompt: 'Nested fanout',
            targets: const <BranchTargetSpec>[
              BranchTargetSpec(agentProfileId: 'agy'),
            ],
            fanoutDepth: 1,
          ),
          throwsStateError,
        );

        // Guard 2: worktree requires bypassPermissions=true.
        await expectLater(
          ctrl.broadcastPrompt(
            prompt: 'Write without bypass',
            targets: const <BranchTargetSpec>[
              BranchTargetSpec(
                agentProfileId: 'codex',
                worktreePath: '/tmp/acme/wt-1',
                bypassPermissions: false,
              ),
            ],
          ),
          throwsStateError,
        );

        // Broadcast to 3 models.
        final created = await ctrl.broadcastPrompt(
          prompt: 'Compare architectures',
          targets: const <BranchTargetSpec>[
            BranchTargetSpec(agentProfileId: 'codex'),
            BranchTargetSpec(agentProfileId: 'agy'),
            BranchTargetSpec(agentProfileId: 'deepseek'),
          ],
        );
        expect(created, hasLength(3));
        expect(ctrl.state.sideBranches, hasLength(3));

        // Deterministic layout assigns Lane 0 to mainline and Lanes 1..3 to side branches.
        final layout = computeTurnGraphLayout(ctrl.state);
        expect(layout.laneCount, 4);
        expect(
          layout.nodes
              .where((n) => n.kind == TurnGraphNodeKind.sideBranch)
              .map((n) => n.lane),
          <int>[1, 2, 3],
        );

        // Land first branch with concise return summary.
        final landed = await ctrl.landBranch(
          branchId: created[0].branchId,
          summaryText: 'Codex verified zero-copy boundary.',
        );
        expect(landed, isNotNull);
        expect(landed!.directInserted, isFalse);
        expect(
          ctrl.state.sideBranches.first.status,
          SideBranchStatus.landed,
        );

        // Prune second branch.
        final pruned = await ctrl.pruneBranch(branchId: created[1].branchId);
        expect(pruned, isTrue);
        expect(
          ctrl.state.sideBranches[1].status,
          SideBranchStatus.detached,
        );

        // Peek from third branch sees landed summary in mainline delta and codex in sibling index.
        final peek = await ctrl.peekBranch(branchId: created[2].branchId);
        expect(peek.mainlineDelta, hasLength(1));
        expect(
          peek.siblingSummaries.any(
            (s) =>
                s.branchId == created[0].branchId &&
                s.status == SideBranchStatus.landed,
          ),
          isTrue,
        );
        expect(
          peek.siblingSummaries.any((s) => s.branchId == created[1].branchId),
          isFalse,
        );
      },
    );

    testWidgets(
      'TurnGraphTab renders hybrid CustomPainter rail + native rows and executes Fork, Adopt, Prune, Reset, and Undo',
      (tester) async {
        final bus = AgentStateEventBus();
        addTearDown(bus.dispose);

        final snapshot = SessionSnapshot(
          id: 'sess-m2-widget',
          agentProfileId: 'codex',
          workspacePath: '/tmp/acme/demo-app',
          title: 'Turn Graph Widget',
          entries: <TranscriptEntry>[
            UserPromptEntry(
              id: 'u1',
              timestamp: baseTs,
              text: 'Anchor question',
            ),
            AssistantMessageEntry(
              id: 'b1-msg',
              timestamp: baseTs.add(const Duration(seconds: 1)),
              text: 'Concise branch answer',
              isStreaming: false,
              agentId: 'agy',
              branchId: 'br-agy',
            ),
            UserPromptEntry(
              id: 'u2',
              timestamp: baseTs.add(const Duration(seconds: 2)),
              text: 'Follow-up turn',
            ),
          ],
          entriesLoaded: true,
          sideBranches: <SideBranch>[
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
                width: 420,
                height: 640,
                child: TurnGraphTab(session: ctrl),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.textContaining('EPOCH 0'), findsOneWidget);
        expect(find.textContaining('Antigravity · Side branch'), findsOneWidget);
        expect(find.byType(CustomPaint), findsWidgets);

        // Select side-branch row to reveal its actions, then Adopt onto main.
        await tester.tap(find.byKey(const ValueKey<String>('tg-row-branch:br-agy')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey<String>('tg-row-adopt-br-agy')),
        );
        await tester.pumpAndSettle();
        expect(ctrl.state.sideBranches.single.status, SideBranchStatus.landed);
        expect(find.textContaining('Landed ·'), findsOneWidget);

        // Turn 1 (u1) hides Reset (#16); hover Turn 2 (u2) to reveal Reset, confirm, then Undo.
        final gesture = await tester.createGesture(
          kind: PointerDeviceKind.mouse,
        );
        await gesture.addPointer(location: Offset.zero);
        addTearDown(gesture.removePointer);
        await gesture.moveTo(
          tester.getCenter(find.byKey(const ValueKey<String>('tg-row-u1'))),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey<String>('tg-row-reset-u1')),
          findsNothing,
        );

        await gesture.moveTo(
          tester.getCenter(find.byKey(const ValueKey<String>('tg-row-u2'))),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const ValueKey<String>('tg-row-reset-u2')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey<String>('reset-confirm-proceed')),
        );
        await tester.pumpAndSettle();
        expect(ctrl.state.mainlineEpoch, 1);
        expect(find.textContaining('EPOCH 1'), findsOneWidget);
        expect(find.byKey(const ValueKey<String>('tg-undo-reset')), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey<String>('tg-undo-reset')));
        await tester.pumpAndSettle();
        expect(ctrl.state.mainlineEpoch, 0);
        expect(find.textContaining('EPOCH 0'), findsOneWidget);
      },
    );

    test(
      'four-state pagination projection collapses completed older branches without inflating lanes',
      () {
        final now = DateTime.utc(2026, 12, 17, 12);
        final snap = SessionSnapshot(
          id: 'sess-paginated-graph',
          agentProfileId: 'agy',
          workspacePath: '',
          createdAt: now,
          updatedAt: now,
          hasMoreBefore: true,
          entries: <TranscriptEntry>[
            UserPromptEntry(id: 'u_tail', timestamp: now, text: 'Latest'),
            AssistantMessageEntry(
              id: 'land_cross',
              timestamp: now,
              text: 'Cross-page landed reply',
              agentId: 'codex',
              summaryOfBranchId: 'br_cross',
              landedBy: BranchLandedBy.auto,
              isStreaming: false,
            ),
          ],
          sideBranches: <SideBranch>[
            for (var i = 0; i < 20; i++)
              SideBranch(
                branchId: 'br_old_$i',
                anchorEntryId: 'u_old_${i ~/ 2}',
                agentProfileId: i.isEven ? 'codex' : 'agy',
                status: SideBranchStatus.landed,
                summaryEntryId: 'land_old_$i',
                createdAt: now,
              ),
            SideBranch(
              branchId: 'br_cross',
              anchorEntryId: 'u_old_anchor',
              agentProfileId: 'codex',
              status: SideBranchStatus.landed,
              summaryEntryId: 'land_cross',
              createdAt: now,
            ),
            SideBranch(
              branchId: 'br_active_1',
              anchorEntryId: 'u_old_active',
              agentProfileId: 'agy',
              status: SideBranchStatus.active,
              createdAt: now,
            ),
            SideBranch(
              branchId: 'br_active_2',
              anchorEntryId: 'u_old_active',
              agentProfileId: 'codex',
              status: SideBranchStatus.active,
              createdAt: now,
            ),
          ],
        );

        final layout = computeTurnGraphLayout(snap);
        expect(layout.laneCount, 2);
        final summaryNode = layout.nodes.firstWhere(
          (n) => n.id == 'synthetic-anchor:earlier-history',
        );
        expect(summaryNode.collapsedBranchCount, 20);
        final crossNode = layout.nodes.firstWhere((n) => n.id == 'land_cross');
        expect(crossNode.hasCrossPageContinuation, isTrue);
        expect(crossNode.crossPageBranchIds, <String>['br_cross']);
        final active1 = layout.nodes.firstWhere(
          (n) => n.id == 'branch:br_active_1',
        );
        final active2 = layout.nodes.firstWhere(
          (n) => n.id == 'branch:br_active_2',
        );
        expect(active1.lane, 1);
        expect(active2.lane, 1);
      },
    );

    test(
      'PolyglotDatabase cold-restore normalizes orphaned running side branches to idle',
      () async {
        final dir = await Directory.systemTemp.createTemp('polyglot_cold_br_');
        addTearDown(() async {
          if (await dir.exists()) await dir.delete(recursive: true);
        });
        final db = PolyglotDatabase.open(p.join(dir.path, 'polyglot.db'));
        addTearDown(db.close);

        final snap = SessionSnapshot(
          id: 'sess-cold-running',
          agentProfileId: 'codex',
          workspacePath: '/tmp/repo',
          title: 'Cold restore test',
          entriesLoaded: true,
          createdAt: baseTs,
          updatedAt: baseTs,
          entries: <TranscriptEntry>[
            UserPromptEntry(id: 'u1', timestamp: baseTs, text: 'hello'),
          ],
          sideBranches: <SideBranch>[
            SideBranch(
              branchId: 'br_zombie',
              anchorEntryId: 'u1',
              agentProfileId: 'custom-deepseek',
              status: SideBranchStatus.active,
              turnStatus: BranchTurnStatus.running,
              createdAt: baseTs,
            ),
            SideBranch(
              branchId: 'br_err',
              anchorEntryId: 'u1',
              agentProfileId: 'agy',
              status: SideBranchStatus.active,
              turnStatus: BranchTurnStatus.error,
              createdAt: baseTs,
            ),
          ],
        );
        db.saveSession(snap);

        final restored = db.loadAllSessions();
        expect(restored, hasLength(1));
        final zombie = restored.single.sideBranches.firstWhere(
          (b) => b.branchId == 'br_zombie',
        );
        final err = restored.single.sideBranches.firstWhere(
          (b) => b.branchId == 'br_err',
        );
        expect(zombie.turnStatus, BranchTurnStatus.idle);
        expect(err.turnStatus, BranchTurnStatus.error);
      },
    );
  });
}
