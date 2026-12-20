import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot/agents/agent_profile.dart';
import 'package:polyglot/infra/process_runner.dart';
import 'package:polyglot/session/agent_state_event.dart';
import 'package:polyglot/session/hub_session_mapper.dart';
import 'package:polyglot/session/polyglot_db.dart';
import 'package:polyglot/session/session_controller.dart';
import 'package:polyglot/session/transcript_models.dart';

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
  final baseTs = DateTime.utc(2026, 12, 16, 12, 0, 0);

  group('ADR 0007 M1: Linear Mainline, Side Branches & Reset Foundation', () {
    test(
      'PolyglotDatabase persists mainlineEpoch, sideBranches, branchHandles, affinities, tombstones, and FTS5 visibility',
      () async {
        final dir = await Directory.systemTemp.createTemp('polyglot_m1_db_');
        addTearDown(() async {
          if (await dir.exists()) await dir.delete(recursive: true);
        });
        final db = PolyglotDatabase.open(p.join(dir.path, 'polyglot.db'));
        addTearDown(db.close);

        final e1 = UserPromptEntry(
          id: 'e1',
          timestamp: baseTs,
          text: 'Inspect alpha deployment topology',
        );
        final e2 = AssistantMessageEntry(
          id: 'e2',
          timestamp: baseTs.add(const Duration(seconds: 2)),
          text: 'Alpha topology verified',
          isStreaming: false,
          agentId: 'codex',
          summaryOfBranchId: 'br-review-1',
        );
        final e3 = UserPromptEntry(
          id: 'e3',
          timestamp: baseTs.add(const Duration(seconds: 5)),
          text: 'Explore ephemeral canary rollback plan',
        );
        final brEntry = AssistantMessageEntry(
          id: 'e-br-1',
          timestamp: baseTs.add(const Duration(seconds: 6)),
          text: 'Canary branch notes for acme/demo-app',
          isStreaming: false,
          agentId: 'agy',
          branchId: 'br-canary-1',
        );

        final branch = SideBranch(
          branchId: 'br-canary-1',
          anchorEntryId: 'e3',
          agentProfileId: 'agy',
          status: SideBranchStatus.active,
          mainlineEpoch: 1,
          title: 'Canary branch',
          summaryEntryId: 'e2',
          createdAt: baseTs.add(const Duration(seconds: 5)),
        );
        const handle = BranchHandle(
          branchId: 'br-canary-1',
          agentProfileId: 'agy',
          acpSessionId: 'upstream-agy-example0001',
          mainlineEpoch: 1,
          syncedEntryCount: 4,
          syncedUpToEntryId: 'e-br-1',
          status: BranchHandleStatus.active,
        );

        final initial = SessionSnapshot(
          id: 'sess-m1-db',
          agentProfileId: 'codex',
          workspacePath: '/tmp/acme/demo-app',
          title: 'M1 DB round-trip',
          entries: <TranscriptEntry>[e1, e2, e3, brEntry],
          entriesLoaded: true,
          mainlineEpoch: 1,
          sideBranches: <SideBranch>[branch],
          branchHandles: const <BranchHandle>[handle],
          providerSessions: const <String, ProviderSessionAffinity>{
            'codex': ProviderSessionAffinity(
              acpSessionId: 'upstream-codex-example0001',
              syncedEntryCount: 3,
              branchId: 'main',
              mainlineEpoch: 1,
              syncedUpToEntryId: 'e3',
              invalidated: false,
            ),
          },
          createdAt: baseTs,
          updatedAt: baseTs,
        );

        db.saveSession(initial);

        final loaded = db.loadAllSessions().single;
        expect(loaded.mainlineEpoch, 1);
        expect(loaded.sideBranches, hasLength(1));
        expect(loaded.sideBranches.single.branchId, 'br-canary-1');
        expect(loaded.sideBranches.single.anchorEntryId, 'e3');
        expect(loaded.branchHandles, hasLength(1));
        expect(
          loaded.branchHandles.single.acpSessionId,
          'upstream-agy-example0001',
        );
        expect(loaded.providerSessions['codex']?.mainlineEpoch, 1);
        expect(loaded.providerSessions['codex']?.syncedUpToEntryId, 'e3');
        expect(loaded.providerSessions['codex']?.invalidated, isFalse);

        final loadedAssistant =
            loaded.entries[1] as AssistantMessageEntry;
        expect(loadedAssistant.summaryOfBranchId, 'br-review-1');
        expect(loaded.entries[3].branchId, 'br-canary-1');

        // Before detach, FTS finds "canary".
        expect(db.searchTranscripts('canary'), isNotEmpty);

        // Incremental save detaching e3 + brEntry must hide them from default FTS.
        final detachedSnap = initial.copyWith(
          entries: <TranscriptEntry>[
            e1,
            e2,
            e3.withDetached(true, atEpoch: 2),
            brEntry.withDetached(true, atEpoch: 2),
          ],
          mainlineEpoch: 2,
          sideBranches: <SideBranch>[
            branch.copyWith(
              status: SideBranchStatus.detached,
              detachedAtEpoch: 2,
            ),
          ],
          providerSessions: const <String, ProviderSessionAffinity>{
            'codex': ProviderSessionAffinity(
              acpSessionId: 'upstream-codex-example0001',
              syncedEntryCount: 3,
              branchId: 'main',
              mainlineEpoch: 1,
              syncedUpToEntryId: 'e3',
              invalidated: true,
            ),
          },
        );
        db.saveSession(detachedSnap);

        expect(db.searchTranscripts('canary'), isEmpty);
        expect(
          db.searchTranscripts('canary', includeDetached: true),
          isNotEmpty,
        );
        expect(detachedSnap.activeMainlineEntries.map((e) => e.id), ['e1', 'e2']);
        expect(detachedSnap.buildHandoffContext(), contains('Alpha topology'));
        expect(
          detachedSnap.buildHandoffContext(),
          isNot(contains('canary rollback')),
        );

        final reloadedDetached = db.loadAllSessions().single;
        expect(reloadedDetached.mainlineEpoch, 2);
        expect(reloadedDetached.entries[2].detached, isTrue);
        expect(reloadedDetached.entries[2].detachedAtEpoch, 2);
        expect(reloadedDetached.providerSessions['codex']?.invalidated, isTrue);
        expect(
          reloadedDetached.providerSessions['codex']?.isValidForEpoch(2),
          isFalse,
        );

        // Undo restores FTS visibility on incremental save.
        db.saveSession(initial);
        expect(db.searchTranscripts('canary'), isNotEmpty);
      },
    );

    test(
      'HubSessionMapper round-trips branch/tombstone fields and applies mainline reset deltas',
      () {
        final orig = AssistantMessageEntry(
          id: 'm1',
          timestamp: baseTs,
          text: 'Summary landed from side branch',
          isStreaming: false,
          agentId: 'codex',
          branchId: null,
          detached: false,
          summaryOfBranchId: 'br-1',
        );
        final wire = HubSessionMapper.entryToJson(orig);
        final decoded =
            HubSessionMapper.entryFromJson(wire) as AssistantMessageEntry;
        expect(decoded.summaryOfBranchId, 'br-1');
        expect(decoded.detached, isFalse);

        final snap = SessionSnapshot(
          id: 'sess-mapper-m1',
          agentProfileId: 'codex',
          workspacePath: '/tmp/acme/demo-app',
          title: 'Mapper M1',
          acpSessionId: 'acp-old-0',
          entries: <TranscriptEntry>[
            UserPromptEntry(id: 'u1', timestamp: baseTs, text: 'Keep me'),
            UserPromptEntry(
              id: 'u2',
              timestamp: baseTs.add(const Duration(seconds: 1)),
              text: 'Detach me',
            ),
            AssistantMessageEntry(
              id: 'b1',
              timestamp: baseTs.add(const Duration(seconds: 2)),
              text: 'Side branch reply',
              isStreaming: false,
              agentId: 'agy',
              branchId: 'br-2',
            ),
          ],
          entriesLoaded: true,
          mainlineEpoch: 0,
          sideBranches: <SideBranch>[
            SideBranch(
              branchId: 'br-2',
              anchorEntryId: 'u2',
              agentProfileId: 'agy',
              status: SideBranchStatus.active,
              mainlineEpoch: 0,
              createdAt: baseTs,
            ),
          ],
          providerSessions: const <String, ProviderSessionAffinity>{
            'codex': ProviderSessionAffinity(
              acpSessionId: 'acp-old-0',
              syncedEntryCount: 2,
              mainlineEpoch: 0,
            ),
          },
          createdAt: baseTs,
          updatedAt: baseTs,
        );

        final resetRes = HubSessionMapper.applyDeltaOps(
          snap,
          const <Map<String, Object?>>[
            <String, Object?>{
              'op': 'mainline_reset',
              'anchorEntryId': 'u1',
              'previousEpoch': 0,
              'mainlineEpoch': 1,
              'detachedEntryIds': <String>['u2', 'b1'],
              'detachedBranchIds': <String>['br-2'],
            },
          ],
          now: baseTs.add(const Duration(seconds: 10)),
        );

        expect(resetRes.shouldPersistNow, isTrue);
        expect(resetRes.state.mainlineEpoch, 1);
        expect(resetRes.state.acpSessionId, isNull);
        expect(resetRes.state.entries[0].detached, isFalse);
        expect(resetRes.state.entries[1].detached, isTrue);
        expect(resetRes.state.entries[1].detachedAtEpoch, 1);
        expect(resetRes.state.entries[2].detached, isTrue);
        expect(
          resetRes.state.sideBranches.single.status,
          SideBranchStatus.detached,
        );
        expect(
          resetRes.state.providerSessions['codex']?.invalidated,
          isTrue,
        );

        final undoRes = HubSessionMapper.applyDeltaOps(
          resetRes.state,
          const <Map<String, Object?>>[
            <String, Object?>{
              'op': 'mainline_undo_reset',
              'restoredEpoch': 0,
              'mainlineEpoch': 0,
              'restoredEntryIds': <String>['u2', 'b1'],
              'restoredBranchIds': <String>['br-2'],
            },
          ],
          now: baseTs.add(const Duration(seconds: 12)),
        );
        expect(undoRes.shouldPersistNow, isTrue);
        expect(undoRes.state.mainlineEpoch, 0);
        expect(undoRes.state.entries[1].detached, isFalse);
        expect(undoRes.state.entries[2].detached, isFalse);
        expect(
          undoRes.state.sideBranches.single.status,
          SideBranchStatus.active,
        );
      },
    );

    test(
      'SessionController.resetMainline cascades tombstones, invalidates epoch handles, supports Undo, and disposes branch handles',
      () async {
        final dir = await Directory.systemTemp.createTemp('polyglot_m1_ctrl_');
        addTearDown(() async {
          if (await dir.exists()) await dir.delete(recursive: true);
        });
        final db = PolyglotDatabase.open(p.join(dir.path, 'polyglot.db'));
        addTearDown(db.close);

        final eventBus = AgentStateEventBus();
        addTearDown(eventBus.dispose);

        final snapshot = SessionSnapshot(
          id: 'sess-ctrl-m1',
          agentProfileId: 'codex',
          workspacePath: '/tmp/acme/demo-app',
          title: 'Controller M1',
          acpSessionId: 'upstream-main-0',
          entries: <TranscriptEntry>[
            UserPromptEntry(
              id: 'm1',
              timestamp: baseTs,
              text: 'Anchor milestone requirement',
            ),
            AssistantMessageEntry(
              id: 'm2',
              timestamp: baseTs.add(const Duration(seconds: 1)),
              text: 'Anchor response kept intact',
              isStreaming: false,
              agentId: 'codex',
            ),
            UserPromptEntry(
              id: 'm3',
              timestamp: baseTs.add(const Duration(seconds: 2)),
              text: 'Experimental detour keyword zebra',
            ),
            AssistantMessageEntry(
              id: 'b-keep-1',
              timestamp: baseTs.add(const Duration(seconds: 3)),
              text: 'Branch rooted at m2 survives reset',
              isStreaming: false,
              agentId: 'agy',
              branchId: 'br-keep',
            ),
            AssistantMessageEntry(
              id: 'b-drop-1',
              timestamp: baseTs.add(const Duration(seconds: 4)),
              text: 'Branch rooted at m3 cascades zebra',
              isStreaming: false,
              agentId: 'agy',
              branchId: 'br-drop',
            ),
          ],
          entriesLoaded: true,
          mainlineEpoch: 0,
          sideBranches: <SideBranch>[
            SideBranch(
              branchId: 'br-keep',
              anchorEntryId: 'm2',
              agentProfileId: 'agy',
              status: SideBranchStatus.active,
              mainlineEpoch: 0,
              createdAt: baseTs,
            ),
            SideBranch(
              branchId: 'br-drop',
              anchorEntryId: 'm3',
              agentProfileId: 'agy',
              status: SideBranchStatus.active,
              mainlineEpoch: 0,
              createdAt: baseTs,
            ),
          ],
          branchHandles: const <BranchHandle>[
            BranchHandle(
              branchId: 'br-keep',
              agentProfileId: 'agy',
              acpSessionId: 'upstream-br-keep',
              mainlineEpoch: 0,
              status: BranchHandleStatus.active,
            ),
            BranchHandle(
              branchId: 'br-drop',
              agentProfileId: 'agy',
              acpSessionId: 'upstream-br-drop',
              mainlineEpoch: 0,
              status: BranchHandleStatus.active,
            ),
          ],
          providerSessions: const <String, ProviderSessionAffinity>{
            'codex': ProviderSessionAffinity(
              acpSessionId: 'upstream-main-0',
              syncedEntryCount: 3,
              mainlineEpoch: 0,
            ),
          },
          createdAt: baseTs,
          updatedAt: baseTs,
        );
        db.saveSession(snapshot);

        final controller = SessionController.restored(
          snapshot: snapshot,
          profile: _demoProfile(),
          processRunner: _NoopProcessRunner(),
          eventBus: eventBus,
          database: db,
        );
        addTearDown(controller.dispose);

        expect(db.searchTranscripts('zebra'), isNotEmpty);

        final outcome = await controller.resetMainline('m2');
        expect(outcome, isNotNull);
        expect(outcome!.previousEpoch, 0);
        expect(outcome.mainlineEpoch, 1);
        expect(outcome.detachedEntryIds, unorderedEquals(<String>['m3', 'b-drop-1']));
        expect(outcome.detachedBranchIds, <String>['br-drop']);
        expect(controller.canUndoMainlineReset, isTrue);

        // Anchor + branch rooted at anchor remain active.
        expect(
          controller.state.activeMainlineEntries.map((e) => e.id),
          <String>['m1', 'm2'],
        );
        expect(
          controller.state.entries.firstWhere((e) => e.id == 'b-keep-1').detached,
          isFalse,
        );
        expect(
          controller.state.entries.firstWhere((e) => e.id == 'b-drop-1').detached,
          isTrue,
        );
        expect(controller.state.acpSessionId, isNull);
        expect(
          controller.state.providerSessions['codex']?.invalidated,
          isTrue,
        );
        expect(
          controller.state.branchHandles.every(
            (h) => h.status == BranchHandleStatus.invalidated,
          ),
          isTrue,
        );
        // Persisted FTS5 excludes detached entries by default.
        expect(db.searchTranscripts('zebra'), isEmpty);

        // Undo restores exact pre-reset state and FTS visibility.
        final undone = await controller.undoLastMainlineReset();
        expect(undone, isTrue);
        expect(controller.canUndoMainlineReset, isFalse);
        expect(controller.state.mainlineEpoch, 0);
        expect(controller.state.acpSessionId, 'upstream-main-0');
        expect(
          controller.state.entries.every((e) => !e.detached),
          isTrue,
        );
        expect(
          controller.state.sideBranches.every(
            (b) => b.status == SideBranchStatus.active,
          ),
          isTrue,
        );
        expect(db.searchTranscripts('zebra'), isNotEmpty);

        // Terminal branch disposal marks the matching handle disposed.
        await controller.disposeBranch(
          branchId: 'br-drop',
          agentProfileId: 'agy',
          reason: BranchDisposalReason.pruned,
        );
        expect(
          controller.state.branchHandles
              .firstWhere((h) => h.branchId == 'br-drop')
              .status,
          BranchHandleStatus.disposed,
        );
        expect(
          controller.state.branchHandles
              .firstWhere((h) => h.branchId == 'br-keep')
              .status,
          BranchHandleStatus.active,
        );
      },
    );
  });
}
