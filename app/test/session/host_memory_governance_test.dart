import 'dart:async';

import 'package:acp/acp.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:polyglot/agents/agent_profile.dart';
import 'package:polyglot/infra/hub_protocol.dart';
import 'package:polyglot/services/acpd_engine_bridge.dart';
import 'package:polyglot/session/agent_state_event.dart';
import 'package:polyglot/session/polyglot_db.dart';
import 'package:polyglot/session/session_controller.dart';
import 'package:polyglot/session/transcript_models.dart';

import '../helpers/fake_acpd_engine_bridge.dart';
import '../helpers/test_fakes.dart';

List<TranscriptEntry> _buildSampleEntries(
  String sessionId,
  DateTime ts, {
  int count = 6,
}) {
  return List<TranscriptEntry>.generate(
    count,
    (i) => i.isEven
        ? UserPromptEntry(
            id: '$sessionId-u-$i',
            timestamp: ts.add(Duration(seconds: i)),
            text: 'Prompt #$i for $sessionId',
          )
        : AssistantMessageEntry(
            id: '$sessionId-a-$i',
            timestamp: ts.add(Duration(seconds: i)),
            text: 'Response #$i for $sessionId',
            isStreaming: false,
            agentId: 'agy',
          ),
    growable: false,
  );
}

final class _GovernanceHarness {
  _GovernanceHarness({
    required DateTime Function() clock,
    int maxHotLoadedSessions = 5,
    bool Function()? shouldPersistQueue,
  }) : bus = AgentStateEventBus(),
       fakeEngine = FakeAcpdEngineBridge(),
       db = PolyglotDatabase.inMemory() {
    mgr = SessionManager(
      processRunner: const NoopProcessRunner(),
      eventBus: bus,
      database: db,
      acpdEngineBridge: fakeEngine.bridge,
      maxHotLoadedSessions: maxHotLoadedSessions,
      shouldPersistQueue: shouldPersistQueue,
      clock: clock,
    );
  }

  final AgentStateEventBus bus;
  final FakeAcpdEngineBridge fakeEngine;
  final PolyglotDatabase db;
  late final SessionManager mgr;

  Future<void> dispose() async {
    await mgr.closeAll();
    mgr.dispose();
    await bus.dispose();
    fakeEngine.dispose();
    db.close();
  }
}

void main() {
  group('ADR 0015 Host Memory Governance & Lifecycle Invariants', () {
    testWidgets(
      'Pillar 1 (Pairing & Single-Session Timer): arms sweep at >=1 live session, releases DB persisted track on close, and leaves zero pending timers',
      (tester) async {
        final h = _GovernanceHarness(clock: () => tester.binding.clock.now());
        final profile = AgentPresets.agy();

        final s1 = h.mgr.createSession(
          profile: profile,
          workspacePath: '/workspace/demo-app',
        );
        await s1.connect();
        h.fakeEngine.completeTurn(
          h.fakeEngine.sessions[s1.state.id]!,
          assistantText: 'Single active session turn',
        );
        await tester.pump();
        expect(s1.isConnectedLocally, isTrue);
        expect(h.db.hasPersistedTrack(s1.state.id), isTrue);

        // Single connected active session MUST arm the idle reaper timer (>=1,
        // not >=2) and disconnect cleanly once past activeIdleDisconnectTimeout.
        await tester.pump(const Duration(minutes: 13));
        expect(s1.isConnectedLocally, isFalse);
        expect(s1.state.entriesLoaded, isTrue);

        // Closing the session evicts Rust state, releases DB persisted track,
        // and leaves zero pending timers on dispose (checked by testWidgets).
        await h.mgr.closeSession(s1.state.id);
        await tester.pump();
        expect(h.mgr.sessions, isEmpty);
        expect(h.fakeEngine.evictedSessionIds, contains(s1.state.id));
        expect(h.db.hasPersistedTrack(s1.state.id), isFalse);

        await h.dispose();
        await tester.pump();
      },
    );

    testWidgets(
      'Pillar 2 (Prompt-Cache Reaping, Safety Guards & Track/Clock Invariants): 8m bg + 12m active reaping, protects running/branch/bg-task/compaction, preserves lastActivityAt & persisted queue',
      (tester) async {
        final h = _GovernanceHarness(
          clock: () => tester.binding.clock.now(),
          shouldPersistQueue: () => true,
        );
        final profile = AgentPresets.agy();
        final baseTime = tester.binding.clock.now();

        expect(h.mgr.idleDisconnectTimeout, const Duration(minutes: 8));
        expect(h.mgr.activeIdleDisconnectTimeout, const Duration(minutes: 12));

        // 1. Background idle session with persisted entries & queued prompt.
        final sBg = h.mgr.createSession(
          profile: profile,
          workspacePath: '/workspace/demo-app',
        );
        await sBg.connect();
        h.fakeEngine.completeTurn(
          h.fakeEngine.sessions[sBg.state.id]!,
          assistantText: 'Background reply persisted to SQLite',
        );
        await tester.pump();
        expect(h.db.hasPersistedTrack(sBg.state.id), isTrue);
        // Live connected session MUST NOT be eligible for cold unload underneath Rust.
        expect(sBg.isConnectedLocally, isTrue);
        expect(sBg.isEligibleForColdUnload, isFalse);
        final bgLastActivityBefore = sBg.lastActivityAt;

        // 2. Stale error session -> eligible for 8m background disconnect.
        final sErr = h.mgr.createSession(
          profile: profile,
          workspacePath: '/workspace/demo-app',
        );
        await sErr.connect();
        h.fakeEngine.emitDelta(sErr.state.id, const <Map<String, Object?>>[
          <String, Object?>{
            'op': 'status_update',
            'status': 'error',
            'activityState': 'error',
            'detail': 'upstream rpc error',
          },
        ]);
        await tester.pump();
        expect(sErr.state.status, SessionStatus.error);
        expect(sErr.isEligibleForIdleReap, isTrue);

        // 3. Running session -> MUST NEVER reap.
        final sRun = h.mgr.createSession(
          profile: profile,
          workspacePath: '/workspace/demo-app',
        );
        await sRun.connect();
        h.fakeEngine.emitDelta(sRun.state.id, const <Map<String, Object?>>[
          <String, Object?>{
            'op': 'status_update',
            'status': 'running',
            'activityState': 'thinking',
          },
        ]);
        await tester.pump();
        expect(sRun.isEligibleForIdleReap, isFalse);

        // 4. Active foreground tab -> disconnects at 12m, keeps UI entries.
        final sAct = h.mgr.createSession(
          profile: profile,
          workspacePath: '/workspace/demo-app',
        );
        await sAct.connect();
        h.fakeEngine.completeTurn(
          h.fakeEngine.sessions[sAct.state.id]!,
          assistantText: 'Visible active tab transcript',
        );
        await tester.pump();
        final actLastActivityBefore = sAct.lastActivityAt;

        // 5. Safety guards: running side branch, active background task, and
        //    in-progress compaction must block BOTH idle reap and cold unload.
        for (final entry in <(String, SessionSnapshot)>[
          (
            'sess-guard-branch',
            SessionSnapshot(
              id: 'sess-guard-branch',
              agentProfileId: profile.id,
              workspacePath: '/workspace/demo-app',
              entries: _buildSampleEntries('sess-guard-branch', baseTime, count: 2),
              entriesLoaded: true,
              status: SessionStatus.idle,
              sideBranches: <SideBranch>[
                SideBranch(
                  branchId: 'br-1',
                  anchorEntryId: 'sess-guard-branch-u-0',
                  agentProfileId: profile.id,
                  createdAt: baseTime,
                  turnStatus: BranchTurnStatus.running,
                ),
              ],
            ),
          ),
          (
            'sess-guard-bgtask',
            SessionSnapshot(
              id: 'sess-guard-bgtask',
              agentProfileId: profile.id,
              workspacePath: '/workspace/demo-app',
              entries: _buildSampleEntries('sess-guard-bgtask', baseTime, count: 2),
              entriesLoaded: true,
              status: SessionStatus.idle,
              backgroundTasks: const <BackgroundTaskItem>[
                BackgroundTaskItem(id: 'bg-1', title: 'Watch logs', status: 'running'),
              ],
            ),
          ),
          (
            'sess-guard-compact',
            SessionSnapshot(
              id: 'sess-guard-compact',
              agentProfileId: profile.id,
              workspacePath: '/workspace/demo-app',
              entries: _buildSampleEntries('sess-guard-compact', baseTime, count: 2),
              entriesLoaded: true,
              status: SessionStatus.idle,
              usage: const SessionUsage(compactionInProgress: true),
            ),
          ),
          (
            'sess-guard-goal',
            SessionSnapshot(
              id: 'sess-guard-goal',
              agentProfileId: profile.id,
              workspacePath: '/workspace/demo-app',
              entries: _buildSampleEntries('sess-guard-goal', baseTime, count: 2),
              entriesLoaded: true,
              status: SessionStatus.idle,
              activeGoal: const GoalSnapshot(
                status: GoalStatus.active,
                objective: 'Autonomous run',
              ),
            ),
          ),
        ]) {
          final guarded = SessionController.restored(
            snapshot: entry.$2,
            profile: profile,
            processRunner: const NoopProcessRunner(),
            eventBus: h.bus,
            database: h.db,
            acpdEngine: h.fakeEngine.bridge,
            clock: () => tester.binding.clock.now(),
          );
          await guarded.connect();
          expect(guarded.isEligibleForIdleReap, isFalse, reason: entry.$1);
          expect(guarded.isEligibleForColdUnload, isFalse, reason: entry.$1);
          await guarded.close();
          guarded.dispose();
        }

        // Verify cold unload flushes via _persistNow (preserving queued prompts)
        // AND releases PolyglotDatabase._persistedTracks without resetting lastActivityAt.
        final queuedCtrl = SessionController.restored(
          snapshot: SessionSnapshot(
            id: 'sess-queued-unload',
            agentProfileId: profile.id,
            workspacePath: '/workspace/demo-app',
            entries: _buildSampleEntries('sess-queued-unload', baseTime, count: 2),
            entriesLoaded: true,
            status: SessionStatus.idle,
            queuedPrompts: <QueuedPromptItem>[
              QueuedPromptItem(id: 'q1', text: 'Keep me in SQLite', createdAt: baseTime),
            ],
          ),
          profile: profile,
          processRunner: const NoopProcessRunner(),
          eventBus: h.bus,
          database: h.db,
          shouldPersistQueue: () => true,
          clock: () => tester.binding.clock.now(),
        );
        final queuedActivityBefore = queuedCtrl.lastActivityAt;
        await tester.pump(const Duration(minutes: 1));
        expect(queuedCtrl.unloadColdEntriesForMemory(), isTrue);
        expect(h.db.hasPersistedTrack('sess-queued-unload'), isFalse);
        expect(queuedCtrl.lastActivityAt, queuedActivityBefore);
        final reloadedQueued = h.db
            .loadAllSessions()
            .firstWhere((s) => s.id == 'sess-queued-unload');
        expect(reloadedQueued.queuedPrompts, hasLength(1));
        expect(reloadedQueued.queuedPrompts.single.text, 'Keep me in SQLite');
        await queuedCtrl.close();
        queuedCtrl.dispose();

        // Verify cold unload computes exact SQLite count even when totalEntryCount
        // started stale at 0 before turns were appended, AND verify Rust `session.evicted`
        // resets local registration cleanly so follow-up connect() re-hydrates.
        final staleCountCtrl = SessionController.restored(
          snapshot: SessionSnapshot(
            id: 'sess-stale-count',
            agentProfileId: profile.id,
            workspacePath: '/workspace/demo-app',
            entries: const <TranscriptEntry>[],
            entriesLoaded: true,
            persistedEntryCount: 0,
            totalEntryCount: 0,
            hasMoreBefore: false,
            status: SessionStatus.idle,
          ),
          profile: profile,
          processRunner: const NoopProcessRunner(),
          eventBus: h.bus,
          database: h.db,
          acpdEngine: h.fakeEngine.bridge,
          clock: () => tester.binding.clock.now(),
        );
        await staleCountCtrl.connect();
        h.fakeEngine.completeTurn(
          h.fakeEngine.sessions['sess-stale-count']!,
          assistantText: 'New reply after 0-entry hydrate',
        );
        await tester.pump();
        expect(staleCountCtrl.state.entries, isNotEmpty);
        final expectedCount = staleCountCtrl.state.entries.length;
        // Simulate Rust backstop eviction -> clears isConnectedLocally without wedging.
        h.fakeEngine.emit(<String, Object?>{
          'version': kHubProtocolVersion,
          'id': generateHubMessageId(),
          'type': 'session.evicted',
          'timestamp': baseTime.toIso8601String(),
          'payload': const <String, Object?>{
            'sessionId': 'sess-stale-count',
            'reason': 'idle_session_eviction',
          },
        });
        await tester.pump();
        expect(staleCountCtrl.isConnectedLocally, isFalse);
        expect(staleCountCtrl.unloadColdEntriesForMemory(), isTrue);
        expect(staleCountCtrl.state.persistedEntryCount, expectedCount);
        expect(staleCountCtrl.state.totalEntryCount, expectedCount);
        expect(staleCountCtrl.state.hasMoreBefore, isTrue);
        staleCountCtrl.ensureEntriesLoaded(tailOnly: true);
        expect(staleCountCtrl.state.entries, hasLength(expectedCount));
        await staleCountCtrl.close();
        staleCountCtrl.dispose();

        // B1: In-flight ensureHydrated() and pre-RPC guarded operations (e.g.
        // compactSession) MUST pin the session against cold unload & idle reap.
        final initGate = Completer<void>();
        final customEvents = StreamController<Map<String, Object?>>.broadcast();
        final delayedBridge = AcpdEngineBridge.custom(
          events: customEvents.stream,
          sendEnvelope: (env) {
            final type = env['type'] as String? ?? '';
            final id = env['id'] as String? ?? '';
            if (type == 'providers.upsert') {
              scheduleMicrotask(() {
                customEvents.add(<String, Object?>{
                  'version': kHubProtocolVersion,
                  'id': generateHubMessageId(),
                  'type': HubMessageType.ack,
                  'correlationId': id,
                  'payload': const <String, Object?>{'ok': true},
                });
              });
            } else if (type == 'session.hydrate') {
              initGate.future.then((_) {
                if (!customEvents.isClosed) {
                  customEvents.add(<String, Object?>{
                    'version': kHubProtocolVersion,
                    'id': generateHubMessageId(),
                    'type': HubMessageType.ack,
                    'correlationId': id,
                    'payload': const <String, Object?>{'ok': true},
                  });
                }
              });
            }
            return true;
          },
        );
        final initCtrl = SessionController.restored(
          snapshot: SessionSnapshot(
            id: 'sess-inflight-init',
            agentProfileId: profile.id,
            workspacePath: '/workspace/demo-app',
            entries: _buildSampleEntries('sess-inflight-init', baseTime, count: 2),
            entriesLoaded: true,
            status: SessionStatus.idle,
            isColdRestored: true,
          ),
          profile: profile,
          processRunner: const NoopProcessRunner(),
          eventBus: h.bus,
          database: h.db,
          acpdEngine: delayedBridge,
          clock: () => tester.binding.clock.now(),
        );
        final initFuture = initCtrl.ensureRustEngineHydrated();
        await tester.pump();
        expect(initCtrl.isEligibleForColdUnload, isFalse);
        expect(initCtrl.isEligibleForIdleReap, isFalse);
        initGate.complete();
        await initFuture;
        await tester.pump();
        expect(initCtrl.isConnectedLocally, isTrue);
        expect(initCtrl.isEligibleForIdleReap, isTrue);
        await initCtrl.close();
        initCtrl.dispose();
        delayedBridge.dispose();
        await customEvents.close();

        final compactGate = Completer<void>();
        final compactFake = FakeAcpdEngineBridge(
          onCompact: (engine, sess, payload) => compactGate.future,
        );
        final compactCtrl = SessionController.restored(
          snapshot: SessionSnapshot(
            id: 'sess-inflight-compact',
            agentProfileId: profile.id,
            workspacePath: '/workspace/demo-app',
            entries: _buildSampleEntries(
              'sess-inflight-compact',
              baseTime,
              count: 2,
            ),
            entriesLoaded: true,
            status: SessionStatus.idle,
          ),
          profile: profile,
          processRunner: const NoopProcessRunner(),
          eventBus: h.bus,
          database: h.db,
          acpdEngine: compactFake.bridge,
          clock: () => tester.binding.clock.now(),
        );
        await compactCtrl.connect();
        expect(compactCtrl.isEligibleForIdleReap, isTrue);
        final compactFuture = compactCtrl.compactSession();
        await tester.pump();
        expect(compactCtrl.isEligibleForIdleReap, isFalse);
        expect(compactCtrl.isEligibleForColdUnload, isFalse);
        compactGate.complete();
        await compactFuture;
        await tester.pump();
        expect(compactCtrl.isEligibleForIdleReap, isTrue);
        await compactCtrl.close();
        compactCtrl.dispose();
        compactFake.dispose();

        // B2: Missed `session.evicted` followed by `engine.lagged` triggers
        // `_resyncRustSession` -> `session_not_found` RPC error self-heals
        // registration so follow-up `connect()` re-hydrates instead of wedging.
        final laggedFake = FakeAcpdEngineBridge();
        final laggedCtrl = SessionController.restored(
          snapshot: SessionSnapshot(
            id: 'sess-lagged-evict',
            agentProfileId: profile.id,
            workspacePath: '/workspace/demo-app',
            entries: _buildSampleEntries(
              'sess-lagged-evict',
              baseTime,
              count: 2,
            ),
            entriesLoaded: true,
            status: SessionStatus.idle,
          ),
          profile: profile,
          processRunner: const NoopProcessRunner(),
          eventBus: h.bus,
          database: h.db,
          acpdEngine: laggedFake.bridge,
          clock: () => tester.binding.clock.now(),
        );
        await laggedCtrl.connect();
        expect(laggedCtrl.isConnectedLocally, isTrue);
        // Drop session server-side WITHOUT emitting `session.evicted`, then lag.
        laggedFake.sessions.remove('sess-lagged-evict');
        laggedFake.emit(<String, Object?>{
          'version': kHubProtocolVersion,
          'id': generateHubMessageId(),
          'type': 'engine.lagged',
          'timestamp': baseTime.toIso8601String(),
          'payload': const <String, Object?>{'skipped': 4},
        });
        await tester.pump();
        expect(laggedCtrl.isConnectedLocally, isFalse);
        await laggedCtrl.connect();
        expect(laggedCtrl.isConnectedLocally, isTrue);
        await laggedCtrl.close();
        laggedCtrl.dispose();
        laggedFake.dispose();

        // At +7m total (1m already pumped + 6m): inside prompt-cache hot zone.
        await tester.pump(const Duration(minutes: 6));
        expect(sBg.isConnectedLocally, isTrue);
        expect(sErr.isConnectedLocally, isTrue);
        expect(sAct.isConnectedLocally, isTrue);
        expect(sRun.isConnectedLocally, isTrue);

        // At +9m: sBg & sErr disconnect, sBg unloads & releases DB track without
        // mutating lastActivityAt; sAct & sRun stay live.
        await tester.pump(const Duration(minutes: 2));
        expect(sBg.isConnectedLocally, isFalse);
        expect(sBg.state.entriesLoaded, isFalse);
        expect(sBg.state.entries, isEmpty);
        expect(h.db.hasPersistedTrack(sBg.state.id), isFalse);
        expect(sBg.lastActivityAt, bgLastActivityBefore);
        expect(sErr.isConnectedLocally, isFalse);
        expect(sAct.isConnectedLocally, isTrue);
        expect(sRun.isConnectedLocally, isTrue);

        // At +13m: active tab disconnects while keeping UI entries & lastActivityAt.
        await tester.pump(const Duration(minutes: 4));
        expect(sAct.isConnectedLocally, isFalse);
        expect(sAct.state.entriesLoaded, isTrue);
        expect(sAct.state.entries, isNotEmpty);
        expect(sAct.lastActivityAt, actLastActivityBefore);

        // Running session MUST remain untouched even after 24 hours.
        await tester.pump(const Duration(hours: 24));
        expect(sRun.isConnectedLocally, isTrue);

        final reaper =
            h.mgr.memoryTelemetrySnapshot()['reaper']! as Map<String, Object?>;
        expect(reaper['reapedBackgroundCount'], 2);
        expect(reaper['reapedActiveCount'], 1);
        expect(reaper['reapedErrorCount'], 1);
        expect((reaper['coldUnloadedCount']! as int), greaterThanOrEqualTo(1));

        await h.dispose();
        await tester.pump();
      },
    );

    testWidgets(
      'Pillar 3 (7-Day / 100-Session LRU Ceiling): caps hydrated background tabs at <=5, releases DB tracks, and reloads losslessly',
      (tester) async {
        final h = _GovernanceHarness(
          clock: () => tester.binding.clock.now(),
          maxHotLoadedSessions: 5,
        );
        final profile = AgentPresets.agy();
        final baseTime = tester.binding.clock.now();

        for (var i = 0; i < 100; i++) {
          final id = 'sess-lru-$i';
          final ts = baseTime.add(Duration(minutes: i));
          h.db.saveSession(
            SessionSnapshot(
              id: id,
              agentProfileId: profile.id,
              workspacePath: '/workspace/demo-app',
              title: 'Session #$i',
              entries: _buildSampleEntries(id, ts, count: 6),
              entriesLoaded: true,
              persistedEntryCount: 6,
              totalEntryCount: 6,
              status: SessionStatus.idle,
              createdAt: ts,
              updatedAt: ts,
              isColdRestored: true,
            ),
          );
        }

        h.mgr.restoreFromDatabase(lazyLoadEntries: true);
        expect(h.mgr.sessions, hasLength(100));

        for (var i = 0; i < 100; i++) {
          final id = 'sess-lru-$i';
          expect(h.mgr.selectSession(id), isTrue);
          final selected = h.mgr.sessionById(id)!;
          selected.ensureEntriesLoaded(tailOnly: true);
          expect(selected.state.entries, hasLength(6));

          final loadedBackground = h.mgr.sessions
              .where(
                (s) => s.state.id != h.mgr.activeSessionId && s.state.entriesLoaded,
              )
              .length;
          expect(loadedBackground, lessThanOrEqualTo(5));

          await tester.pump(
            i % 4 == 3 ? const Duration(hours: 7) : const Duration(minutes: 1),
          );
        }

        // Unloaded session #0 dropped both in-memory entries and DB persisted track,
        // and rehydrates losslessly from SQLite when re-selected.
        final first = h.mgr.sessionById('sess-lru-0')!;
        expect(first.state.entriesLoaded, isFalse);
        expect(first.state.entries, isEmpty);
        expect(h.db.hasPersistedTrack('sess-lru-0'), isFalse);

        h.mgr.selectSession(first.state.id);
        first.ensureEntriesLoaded(tailOnly: true);
        expect(first.state.entries, hasLength(6));
        expect(
          (first.state.entries.first as UserPromptEntry).text,
          'Prompt #0 for sess-lru-0',
        );

        final tel = h.mgr.memoryTelemetrySnapshot();
        expect(tel['sessionCount'], 100);
        expect((tel['loadedSessionCount']! as int), lessThanOrEqualTo(6));
        expect((tel['totalResidentEntries']! as int), lessThanOrEqualTo(36));

        // NB3: Creating & selecting fresh sessions also enforces the hot LRU cap.
        for (var i = 0; i < 4; i++) {
          h.mgr.createSession(
            profile: profile,
            workspacePath: '/workspace/demo-app',
            select: true,
          );
          final loadedBgAfterCreate = h.mgr.sessions
              .where(
                (s) =>
                    s.state.id != h.mgr.activeSessionId &&
                    s.state.entriesLoaded,
              )
              .length;
          expect(loadedBgAfterCreate, lessThanOrEqualTo(5));
        }

        await h.dispose();
        await tester.pump();
      },
    );
  });
}
