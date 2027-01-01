import 'package:polyglot_core/polyglot_core.dart';
import 'package:test/test.dart';

Map<String, Object?> _makeSnapshot(String sessionId, {int seq = 0}) =>
    <String, Object?>{
      'seq': seq,
      'header': <String, Object?>{
        'id': sessionId,
        'nodeId': 'node-host-1',
        'projectId': 'proj-1',
        'workspacePath': '/workspace/demo',
        'agentId': 'codex',
        'title': 'Cross-Transport Session',
        'status': 'running',
        'createdAt': '2026-12-20T00:00:00Z',
        'updatedAt': '2026-12-20T00:00:00Z',
      },
      'entries': <Map<String, Object?>>[
        <String, Object?>{
          'id': 'u-1',
          'type': 'user_prompt',
          'timestamp': '2026-12-20T00:00:01Z',
          'text': 'Hello across links',
        },
      ],
      'pendingApprovals': const <Map<String, Object?>>[],
    };

Map<String, Object?> _makeAssistantEntry(String id, String text) =>
    <String, Object?>{
      'id': id,
      'type': 'assistant_message',
      'timestamp': '2026-12-20T00:00:02Z',
      'text': text,
      'isStreaming': true,
    };

void main() {
  group('HubWireSessionBridge process-level wireSeq & cross-transport resumption (PLG-41)', () {
    test('default resetConnection() clears wireSeq and deltaRing for backward compatibility', () {
      final bridge = HubWireSessionBridge(
        clock: () => DateTime.utc(2026, 12, 20, 0, 0, 10),
      );
      bridge.translateSnapshot(
        rawSnapshot: _makeSnapshot('sess-1', seq: 0),
        effectiveNodeId: 'node-host-1',
      );
      bridge.translateDelta(
        sessionId: 'sess-1',
        engineSeq: 1,
        rawOps: <Map<String, Object?>>[
          <String, Object?>{
            'op': 'entry_append',
            'entry': _makeAssistantEntry('a-1', 'chunk-1'),
          },
        ],
        effectiveNodeId: 'node-host-1',
        lookupEntry: (_) => null,
      );
      expect(bridge.currentWireSeq('sess-1'), equals(1));
      expect(bridge.checkSubscribeReplay('sess-1', 0), isA<HubWireReplayDeltas>());

      // Default preserveSessionSeq == false resets all wire session state.
      bridge.resetConnection();
      expect(bridge.currentWireSeq('sess-1'), isNull);
      expect(
        bridge.checkSubscribeReplay('sess-1', 0),
        isA<HubWireReplayNeedSnapshot>(),
      );
    });

    test(
      'resetConnection(preserveSessionSeq: true) preserves monotonic wireSeq and 256-frame deltaRing across Relay <-> LAN <-> iroh switches',
      () {
        final bridge = HubWireSessionBridge(
          clock: () => DateTime.utc(2026, 12, 20, 0, 1, 0),
        );
        final clientSync = SessionSyncTracker();

        // 1. Initial subscribe over Relay WS: baseline snapshot at wireSeq 0.
        final snapRouted = bridge.translateSnapshot(
          rawSnapshot: _makeSnapshot('sess-x', seq: 0),
          effectiveNodeId: 'node-host-1',
        );
        final snap = CatalogSessionSnapshot.fromJson(
          snapRouted.pageFrames.single.payload,
        );
        expect(snap.seq, equals(0));
        clientSync.applySnapshot(snap.seq);

        // Emit deltas 1 & 2 over Relay WS and apply on client.
        for (var engineSeq = 1; engineSeq <= 2; engineSeq++) {
          final routed = bridge.translateDelta(
            sessionId: 'sess-x',
            engineSeq: engineSeq,
            rawOps: <Map<String, Object?>>[
              <String, Object?>{
                'op': 'entry_append',
                'entry': _makeAssistantEntry('a-$engineSeq', 'msg-$engineSeq'),
              },
            ],
            effectiveNodeId: 'node-host-1',
            lookupEntry: (_) => null,
          );
          final delta = CatalogSessionDelta.fromJson(
            routed.deltaFrames.single.payload,
          );
          expect(delta.seq, equals(engineSeq));
          expect(clientSync.ingestDelta(delta.seq).kind, equals(DeltaIngestKind.apply));
        }
        expect(clientSync.lastSeq, equals(2));

        // 2. Host transport resets while switching Relay -> LAN Direct with preserveSessionSeq: true.
        bridge.resetConnection(preserveSessionSeq: true);
        expect(bridge.currentWireSeq('sess-x'), equals(2));

        // While client is switching links, host produces deltas 3 & 4 monotonically.
        for (var engineSeq = 3; engineSeq <= 4; engineSeq++) {
          final routed = bridge.translateDelta(
            sessionId: 'sess-x',
            engineSeq: engineSeq,
            rawOps: <Map<String, Object?>>[
              <String, Object?>{
                'op': 'entry_append',
                'entry': _makeAssistantEntry('a-$engineSeq', 'msg-$engineSeq'),
              },
            ],
            effectiveNodeId: 'node-host-1',
            lookupEntry: (_) => null,
          );
          final delta = CatalogSessionDelta.fromJson(
            routed.deltaFrames.single.payload,
          );
          expect(delta.seq, equals(engineSeq));
        }

        // Client attaches on LAN Direct and sends session.subscribe(fromSeq: 2).
        final replayDecision = bridge.checkSubscribeReplay('sess-x', clientSync.lastSeq);
        expect(replayDecision, isA<HubWireReplayDeltas>());
        final replayed = (replayDecision as HubWireReplayDeltas).deltas;
        expect(replayed.map((d) => d.seq).toList(), equals(<int>[3, 4]));
        for (final delta in replayed) {
          expect(clientSync.ingestDelta(delta.seq).kind, equals(DeltaIngestKind.apply));
        }
        expect(clientSync.lastSeq, equals(4));

        // 3. Another transport switch (LAN -> iroh P2P) with no missed frames -> up_to_date.
        bridge.resetConnection(preserveSessionSeq: true);
        final upToDate = bridge.checkSubscribeReplay('sess-x', clientSync.lastSeq);
        expect(upToDate, isA<HubWireReplayUpToDate>());
        expect((upToDate as HubWireReplayUpToDate).seq, equals(4));

        // 4. Push 260 more small deltas across another switch -> bounded 256-frame ring.
        for (var engineSeq = 5; engineSeq <= 264; engineSeq++) {
          final routed = bridge.translateDelta(
            sessionId: 'sess-x',
            engineSeq: engineSeq,
            rawOps: <Map<String, Object?>>[
              <String, Object?>{
                'op': 'text_append',
                'entryId': 'a-4',
                'field': 'text',
                'delta': 'x',
              },
            ],
            effectiveNodeId: 'node-host-1',
            lookupEntry: (_) => null,
          );
          expect(routed.deltaFrames, hasLength(1));
        }
        bridge.resetConnection(preserveSessionSeq: true);
        expect(bridge.currentWireSeq('sess-x'), equals(264));

        // Old cursor seq=4 was evicted beyond the 256-frame window -> NeedSnapshot.
        expect(
          bridge.checkSubscribeReplay('sess-x', 4),
          isA<HubWireReplayNeedSnapshot>(),
        );
        // Cursor at seq=8 (exact 256 missed frames: 9..264) replays losslessly!
        final exact256 = bridge.checkSubscribeReplay('sess-x', 8);
        expect(exact256, isA<HubWireReplayDeltas>());
        final deltas256 = (exact256 as HubWireReplayDeltas).deltas;
        expect(deltas256.length, equals(256));
        expect(deltas256.first.seq, equals(9));
        expect(deltas256.last.seq, equals(264));
      },
    );

    test(
      'resetConnection(preserveSessionSeq: true) marks a wire gap if throttled _pendingDirty updates were discarded',
      () {
        var now = DateTime.utc(2026, 12, 20, 0, 2, 0);
        final bridge = HubWireSessionBridge(clock: () => now);

        bridge.translateSnapshot(
          rawSnapshot: _makeSnapshot('sess-throttle', seq: 0),
          effectiveNodeId: 'node-host-1',
        );

        // Emit running tool_call (wireSeq 1), activating 250ms running throttle.
        final firstDelta = bridge.translateDelta(
          sessionId: 'sess-throttle',
          engineSeq: 1,
          rawOps: <Map<String, Object?>>[
            <String, Object?>{
              'op': 'entry_append',
              'entry': <String, Object?>{
                'id': 'tc-1',
                'type': 'tool_call',
                'timestamp': '2026-12-20T00:02:00Z',
                'toolCallId': 'call-1',
                'title': 'Run build',
                'kind': 'execute',
                'status': 'in_progress',
              },
            },
          ],
          effectiveNodeId: 'node-host-1',
          lookupEntry: (_) => null,
          now: now,
        );
        expect(firstDelta.deltaFrames, hasLength(1));
        expect(bridge.currentWireSeq('sess-throttle'), equals(1));

        // 50ms later, running tool_call_patch (engineSeq 2) is deferred into _pendingDirty.
        now = now.add(const Duration(milliseconds: 50));
        final deferred = bridge.translateDelta(
          sessionId: 'sess-throttle',
          engineSeq: 2,
          rawOps: <Map<String, Object?>>[
            <String, Object?>{
              'op': 'tool_call_patch',
              'entryId': 'tc-1',
              'status': 'in_progress',
              'rawOutput': 'step 2 output',
            },
          ],
          effectiveNodeId: 'node-host-1',
          lookupEntry: (_) => null,
          now: now,
        );
        expect(deferred.isEmpty, isTrue);
        expect(bridge.nextThrottleDeadline, isNotNull);

        // Reset connection before flush: discarded dirty update MUST force NeedSnapshot
        // instead of falsely reporting UpToDate(1) and silently losing engineSeq 2.
        bridge.resetConnection(preserveSessionSeq: true);
        expect(
          bridge.checkSubscribeReplay('sess-throttle', 1),
          isA<HubWireReplayNeedSnapshot>(),
        );
      },
    );
  });
}
