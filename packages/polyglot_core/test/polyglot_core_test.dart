import 'package:polyglot_core/polyglot_core.dart';
import 'package:test/test.dart';

void main() {
  group('PolyglotHttpClient', () {
    late Map<String, String> Function() savedProvider;

    setUp(() {
      savedProvider = PolyglotHttpClient.defaultEnvironmentProvider;
    });

    tearDown(() {
      PolyglotHttpClient.defaultEnvironmentProvider = savedProvider;
    });

    test('uses injectable defaultEnvironmentProvider and filters SOCKS5 proxies', () {
      PolyglotHttpClient.defaultEnvironmentProvider = () => const <String, String>{
        'HTTPS_PROXY': 'socks5h://127.0.0.1:17890',
      };
      expect(
        PolyglotHttpClient.resolveProxy(Uri.parse('https://example.com/api')),
        'DIRECT',
      );

      PolyglotHttpClient.defaultEnvironmentProvider = () => const <String, String>{
        'HTTPS_PROXY': 'http://192.0.2.10:8080',
      };
      expect(
        PolyglotHttpClient.resolveProxy(Uri.parse('https://example.com/api')),
        'PROXY 192.0.2.10:8080',
      );
      expect(
        PolyglotHttpClient.resolveProxy(
          Uri.parse('https://sub.internal.example/api'),
          bypassDomains: const <String>['*.internal.example'],
        ),
        'DIRECT',
      );
    });
  });

  group('HubSync primitives', () {
    test('SessionSyncTracker detects duplicates and gaps', () {
      final tracker = SessionSyncTracker(initialSeq: 2);
      expect(tracker.ingestDelta(2).kind, DeltaIngestKind.ignoreDuplicate);
      expect(tracker.ingestDelta(3).kind, DeltaIngestKind.apply);
      final gap = tracker.ingestDelta(6);
      expect(gap.kind, DeltaIngestKind.requestResync);
      expect(gap.fromSeq, 3);
      expect(tracker.awaitingResync, isTrue);
      tracker.applySnapshot(6);
      expect(tracker.awaitingResync, isFalse);
      expect(tracker.lastSeq, 6);
    });

    test('DeltaReplayBuffer replays contiguous ranges and falls back on eviction', () {
      final buffer = DeltaReplayBuffer<String>(capacity: 2);
      buffer.push(1, 'd1');
      buffer.push(2, 'd2');
      buffer.push(3, 'd3');

      final replay = buffer.replaySince(1, currentSeq: 3);
      expect(replay.kind, DeltaReplayKind.replay);
      expect(replay.deltas, ['d2', 'd3']);

      final evicted = buffer.replaySince(0, currentSeq: 3);
      expect(evicted.kind, DeltaReplayKind.needSnapshot);
    });
  });

  group('Domain & Hook models', () {
    test('GoalPromptFormat parses /goal and strips sentinel outside code blocks', () {
      expect(GoalPromptFormat.parseGoalTask('/goal ship wave 1'), 'ship wave 1');
      const md = 'Done!\n```html\n<!-- GOAL_COMPLETE -->\n```\n<!-- GOAL_COMPLETE -->';
      expect(GoalPromptFormat.detectOutcome(md), GoalOutcome.completed);
      final stripped = GoalPromptFormat.stripHtmlComments(md);
      expect(stripped, contains('```html\n<!-- GOAL_COMPLETE -->\n```'));
      expect(stripped.trimRight().endsWith('```'), isTrue);
    });

    test('HookCrypto computes standard SHA-256 and HMAC-SHA256 digests', () {
      expect(
        HookCrypto.sha256Hex('abc'),
        'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
      );
      expect(
        HookCrypto.hmacSha256Hex(
          secret: 'key',
          message: 'The quick brown fox jumps over the lazy dog',
        ),
        'f7bc83f430538424b13298e6aa6fb143ef4d59a14946175997479dbc2d1a3cd8',
      );
    });

    test('HookConfigDocument parses valid declarative rules and skips invalid ones', () {
      const raw = '''
{
  "schemaVersion": 1,
  "hooks": [
    {
      "id": "audit-http",
      "type": "http",
      "events": ["before_prompt"],
      "url": "https://gateway.example/hooks"
    },
    {
      "id": "bad-http",
      "type": "http",
      "events": ["before_prompt"],
      "url": "ftp://gateway.example/hooks"
    }
  ]
}
''';
      final parsed = HookConfigDocument.parse(raw);
      expect(parsed.document.hooks.length, 1);
      expect(parsed.document.hooks.single.id, 'audit-http');
      expect(parsed.warnings.length, 1);
    });

    test('HubRemoteTranscriptEntry round-trips bounded tool rawInput across JSON and copyWith', () {
      const mcpRawInput = <String, Object?>{
        'ServerName': 'polyglot_app',
        'ToolName': 'polyglot_read_session',
        'Arguments': <String, Object?>{
          'id': 'session-abc123456',
          'nodeId': 'dev_workstation_1',
          'tailTurns': 8,
        },
      };
      final wire = <String, Object?>{
        'id': 'ent_tc_mcp_1',
        'type': 'tool_call',
        'timestamp': '2026-12-26T01:00:00.000Z',
        'toolCallId': 'call_mcp_1',
        'title': 'call_mcp_tool',
        'kind': 'execute',
        'status': 'completed',
        'output': 'The output was large and was saved to: file:///tmp/out.txt',
        'rawInput': mcpRawInput,
      };

      final parsed = HubRemoteTranscriptEntry.fromJson(wire);
      expect(parsed.rawInput, equals(mcpRawInput));
      expect(parsed.toolCallId, 'call_mcp_1');

      // copyWith preserves rawInput by default and updates it when opted in.
      final statusUpdated = parsed.copyWith(status: 'failed');
      expect(statusUpdated.rawInput, equals(mcpRawInput));
      final replaced = parsed.copyWith(
        rawInput: const <String, Object?>{'id': 'session-next'},
        updateRawInput: true,
      );
      expect(replaced.rawInput, equals(const <String, Object?>{'id': 'session-next'}));
    });

    test('HubRemoteTranscriptEntry preserves compaction error across JSON and copyWith', () {
      final wire = <String, Object?>{
        'id': 'ent_compact_1',
        'type': 'compaction',
        'timestamp': '2026-12-27T18:00:00.000Z',
        'status': 'failed',
        'error': 'Provider returned 503 during summary generation',
      };

      final parsed = HubRemoteTranscriptEntry.fromJson(wire);
      expect(parsed.type, 'compaction');
      expect(parsed.status, 'failed');
      expect(parsed.error, 'Provider returned 503 during summary generation');

      final statusOnly = parsed.copyWith(status: 'failed');
      expect(statusOnly.error, 'Provider returned 503 during summary generation');

      final cleared = parsed.copyWith(error: null, updateError: true);
      expect(cleared.error, isNull);
    });

    test('ChildCompletionStatus and HubRemoteTranscriptEntry round-trip child_completion fields', () {
      expect(ChildCompletionStatus.fromWire('completed'), ChildCompletionStatus.completed);
      expect(ChildCompletionStatus.fromWire('failed'), ChildCompletionStatus.failed);
      expect(ChildCompletionStatus.fromWire('error'), ChildCompletionStatus.failed);
      expect(ChildCompletionStatus.fromWire('cancelled'), ChildCompletionStatus.cancelled);
      expect(ChildCompletionStatus.fromWire('canceled'), ChildCompletionStatus.cancelled);
      expect(ChildCompletionStatus.fromWire(null), ChildCompletionStatus.completed);

      final wire = <String, Object?>{
        'id': 'child_completion_1',
        'type': 'child_completion',
        'timestamp': '2026-12-28T09:30:00Z',
        'childSessionId': 'sess-child-99',
        'childTitle': 'Integration Audit Worker',
        'sourceNodeId': 'node-worker-2',
        'status': 'completed',
        'summary': 'All 14 checks passed.',
        'branchId': 'br-1',
        'detached': true,
        'detachedAtEpoch': 4,
      };

      final parsed = HubRemoteTranscriptEntry.fromJson(wire);
      expect(parsed.type, 'child_completion');
      expect(parsed.childSessionId, 'sess-child-99');
      expect(parsed.childTitle, 'Integration Audit Worker');
      expect(parsed.sourceNodeId, 'node-worker-2');
      expect(parsed.status, 'completed');
      expect(parsed.summary, 'All 14 checks passed.');
      expect(parsed.error, isNull);
      expect(parsed.branchId, 'br-1');
      expect(parsed.detached, isTrue);
      expect(parsed.detachedAtEpoch, 4);

      final updated = parsed.copyWith(
        status: 'failed',
        summary: null,
        updateSummary: true,
        error: 'Exit code 1',
        updateError: true,
      );
      expect(updated.childSessionId, 'sess-child-99');
      expect(updated.childTitle, 'Integration Audit Worker');
      expect(updated.sourceNodeId, 'node-worker-2');
      expect(updated.status, 'failed');
      expect(updated.summary, isNull);
      expect(updated.error, 'Exit code 1');
      expect(updated.detachedAtEpoch, 4);
    });
  });
}
