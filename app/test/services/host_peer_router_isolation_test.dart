import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot/agents/agent_registry.dart';
import 'package:polyglot/infra/desktop_peer_identity_store.dart';
import 'package:polyglot/infra/hub_protocol.dart';
import 'package:polyglot/infra/json_store.dart';
import 'package:polyglot/infra/log_buffer.dart';
import 'package:polyglot/infra/process_runner.dart';
import 'package:polyglot/services/app_settings.dart';
import 'package:polyglot/services/hub_relay_service.dart';
import 'package:polyglot/services/relay/desktop_peer_trust_sync.dart';
import 'package:polyglot/services/relay/host_peer_router.dart';
import 'package:polyglot/services/relay/relay_host_handler.dart';
import 'package:polyglot/services/workspace_service.dart';
import 'package:polyglot/session/agent_state_event.dart';
import 'package:polyglot/session/polyglot_db.dart';
import 'package:polyglot/session/session_controller.dart';
import 'package:polyglot/session/session_manager.dart';

import '../helpers/fake_acpd_engine_bridge.dart';

final class _FakeProcessRunner implements ProcessRunner {
  @override
  Future<String?> findExecutable(
    String command, {
    List<String> extraSearchPaths = const <String>[],
  }) async => '/fake/bin/$command';

  @override
  Future<CommandOutput> run(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
    Duration? timeout,
  }) async => const CommandOutput(exitCode: 0, stdout: '1.0.0', stderr: '');

  @override
  Future<ManagedProcess> start(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
  }) => throw UnsupportedError('Not used in unit test');
}

/// Deterministic in-memory [HubFrameChannel] simulating a direct LAN / iroh
/// peer connection without binding real network sockets.
final class _InMemoryDirectChannel implements HubFrameChannel {
  _InMemoryDirectChannel({
    required this.channelId,
    this.kind = HubTransportKind.lanDirect,
    this.pinnedNodeId,
  });

  @override
  final String channelId;

  @override
  final HubTransportKind kind;

  @override
  final String? pinnedNodeId;

  final List<HubEnvelope> outbound = <HubEnvelope>[];
  final StreamController<HubEnvelope> _incoming =
      StreamController<HubEnvelope>.broadcast();
  final StreamController<HubLinkHealth> _health =
      StreamController<HubLinkHealth>.broadcast();
  bool _open = true;

  @override
  bool get isOpen => _open;

  @override
  Stream<HubEnvelope> get incoming => _incoming.stream;

  @override
  Stream<HubLinkHealth> get healthStream => _health.stream;

  void receiveFromPeer(HubEnvelope envelope) {
    if (!_open || _incoming.isClosed) return;
    _incoming.add(envelope);
  }

  @override
  void sendEncoded(
    String encodedJson, {
    int maxFrameBytes = kDefaultHubMaxOutboundFrameBytes,
  }) {
    if (!_open) {
      throw const HubRelayException('Direct channel is closed.');
    }
    final map = (jsonDecode(encodedJson) as Map<Object?, Object?>).map(
      (k, v) => MapEntry(k.toString(), v),
    );
    outbound.add(HubEnvelope.fromJson(map));
  }

  @override
  Future<void> close([int? code, String? reason]) async {
    if (!_open) return;
    _open = false;
    if (!_health.isClosed) {
      _health.add(
        HubLinkHealth(
          kind: kind,
          connected: false,
          failureReason: reason,
        ),
      );
      await _health.close();
    }
    if (!_incoming.isClosed) {
      await _incoming.close();
    }
  }
}

final class _FakeLanConnector implements HubTransportConnector {
  @override
  HubTransportKind get kind => HubTransportKind.lanDirect;

  @override
  bool canConnect(PeerRouteCandidate candidate) =>
      candidate.lanAddrs.isNotEmpty;

  @override
  Future<HubBoundLink> connect(
    PeerRouteCandidate candidate, {
    required ProbeTrigger trigger,
    Duration? timeout,
  }) async => HubBoundLink(
    frameChannel: _InMemoryDirectChannel(
      channelId: 'lan-${candidate.nodeId}',
      pinnedNodeId: candidate.nodeId,
    ),
    nodeId: candidate.nodeId,
    networkId: candidate.networkId,
  );
}

Future<void> _flushMicrotasks() async {
  for (var i = 0; i < 6; i++) {
    await Future<void>.value();
  }
}

void main() {
  group('PLG-41 HostPeerRouter multi-link isolation & process-level wireSeq', () {
    late Directory tmpDir;
    late SettingsService settingsService;
    late PolyglotDatabase db;
    late WorkspaceService workspaceService;
    late FakeAcpdEngineBridge fakeEngine;
    late AgentRegistry agentRegistry;
    late SessionManager sessionManager;
    late HostPeerRouter router;
    late RelayHostHandler handler;
    late bool relayConnected;
    late bool relayRegistered;
    late List<HubEnvelope> relayOutbound;
    late SessionController session;

    setUp(() async {
      tmpDir = Directory.systemTemp.createTempSync('plg41_router_');
      settingsService = SettingsService(
        store: JsonStore(filePath: p.join(tmpDir.path, 'settings.json')),
      );
      db = PolyglotDatabase.inMemory();
      workspaceService = WorkspaceService(settingsService: settingsService);
      fakeEngine = FakeAcpdEngineBridge(autoEchoPrompt: false);
      final runner = _FakeProcessRunner();
      final logBuffer = LogBuffer();
      agentRegistry = AgentRegistry(
        processRunner: runner,
        settingsService: settingsService,
        database: db,
        logBuffer: logBuffer,
      )..attachAcpdEngineBridge(fakeEngine.bridge);
      sessionManager = SessionManager(
        processRunner: runner,
        eventBus: AgentStateEventBus(),
        logBuffer: logBuffer,
        database: db,
        agentRegistry: agentRegistry,
        acpdEngineBridge: fakeEngine.bridge,
      );

      session = sessionManager.createSession(
        profile: agentRegistry.defaultAdapter.profile,
        workspacePath: tmpDir.path,
        initialTitle: 'PLG-41 Session',
      );
      await session.ensureRustEngineHydrated();

      relayConnected = true;
      relayRegistered = true;
      relayOutbound = <HubEnvelope>[];
      router = HostPeerRouter();
      router.attachLink(
        CallbackHubFrameChannel(
          channelId: HostPeerRouter.relayHubLinkId,
          kind: HubTransportKind.relayWs,
          sendEnvelope: relayOutbound.add,
          isOpen: () => relayConnected,
        ),
        linkId: HostPeerRouter.relayHubLinkId,
        listenIncoming: false,
      );

      handler = RelayHostHandler(
        settingsService: settingsService,
        workspaceService: workspaceService,
        agentRegistry: agentRegistry,
        getSessionManager: () => sessionManager,
        appVersion: '1.0.0-test',
        isConnected: () => relayConnected,
        isRegisteredAsNode: () => relayRegistered,
        getLocalNodeId: () => 'node-desktop-1',
        getLocalDeviceName: () => 'Desktop Host',
        peerRouter: router,
        acpdEngineBridge: fakeEngine.bridge,
        getLocalPeerPublicKey: () => 'a' * 64,
        getLocalDirectHints: () => PeerDirectHints(
          lanAddrs: const <String>['192.0.2.10:8443'],
          certFingerprint: 'sha256:abcdef0123456789',
        ),
      );
      handler.attachSessionManager();
    });

    tearDown(() {
      handler.dispose();
      router.dispose();
      sessionManager.dispose();
      db.close();
      if (tmpDir.existsSync()) {
        tmpDir.deleteSync(recursive: true);
      }
    });

    test(
      'Relay disconnect isolates direct LAN peer with strictly contiguous wireSeq, zero resets, and zero drops',
      () async {
        final sid = session.state.id;
        final lanPeer = _InMemoryDirectChannel(
          channelId: 'lan-peer-1',
          pinnedNodeId: 'peer-phone-1',
        );
        router.attachLink(lanPeer, linkId: 'lan-peer-1');

        // Both Relay and LAN peer subscribe to the same session.
        await handler.handleSessionSubscribe(
          HubEnvelope(
            id: 'sub-relay-1',
            type: HubMessageType.sessionSubscribe,
            payload: <String, Object?>{'sessionId': sid},
          ),
          linkId: HostPeerRouter.relayHubLinkId,
        );
        lanPeer.receiveFromPeer(
          HubEnvelope(
            id: 'sub-lan-1',
            type: HubMessageType.sessionSubscribe,
            payload: <String, Object?>{'sessionId': sid},
          ),
        );
        await _flushMicrotasks();

        // Both links receive their own correlated snapshot, never the other's.
        expect(
          relayOutbound.where(
            (e) =>
                e.type == HubMessageType.sessionSnapshot &&
                e.correlationId == 'sub-relay-1',
          ),
          hasLength(1),
        );
        expect(
          relayOutbound.where((e) => e.correlationId == 'sub-lan-1'),
          isEmpty,
        );
        expect(
          lanPeer.outbound.where(
            (e) =>
                e.type == HubMessageType.sessionSnapshot &&
                e.correlationId == 'sub-lan-1',
          ),
          hasLength(1),
        );
        expect(
          lanPeer.outbound.where((e) => e.correlationId == 'sub-relay-1'),
          isEmpty,
        );

        final initialSeq = handler.catalogBridge.currentWireSeq(sid)!;

        // Emit 2 deltas while both links are up.
        fakeEngine.emitDelta(sid, <Map<String, Object?>>[
          <String, Object?>{
            'op': 'entry_append',
            'entry': <String, Object?>{
              'id': 'e-1',
              'type': 'user_prompt',
              'text': 'delta 1',
              'timestamp': '2027-01-01T00:00:01Z',
            },
          },
        ]);
        fakeEngine.emitDelta(sid, <Map<String, Object?>>[
          <String, Object?>{
            'op': 'entry_append',
            'entry': <String, Object?>{
              'id': 'e-2',
              'type': 'assistant_message',
              'text': 'delta 2',
              'isStreaming': false,
              'timestamp': '2027-01-01T00:00:02Z',
            },
          },
        ]);
        await _flushMicrotasks();

        expect(handler.catalogBridge.currentWireSeq(sid), initialSeq + 2);
        final relayDeltaCountBeforeDrop = relayOutbound
            .where((e) => e.type == HubMessageType.sessionDelta)
            .length;
        expect(relayDeltaCountBeforeDrop, 2);

        // Simulate abrupt central Relay Hub disconnect.
        relayConnected = false;
        relayRegistered = false;
        handler.handleLinkDisconnected(HostPeerRouter.relayHubLinkId);

        // Direct LAN peer MUST remain active, subscribed, and untouched.
        expect(router.isLinkActive('lan-peer-1'), isTrue);
        expect(router.isLinkActive(HostPeerRouter.relayHubLinkId), isFalse);
        expect(handler.relayedSessionCount, 1);
        expect(handler.catalogBridge.currentWireSeq(sid), initialSeq + 2);

        // Emit 2 more deltas while Relay Hub is completely offline.
        fakeEngine.emitDelta(sid, <Map<String, Object?>>[
          <String, Object?>{
            'op': 'entry_append',
            'entry': <String, Object?>{
              'id': 'e-3',
              'type': 'user_prompt',
              'text': 'delta 3 while relay offline',
              'timestamp': '2027-01-01T00:00:03Z',
            },
          },
        ]);
        fakeEngine.emitDelta(sid, <Map<String, Object?>>[
          <String, Object?>{
            'op': 'entry_append',
            'entry': <String, Object?>{
              'id': 'e-4',
              'type': 'assistant_message',
              'text': 'delta 4 while relay offline',
              'isStreaming': false,
              'timestamp': '2027-01-01T00:00:04Z',
            },
          },
        ]);
        await _flushMicrotasks();

        // Relay received zero post-disconnect frames.
        expect(
          relayOutbound
              .where((e) => e.type == HubMessageType.sessionDelta)
              .length,
          relayDeltaCountBeforeDrop,
        );

        // Direct LAN peer received strictly contiguous wireSeq 1..4 with zero gap.
        final lanDeltaSeqs = lanPeer.outbound
            .where((e) => e.type == HubMessageType.sessionDelta)
            .map((e) => (e.payload['seq']! as num).toInt())
            .toList();
        expect(
          lanDeltaSeqs,
          equals(<int>[
            initialSeq + 1,
            initialSeq + 2,
            initialSeq + 3,
            initialSeq + 4,
          ]),
        );
        expect(handler.catalogBridge.currentWireSeq(sid), initialSeq + 4);
      },
    );

    test(
      'Unicast RPC replies never cross links, orphan replies drop safely, and approval.resolved broadcasts to all active links',
      () async {
        final sid = session.state.id;
        final lanPeer = _InMemoryDirectChannel(
          channelId: 'lan-peer-rpc',
          pinnedNodeId: 'peer-phone-2',
        );
        final irohPeer = _InMemoryDirectChannel(
          channelId: 'iroh-peer-rpc',
          kind: HubTransportKind.irohP2p,
          pinnedNodeId: 'peer-tablet-1',
        );
        router.attachLink(lanPeer, linkId: 'lan-peer-rpc');
        router.attachLink(irohPeer, linkId: 'iroh-peer-rpc');

        // Concurrent unicast RPCs from all 3 links.
        await handler.handleNodeSkillsList(
          HubEnvelope(
            id: 'rpc-relay',
            type: HubMessageType.nodeSkillsList,
            payload: const <String, Object?>{},
          ),
          linkId: HostPeerRouter.relayHubLinkId,
        );
        lanPeer.receiveFromPeer(
          HubEnvelope(
            id: 'rpc-lan',
            type: HubMessageType.nodeSkillsList,
            payload: const <String, Object?>{},
          ),
        );
        irohPeer.receiveFromPeer(
          HubEnvelope(
            id: 'rpc-iroh',
            type: HubMessageType.nodeSessionsList,
            payload: const <String, Object?>{},
          ),
        );
        await _flushMicrotasks();

        expect(
          relayOutbound.where((e) => e.correlationId == 'rpc-relay'),
          hasLength(1),
        );
        expect(
          relayOutbound.where(
            (e) =>
                e.correlationId == 'rpc-lan' || e.correlationId == 'rpc-iroh',
          ),
          isEmpty,
        );
        expect(
          lanPeer.outbound.where((e) => e.correlationId == 'rpc-lan'),
          hasLength(1),
        );
        expect(
          lanPeer.outbound.where(
            (e) =>
                e.correlationId == 'rpc-relay' ||
                e.correlationId == 'rpc-iroh',
          ),
          isEmpty,
        );
        expect(
          irohPeer.outbound.where((e) => e.correlationId == 'rpc-iroh'),
          hasLength(1),
        );
        expect(
          irohPeer.outbound.where(
            (e) =>
                e.correlationId == 'rpc-relay' || e.correlationId == 'rpc-lan',
          ),
          isEmpty,
        );

        // Record an in-flight correlation on irohPeer, then close irohPeer before
        // reply arrives: reply MUST drop cleanly without leaking to Relay or LAN.
        router.recordInboundRequest(
          'iroh-peer-rpc',
          HubEnvelope(
            id: 'rpc-orphan',
            type: HubMessageType.nodeSkillsList,
            payload: const <String, Object?>{},
          ),
        );
        await irohPeer.close();
        await _flushMicrotasks();
        expect(router.originLinkForCorrelation('rpc-orphan'), isNull);

        // Single-winner approval arbitration: acpd-core emits approval.requested
        // -> both surviving links receive it; LAN peer decides -> acpd-core
        // resolves -> BOTH Relay and LAN peer receive approval.resolved.
        final decisionFuture = fakeEngine.requestApproval(
          sessionId: sid,
          kind: 'permission',
          permission: const <String, Object?>{
            'toolCallId': 'tc-arb',
            'toolName': 'run_command',
            'title': 'Run tests',
            'kind': 'execute',
            'options': <Map<String, Object?>>[
              <String, Object?>{
                'optionId': 'allow_once',
                'name': 'Allow once',
                'kind': 'allow_once',
              },
            ],
          },
        );
        await _flushMicrotasks();

        final relayApprReq = relayOutbound
            .where((e) => e.type == HubMessageType.approvalRequested)
            .toList();
        final lanApprReq = lanPeer.outbound
            .where((e) => e.type == HubMessageType.approvalRequested)
            .toList();
        expect(relayApprReq, hasLength(1));
        expect(lanApprReq, hasLength(1));
        final approvalId = relayApprReq.single.payload['approvalId']! as String;

        lanPeer.receiveFromPeer(
          HubEnvelope(
            id: 'decide-lan-1',
            type: HubMessageType.approvalDecide,
            payload: <String, Object?>{
              'approvalId': approvalId,
              'outcome': const <String, Object?>{
                'status': 'selected',
                'optionId': 'allow_once',
              },
            },
          ),
        );
        final resolvedOutcome = await decisionFuture;
        await _flushMicrotasks();

        expect(resolvedOutcome['optionId'], 'allow_once');
        expect(
          relayOutbound.where(
            (e) =>
                e.type == HubMessageType.approvalResolved &&
                e.payload['approvalId'] == approvalId,
          ),
          hasLength(1),
        );
        expect(
          lanPeer.outbound.where(
            (e) =>
                e.type == HubMessageType.approvalResolved &&
                e.payload['approvalId'] == approvalId,
          ),
          hasLength(1),
        );
      },
    );

    test(
      'Cross-link fromSeq incremental resume returns up_to_date or replayed deltas instead of full snapshot',
      () async {
        final sid = session.state.id;

        // 1. Link 1 (Relay) subscribes and receives baseline + 2 deltas.
        await handler.handleSessionSubscribe(
          HubEnvelope(
            id: 'sub-link1',
            type: HubMessageType.sessionSubscribe,
            payload: <String, Object?>{'sessionId': sid},
          ),
          linkId: HostPeerRouter.relayHubLinkId,
        );
        await _flushMicrotasks();
        final baseSeq = handler.catalogBridge.currentWireSeq(sid)!;

        fakeEngine.emitDelta(sid, <Map<String, Object?>>[
          <String, Object?>{
            'op': 'entry_append',
            'entry': <String, Object?>{
              'id': 'h-1',
              'type': 'user_prompt',
              'text': 'first',
              'timestamp': '2027-01-01T00:01:01Z',
            },
          },
        ]);
        fakeEngine.emitDelta(sid, <Map<String, Object?>>[
          <String, Object?>{
            'op': 'entry_append',
            'entry': <String, Object?>{
              'id': 'h-2',
              'type': 'assistant_message',
              'text': 'second',
              'isStreaming': false,
              'timestamp': '2027-01-01T00:01:02Z',
            },
          },
        ]);
        await _flushMicrotasks();
        final seqAtHandover = baseSeq + 2;
        expect(handler.catalogBridge.currentWireSeq(sid), seqAtHandover);

        // 2. Link 1 disconnects completely (0 active links): wireSeq & deltaRing
        //    MUST be preserved on the host process.
        relayConnected = false;
        handler.handleLinkDisconnected(HostPeerRouter.relayHubLinkId);
        expect(router.hasActiveLinks, isFalse);
        expect(handler.catalogBridge.currentWireSeq(sid), seqAtHandover);

        // 3. Link 2 (Direct LAN) connects and subscribes with `fromSeq: seqAtHandover`
        //    -> receives `up_to_date` ack, ZERO `session.snapshot`.
        final lanPeerUpToDate = _InMemoryDirectChannel(
          channelId: 'lan-handover-1',
          pinnedNodeId: 'peer-phone-1',
        );
        router.attachLink(lanPeerUpToDate, linkId: 'lan-handover-1');
        lanPeerUpToDate.receiveFromPeer(
          HubEnvelope(
            id: 'sub-link2-utd',
            type: HubMessageType.sessionSubscribe,
            payload: <String, Object?>{
              'sessionId': sid,
              'fromSeq': seqAtHandover,
            },
          ),
        );
        await _flushMicrotasks();

        expect(
          lanPeerUpToDate.outbound.where(
            (e) => e.type == HubMessageType.sessionSnapshot,
          ),
          isEmpty,
        );
        final utdAck = lanPeerUpToDate.outbound.singleWhere(
          (e) =>
              e.type == HubMessageType.ack &&
              e.correlationId == 'sub-link2-utd',
        );
        expect(utdAck.payload['detail'], 'up_to_date');
        expect(utdAck.payload['seq'], seqAtHandover);

        // 4. Emit 2 new deltas while Link 2 is live (and Link 3 hasn't joined yet).
        fakeEngine.emitDelta(sid, <Map<String, Object?>>[
          <String, Object?>{
            'op': 'entry_append',
            'entry': <String, Object?>{
              'id': 'h-3',
              'type': 'user_prompt',
              'text': 'third',
              'timestamp': '2027-01-01T00:01:03Z',
            },
          },
        ]);
        fakeEngine.emitDelta(sid, <Map<String, Object?>>[
          <String, Object?>{
            'op': 'entry_append',
            'entry': <String, Object?>{
              'id': 'h-4',
              'type': 'assistant_message',
              'text': 'fourth',
              'isStreaming': false,
              'timestamp': '2027-01-01T00:01:04Z',
            },
          },
        ]);
        await _flushMicrotasks();
        final lanPeer2DeltaCountBeforeLink3 = lanPeerUpToDate.outbound
            .where((e) => e.type == HubMessageType.sessionDelta)
            .length;
        expect(lanPeer2DeltaCountBeforeLink3, 2);

        // 5. Link 3 (iroh P2P) joins with `fromSeq: seqAtHandover` -> receives
        //    ONLY the 2 incremental replayed deltas + `replayed` ack (NO full
        //    snapshot), and Link 2 does NOT receive duplicate replayed deltas!
        final irohPeer = _InMemoryDirectChannel(
          channelId: 'iroh-handover-2',
          kind: HubTransportKind.irohP2p,
          pinnedNodeId: 'peer-phone-2',
        );
        router.attachLink(irohPeer, linkId: 'iroh-handover-2');
        irohPeer.receiveFromPeer(
          HubEnvelope(
            id: 'sub-link3-replay',
            type: HubMessageType.sessionSubscribe,
            payload: <String, Object?>{
              'sessionId': sid,
              'fromSeq': seqAtHandover,
            },
          ),
        );
        await _flushMicrotasks();

        expect(
          irohPeer.outbound.where(
            (e) => e.type == HubMessageType.sessionSnapshot,
          ),
          isEmpty,
        );
        final replayedSeqs = irohPeer.outbound
            .where((e) => e.type == HubMessageType.sessionDelta)
            .map((e) => (e.payload['seq']! as num).toInt())
            .toList();
        expect(replayedSeqs, equals(<int>[seqAtHandover + 1, seqAtHandover + 2]));
        final replayedAck = irohPeer.outbound.singleWhere(
          (e) =>
              e.type == HubMessageType.ack &&
              e.correlationId == 'sub-link3-replay',
        );
        expect(replayedAck.payload['detail'], 'replayed');
        expect(replayedAck.payload['replayed'], 2);
        expect(replayedAck.payload['seq'], seqAtHandover + 2);

        // Link 2 was NOT spammed with Link 3's targeted replay deltas!
        expect(
          lanPeerUpToDate.outbound
              .where((e) => e.type == HubMessageType.sessionDelta)
              .length,
          lanPeer2DeltaCountBeforeLink3,
        );

        // 6. Evicting the closed local session clears its process-level wireSeq.
        handler.evictClosedSession(sid);
        expect(handler.catalogBridge.currentWireSeq(sid), isNull);
      },
    );

    test(
      'node.register and node.inventory advertise peerPublicKey and directHints',
      () {
        handler.sendNodeRegister();
        final reg = relayOutbound.singleWhere(
          (e) => e.type == HubMessageType.nodeRegister,
        );
        expect(reg.payload['peerPublicKey'], 'a' * 64);
        final regHints = reg.payload['directHints'] as Map<Object?, Object?>?;
        expect(regHints, isNotNull);
        expect(regHints!['lanAddrs'], equals(<String>['192.0.2.10:8443']));
        expect(regHints['certFingerprint'], 'sha256:abcdef0123456789');

        handler.sendNodeInventory();
        final inv = relayOutbound.singleWhere(
          (e) => e.type == HubMessageType.nodeInventory,
        );
        expect(inv.payload['peerPublicKey'], 'a' * 64);
        final invHints = inv.payload['directHints'] as Map<Object?, Object?>?;
        expect(invHints?['lanAddrs'], equals(<String>['192.0.2.10:8443']));
      },
    );

    test(
      'HubRelayService exposes pluggable PeerRouteCoordinator and registerTransportConnector',
      () async {
        final relayService = HubRelayService(
          settingsService: settingsService,
          workspaceService: workspaceService,
          agentRegistry: agentRegistry,
          getSessionManager: () => sessionManager,
          acpdEngineBridge: fakeEngine.bridge,
          peerIdentityStore: DesktopPeerIdentityStore(
            protector: MemoryDesktopSecretProtector(),
          ),
          peerTrustSync: DesktopPeerTrustSync(
            identityStore: DesktopPeerIdentityStore(
              protector: MemoryDesktopSecretProtector(),
            ),
          ),
        );
        addTearDown(relayService.dispose);

        relayService.registerTransportConnector(_FakeLanConnector());
        final link = await relayService.routeCoordinator.probeRoute(
          PeerRouteCandidate(
            nodeId: 'peer-lan-1',
            directHints: PeerDirectHints(
              lanAddrs: const <String>['192.0.2.99:8443'],
            ),
          ),
          trigger: ProbeTrigger.manual,
        );
        expect(link, isNotNull);
        expect(link!.kind, HubTransportKind.lanDirect);
        expect(
          relayService.routeCoordinator.activeKindFor('peer-lan-1'),
          HubTransportKind.lanDirect,
        );
      },
    );

    test(
      'P1-1: orphaned correlated unicast replies drop fail-closed and NEVER leak onto relay-hub',
      () async {
        final lanPeer = _InMemoryDirectChannel(
          channelId: 'lan-peer-orphan',
          pinnedNodeId: 'peer-phone-orphan',
        );
        router.attachLink(lanPeer, linkId: 'lan-peer-orphan');

        router.recordInboundRequest(
          'lan-peer-orphan',
          HubEnvelope(
            id: 'corr-direct-secret',
            type: HubMessageType.nodeFileRead,
            payload: const <String, Object?>{'path': 'secret.txt'},
          ),
        );
        // Direct peer drops mid-RPC; late reply must return 0 and NEVER leak to Relay.
        await lanPeer.close();
        await _flushMicrotasks();

        relayOutbound.clear();
        for (final reply in <HubEnvelope>[
          HubEnvelope(
            type: HubMessageType.ack,
            correlationId: 'corr-direct-secret',
            payload: const <String, Object?>{'ok': true, 'secret': 'nope'},
          ),
          HubEnvelope(
            type: HubMessageType.error,
            correlationId: 'corr-direct-secret',
            payload: const <String, Object?>{'code': 'err', 'message': 'x'},
          ),
          HubEnvelope(
            type: HubMessageType.sessionEntriesPageResult,
            correlationId: 'corr-direct-secret',
            payload: const <String, Object?>{'sessionId': 's1'},
          ),
          HubEnvelope(
            type: HubMessageType.sessionSnapshot,
            correlationId: 'corr-direct-secret',
            payload: const <String, Object?>{'header': <String, Object?>{'id': 's1'}},
          ),
        ]) {
          expect(router.routeOutbound(reply), 0);
        }
        expect(relayOutbound, isEmpty);

        // Uncorrelated ack (no correlationId) still routes to relay-hub.
        final delivered = router.routeOutbound(
          HubEnvelope(
            type: HubMessageType.ack,
            payload: const <String, Object?>{'ok': true},
          ),
        );
        expect(delivered, 1);
        expect(relayOutbound, hasLength(1));

        // Defense-in-depth: even if correlation map evicts under burst pressure,
        // Dart-side RPC replies with explicit targetLinkId still return strictly
        // to the requesting direct peer without touching relay-hub.
        final tinyRouter = HostPeerRouter(maxPendingCorrelations: 1);
        addTearDown(tinyRouter.dispose);
        final relayOut2 = <HubEnvelope>[];
        tinyRouter.attachLink(
          CallbackHubFrameChannel(
            channelId: HostPeerRouter.relayHubLinkId,
            kind: HubTransportKind.relayWs,
            sendEnvelope: relayOut2.add,
            isOpen: () => true,
          ),
          linkId: HostPeerRouter.relayHubLinkId,
          listenIncoming: false,
        );
        final direct2 = _InMemoryDirectChannel(channelId: 'lan-tiny');
        tinyRouter.attachLink(direct2, linkId: 'lan-tiny');
        final tinyHandler = RelayHostHandler(
          settingsService: settingsService,
          workspaceService: workspaceService,
          agentRegistry: agentRegistry,
          getSessionManager: () => sessionManager,
          appVersion: '1.0.0-test',
          isConnected: () => true,
          isRegisteredAsNode: () => true,
          getLocalNodeId: () => 'node-desktop-1',
          getLocalDeviceName: () => 'Desktop Host',
          peerRouter: tinyRouter,
          acpdEngineBridge: fakeEngine.bridge,
        );
        addTearDown(tinyHandler.dispose);
        // Evict correlation table concurrently via another link's request.
        tinyRouter.recordInboundRequest(
          HostPeerRouter.relayHubLinkId,
          HubEnvelope(
            id: 'burst-other',
            type: HubMessageType.nodeSkillsList,
            payload: const <String, Object?>{},
          ),
        );
        await tinyHandler.handleSessionEntriesPage(
          HubEnvelope(
            id: 'lan-page-req',
            type: HubMessageType.sessionEntriesPage,
            payload: <String, Object?>{
              'nodeId': 'node-desktop-1',
              'sessionId': session.state.id,
            },
          ),
          linkId: 'lan-tiny',
        );
        expect(direct2.outbound.where((e) => e.correlationId == 'lan-page-req'), hasLength(1));
        expect(relayOut2, isEmpty);
      },
    );

    test(
      'P1-4 & P2-7: HostPeerRouter.dispose closes direct channels and HubRelayService.unpair severs direct peers and resets trust epoch',
      () async {
        final trustFile = p.join(tmpDir.path, 'peer_trust_cache.json');
        final idStore = DesktopPeerIdentityStore(
          protector: MemoryDesktopSecretProtector(),
        );
        final trustSync = DesktopPeerTrustSync(
          identityStore: idStore,
          cacheStore: FilePeerTrustCacheStore(filePath: trustFile),
        );
        trustSync.cache.upsert(
          PeerTrustRecord(
            nodeId: 'old-peer',
            deviceId: 'old-peer',
            peerPublicKey: 'c' * 64,
            revocationEpoch: 9,
            trustedAt: DateTime.utc(2027, 1, 1),
          ),
        );
        await FilePeerTrustCacheStore(filePath: trustFile).save(trustSync.cache);
        expect(File(trustFile).existsSync(), isTrue);

        final relayService = HubRelayService(
          settingsService: settingsService,
          workspaceService: workspaceService,
          agentRegistry: agentRegistry,
          getSessionManager: () => sessionManager,
          acpdEngineBridge: fakeEngine.bridge,
          peerIdentityStore: idStore,
          peerTrustSync: trustSync,
        );
        addTearDown(relayService.dispose);

        final directIncoming = _InMemoryDirectChannel(
          channelId: 'lan-incoming-old-tenant',
          pinnedNodeId: 'old-peer',
        );
        relayService.attachDirectPeerChannel(
          directIncoming,
          linkId: 'lan-incoming-old-tenant',
          peerNodeId: 'old-peer',
        );
        relayService.registerTransportConnector(_FakeLanConnector());
        final outboundDirect = await relayService.routeCoordinator.probeRoute(
          PeerRouteCandidate(
            nodeId: 'old-peer',
            directHints: PeerDirectHints(
              lanAddrs: const <String>['192.0.2.77:8443'],
            ),
          ),
          trigger: ProbeTrigger.manual,
        );
        expect(outboundDirect, isNotNull);
        expect(outboundDirect!.isOpen, isTrue);

        await relayService.unpair();

        // Direct incoming and outbound channels MUST be closed & detached.
        expect(directIncoming.isOpen, isFalse);
        expect(outboundDirect.isOpen, isFalse);
        expect(relayService.hostPeerRouter.hasActiveLinks, isFalse);
        expect(relayService.routeCoordinator.activeLinkFor('old-peer'), isNull);
        // Trust cache + disk file wiped and revocationEpoch reset to 0.
        expect(relayService.peerTrustCache.isEmpty, isTrue);
        expect(relayService.peerTrustCache.revocationEpoch, 0);
        expect(File(trustFile).existsSync(), isFalse);

        // HostPeerRouter.dispose() closes any still-attached direct channels.
        final disposeRouter = HostPeerRouter();
        final directOnDispose = _InMemoryDirectChannel(
          channelId: 'lan-dispose-check',
        );
        disposeRouter.attachLink(directOnDispose, linkId: 'lan-dispose-check');
        disposeRouter.dispose();
        await _flushMicrotasks();
        expect(directOnDispose.isOpen, isFalse);
      },
    );

    test(
      'P2-6: disconnected throttled running-entry update marks wire gap so fromSeq falls back to snapshot instead of false up_to_date',
      () async {
        final sid = session.state.id;
        await handler.handleSessionSubscribe(
          HubEnvelope(
            id: 'sub-gap-1',
            type: HubMessageType.sessionSubscribe,
            payload: <String, Object?>{'sessionId': sid},
          ),
          linkId: HostPeerRouter.relayHubLinkId,
        );
        await _flushMicrotasks();

        // Disconnect all links.
        relayConnected = false;
        handler.handleLinkDisconnected(HostPeerRouter.relayHubLinkId);
        expect(router.hasActiveLinks, isFalse);

        // Emit a running thought while offline (populates `_runningThrottle`),
        // then immediately emit a `text_append` within the 200 ms throttle
        // window so `_checkPreProjectionDefer` defers it into `_pendingDirty`.
        fakeEngine.emitDelta(sid, <Map<String, Object?>>[
          <String, Object?>{
            'op': 'entry_append',
            'entry': <String, Object?>{
              'id': 'th-run-1',
              'type': 'thought',
              'text': 'step 1',
              'timestamp': '2027-01-01T00:05:00Z',
            },
          },
        ]);
        await _flushMicrotasks();
        final seqAfterAppend = handler.catalogBridge.currentWireSeq(sid)!;

        fakeEngine.emitDelta(sid, <Map<String, Object?>>[
          <String, Object?>{
            'op': 'text_append',
            'entryId': 'th-run-1',
            'field': 'text',
            'delta': ' -> step 2 (throttled while offline)',
          },
        ]);
        await _flushMicrotasks();

        // New direct peer subscribing with `fromSeq: seqAfterAppend` MUST NOT
        // get a false `up_to_date` ack — the P2-6 gap marker forces a fresh
        // baseline snapshot.
        final lanPeer = _InMemoryDirectChannel(channelId: 'lan-gap-peer');
        router.attachLink(lanPeer, linkId: 'lan-gap-peer');
        lanPeer.receiveFromPeer(
          HubEnvelope(
            id: 'sub-gap-2',
            type: HubMessageType.sessionSubscribe,
            payload: <String, Object?>{
              'sessionId': sid,
              'fromSeq': seqAfterAppend,
            },
          ),
        );
        await _flushMicrotasks();

        expect(
          lanPeer.outbound.where(
            (e) =>
                e.type == HubMessageType.ack &&
                e.payload['detail'] == 'up_to_date',
          ),
          isEmpty,
        );
        expect(
          lanPeer.outbound.where(
            (e) =>
                e.type == HubMessageType.sessionSnapshot &&
                e.correlationId == 'sub-gap-2',
          ),
          hasLength(1),
        );
      },
    );
  });
}
