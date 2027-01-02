import 'dart:async';
import 'dart:convert';

import 'package:fake_async/fake_async.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:test/test.dart';

final class _FakeFrameChannel implements HubFrameChannel {
  _FakeFrameChannel({
    required this.channelId,
    required this.kind,
    this.pinnedNodeId,
  });

  @override
  final String channelId;

  @override
  final HubTransportKind kind;

  @override
  final String? pinnedNodeId;

  final StreamController<HubEnvelope> _incoming =
      StreamController<HubEnvelope>.broadcast();
  final StreamController<HubLinkHealth> _health =
      StreamController<HubLinkHealth>.broadcast();
  final List<String> sentFrames = <String>[];
  bool _open = true;
  int closeCount = 0;

  @override
  bool get isOpen => _open;

  @override
  Stream<HubEnvelope> get incoming => _incoming.stream;

  @override
  Stream<HubLinkHealth> get healthStream => _health.stream;

  void emitIncoming(HubEnvelope envelope) {
    if (!_incoming.isClosed) {
      _incoming.add(envelope);
    }
  }

  void simulateDrop({String reason = 'link_dropped'}) {
    _open = false;
    if (!_health.isClosed) {
      _health.add(
        HubLinkHealth(
          kind: kind,
          connected: false,
          failureReason: reason,
        ),
      );
      unawaited(_health.close());
    }
    if (!_incoming.isClosed) {
      unawaited(_incoming.close());
    }
  }

  @override
  void sendEncoded(
    String encodedJson, {
    int maxFrameBytes = kDefaultHubMaxOutboundFrameBytes,
  }) {
    if (!_open) {
      throw const HubRelayException('Channel is closed.');
    }
    sentFrames.add(encodedJson);
  }

  @override
  Future<void> close([int? code, String? reason]) async {
    closeCount += 1;
    if (!_open) return;
    _open = false;
    if (!_health.isClosed) {
      _health.add(
        HubLinkHealth(kind: kind, connected: false, failureReason: reason),
      );
      await _health.close();
    }
    if (!_incoming.isClosed) {
      await _incoming.close();
    }
  }
}

final class _FakeConnector implements HubTransportConnector {
  _FakeConnector(
    this.kind,
    this._onConnect, {
    bool Function(PeerRouteCandidate)? canConnect,
  }) : canConnectPredicate = canConnect;

  @override
  final HubTransportKind kind;

  final Future<HubBoundLink> Function(
    PeerRouteCandidate candidate,
    ProbeTrigger trigger,
    Duration? timeout,
  )
  _onConnect;
  final bool Function(PeerRouteCandidate)? canConnectPredicate;
  int connectCalls = 0;

  @override
  bool canConnect(PeerRouteCandidate candidate) =>
      canConnectPredicate?.call(candidate) ?? true;

  @override
  Future<HubBoundLink> connect(
    PeerRouteCandidate candidate, {
    required ProbeTrigger trigger,
    Duration? timeout,
  }) {
    connectCalls += 1;
    return _onConnect(candidate, trigger, timeout);
  }
}

HubBoundLink _makeLink({
  required String id,
  required HubTransportKind kind,
  String? nodeId,
  String? networkId,
}) {
  final ch = _FakeFrameChannel(
    channelId: id,
    kind: kind,
    pinnedNodeId: kind.isDirect ? nodeId : null,
  );
  return HubBoundLink(
    frameChannel: ch,
    nodeId: kind.isDirect ? nodeId : null,
    networkId: networkId,
    connectedAt: DateTime.utc(2026, 12, 20, 10, 0, 0),
  );
}

void main() {
  group('PeerRouteCoordinator Happy Eyeballs & AP-isolation negative cache', () {
    test(
      'falls back after 800ms LAN timeout, closes late LAN link, caches AP isolation, and clears on markNetworkChanged',
      () {
        fakeAsync((FakeAsync async) {
          final lateLanCompleter = Completer<HubBoundLink>();
          final lanLinksCreated = <_FakeFrameChannel>[];
          var allowLanSuccess = false;

          final lanConnector = _FakeConnector(
            HubTransportKind.lanDirect,
            (candidate, trigger, timeout) {
              if (!allowLanSuccess) {
                return lateLanCompleter.future;
              }
              final link = _makeLink(
                id: 'lan-home-1',
                kind: HubTransportKind.lanDirect,
                nodeId: candidate.nodeId,
                networkId: candidate.networkId,
              );
              lanLinksCreated.add(link.frameChannel as _FakeFrameChannel);
              return Future<HubBoundLink>.value(link);
            },
            canConnect: (c) => c.lanAddrs.isNotEmpty,
          );

          final relayFallback = _makeLink(
            id: 'relay-1',
            kind: HubTransportKind.relayWs,
          );

          final coordinator = PeerRouteCoordinator(
            connectors: <HubTransportConnector>[lanConnector],
            initialNetworkId: 'wifi-hotel',
          )..setFallbackLink(relayFallback);

          final candidate = PeerRouteCandidate(
            nodeId: 'node-desktop-1',
            directHints: PeerDirectHints(
              lanAddrs: const <String>['192.0.2.10:9443'],
              certFingerprint: 'aabbcc',
            ),
          );

          HubBoundLink? firstResult;
          var firstDone = false;
          unawaited(
            coordinator
                .probeRoute(candidate, trigger: ProbeTrigger.startup)
                .then((link) {
                  firstResult = link;
                  firstDone = true;
                }),
          );

          // At 799 ms LAN is still within its 800 ms budget.
          async.elapse(const Duration(milliseconds: 799));
          expect(firstDone, isFalse);
          expect(coordinator.activeKindFor('node-desktop-1'), equals(HubTransportKind.relayWs));

          // At 800 ms LAN times out -> falls back to Relay and records AP isolation.
          async.elapse(const Duration(milliseconds: 1));
          expect(firstDone, isTrue);
          expect(firstResult?.channelId, equals('relay-1'));
          expect(coordinator.activeKindFor('node-desktop-1'), equals(HubTransportKind.relayWs));
          expect(
            coordinator.isLanNegativelyCached('node-desktop-1', networkId: 'wifi-hotel'),
            isTrue,
          );
          expect(lanConnector.connectCalls, equals(1));

          // Late LAN completion after timeout must be closed immediately (zero socket leak).
          final leakedLan = _makeLink(
            id: 'lan-late-1',
            kind: HubTransportKind.lanDirect,
            nodeId: 'node-desktop-1',
          );
          lateLanCompleter.complete(leakedLan);
          async.flushMicrotasks();
          expect((leakedLan.frameChannel as _FakeFrameChannel).closeCount, equals(1));
          expect(leakedLan.isOpen, isFalse);

          // Second probe on the SAME network skips LAN immediately due to negative cache.
          HubBoundLink? secondResult;
          unawaited(
            coordinator
                .probeRoute(candidate, trigger: ProbeTrigger.startup)
                .then((link) => secondResult = link),
          );
          async.flushMicrotasks();
          expect(secondResult?.channelId, equals('relay-1'));
          expect(lanConnector.connectCalls, equals(1));

          // Switching network clears the AP-isolation negative cache.
          coordinator.markNetworkChanged('wifi-home');
          expect(coordinator.lanNegativeCacheSize, equals(0));
          expect(
            coordinator.isLanNegativelyCached('node-desktop-1', networkId: 'wifi-home'),
            isFalse,
          );

          allowLanSuccess = true;
          HubBoundLink? thirdResult;
          unawaited(
            coordinator
                .probeRoute(candidate, trigger: ProbeTrigger.networkChanged)
                .then((link) => thirdResult = link),
          );
          async.flushMicrotasks();
          expect(lanConnector.connectCalls, equals(2));
          expect(thirdResult?.kind, equals(HubTransportKind.lanDirect));
          expect(coordinator.activeKindFor('node-desktop-1'), equals(HubTransportKind.lanDirect));
          // Shared Relay fallback remains open for multiplexed failover.
          expect(relayFallback.isOpen, isTrue);

          unawaited(coordinator.dispose());
          async.flushMicrotasks();
        });
      },
    );

    test('upgrades to iroh P2P within 8000ms budget and gives connector 500ms grace before outer failsafe timeout', () {
      fakeAsync((FakeAsync async) {
        final lanConnector = _FakeConnector(
          HubTransportKind.lanDirect,
          (_, _, _) => Future<HubBoundLink>.error(const HubRelayException('AP isolated')),
          canConnect: (c) => c.lanAddrs.isNotEmpty,
        );

        final irohCompleterA = Completer<HubBoundLink>();
        final irohCompleterB = Completer<HubBoundLink>();
        final irohConnector = _FakeConnector(
          HubTransportKind.irohP2p,
          (candidate, trigger, timeout) => candidate.nodeId == 'node-fast'
              ? irohCompleterA.future
              : irohCompleterB.future,
          canConnect: (c) => c.irohEndpointId != null,
        );

        final relayFallback = _makeLink(id: 'relay-1', kind: HubTransportKind.relayWs);
        final coordinator = PeerRouteCoordinator(
          connectors: <HubTransportConnector>[lanConnector, irohConnector],
          initialNetworkId: 'cell-5g',
        )..setFallbackLink(relayFallback);

        final fastCandidate = PeerRouteCandidate(
          nodeId: 'node-fast',
          directHints: PeerDirectHints(
            lanAddrs: const <String>['192.0.2.10:9443'],
            irohEndpointId: 'iroh-fast',
          ),
        );

        HubBoundLink? fastResult;
        unawaited(
          coordinator
              .probeRoute(fastCandidate, trigger: ProbeTrigger.startup)
              .then((link) => fastResult = link),
        );

        // LAN fails immediately -> iroh succeeds at 4500 ms (< 8000 ms).
        async.elapse(const Duration(milliseconds: 4500));
        final fastIroh = _makeLink(
          id: 'iroh-fast-1',
          kind: HubTransportKind.irohP2p,
          nodeId: 'node-fast',
        );
        irohCompleterA.complete(fastIroh);
        async.flushMicrotasks();
        expect(fastResult?.channelId, equals('iroh-fast-1'));
        expect(coordinator.activeKindFor('node-fast'), equals(HubTransportKind.irohP2p));

        // Slow node: iroh stalls past 8000 ms + 500 ms outer grace -> stays on Relay WS and closes late link.
        final slowCandidate = PeerRouteCandidate(
          nodeId: 'node-slow',
          directHints: PeerDirectHints(irohEndpointId: 'iroh-slow'),
        );
        HubBoundLink? slowResult;
        var slowDone = false;
        unawaited(
          coordinator
              .probeRoute(slowCandidate, trigger: ProbeTrigger.startup)
              .then((link) {
                slowResult = link;
                slowDone = true;
              }),
        );
        async.elapse(const Duration(milliseconds: 8499));
        expect(slowDone, isFalse);
        async.elapse(const Duration(milliseconds: 1));
        expect(slowDone, isTrue);
        expect(slowResult?.channelId, equals('relay-1'));
        expect(coordinator.activeKindFor('node-slow'), equals(HubTransportKind.relayWs));

        final lateIroh = _makeLink(
          id: 'iroh-late-1',
          kind: HubTransportKind.irohP2p,
          nodeId: 'node-slow',
        );
        irohCompleterB.complete(lateIroh);
        async.flushMicrotasks();
        expect(lateIroh.isOpen, isFalse);

        unawaited(coordinator.dispose());
        async.flushMicrotasks();
      });
    });
  });

  group('PeerRouteCoordinator Make-Before-Break handover, seq dedup & prompt replay', () {
    test(
      'keeps old link active during verifyHandover, deduplicates overlapping seq, replays clientMessageId, and swaps atomically',
      () async {
        final relayLink = _makeLink(id: 'relay-1', kind: HubTransportKind.relayWs);
        final oldLanLink = _makeLink(
          id: 'lan-old',
          kind: HubTransportKind.lanDirect,
          nodeId: 'node-1',
        );
        final newLanLink = _makeLink(
          id: 'lan-new',
          kind: HubTransportKind.lanDirect,
          nodeId: 'node-1',
        );

        final handoverGate = Completer<bool>();
        final events = <PeerRouteSwitchedEvent>[];

        final coordinator = PeerRouteCoordinator()..setFallbackLink(relayLink);
        final eventSub = coordinator.routeSwitches.listen(events.add);

        // First attach oldLanLink cleanly.
        expect(
          await coordinator.switchToLink(
            nodeId: 'node-1',
            newLink: oldLanLink,
            trigger: ProbeTrigger.startup,
          ),
          isTrue,
        );
        expect(coordinator.activeLinkFor('node-1')?.channelId, equals('lan-old'));

        // Track client sync & unacknowledged prompt across MBB overlap.
        final syncTracker = SessionSyncTracker(initialSeq: 4);
        final promptTracker = PromptIdempotencyTracker(
          clock: () => DateTime.utc(2026, 12, 20, 12, 0, 0),
        );
        final hostIdempotencyGuard = PromptIdempotencyGuard();

        final pendingPrompt = promptTracker.register(
          nodeId: 'node-1',
          sessionId: 'sess-1',
          prompt: 'Ship PLG-41',
          explicitClientMessageId: 'cmid_plg41_001',
        );

        // Start MBB switch from lan-old -> lan-new gated by handoverGate.
        final switchFuture = coordinator.switchToLink(
          nodeId: 'node-1',
          newLink: newLanLink,
          trigger: ProbeTrigger.networkChanged,
          verifyHandover: (nodeId, candidate, previous) async {
            expect(nodeId, equals('node-1'));
            expect(candidate.channelId, equals('lan-new'));
            expect(previous?.channelId, equals('lan-old'));
            return handoverGate.future;
          },
        );

        // While verifyHandover is pending, active route MUST remain lan-old (zero break).
        await pumpEventQueue();
        expect(coordinator.activeLinkFor('node-1')?.channelId, equals('lan-old'));
        expect(oldLanLink.isOpen, isTrue);
        expect(events, hasLength(1));

        // Overlapping delta seq=5 arrives on BOTH old and new links during handover window.
        final appliedSeqs = <int>[];
        final duplicateSeqs = <int>[];
        void handleEnvelope(HubEnvelope env) {
          final seq = (env.payload['seq']! as num).toInt();
          final res = syncTracker.ingestDelta(seq);
          if (res.kind == DeltaIngestKind.apply) {
            appliedSeqs.add(seq);
          } else if (res.kind == DeltaIngestKind.ignoreDuplicate) {
            duplicateSeqs.add(seq);
          }
        }

        final subOld = oldLanLink.frameChannel.incoming.listen(handleEnvelope);
        final subNew = newLanLink.frameChannel.incoming.listen(handleEnvelope);

        final overlapDelta = HubEnvelope(
          type: HubMessageType.sessionDelta,
          nodeId: 'node-1',
          payload: const <String, Object?>{'sessionId': 'sess-1', 'seq': 5},
        );
        (oldLanLink.frameChannel as _FakeFrameChannel).emitIncoming(overlapDelta);
        (newLanLink.frameChannel as _FakeFrameChannel).emitIncoming(overlapDelta);
        await pumpEventQueue();

        expect(appliedSeqs, equals(<int>[5]));
        expect(duplicateSeqs, equals(<int>[5]));
        expect(syncTracker.lastSeq, equals(5));

        // Complete handover verification -> route swaps atomically and old direct link closes.
        handoverGate.complete(true);
        expect(await switchFuture, isTrue);
        expect(coordinator.activeLinkFor('node-1')?.channelId, equals('lan-new'));
        expect(oldLanLink.isOpen, isFalse);
        expect(newLanLink.isOpen, isTrue);
        expect(relayLink.isOpen, isTrue);
        expect(events, hasLength(2));
        expect(events.last.previousChannelId, equals('lan-old'));
        expect(events.last.activeChannelId, equals('lan-new'));

        // Replay unacknowledged prompt with identical clientMessageId over new link:
        // host guard accepts first execution and deduplicates the replay cleanly.
        expect(
          hostIdempotencyGuard.checkAndRecord(pendingPrompt.clientMessageId),
          isTrue,
        );
        final replayFrame = jsonEncode(
          HubEnvelope(
            type: HubMessageType.promptSend,
            nodeId: pendingPrompt.nodeId,
            payload: <String, Object?>{
              'sessionId': pendingPrompt.sessionId,
              'prompt': pendingPrompt.prompt,
              'clientMessageId': pendingPrompt.clientMessageId,
            },
          ).toJson(),
        );
        coordinator.activeLinkFor('node-1')!.frameChannel.sendEncoded(replayFrame);
        expect((newLanLink.frameChannel as _FakeFrameChannel).sentFrames, hasLength(1));
        expect(
          hostIdempotencyGuard.checkAndRecord(pendingPrompt.clientMessageId),
          isFalse,
        );

        await subOld.cancel();
        await subNew.cancel();
        await eventSub.cancel();
        await coordinator.dispose();
      },
    );

    test('preserves old link with zero interruption when verifyHandover returns false or throws', () async {
      final relayLink = _makeLink(id: 'relay-1', kind: HubTransportKind.relayWs);
      final badCandidateFalse = _makeLink(
        id: 'lan-fail-false',
        kind: HubTransportKind.lanDirect,
        nodeId: 'node-1',
      );
      final badCandidateThrows = _makeLink(
        id: 'lan-fail-throw',
        kind: HubTransportKind.lanDirect,
        nodeId: 'node-1',
      );

      final events = <PeerRouteSwitchedEvent>[];
      final coordinator = PeerRouteCoordinator()..setFallbackLink(relayLink);
      final sub = coordinator.routeSwitches.listen(events.add);

      final resFalse = await coordinator.switchToLink(
        nodeId: 'node-1',
        newLink: badCandidateFalse,
        trigger: ProbeTrigger.startup,
        verifyHandover: (_, _, _) async => false,
      );
      expect(resFalse, isFalse);
      expect(badCandidateFalse.isOpen, isFalse);
      expect(relayLink.isOpen, isTrue);
      expect(coordinator.activeLinkFor('node-1')?.channelId, equals('relay-1'));
      expect(events, isEmpty);

      final resThrow = await coordinator.switchToLink(
        nodeId: 'node-1',
        newLink: badCandidateThrows,
        trigger: ProbeTrigger.manual,
        verifyHandover: (_, _, _) async => throw const HubRelayException('resume rejected'),
      );
      expect(resThrow, isFalse);
      expect(badCandidateThrows.isOpen, isFalse);
      expect(relayLink.isOpen, isTrue);
      expect(coordinator.activeLinkFor('node-1')?.channelId, equals('relay-1'));
      expect(events, isEmpty);

      await sub.cancel();
      await coordinator.dispose();
    });

    test('fails over automatically to warm Relay fallback when active direct link drops', () async {
      final relayLink = _makeLink(id: 'relay-1', kind: HubTransportKind.relayWs);
      final lanLink = _makeLink(
        id: 'lan-1',
        kind: HubTransportKind.lanDirect,
        nodeId: 'node-1',
      );

      final events = <PeerRouteSwitchedEvent>[];
      final coordinator = PeerRouteCoordinator()..setFallbackLink(relayLink);
      final sub = coordinator.routeSwitches.listen(events.add);

      expect(
        await coordinator.switchToLink(
          nodeId: 'node-1',
          newLink: lanLink,
          trigger: ProbeTrigger.startup,
        ),
        isTrue,
      );
      expect(coordinator.activeKindFor('node-1'), equals(HubTransportKind.lanDirect));

      final failoverEvent = coordinator.routeSwitches.first;
      (lanLink.frameChannel as _FakeFrameChannel).simulateDrop(reason: 'wifi_lost');
      await failoverEvent;

      expect(coordinator.activeKindFor('node-1'), equals(HubTransportKind.relayWs));
      expect(coordinator.activeLinkFor('node-1')?.channelId, equals('relay-1'));
      expect(events.last.previousKind, equals(HubTransportKind.lanDirect));
      expect(events.last.activeKind, equals(HubTransportKind.relayWs));
      expect(events.last.trigger, equals(ProbeTrigger.failover));

      await sub.cancel();
      await coordinator.dispose();
    });

    test(
      'invalidates in-flight LAN probe on markNetworkChanged, single-flights cold Relay dial, falls through on LAN handover fail, and cancels timers on dispose',
      () {
        fakeAsync((FakeAsync async) {
          // 1. markNetworkChanged invalidates in-flight probe (no negative-cache re-poisoning).
          final hangingLan = Completer<HubBoundLink>();
          final lanConnector = _FakeConnector(
            HubTransportKind.lanDirect,
            (_, _, _) => hangingLan.future,
            canConnect: (c) => c.lanAddrs.isNotEmpty,
          );
          final relayDialCompleter = Completer<HubBoundLink>();
          final relayConnector = _FakeConnector(
            HubTransportKind.relayWs,
            (_, _, _) => relayDialCompleter.future,
          );

          final coordinator = PeerRouteCoordinator(
            connectors: <HubTransportConnector>[lanConnector, relayConnector],
          );

          final candidateA = PeerRouteCandidate(
            nodeId: 'node-a',
            directHints: PeerDirectHints(lanAddrs: const <String>['192.0.2.1:9443']),
          );
          unawaited(coordinator.probeRoute(candidateA, trigger: ProbeTrigger.startup));

          // Network changes mid-probe at 200ms while LAN probe is still pending.
          async.elapse(const Duration(milliseconds: 200));
          coordinator.markNetworkChanged(null);

          // Original 800ms timer expires at t=800ms -> MUST NOT re-poison negative cache.
          async.elapse(const Duration(milliseconds: 600));
          expect(coordinator.isLanNegativelyCached('node-a'), isFalse);

          // 2. Concurrent cold-start probes single-flight Relay WS (1 dial, 0 leaked sockets).
          final candidateB = const PeerRouteCandidate(nodeId: 'node-b');
          final candidateC = const PeerRouteCandidate(nodeId: 'node-c');
          HubBoundLink? linkB;
          HubBoundLink? linkC;
          unawaited(
            coordinator
                .probeRoute(candidateB, trigger: ProbeTrigger.startup)
                .then((l) => linkB = l),
          );
          unawaited(
            coordinator
                .probeRoute(candidateC, trigger: ProbeTrigger.startup)
                .then((l) => linkC = l),
          );
          async.flushMicrotasks();
          expect(relayConnector.connectCalls, equals(1));

          final sharedRelay = _makeLink(id: 'relay-shared', kind: HubTransportKind.relayWs);
          relayDialCompleter.complete(sharedRelay);
          async.flushMicrotasks();
          expect(linkB?.channelId, equals('relay-shared'));
          expect(linkC?.channelId, equals('relay-shared'));
          expect(sharedRelay.isOpen, isTrue);

          // 3. Cold-start LAN verifyHandover failure falls through to Relay instead of returning null.
          final coldLanLink = _makeLink(
            id: 'lan-bad-handover',
            kind: HubTransportKind.lanDirect,
            nodeId: 'node-cold',
          );
          final coldRelayLink = _makeLink(id: 'relay-cold', kind: HubTransportKind.relayWs);
          final coldCoordinator = PeerRouteCoordinator(
            connectors: <HubTransportConnector>[
              _FakeConnector(
                HubTransportKind.lanDirect,
                (_, _, _) async => coldLanLink,
                canConnect: (c) => c.lanAddrs.isNotEmpty,
              ),
              _FakeConnector(
                HubTransportKind.relayWs,
                (_, _, _) async => coldRelayLink,
              ),
            ],
          );
          HubBoundLink? coldResult;
          unawaited(
            coldCoordinator
                .probeRoute(
                  PeerRouteCandidate(
                    nodeId: 'node-cold',
                    directHints: PeerDirectHints(lanAddrs: const <String>['192.0.2.9:9443']),
                  ),
                  trigger: ProbeTrigger.startup,
                  verifyHandover: (_, _, _) async => false,
                )
                .then((l) => coldResult = l),
          );
          async.flushMicrotasks();
          expect(coldLanLink.isOpen, isFalse);
          expect(coldResult?.channelId, equals('relay-cold'));
          expect(coldCoordinator.activeKindFor('node-cold'), equals(HubTransportKind.relayWs));

          // 4. dispose() cancels active probe timers cleanly (zero pending FakeAsync timers).
          final hangingProbeCoordinator = PeerRouteCoordinator(
            connectors: <HubTransportConnector>[
              _FakeConnector(
                HubTransportKind.lanDirect,
                (_, _, _) => Completer<HubBoundLink>().future,
                canConnect: (c) => c.lanAddrs.isNotEmpty,
              ),
            ],
          );
          unawaited(
            hangingProbeCoordinator.probeRoute(
              PeerRouteCandidate(
                nodeId: 'node-dispose',
                directHints: PeerDirectHints(lanAddrs: const <String>['192.0.2.15:9443']),
              ),
              trigger: ProbeTrigger.startup,
            ),
          );
          async.flushMicrotasks();
          expect(async.pendingTimers, isNotEmpty);

          unawaited(hangingProbeCoordinator.dispose());
          unawaited(coldCoordinator.dispose());
          unawaited(coordinator.dispose());
          async.flushMicrotasks();
          expect(async.pendingTimers, isEmpty);
        });
      },
    );

    test('onLog emits skip, failure, and timeout diagnostics without disrupting failover', () {
      fakeAsync((async) {
        final logs = <String>[];
        final relayLink = _makeLink(
          id: 'relay-diag',
          kind: HubTransportKind.relayWs,
        );
        final coordinator = PeerRouteCoordinator(
          onLog: logs.add,
          connectors: <HubTransportConnector>[
            _FakeConnector(
              HubTransportKind.lanDirect,
              (_, _, _) => Future<HubBoundLink>.error(StateError('tls_pin_mismatch')),
              canConnect: (c) => c.lanAddrs.isNotEmpty,
            ),
            _FakeConnector(
              HubTransportKind.relayWs,
              (_, _, _) async => relayLink,
            ),
          ],
        );

        unawaited(
          coordinator.probeRoute(
            const PeerRouteCandidate(nodeId: 'node-skip'),
            trigger: ProbeTrigger.startup,
          ),
        );
        async.flushMicrotasks();
        expect(
          logs.any((l) => l.contains('Skipping lan_direct probe for node-skip')),
          isTrue,
        );

        unawaited(
          coordinator.probeRoute(
            PeerRouteCandidate(
              nodeId: 'node-fail',
              directHints: PeerDirectHints(
                lanAddrs: const <String>['192.0.2.50:37890'],
              ),
            ),
            trigger: ProbeTrigger.networkChanged,
          ),
        );
        async.flushMicrotasks();
        expect(
          logs.any(
            (l) =>
                l.contains('lan_direct probe failed for node-fail') &&
                l.contains('tls_pin_mismatch'),
          ),
          isTrue,
        );

        unawaited(coordinator.dispose());
        async.flushMicrotasks();
      });
    });
  });
}
