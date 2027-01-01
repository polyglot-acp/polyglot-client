import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:polyglot/agents/agent_profile.dart';
import 'package:polyglot/infra/hub_protocol.dart';
import 'package:polyglot/services/acpd_engine_bridge.dart';
import 'package:polyglot/session/agent_state_event.dart';
import 'package:polyglot/session/polyglot_db.dart';
import 'package:polyglot/session/session_controller.dart';
import 'package:polyglot/session/session_manager.dart';
import 'package:polyglot/session/transcript_models.dart';

import '../helpers/test_fakes.dart';

/// Compact deterministic harness for `AcpdEngineBridge` RPC interception.
final class _TeardownRpcHarness {
  _TeardownRpcHarness({
    Set<String> autoAckTypes = const <String>{
      'providers.upsert',
      'session.create',
    },
    bool Function(Map<String, Object?> env)? onEnvelope,
  }) {
    bridge = AcpdEngineBridge.custom(
      events: _events.stream,
      sendEnvelope: (env) {
        final type = env['type'] as String? ?? '';
        final id = env['id'] as String? ?? '';
        final payload =
            (env['payload'] as Map?)?.cast<String, Object?>() ??
            const <String, Object?>{};
        sent.add((type: type, id: id, payload: payload));
        final waiter = _waiters.remove(type);
        if (waiter != null && !waiter.isCompleted) {
          waiter.complete((id: id, payload: payload));
        }
        if (onEnvelope != null) {
          return onEnvelope(env);
        }
        if (autoAckTypes.contains(type)) {
          scheduleMicrotask(() => emitAck(id));
        }
        return true;
      },
    );
    eventBus = AgentStateEventBus();
    addTearDown(() async {
      _manager?.dispose();
      bridge.dispose();
      await _events.close();
      await eventBus.dispose();
    });
  }

  final StreamController<Map<String, Object?>> _events =
      StreamController<Map<String, Object?>>.broadcast();
  final Map<String, Completer<({String id, Map<String, Object?> payload})>>
  _waiters =
      <String, Completer<({String id, Map<String, Object?> payload})>>{};

  final List<({String type, String id, Map<String, Object?> payload})> sent =
      <({String type, String id, Map<String, Object?> payload})>[];

  late final AcpdEngineBridge bridge;
  late final AgentStateEventBus eventBus;
  SessionManager? _manager;

  SessionManager createManager({PolyglotDatabase? database}) {
    final mgr = SessionManager(
      processRunner: const NoopProcessRunner(),
      eventBus: eventBus,
      database: database,
      acpdEngineBridge: bridge,
    );
    _manager = mgr;
    return mgr;
  }

  void emitEvent(Map<String, Object?> envelope) => _events.add(envelope);

  SessionController createController(String id, {bool attachEngine = true}) {
    return SessionController(
      id: id,
      profile: AgentPresets.agy(),
      workspacePath: '/workspace/demo',
      processRunner: const NoopProcessRunner(),
      eventBus: eventBus,
      acpdEngine: attachEngine ? bridge : null,
    );
  }

  Future<({String id, Map<String, Object?> payload})> nextEnvelope(
    String type,
  ) {
    final completer = _waiters.putIfAbsent(
      type,
      () => Completer<({String id, Map<String, Object?> payload})>(),
    );
    return completer.future.timeout(const Duration(seconds: 5));
  }

  void emitAck(String corrId, [String detail = 'ok']) {
    _events.add(<String, Object?>{
      'version': kHubProtocolVersion,
      'id': generateHubMessageId(),
      'type': HubMessageType.ack,
      'correlationId': corrId,
      'payload': <String, Object?>{'ok': true, 'detail': detail},
    });
  }
}

void main() {
  group('Session close() / closeAll() bounded teardown', () {
    test(
      'SessionManager.closeAll awaits session.disconnect RPC ack before returning',
      () async {
        final h = _TeardownRpcHarness();
        final mgr = h.createManager();
        final session = mgr.createSession(
          profile: AgentPresets.agy(),
          workspacePath: '/workspace/demo',
        );
        await session.connect();

        final disconnectWaiter = h.nextEnvelope('session.disconnect');
        var done = false;
        final closeAllFuture = mgr.closeAll().then((_) => done = true);

        final env = await disconnectWaiter;
        expect(env.payload['evict'], isTrue);
        await Future<void>.delayed(Duration.zero);
        expect(done, isFalse);

        h.emitAck(env.id, 'session_disconnected');
        await closeAllFuture.timeout(const Duration(seconds: 5));
        expect(done, isTrue);
      },
    );

    test(
      'SessionController.close is idempotent under concurrent and repeated calls',
      () async {
        final h = _TeardownRpcHarness();
        final controller = h.createController('sess-idempotent');
        await controller.connect();

        final disconnectWaiter = h.nextEnvelope('session.disconnect');
        final first = controller.close();
        final second = controller.close();

        final env = await disconnectWaiter;
        expect(
          h.sent.where((e) => e.type == 'session.disconnect'),
          hasLength(1),
        );

        h.emitAck(env.id);
        await Future.wait(<Future<void>>[
          first,
          second,
        ]).timeout(const Duration(seconds: 5));

        await controller.close().timeout(const Duration(seconds: 5));
        expect(
          h.sent.where((e) => e.type == 'session.disconnect'),
          hasLength(1),
        );
      },
    );

    test(
      'close() mid-ensureHydrated waits for session.create before evicting and never orphans registration',
      () async {
        final h = _TeardownRpcHarness(
          autoAckTypes: const <String>{'providers.upsert'},
        );
        final controller = h.createController('sess-mid-hydrate');

        final createWaiter = h.nextEnvelope('session.create');
        final connectFuture = controller.connect();
        final createEnv = await createWaiter;

        // Start close() while session.create is still in flight.
        final disconnectWaiter = h.nextEnvelope('session.disconnect');
        var closeDone = false;
        final closeFuture = controller.close().then((_) => closeDone = true);

        // session.disconnect must NOT race ahead of in-flight session.create.
        await Future<void>.delayed(Duration.zero);
        expect(
          h.sent.where((e) => e.type == 'session.disconnect'),
          isEmpty,
        );
        expect(closeDone, isFalse);

        // Complete session.create; close() should then issue exactly one disconnect.
        h.emitAck(createEnv.id);
        await connectFuture.timeout(const Duration(seconds: 5));
        final disconnectEnv = await disconnectWaiter;
        expect(disconnectEnv.payload['evict'], isTrue);

        h.emitAck(disconnectEnv.id);
        await closeFuture.timeout(const Duration(seconds: 5));
        expect(closeDone, isTrue);
        expect(controller.isConnectedLocally, isFalse);
        expect(
          h.sent.where((e) => e.type == 'session.disconnect'),
          hasLength(1),
        );
      },
    );

    test(
      'disconnectSession and close never throw or hang on timeout, unavailable engine, or unregistered session',
      () async {
        final h = _TeardownRpcHarness(autoAckTypes: const <String>{});
        await h.bridge
            .disconnectSession(
              'sess-timeout',
              evict: true,
              timeout: const Duration(milliseconds: 30),
            )
            .timeout(const Duration(seconds: 2));

        // Unregistered session sends zero RPCs on close().
        final unregistered = h.createController('sess-unregistered');
        await unregistered.close().timeout(const Duration(seconds: 2));
        expect(
          h.sent.where((e) => e.payload['sessionId'] == 'sess-unregistered'),
          isEmpty,
        );

        // Disposed/unavailable bridge returns immediately.
        h.bridge.dispose();
        await h.bridge
            .disconnectSession('sess-disposed', evict: true)
            .timeout(const Duration(seconds: 2));
        await h.bridge
            .deleteSession('sess-disposed')
            .timeout(const Duration(seconds: 2));
      },
    );

    test(
      'SessionManager.closeSession with deleteFromHistory awaits single session.delete RPC',
      () async {
        final h = _TeardownRpcHarness();
        final mgr = h.createManager();
        final session = mgr.createSession(
          profile: AgentPresets.agy(),
          workspacePath: '/workspace/demo',
        );
        await session.connect();

        final deleteWaiter = h.nextEnvelope('session.delete');
        var closed = false;
        final closeFuture = mgr
            .closeSession(session.state.id, deleteFromHistory: true)
            .then((_) => closed = true);

        final deleteEnv = await deleteWaiter;
        await Future<void>.delayed(Duration.zero);
        expect(closed, isFalse);
        expect(
          h.sent.where((e) => e.type == 'session.disconnect'),
          isEmpty,
        );

        h.emitAck(deleteEnv.id);
        await closeFuture.timeout(const Duration(seconds: 5));
        expect(closed, isTrue);
      },
    );
  });

  group('SessionPromptDispatcher.enqueuePrompt serialization', () {
    test(
      'rapid synchronous enqueuePrompt calls dispatch in strict FIFO order awaiting each prior ack',
      () async {
        final promptAcks = <String>[];
        final promptTexts = <String>[];
        final promptWaiters = <Completer<void>>[
          Completer<void>(),
          Completer<void>(),
          Completer<void>(),
        ];
        late final _TeardownRpcHarness h;
        h = _TeardownRpcHarness(
          onEnvelope: (env) {
            final type = env['type'] as String? ?? '';
            final id = env['id'] as String? ?? '';
            final payload =
                (env['payload'] as Map?)?.cast<String, Object?>() ??
                const <String, Object?>{};
            if (type == 'providers.upsert' || type == 'session.create') {
              scheduleMicrotask(() => h.emitAck(id));
              return true;
            }
            if (type == 'prompt.send' &&
                payload['dispatchMode'] == 'enqueue') {
              final idx = promptAcks.length;
              promptAcks.add(id);
              promptTexts.add(payload['prompt'] as String? ?? '');
              if (idx < promptWaiters.length &&
                  !promptWaiters[idx].isCompleted) {
                promptWaiters[idx].complete();
              }
              return true;
            }
            return true;
          },
        );
        final controller = h.createController('sess-fifo');
        await controller.connect();

        controller.enqueuePrompt('first');
        controller.enqueuePrompt('second');
        controller.enqueuePrompt('third');

        await promptWaiters[0].future.timeout(const Duration(seconds: 5));
        await Future<void>.delayed(Duration.zero);
        expect(promptTexts, equals(<String>['first']));

        h.emitAck(promptAcks[0]);
        await promptWaiters[1].future.timeout(const Duration(seconds: 5));
        await Future<void>.delayed(Duration.zero);
        expect(promptTexts, equals(<String>['first', 'second']));

        h.emitAck(promptAcks[1]);
        await promptWaiters[2].future.timeout(const Duration(seconds: 5));
        expect(promptTexts, equals(<String>['first', 'second', 'third']));

        h.emitAck(promptAcks[2]);
        await Future<void>.delayed(Duration.zero);
      },
    );
  });

  group('SessionController.disconnectIdleForMemory pending-ack window', () {
    test(
      'selectSession during pending disconnect ack preserves reloaded entries after ack arrives',
      () async {
        final db = PolyglotDatabase.inMemory();
        addTearDown(db.close);
        final h = _TeardownRpcHarness(
          autoAckTypes: const <String>{
            'providers.upsert',
            'session.create',
            'session.hydrate',
          },
        );
        final now = DateTime.utc(2026, 12, 31, 3);
        db.saveSession(
          SessionSnapshot(
            id: 'sess-bg-reap',
            agentProfileId: AgentPresets.agy().id,
            workspacePath: '/workspace/demo',
            entries: <TranscriptEntry>[
              UserPromptEntry(id: 'u-1', timestamp: now, text: 'hello'),
              AssistantMessageEntry(
                id: 'a-1',
                timestamp: now.add(const Duration(seconds: 1)),
                text: 'world',
                isStreaming: false,
                agentId: 'agy',
              ),
            ],
            entriesLoaded: true,
            persistedEntryCount: 2,
          ),
        );
        final mgr = h.createManager(database: db);
        mgr.restoreFromDatabase();
        final bg = mgr.sessions.single;
        final active = mgr.createSession(
          profile: AgentPresets.agy(),
          workspacePath: '/workspace/demo',
        );
        bg.ensureEntriesLoaded();
        await bg.connect();
        mgr.selectSession(active.state.id);
        expect(bg.state.entries, hasLength(2));
        expect(bg.isEligibleForIdleReap, isTrue);

        // Hold back session.disconnect ack while user opens the background tab.
        final disconnectWaiter = h.nextEnvelope('session.disconnect');
        final reapFuture = bg.disconnectIdleForMemory(unloadColdEntries: true);
        final disconnectEnv = await disconnectWaiter;

        mgr.selectSession(bg.state.id);
        expect(mgr.activeSessionId, bg.state.id);
        expect(bg.state.entriesLoaded, isTrue);
        expect(bg.state.entries, hasLength(2));

        // Release ack: active session's entries must NOT be wiped to empty.
        h.emitAck(disconnectEnv.id, 'session_disconnected');
        expect(
          await reapFuture.timeout(const Duration(seconds: 5)),
          isTrue,
        );
        expect(bg.state.entriesLoaded, isTrue);
        expect(bg.state.entries, hasLength(2));
      },
    );

    test(
      'sendPrompt during pending disconnect ack keeps session warm instead of overwriting isColdRestored',
      () async {
        late final _TeardownRpcHarness h;
        final disconnectSent = Completer<String>();
        h = _TeardownRpcHarness(
          onEnvelope: (env) {
            final type = env['type'] as String? ?? '';
            final id = env['id'] as String? ?? '';
            final payload =
                (env['payload'] as Map?)?.cast<String, Object?>() ??
                const <String, Object?>{};
            if (type == 'providers.upsert' ||
                type == 'session.create' ||
                type == 'session.hydrate') {
              scheduleMicrotask(() => h.emitAck(id));
              return true;
            }
            if (type == 'session.disconnect') {
              if (!disconnectSent.isCompleted) disconnectSent.complete(id);
              return true;
            }
            if (type == 'prompt.send') {
              final sid = payload['sessionId'] as String? ?? '';
              scheduleMicrotask(() {
                h.emitEvent(<String, Object?>{
                  'version': kHubProtocolVersion,
                  'id': generateHubMessageId(),
                  'type': HubMessageType.sessionDelta,
                  'payload': <String, Object?>{
                    'sessionId': sid,
                    'seq': 1,
                    'ops': <Map<String, Object?>>[
                      <String, Object?>{
                        'op': 'status_update',
                        'status': 'running',
                        'activityState': 'thinking',
                      },
                    ],
                  },
                });
                h.emitAck(id);
              });
              return true;
            }
            return true;
          },
        );
        final controller = h.createController('sess-idle-send');
        await controller.connect();
        expect(controller.state.isColdRestored, isFalse);

        // Hold back session.disconnect ack while user sends a prompt on the tab.
        final reapFuture = controller.disconnectIdleForMemory(
          unloadColdEntries: false,
        );
        final disconnectId = await disconnectSent.future.timeout(
          const Duration(seconds: 5),
        );

        await controller
            .sendPrompt('resume now')
            .timeout(const Duration(seconds: 5));
        await Future<void>.delayed(Duration.zero);
        expect(controller.isConnectedLocally, isTrue);
        expect(controller.state.status, SessionStatus.running);
        expect(controller.state.isColdRestored, isFalse);

        // Release ack: running session must NOT be marked isColdRestored=true.
        h.emitAck(disconnectId, 'session_disconnected');
        expect(
          await reapFuture.timeout(const Duration(seconds: 5)),
          isTrue,
        );
        expect(controller.isConnectedLocally, isTrue);
        expect(controller.state.status, SessionStatus.running);
        expect(controller.state.isColdRestored, isFalse);
      },
    );
  });
}
