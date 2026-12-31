import 'package:flutter_test/flutter_test.dart';
import 'package:polyglot/agents/agent_registry.dart';
import 'package:polyglot/agents/composer_attachment.dart';
import 'package:polyglot/infra/hub_protocol.dart';
import 'package:polyglot/infra/hub_sync.dart';
import 'package:polyglot/infra/json_store.dart';
import 'package:polyglot/infra/process_runner.dart';
import 'package:polyglot/services/app_settings.dart';
import 'package:polyglot/services/relay/relay_mirror_store.dart';

void main() {
  group('SessionSyncTracker', () {
    test('applies sequential deltas and ignores duplicates idempotently', () {
      final tracker = SessionSyncTracker();
      expect(tracker.lastSeq, 0);

      expect(tracker.ingestDelta(1).kind, DeltaIngestKind.apply);
      expect(tracker.lastSeq, 1);

      expect(tracker.ingestDelta(2).kind, DeltaIngestKind.apply);
      expect(tracker.lastSeq, 2);

      // Replay / duplicate frames are safely ignored.
      expect(tracker.ingestDelta(1).kind, DeltaIngestKind.ignoreDuplicate);
      expect(tracker.ingestDelta(2).kind, DeltaIngestKind.ignoreDuplicate);
      expect(tracker.lastSeq, 2);
    });

    test('detects gaps, avoids duplicate resync storms, and heals via catch-up or snapshot', () {
      final tracker = SessionSyncTracker();
      tracker.applySnapshot(10);
      expect(tracker.lastSeq, 10);

      // Jump from 10 -> 13 indicates dropped seq 11 & 12.
      final gap = tracker.ingestDelta(13);
      expect(gap.kind, DeltaIngestKind.requestResync);
      expect(gap.fromSeq, 10);
      expect(tracker.awaitingResync, isTrue);

      // Further out-of-order frames while resync is in flight do not trigger storm.
      expect(tracker.ingestDelta(14).kind, DeltaIngestKind.awaitingResync);

      // Replayed catch-up deltas starting at 11 heal seamlessly in order!
      expect(tracker.ingestDelta(11).kind, DeltaIngestKind.apply);
      expect(tracker.ingestDelta(12).kind, DeltaIngestKind.apply);
      expect(tracker.ingestDelta(13).kind, DeltaIngestKind.apply);
      expect(tracker.lastSeq, 13);
      expect(tracker.awaitingResync, isFalse);

      // Reconnect flow uses lastSeq as fromSeq; snapshot resets cleanly.
      expect(tracker.beginReconnectResync(), 13);
      expect(tracker.awaitingResync, isTrue);
      tracker.applySnapshot(25);
      expect(tracker.lastSeq, 25);
      expect(tracker.awaitingResync, isFalse);
    });
  });

  group('PromptIdempotencyTracker', () {
    test('retains stable clientMessageId until acknowledged', () {
      final tracker = PromptIdempotencyTracker();
      final p1 = tracker.register(
        nodeId: 'node-1',
        sessionId: 'sess-1',
        prompt: 'Check build',
      );
      expect(p1.clientMessageId, isNotEmpty);
      expect(tracker.pendingRetries.length, 1);
      expect(tracker.pendingRetries.first.clientMessageId, p1.clientMessageId);

      expect(tracker.acknowledge(p1.clientMessageId), isTrue);
      expect(tracker.pendingRetries, isEmpty);
      expect(tracker.acknowledge(p1.clientMessageId), isFalse);
    });
  });

  group('DeltaReplayBuffer', () {
    test('returns upToDate, contiguous replay, or needSnapshot accurately', () {
      final buf = DeltaReplayBuffer<String>(capacity: 3);
      buf.push(1, 'd1');
      buf.push(2, 'd2');
      buf.push(3, 'd3');

      expect(
        buf.replaySince(3, currentSeq: 3).kind,
        DeltaReplayKind.upToDate,
      );

      final replay = buf.replaySince(1, currentSeq: 3);
      expect(replay.kind, DeltaReplayKind.replay);
      expect(replay.deltas, ['d2', 'd3']);

      // Evict seq 1 by pushing seq 4 -> fromSeq=0 now requires snapshot.
      buf.push(4, 'd4');
      expect(buf.latestSeq, 4);
      expect(
        buf.replaySince(0, currentSeq: 4).kind,
        DeltaReplayKind.needSnapshot,
      );
      final afterEvict = buf.replaySince(2, currentSeq: 4);
      expect(afterEvict.kind, DeltaReplayKind.replay);
      expect(afterEvict.deltas, ['d3', 'd4']);

      // Host restarted / seq regressed -> needSnapshot.
      expect(
        buf.replaySince(9, currentSeq: 4).kind,
        DeltaReplayKind.needSnapshot,
      );
    });
  });

  group('PromptIdempotencyGuard', () {
    test('deduplicates repeated clientMessageIds and evicts oldest beyond cap', () {
      final guard = PromptIdempotencyGuard(capacity: 2);
      expect(guard.checkAndRecord(null), isTrue);
      expect(guard.checkAndRecord(''), isTrue);
      expect(guard.checkAndRecord('cmid-1'), isTrue);
      expect(guard.checkAndRecord('cmid-1'), isFalse);
      expect(guard.checkAndRecord('cmid-2'), isTrue);
      expect(guard.checkAndRecord('cmid-3'), isTrue);
      // cmid-1 evicted, cmid-2 still remembered.
      expect(guard.checkAndRecord('cmid-2'), isFalse);
      expect(guard.checkAndRecord('cmid-1'), isTrue);
    });
  });

  group('RelayMirrorStore sync integration', () {
    test('suppresses duplicate text_append deltas and auto-resyncs on seq gap', () {
      final settings = SettingsService(
        store: JsonStore(filePath: 'nonexistent-sync-test.json'),
      );
      final registry = AgentRegistry(
        processRunner: const IoProcessRunner(),
        settingsService: settings,
      );
      final resubscribeCalls = <(String, String)>[];

      final store = RelayMirrorStore(
        agentRegistry: registry,
        isConnected: () => true,
        findKnownSessionHeader: (_, _) => null,
        onSendPrompt: ({
          required String nodeId,
          required String sessionId,
          required String prompt,
          String dispatchMode = 'normal',
          List<ComposerAttachment> attachments = const <ComposerAttachment>[],
          String? workflowModeName,
          Map<String, String>? configOverrides,
          Map<String, String>? restoreConfigAfterTurn,
          bool forceInterrupt = false, Object? turnMeta,
        }) {},
        onCancelTurn: ({required String nodeId, required String sessionId}) {},
        onDecideApproval: ({
          required String approvalId,
          required HubApprovalOutcome outcome,
          String? nodeId,
          String? sessionId,
        }) {},
        onSetSessionConfig: ({
          required String nodeId,
          required String sessionId,
          required String configId,
          required String value,
        }) async {},
        onRunShellCommand: ({
          required String nodeId,
          required String sessionId,
          required String command,
          required bool sharedWithAgent,
          String? workspacePath,
        }) async {},
        onResubscribe: (nodeId, sessionId, {required trigger}) {
          expect(trigger, HubSubscribeTrigger.auto);
          resubscribeCalls.add((nodeId, sessionId));
        },
        onChanged: () {},
      );
      addTearDown(store.dispose);

      // Initial snapshot at seq 1 with one streaming assistant message.
      store.handleSessionSnapshot(
        HubEnvelope(
          type: HubMessageType.sessionSnapshot,
          nodeId: 'node-a',
          payload: <String, Object?>{
            'sessionId': 'sess-1',
            'seq': 1,
            'totalEntryCount': 1,
            'hasMoreBefore': false,
            'nextBeforeCursor': null,
            'pendingApprovalIds': const <String>[],
            'header': <String, Object?>{
              'id': 'sess-1',
              'nodeId': 'node-a',
              'title': 'Sync Test',
              'agentId': 'agy',
              'status': 'running',
            },
            'entries': <Map<String, Object?>>[
              <String, Object?>{
                'id': 'e1',
                'seq': 0,
                'timestamp': '2026-12-30T00:00:00Z',
                'type': 'assistant_message',
                'text': 'Hello',
                'textSlice': const <String, Object?>{
                  'offsetBytes': 0,
                  'lengthBytes': 5,
                  'totalBytes': 5,
                  'isComplete': true,
                },
                'isStreaming': true,
              },
            ],
          },
        ),
      );

      // Seq 2 arrives in order -> applied.
      store.handleSessionDelta(
        HubEnvelope(
          type: HubMessageType.sessionDelta,
          nodeId: 'node-a',
          payload: <String, Object?>{
            'nodeId': 'node-a',
            'sessionId': 'sess-1',
            'seq': 2,
            'ops': <Map<String, Object?>>[
              <String, Object?>{
                'op': 'text_append',
                'entryId': 'e1',
                'field': 'text',
                'delta': ' world',
                'isStreaming': true,
              },
            ],
          },
        ),
      );
      expect(store.mirrorFor('node-a', 'sess-1')!.entries.first.text, 'Hello world');
      expect(store.mirrorFor('node-a', 'sess-1')!.lastSeq, 2);

      // Duplicate seq 2 arrives -> ignored (text must NOT become "Hello world world").
      store.handleSessionDelta(
        HubEnvelope(
          type: HubMessageType.sessionDelta,
          nodeId: 'node-a',
          payload: <String, Object?>{
            'nodeId': 'node-a',
            'sessionId': 'sess-1',
            'seq': 2,
            'ops': <Map<String, Object?>>[
              <String, Object?>{
                'op': 'text_append',
                'entryId': 'e1',
                'field': 'text',
                'delta': ' world',
                'isStreaming': true,
              },
            ],
          },
        ),
      );
      expect(store.mirrorFor('node-a', 'sess-1')!.entries.first.text, 'Hello world');

      // Gap: seq 4 arrives (seq 3 dropped) -> triggers onResubscribe, does NOT corrupt order.
      store.handleSessionDelta(
        HubEnvelope(
          type: HubMessageType.sessionDelta,
          nodeId: 'node-a',
          payload: <String, Object?>{
            'nodeId': 'node-a',
            'sessionId': 'sess-1',
            'seq': 4,
            'ops': <Map<String, Object?>>[
              <String, Object?>{
                'op': 'text_append',
                'entryId': 'e1',
                'field': 'text',
                'delta': '!',
                'isStreaming': false,
              },
            ],
          },
        ),
      );
      expect(resubscribeCalls, [('node-a', 'sess-1')]);
      expect(store.mirrorFor('node-a', 'sess-1')!.entries.first.text, 'Hello world');

      // Replayed seq 3 then seq 4 heal seamlessly in exact order!
      store.handleSessionDelta(
        HubEnvelope(
          type: HubMessageType.sessionDelta,
          nodeId: 'node-a',
          payload: <String, Object?>{
            'nodeId': 'node-a',
            'sessionId': 'sess-1',
            'seq': 3,
            'ops': <Map<String, Object?>>[
              <String, Object?>{
                'op': 'text_append',
                'entryId': 'e1',
                'field': 'text',
                'delta': ' from Rust',
                'isStreaming': true,
              },
            ],
          },
        ),
      );
      store.handleSessionDelta(
        HubEnvelope(
          type: HubMessageType.sessionDelta,
          nodeId: 'node-a',
          payload: <String, Object?>{
            'nodeId': 'node-a',
            'sessionId': 'sess-1',
            'seq': 4,
            'ops': <Map<String, Object?>>[
              <String, Object?>{
                'op': 'text_append',
                'entryId': 'e1',
                'field': 'text',
                'delta': '!',
                'isStreaming': false,
              },
            ],
          },
        ),
      );
      expect(
        store.mirrorFor('node-a', 'sess-1')!.entries.first.text,
        'Hello world from Rust!',
      );
      expect(store.mirrorFor('node-a', 'sess-1')!.lastSeq, 4);
    });
  });
}
