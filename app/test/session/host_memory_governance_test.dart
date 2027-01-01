import 'dart:async';
import 'dart:io';

import 'package:acp/acp.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot/agents/agent_profile.dart';
import 'package:polyglot/agents/agent_registry.dart';
import 'package:polyglot/infra/app_paths.dart';
import 'package:polyglot/infra/host_memory_governance.dart';
import 'package:polyglot/infra/hub_protocol.dart';
import 'package:polyglot/infra/json_store.dart';
import 'package:polyglot/infra/log_buffer.dart';
import 'package:polyglot/services/acpd_engine_bridge.dart';
import 'package:polyglot/services/app_settings.dart';
import 'package:polyglot/services/built_in_browser_service.dart';
import 'package:polyglot/services/hub_relay_service.dart';
import 'package:polyglot/services/local_api_service.dart';
import 'package:polyglot/services/relay/relay_host_handler.dart';
import 'package:polyglot/services/web_chip_live_service.dart';
import 'package:polyglot/services/workspace_service.dart';
import 'package:polyglot/session/agent_state_event.dart';
import 'package:polyglot/session/hooks/hook_models.dart';
import 'package:polyglot/session/hooks/session_hook_pipeline.dart';
import 'package:polyglot/session/polyglot_db.dart';
import 'package:polyglot/session/session_controller.dart';
import 'package:polyglot/session/session_manager.dart';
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

final class _CountingToolObserverRunner extends BaseLifecycleHookRunner {
  @override
  String get id => 'test-tool-observer';

  final List<String> observedToolCallIds = <String>[];

  @override
  Future<void> onToolCallObserved(ToolCallObservedHookContext context) async {
    observedToolCallIds.add(context.toolCallId);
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
            if (type == 'providers.upsert' || type == 'session.disconnect') {
              scheduleMicrotask(() {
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

    test(
      'Pillar 4 (All-Entrypoint Cold Read Isolation & Bypass Hot-Window Ceiling): Local API reads never pollute RAM and non-select loads stay <= maxHotLoadedSessions',
      () async {
        final tempDir = Directory.systemTemp.createTempSync('adr0015_p4_');
        addTearDown(() {
          if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
        });
        final baseTime = DateTime.utc(2026, 12, 27, 12, 0);
        final h = _GovernanceHarness(
          clock: () => baseTime,
          maxHotLoadedSessions: 5,
        );
        final settings = SettingsService(
          store: JsonStore(filePath: p.join(tempDir.path, 'settings.json')),
        );
        await settings.load();
        final workspace = WorkspaceService(settingsService: settings);
        final registry = AgentRegistry(
          processRunner: const NoopProcessRunner(),
          settingsService: settings,
          database: h.db,
        );
        final localApi = PolyglotLocalApiService(
          settingsService: settings,
          workspaceService: workspace,
          agentRegistry: registry,
          getSessionManager: () => h.mgr,
          appVersionOverride: '0.1.0-test',
        );

        final profile = AgentPresets.agy();
        for (var i = 0; i < 25; i++) {
          final id = 'sess-api-$i';
          final ts = baseTime.add(Duration(minutes: i));
          h.db.saveSession(
            SessionSnapshot(
              id: id,
              agentProfileId: profile.id,
              workspacePath: tempDir.path,
              title: 'Cold API Session #$i',
              entries: <TranscriptEntry>[
                ..._buildSampleEntries(id, ts, count: 4),
                ToolCallEntry(
                  id: '$id-tc-entry',
                  timestamp: ts.add(const Duration(seconds: 5)),
                  toolCallId: '$id-tc-1',
                  title: 'Edit file',
                  status: ToolCallStatus.completed,
                  content: const <ToolCallContent>[
                    ToolCallDiffContent(
                      path: 'lib/demo.dart',
                      oldText: 'old',
                      newText: 'new',
                    ),
                  ],
                ),
              ],
              entriesLoaded: true,
              persistedEntryCount: 5,
              totalEntryCount: 5,
              status: SessionStatus.idle,
              createdAt: ts,
              updatedAt: ts,
              isColdRestored: true,
            ),
          );
          h.db.releaseSessionTrack(id);
        }

        h.mgr.restoreFromDatabase(lazyLoadEntries: true);
        expect(h.mgr.sessions, hasLength(25));
        expect(h.db.persistedTrackCount, 0);

        // 1. Scanning all 25 cold sessions via Local API readSession & readSessionDiffs
        //    must return accurate data while keeping loadedSessionCount & tracks at 0.
        for (var i = 0; i < 25; i++) {
          final id = 'sess-api-$i';
          final readResp = await localApi.readSession(
            sessionId: id,
            includeDiffs: true,
          );
          expect(readResp.statusCode, HttpStatus.ok);
          expect(readResp.body['totalEntries'], 5);
          expect((readResp.body['diffs']! as List), hasLength(1));

          final diffResp = await localApi.readSessionDiffs(
            sessionId: id,
            includeContent: true,
          );
          expect(diffResp.statusCode, HttpStatus.ok);
          expect(diffResp.body['diffCount'], 1);
        }
        final telAfterReads = h.mgr.memoryTelemetrySnapshot();
        expect(telAfterReads['loadedSessionCount'], 0);
        expect(telAfterReads['totalResidentEntries'], 0);
        expect(h.db.persistedTrackCount, 0);
        for (var i = 0; i < 25; i++) {
          expect(h.db.hasPersistedTrack('sess-api-$i'), isFalse);
        }

        // 2. Direct background ensureEntriesLoaded() bypasses (even at identical
        //    clock timestamps) must auto-enforce <= maxHotLoadedSessions
        //    without evicting the session just loaded.
        for (var i = 0; i < 12; i++) {
          final ctrl = h.mgr.sessionById('sess-api-$i')!;
          ctrl.ensureEntriesLoaded();
          expect(ctrl.state.entriesLoaded, isTrue);
          final loadedBg = h.mgr.sessions
              .where(
                (s) =>
                    s.state.id != h.mgr.activeSessionId &&
                    s.state.entriesLoaded,
              )
              .length;
          expect(loadedBg, lessThanOrEqualTo(5));
        }

        localApi.dispose();
        registry.dispose();
        workspace.dispose();
        settings.dispose();
        await h.dispose();
      },
    );

    test(
      'Pillar 5 (Relay 7x24 Bounded Trackers & Closed-Session Pruning): correlation set stays bounded and deleted sessions are pruned',
      () async {
        final tempDir = Directory.systemTemp.createTempSync('adr0015_p5_');
        addTearDown(() {
          if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
        });
        final baseTime = DateTime.utc(2026, 12, 27, 12, 0);
        final h = _GovernanceHarness(clock: () => baseTime);
        final settings = SettingsService(
          store: JsonStore(filePath: p.join(tempDir.path, 'settings.json')),
        );
        await settings.load();
        final workspace = WorkspaceService(settingsService: settings);
        final registry = AgentRegistry(
          processRunner: const NoopProcessRunner(),
          settingsService: settings,
          database: h.db,
        );
        final sent = <HubEnvelope>[];
        final handler = RelayHostHandler(
          settingsService: settings,
          workspaceService: workspace,
          agentRegistry: registry,
          getSessionManager: () => h.mgr,
          acpdEngineBridge: h.fakeEngine.bridge,
          appVersion: '0.1.0-test',
          isConnected: () => true,
          isRegisteredAsNode: () => true,
          getLocalNodeId: () => 'node-local',
          getLocalDeviceName: () => 'Test Desktop',
          sendEnvelope: sent.add,
        );

        final profile = AgentPresets.agy();
        final s1 = h.mgr.createSession(
          profile: profile,
          workspacePath: tempDir.path,
        );
        final s2 = h.mgr.createSession(
          profile: profile,
          workspacePath: tempDir.path,
        );
        final s3 = h.mgr.createSession(
          profile: profile,
          workspacePath: tempDir.path,
        );
        await s1.connect();
        await s2.connect();
        await s3.connect();

        // Subscribe to all 3 live sessions; session.snapshot reply must clear
        // the forwarded correlation ID rather than leaking it until disconnect.
        for (final s in [s1, s2, s3]) {
          await handler.handleSessionSubscribe(
            HubEnvelope(
              id: 'sub-${s.state.id}',
              type: HubMessageType.sessionSubscribe,
              payload: <String, Object?>{
                'sessionId': s.state.id,
                'tailLimit': 20,
              },
            ),
          );
        }
        await pumpEventQueue();
        expect(handler.relayedSessionCount, 3);
        expect(handler.requestedTailLimitCount, 3);
        expect(handler.trackedCorrelationIdCount, 0);

        // Simulate 650 forwarded envelopes whose replies never arrive (e.g.
        // silent drops): tracker MUST stay capped at maxTrackedCorrelationIds.
        final silentEvents = StreamController<Map<String, Object?>>.broadcast();
        final silentBridge = AcpdEngineBridge.custom(
          events: silentEvents.stream,
          sendEnvelope: (_) => true,
        );
        final silentHandler = RelayHostHandler(
          settingsService: settings,
          workspaceService: workspace,
          agentRegistry: registry,
          getSessionManager: () => h.mgr,
          acpdEngineBridge: silentBridge,
          appVersion: '0.1.0-test',
          isConnected: () => true,
          isRegisteredAsNode: () => true,
          getLocalNodeId: () => 'node-local',
          getLocalDeviceName: () => 'Test Desktop',
          sendEnvelope: (_) {},
        );
        for (var i = 0; i < 650; i++) {
          silentHandler.handlePromptCancel(
            HubEnvelope(
              id: 'cancel-$i',
              type: HubMessageType.promptCancel,
              payload: <String, Object?>{'sessionId': s1.state.id},
            ),
          );
        }
        expect(
          silentHandler.trackedCorrelationIdCount,
          RelayHostHandler.maxTrackedCorrelationIds,
        );
        final silentBudgets = silentHandler.collectMemoryBudgets();
        expect(silentBudgets.every((b) => b.isWithinBudget), isTrue);
        final corrBudget = silentBudgets.firstWhere(
          (b) => b.metric == 'trackedCorrelationIds',
        );
        expect(
          corrBudget.evictions,
          650 - RelayHostHandler.maxTrackedCorrelationIds,
        );
        silentHandler.dispose();
        silentBridge.dispose();
        await silentEvents.close();

        // Closing 2 sessions and emitting inventory must prune dead session IDs
        // from _rustRelayedSessions and _requestedTailLimits.
        await h.mgr.closeSession(s1.state.id);
        await h.mgr.closeSession(s2.state.id);
        handler.sendNodeInventory();
        expect(handler.relayedSessionCount, 1);
        expect(handler.requestedTailLimitCount, 1);

        handler.dispose();
        registry.dispose();
        workspace.dispose();
        settings.dispose();
        await h.dispose();
      },
    );

    testWidgets(
      'Pillar 6 (Bridge Observer Reset Without Replay): disconnectForIdle clears observed tool-call IDs and reconnect snapshot re-seeds cleanly',
      (tester) async {
        final observer = _CountingToolObserverRunner();
        final pipeline = SessionHookPipeline(runners: [observer]);
        final bus = AgentStateEventBus();
        final fakeEngine = FakeAcpdEngineBridge();
        final db = PolyglotDatabase.inMemory();
        final profile = AgentPresets.agy();
        final baseTime = tester.binding.clock.now();

        final ctrl = SessionController(
          id: 'sess-observer-reset',
          profile: profile,
          workspacePath: '/workspace/demo-app',
          eventBus: bus,
          acpdEngine: fakeEngine.bridge,
          database: db,
          hookPipeline: pipeline,
          processRunner: const NoopProcessRunner(),
          clock: () => tester.binding.clock.now(),
        );
        await ctrl.connect();

        fakeEngine.emitDelta(ctrl.state.id, <Map<String, Object?>>[
          <String, Object?>{
            'op': 'entry_append',
            'entry': <String, Object?>{
              'type': 'tool_call',
              'id': 'e-tc-1',
              'timestamp': baseTime.toUtc().toIso8601String(),
              'toolCallId': 'tc-1',
              'title': 'Read file',
              'status': 'completed',
            },
          },
        ]);
        await tester.pump();
        expect(observer.observedToolCallIds, equals(['tc-1']));

        // Idle disconnect clears the bridge's observed set.
        expect(await ctrl.disconnectIdleForMemory(), isTrue);

        // Reconnect hydrates & receives snapshot containing tc-1 -> must NOT replay tc-1.
        await ctrl.connect();
        await tester.pump();
        expect(observer.observedToolCallIds, equals(['tc-1']));

        // A new terminal tool call after reconnect is still observed normally.
        fakeEngine.emitDelta(ctrl.state.id, <Map<String, Object?>>[
          <String, Object?>{
            'op': 'entry_append',
            'entry': <String, Object?>{
              'type': 'tool_call',
              'id': 'e-tc-2',
              'timestamp': baseTime
                  .add(const Duration(seconds: 5))
                  .toUtc()
                  .toIso8601String(),
              'toolCallId': 'tc-2',
              'title': 'Write file',
              'status': 'completed',
            },
          },
        ]);
        await tester.pump();
        expect(observer.observedToolCallIds, equals(['tc-1', 'tc-2']));

        await ctrl.close();
        ctrl.dispose();
        await bus.dispose();
        fakeEngine.dispose();
        db.close();
        await tester.pump();
      },
    );

    test(
      'BoundedSet and BoundedMap enforce hard ceilings and recency eviction deterministically',
      () {
        final set = BoundedSet<String>(maxEntries: 8);
        for (var i = 0; i < 50; i++) {
          expect(set.add('k-$i'), isTrue);
        }
        expect(set.length, 8);
        expect(set.evictionCount, 42);
        expect(set.contains('k-0'), isFalse);
        expect(set.contains('k-42'), isTrue);
        // Re-adding an existing key refreshes recency without evicting.
        expect(set.add('k-42'), isFalse);
        expect(set.length, 8);
        expect(set.evictionCount, 42);
        expect(set.add('k-50'), isTrue);
        expect(set.contains('k-42'), isTrue);
        expect(set.contains('k-43'), isFalse);

        final map = BoundedMap<String, int>(maxEntries: 8);
        for (var i = 0; i < 50; i++) {
          map['m-$i'] = i;
        }
        expect(map.length, 8);
        expect(map.evictionCount, 42);
        expect(map['m-0'], isNull);
        expect(map['m-42'], 42);
        // Updating an existing key refreshes recency without evicting.
        map['m-42'] = 420;
        expect(map.evictionCount, 42);
        map['m-50'] = 50;
        expect(map['m-42'], 420);
        expect(map['m-43'], isNull);
      },
    );

    test(
      'Pillar 7 (Full-Host 7x24 Soak Backbone): HostMemoryRegistry enforces budgets across all Composition-Root participants with zero violations',
      () async {
        final tempDir = Directory.systemTemp.createTempSync('adr0015_p7_');
        addTearDown(() {
          if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
        });
        var now = DateTime.utc(2026, 12, 27, 12, 0);
        final h = _GovernanceHarness(
          clock: () => now,
          maxHotLoadedSessions: 5,
        );
        final paths = AppPaths(appDataDir: tempDir.path);
        final settings = SettingsService(
          store: JsonStore(filePath: paths.settingsFilePath),
        );
        await settings.load();
        final workspace = WorkspaceService(settingsService: settings);
        final logBuffer = LogBuffer();
        final agentRegistry = AgentRegistry(
          processRunner: const NoopProcessRunner(),
          settingsService: settings,
          database: h.db,
          logBuffer: logBuffer,
        );
        final browserService = BuiltInBrowserService(
          settingsService: settings,
          paths: paths,
          processRunner: const NoopProcessRunner(),
        );
        final webChipLiveService = WebChipLiveService(
          browserService: browserService,
          settingsService: settings,
          processRunner: const NoopProcessRunner(),
        );
        final memoryRegistry = HostMemoryRegistry();
        final localApi = PolyglotLocalApiService(
          workspaceService: workspace,
          settingsService: settings,
          agentRegistry: agentRegistry,
          getSessionManager: () => h.mgr,
          memoryRegistry: memoryRegistry,
          appVersionOverride: '0.1.0-test',
        );
        final hubRelayService = HubRelayService(
          settingsService: settings,
          workspaceService: workspace,
          agentRegistry: agentRegistry,
          getSessionManager: () => h.mgr,
          localApiService: localApi,
          logBuffer: logBuffer,
          acpdEngineBridge: h.fakeEngine.bridge,
          autoReconnect: false,
          appVersionOverride: '0.1.0-test',
        );
        hubRelayService.attachSessionManager();

        memoryRegistry
          ..register(logBuffer)
          ..register(h.fakeEngine.bridge)
          ..register(browserService)
          ..register(webChipLiveService)
          ..register(h.mgr)
          ..register(hubRelayService);

        // 1. Flood LogBuffer beyond its hard ring ceiling.
        for (var i = 0; i < logBuffer.maxEntries + 500; i++) {
          logBuffer.add(LogSource.app, 'soak-log-$i');
        }
        expect(memoryRegistry.findBudgetViolations(), isEmpty);

        // 2. Seed 30 persisted sessions, restore lazy, and inspect all via Local API.
        final profile = AgentPresets.agy();
        for (var i = 0; i < 30; i++) {
          final id = 'sess-soak-$i';
          final ts = now.add(Duration(seconds: i));
          h.db.saveSession(
            SessionSnapshot(
              id: id,
              agentProfileId: profile.id,
              workspacePath: tempDir.path,
              title: 'Soak Session #$i',
              entries: _buildSampleEntries(id, ts, count: 4),
              entriesLoaded: true,
              persistedEntryCount: 4,
              totalEntryCount: 4,
              status: SessionStatus.idle,
              createdAt: ts,
              updatedAt: ts,
              isColdRestored: true,
            ),
          );
          h.db.releaseSessionTrack(id);
        }
        h.mgr.restoreFromDatabase(lazyLoadEntries: true);
        for (var i = 0; i < 30; i++) {
          final resp = await localApi.readSession(sessionId: 'sess-soak-$i');
          expect(resp.statusCode, HttpStatus.ok);
        }
        expect(h.db.persistedTrackCount, 0);
        expect(memoryRegistry.findBudgetViolations(), isEmpty);

        // 3. Mix UI selection + direct ensureEntriesLoaded bypasses + idle reaping.
        for (var i = 0; i < 12; i++) {
          now = now.add(const Duration(seconds: 10));
          if (i.isEven) {
            h.mgr.selectSession('sess-soak-$i');
          } else {
            h.mgr.sessionById('sess-soak-$i')!.ensureEntriesLoaded();
          }
          expect(memoryRegistry.findBudgetViolations(), isEmpty);
        }

        now = now.add(const Duration(minutes: 15));
        await h.mgr.reapIdleSessions(includeActive: true, unloadCold: true);
        expect(memoryRegistry.findBudgetViolations(), isEmpty);

        // 4. Verify GET /v1/health memory payload surfaces all 6 participants cleanly.
        final health = localApi.healthMemoryMetrics();
        expect(health['budgetViolations'], isEmpty);
        final participants = health['participants']! as Map<String, Object?>;
        expect(
          participants.keys,
          containsAll(<String>[
            'log_buffer',
            'acpd_engine_bridge',
            'built_in_browser',
            'web_chip_live',
            'session_manager',
            'hub_relay',
          ]),
        );

        memoryRegistry.clear();
        hubRelayService.dispose();
        localApi.dispose();
        webChipLiveService.dispose();
        browserService.dispose();
        agentRegistry.dispose();
        workspace.dispose();
        logBuffer.dispose();
        settings.dispose();
        await h.dispose();
      },
    );
  });
}
