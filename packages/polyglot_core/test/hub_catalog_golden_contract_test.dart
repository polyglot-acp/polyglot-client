import 'dart:convert';
import 'dart:io';

import 'package:polyglot_core/polyglot_core.dart';
import 'package:test/test.dart';

Map<String, Object?> _asMap(Object? raw) =>
    (raw! as Map<Object?, Object?>).map((k, v) => MapEntry(k.toString(), v));

Map<String, Object?> _loadGoldenCases() {
  final file = File('../../app/test/fixtures/hub_protocol_v1_golden.json');
  expect(
    file.existsSync(),
    isTrue,
    reason: 'Verbatim golden fixture synced from polyglot-acpd must exist.',
  );
  final root = _asMap(jsonDecode(file.readAsStringSync()));
  return _asMap(root['cases']);
}

Map<String, Object?> _loadSchema() {
  final file = File('../../app/test/fixtures/hub-protocol-v1.schema.json');
  expect(
    file.existsSync(),
    isTrue,
    reason: 'Verbatim JSON schema synced from polyglot-acpd must exist.',
  );
  return _asMap(jsonDecode(file.readAsStringSync()));
}

void main() {
  group('ADR 0007 SoT Golden & Schema Bidirectional Contract', () {
    late Map<String, Object?> cases;
    late Map<String, Object?> schema;

    setUpAll(() {
      cases = _loadGoldenCases();
      schema = _loadSchema();
    });

    test('schema defines all canonical ADR 0007 message types & defs', () {
      final defs = _asMap(schema[r'$defs']);
      for (final requiredDef in const <String>[
        'CatalogEntry',
        'CatalogPageCursor',
        'DetailPageCursor',
        'DetailPartSummary',
        'DetailPageItem',
        'DetailTarget',
        'EntryAssetSource',
        'SessionEntriesPageRequest',
        'SessionEntriesPageResult',
        'SessionEntryDetailGetRequest',
        'SessionEntryDetailResult',
        'SessionDiffsReadRequest',
        'SessionDiffsResult',
        'PendingQuestionPayload',
        'NodeFileStreamPullRequest',
        'SessionPortalMeta',
        'ToolFileChangeSummary',
        'TextByteSlice',
        'DiffTextSlice',
        'SubagentRecord',
        'SubagentStatus',
      ]) {
        expect(
          defs.containsKey(requiredDef),
          isTrue,
          reason: 'Schema must define $requiredDef',
        );
      }
    });

    test('round-trips every ADR 0007 golden envelope payload bidirectionally', () {
      void expectRoundTrip<T>(
        String caseName,
        String expectedType,
        T Function(Map<String, Object?>) parse,
        Map<String, Object?> Function(T) serialize,
      ) {
        final rawEnv = _asMap(cases[caseName]);
        expect(rawEnv['type'], expectedType, reason: 'case=$caseName');
        final env = HubEnvelope.fromJson(rawEnv);
        expect(env.type, expectedType);

        final parsed = parse(env.payload);
        final reencoded = serialize(parsed);
        // Re-decode our own serialized output to guarantee bidirectional parity.
        final reparsed = parse(
          _asMap(jsonDecode(jsonEncode(reencoded))),
        );
        expect(
          serialize(reparsed),
          equals(reencoded),
          reason: 'idempotent round-trip for $caseName',
        );
        // Strip explicit null optional keys on both sides so Rust serde
        // `Option<T>` serialized as `null` vs omitted compares semantically.
        Object? stripNulls(Object? v) {
          if (v is Map) {
            return <String, Object?>{
              for (final e in v.entries)
                if (e.value != null) e.key.toString(): stripNulls(e.value),
            };
          }
          if (v is List) {
            return v.map(stripNulls).toList(growable: false);
          }
          return v;
        }

        expect(
          stripNulls(reencoded),
          equals(stripNulls(env.payload)),
          reason: 'exact semantic wire parity with golden for $caseName',
        );
      }

      // Snapshot
      expectRoundTrip(
        'session_snapshot_active',
        HubMessageType.sessionSnapshot,
        CatalogSessionSnapshot.fromJson,
        (v) => v.toJson(),
      );

      // Catalog pagination
      expectRoundTrip(
        'session_entries_page_req',
        HubMessageType.sessionEntriesPage,
        SessionEntriesPageRequest.fromJson,
        (v) => v.toJson(),
      );
      expectRoundTrip(
        'session_entries_page_res_text_slice',
        HubMessageType.sessionEntriesPageResult,
        SessionEntriesPageResult.fromJson,
        (v) => v.toJson(),
      );

      // Deltas (all catalog-compatible golden delta cases)
      for (final deltaCase in const <String>[
        'session_delta_queue_replace',
        'session_delta_settlement',
        'session_delta_v2_convergence_and_reset',
        'session_delta_landed_trace_snapshot',
        'session_delta_compaction_and_usage',
        'session_delta_child_completion',
        'session_delta_running_patches',
        'session_delta_subagents_replace',
      ]) {
        expectRoundTrip(
          deltaCase,
          HubMessageType.sessionDelta,
          CatalogSessionDelta.fromJson,
          (v) => v.toJson(),
        );
      }

      // Detail get / result (prefix, replaced, diff, asset_ref, approval)
      expectRoundTrip(
        'session_entry_detail_get',
        HubMessageType.sessionEntryDetailGet,
        SessionEntryDetailGetRequest.fromJson,
        (v) => v.toJson(),
      );
      for (final detailResCase in const <String>[
        'session_entry_detail_res_prefix',
        'session_entry_detail_res_replaced',
        'session_entry_detail_res_diff',
        'session_entry_detail_res_asset_ref',
        'session_entry_detail_res_approval',
      ]) {
        expectRoundTrip(
          detailResCase,
          HubMessageType.sessionEntryDetailResult,
          SessionEntryDetailResult.fromJson,
          (v) => v.toJson(),
        );
      }

      // File stream pull (path + entry_asset)
      expectRoundTrip(
        'node_file_stream_pull_path',
        HubMessageType.nodeFileStreamPull,
        NodeFileStreamPullRequest.fromJson,
        (v) => v.toJson(),
      );
      expectRoundTrip(
        'node_file_stream_pull_entry_asset',
        HubMessageType.nodeFileStreamPull,
        NodeFileStreamPullRequest.fromJson,
        (v) => v.toJson(),
      );

      // Approvals (permission, paginated permission, question, paginated cross-session)
      for (final approvalCase in const <String>[
        'approval_requested_permission',
        'approval_requested_permission_paginated',
        'approval_requested_question',
        'approval_requested_cross_session_paginated',
      ]) {
        expectRoundTrip(
          approvalCase,
          HubMessageType.approvalRequested,
          PaginatedApprovalRequestedEvent.fromJson,
          (v) => v.toJson(),
        );
      }

      // Branch peek result
      expectRoundTrip(
        'session_branch_peek_result',
        HubMessageType.sessionBranchPeekResult,
        CatalogSessionBranchPeekResult.fromJson,
        (v) => v.toJson(),
      );
    });

    test('strictly rejects missing required fields and forbidden legacy wire fields', () {
      // 1. Legacy snapshot containing consolidatedDiffs
      final snapshotPayload = _asMap(
        jsonDecode(
          jsonEncode(_asMap(cases['session_snapshot_active'])['payload']),
        ),
      );
      snapshotPayload['consolidatedDiffs'] = const <Object?>[];
      expect(
        () => CatalogSessionSnapshot.fromJson(snapshotPayload),
        throwsFormatException,
      );

      // 2. Legacy tool_call catalog entry carrying rawInput / rawOutput / content
      for (final forbiddenKey in const <String>[
        'rawInput',
        'rawOutput',
        'content',
      ]) {
        expect(
          () => CatalogEntry.fromJson(<String, Object?>{
            'id': 'tc-1',
            'seq': 1,
            'type': 'tool_call',
            'timestamp': '2026-01-01T00:00:00Z',
            'toolCallId': 'call-1',
            'title': 'Run',
            'kind': 'execute',
            'status': 'completed',
            'changedFiles': const <Object?>[],
            'detailParts': const <Object?>[],
            'detailTag': 'sha256:00',
            forbiddenKey: 'forbidden-legacy-blob',
          }),
          throwsFormatException,
          reason: 'tool_call must reject legacy $forbiddenKey',
        );
      }

      // 3. ToolCall missing required detailParts or detailTag
      expect(
        () => CatalogEntry.fromJson(<String, Object?>{
          'id': 'tc-2',
          'seq': 2,
          'type': 'tool_call',
          'timestamp': '2026-01-01T00:00:00Z',
          'toolCallId': 'call-2',
          'title': 'Run',
          'kind': 'execute',
          'status': 'completed',
          'changedFiles': const <Object?>[],
        }),
        throwsFormatException,
      );

      // 4. Thought catalog entry carrying legacy inline text
      expect(
        () => CatalogEntry.fromJson(<String, Object?>{
          'id': 'th-1',
          'seq': 3,
          'type': 'thought',
          'timestamp': '2026-01-01T00:00:00Z',
          'isFinalized': true,
          'text': 'forbidden-inline-thought',
          'detailParts': const <Object?>[],
          'detailTag': 'sha256:00',
        }),
        throwsFormatException,
      );

      // 5. LocalShell catalog entry carrying legacy stdout/stderr
      expect(
        () => CatalogEntry.fromJson(<String, Object?>{
          'id': 'sh-1',
          'seq': 4,
          'type': 'local_shell',
          'timestamp': '2026-01-01T00:00:00Z',
          'command': 'ls',
          'sharedWithAgent': false,
          'isRunning': false,
          'stdout': 'forbidden',
          'detailParts': const <Object?>[],
          'detailTag': 'sha256:00',
        }),
        throwsFormatException,
      );

      // 6. Legacy session.entries.page using beforeSeq or limit
      expect(
        () => SessionEntriesPageRequest.fromJson(<String, Object?>{
          'nodeId': 'node-1',
          'sessionId': 'sess-1',
          'beforeSeq': 10,
        }),
        throwsFormatException,
      );
      expect(
        () => SessionEntriesPageRequest.fromJson(<String, Object?>{
          'nodeId': 'node-1',
          'sessionId': 'sess-1',
          'limit': 50,
        }),
        throwsFormatException,
      );

      // 7. Legacy node.file.stream.pull missing source wrapper (top-level path)
      expect(
        () => NodeFileStreamPullRequest.fromJson(<String, Object?>{
          'streamId': 's-1',
          'path': 'README.md',
        }),
        throwsFormatException,
      );

      // 8. Detail image item carrying inline base64 data / bytesBase64
      expect(
        () => DetailPageItem.fromJson(<String, Object?>{
          'kind': 'image',
          'partIndex': 0,
          'partGeneration': 'gen-1',
          'replaced': false,
          'assetId': 'asset-1',
          'mimeType': 'image/png',
          'byteSize': 128,
          'data': 'AAAA',
          'source': <String, Object?>{
            'sessionId': 'sess-1',
            'entryId': 'tc-1',
            'assetId': 'asset-1',
          },
        }),
        throwsFormatException,
      );

      // 9. UserPrompt attachment carrying inline bytesBase64
      expect(
        () => CatalogEntry.fromJson(<String, Object?>{
          'id': 'up-1',
          'seq': 0,
          'type': 'user_prompt',
          'timestamp': '2026-01-01T00:00:00Z',
          'text': 'hi',
          'textSlice': <String, Object?>{
            'offsetBytes': 0,
            'lengthBytes': 2,
            'totalBytes': 2,
            'isComplete': true,
          },
          'attachments': <Map<String, Object?>>[
            <String, Object?>{
              'name': 'pic.png',
              'mimeType': 'image/png',
              'bytesBase64': 'AAAA',
            },
          ],
        }),
        throwsFormatException,
      );

      // 10. tool_output missing required origin field
      expect(
        () => DetailPageItem.fromJson(<String, Object?>{
          'kind': 'tool_output',
          'partIndex': 0,
          'partGeneration': 'gen-1',
          'replaced': false,
          'encoding': 'text',
          'data': 'ok',
          'slice': <String, Object?>{
            'offsetBytes': 0,
            'lengthBytes': 2,
            'totalBytes': 2,
            'isComplete': true,
          },
        }),
        throwsFormatException,
      );
    });
  });
}
