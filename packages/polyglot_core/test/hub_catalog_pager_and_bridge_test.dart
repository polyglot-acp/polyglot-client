import 'dart:convert';
import 'dart:typed_data';

import 'package:polyglot_core/polyglot_core.dart';
import 'package:test/test.dart';

Map<String, Object?> _makeHeader(String sessionId) => <String, Object?>{
  'id': sessionId,
  'nodeId': 'node-host-1',
  'projectId': 'proj-1',
  'workspacePath': '/workspace/demo',
  'agentId': 'codex',
  'title': 'Demo Session',
  'status': 'running',
  'createdAt': '2026-01-01T00:00:00Z',
  'updatedAt': '2026-01-01T00:00:00Z',
};

Map<String, Object?> _makeRawUserPrompt(String id, String text) =>
    <String, Object?>{
      'id': id,
      'type': 'user_prompt',
      'timestamp': '2026-01-01T00:00:01Z',
      'text': text,
    };

Map<String, Object?> _makeRawAssistant(
  String id,
  String text, {
  bool isStreaming = false,
  List<Map<String, Object?>>? landedTrace,
}) => <String, Object?>{
  'id': id,
  'type': 'assistant_message',
  'timestamp': '2026-01-01T00:00:02Z',
  'text': text,
  'isStreaming': isStreaming,
  'landedTrace': ?landedTrace,
};

Map<String, Object?> _makeRawToolCall(
  String id, {
  String status = 'completed',
  Object? rawInput,
  Object? rawOutput,
  List<Map<String, Object?>> content = const <Map<String, Object?>>[],
}) => <String, Object?>{
  'id': id,
  'type': 'tool_call',
  'timestamp': '2026-01-01T00:00:03Z',
  'toolCallId': 'call-$id',
  'title': 'Tool $id',
  'kind': 'execute',
  'status': status,
  'rawInput': ?rawInput,
  'rawOutput': ?rawOutput,
  if (content.isNotEmpty) 'content': content,
};

/// Strict client receiver enforcing ADR 0007 §4.4: accepts ONLY `seq == lastSeq + 1`,
/// requesting resync on any gap (`seq > lastSeq + 1`) and ignoring duplicates (`seq <= lastSeq`).
final class _StrictLastPlusOneReceiver {
  int? lastSeq;
  int resyncCount = 0;
  final Map<String, String> proseByEntryId = <String, String>{};
  final Map<String, String> detailTagByEntryId = <String, String>{};
  final Map<String, String> statusByEntryId = <String, String>{};
  final List<int> appliedDeltaSeqs = <int>[];

  void applySnapshot(CatalogSessionSnapshot snap) {
    lastSeq = snap.seq;
    proseByEntryId.clear();
    detailTagByEntryId.clear();
    statusByEntryId.clear();
    for (final entry in snap.entries) {
      _ingestCatalogEntry(entry);
    }
  }

  /// Returns `true` if a seq gap was detected and resync is required.
  bool applyDelta(CatalogSessionDelta delta) {
    final prev = lastSeq;
    if (prev == null) {
      resyncCount++;
      return true;
    }
    if (delta.seq <= prev) {
      return false;
    }
    if (delta.seq != prev + 1) {
      resyncCount++;
      return true;
    }
    lastSeq = delta.seq;
    appliedDeltaSeqs.add(delta.seq);
    for (final op in delta.ops) {
      final kind = op['op'];
      if (kind == 'entry_append') {
        final rawEntry = (op['entry']! as Map).map(
          (k, v) => MapEntry(k.toString(), v),
        );
        _ingestCatalogEntry(CatalogEntry.fromJson(rawEntry));
      } else if (kind == 'text_append') {
        final entryId = op['entryId']! as String;
        final chunk = op['delta']! as String;
        proseByEntryId[entryId] = (proseByEntryId[entryId] ?? '') + chunk;
      } else if (kind == 'tool_call_patch') {
        final entryId = op['entryId']! as String;
        if (op['detailTag'] is String) {
          detailTagByEntryId[entryId] = op['detailTag']! as String;
        }
        if (op['status'] is String) {
          statusByEntryId[entryId] = op['status']! as String;
        }
      }
    }
    return false;
  }

  void _ingestCatalogEntry(CatalogEntry entry) {
    switch (entry) {
      case UserPromptCatalogEntry(:final id, :final text):
        proseByEntryId[id] = text;
      case AssistantMessageCatalogEntry(:final id, :final text):
        proseByEntryId[id] = text;
      case ToolCallCatalogEntry(:final id, :final detailTag, :final status):
        detailTagByEntryId[id] = detailTag;
        statusByEntryId[id] = status;
      case ThoughtCatalogEntry(:final id, :final detailTag):
        detailTagByEntryId[id] = detailTag;
      case LocalShellCatalogEntry(:final id, :final detailTag):
        detailTagByEntryId[id] = detailTag;
      case ProviderHandoffCatalogEntry():
      case CompactionCatalogEntry():
      case ChildCompletionCatalogEntry():
        break;
    }
  }
}

void main() {
  group('CatalogProjectionState & Pagination Invariants', () {
    test(
      '3 x 5 MiB images stay <= 256 KiB in snapshot with exact-match rawOutput dedup',
      () {
        final imgA = base64Encode(Uint8List.fromList(List<int>.filled(5 * 1024 * 1024, 0x41)));
        final imgB = base64Encode(Uint8List.fromList(List<int>.filled(5 * 1024 * 1024, 0x42)));
        final imgC = base64Encode(Uint8List.fromList(List<int>.filled(5 * 1024 * 1024, 0x43)));
        final unrelatedBase64 = base64Encode(utf8.encode('not-an-exact-image-match'));

        final rawToolA = _makeRawToolCall(
          'tc-img-a',
          rawOutput: <String, Object?>{
            'imageBase64': imgA,
            'otherBlob': unrelatedBase64,
          },
          content: <Map<String, Object?>>[
            <String, Object?>{
              'type': 'content',
              'content': <String, Object?>{
                'type': 'image',
                'mimeType': 'image/png',
                'data': imgA,
              },
            },
          ],
        );
        final rawToolB = _makeRawToolCall(
          'tc-img-b',
          rawOutput: imgB,
          content: <Map<String, Object?>>[
            <String, Object?>{
              'type': 'content',
              'content': <String, Object?>{
                'type': 'image',
                'mimeType': 'image/jpeg',
                'data': imgB,
              },
            },
          ],
        );
        final rawToolC = _makeRawToolCall(
          'tc-img-c',
          content: <Map<String, Object?>>[
            <String, Object?>{
              'type': 'content',
              'content': <String, Object?>{
                'type': 'image',
                'mimeType': 'image/webp',
                'data': imgC,
              },
            },
          ],
        );

        final projector = CatalogProjectionState();
        final shell = HubEnvelopeShell(
          id: 'env-snap-images',
          type: HubMessageType.sessionSnapshot,
          timestamp: '2026-01-01T00:00:10Z',
          nodeId: 'node-host-1',
        );

        final snap = projector.buildCatalogSnapshot(
          rawSnapshot: <String, Object?>{
            'header': _makeHeader('sess-img'),
            'seq': 3,
            'entries': <Map<String, Object?>>[rawToolA, rawToolB, rawToolC],
            'configOptions': const <Object?>[],
            'pendingApprovals': const <Object?>[],
          },
          wireSeq: 3,
          shell: shell,
        );

        final wireJson = jsonEncode(shell.wrap(snap.toJson()).toJson());
        final wireBytes = utf8.encode(wireJson).length;
        expect(wireBytes, lessThanOrEqualTo(kMaxWirePageBytes));
        expect(wireJson.contains(imgA.substring(0, 256)), isFalse);
        expect(snap.entries.length, 3);

        for (final entry in snap.entries) {
          final tc = entry as ToolCallCatalogEntry;
          expect(
            tc.details.any((p) => p.kind == DetailKind.image),
            isTrue,
          );
        }

        // Verify exact-match rawOutput image was replaced by assetId reference,
        // while non-matching base64 remained intact.
        final detailA = projector.buildEntryDetailPage(
          sessionId: 'sess-img',
          target: const EntryDetailTarget(entryId: 'tc-img-a'),
          source: EntryDetailSource(entryId: 'tc-img-a', rawEntry: rawToolA),
          kindsFilter: const <DetailKind>[DetailKind.toolOutput, DetailKind.image],
          cursor: null,
          ifNoneMatchTag: null,
          shell: HubEnvelopeShell(
            id: 'env-det-a',
            type: HubMessageType.sessionEntryDetailResult,
            timestamp: '2026-01-01T00:00:11Z',
            nodeId: 'node-host-1',
          ),
        );
        final imageItem = detailA.items.whereType<ImageDetailItem>().single;
        final rawOutItem = detailA.items
            .whereType<ToolOutputDetailItem>()
            .singleWhere((i) => i.origin == ToolOutputOrigin.rawOutput);
        expect(rawOutItem.data, contains(imageItem.assetId));
        expect(rawOutItem.data, contains(unrelatedBase64));
        expect(rawOutItem.data.contains(imgA.substring(0, 128)), isFalse);
      },
    );

    test(
      'exhaustive reverse pagination preserves >256 KiB multi-byte UTF-8 prose without loss or corruption',
      () {
        final pattern = '星夜炫彩猫娘✨🚀-';
        final hugeProse = List<String>.filled(28000, pattern).join();
        expect(utf8.encode(hugeProse).length, greaterThan(kMaxWirePageBytes * 2));

        final entries = <Map<String, Object?>>[
          _makeRawUserPrompt('e-0', 'start'),
          _makeRawAssistant('e-1', hugeProse),
          _makeRawUserPrompt('e-2', 'tail'),
        ];

        final projector = CatalogProjectionState();
        final snapShell = HubEnvelopeShell(
          id: 'env-snap-utf8',
          type: HubMessageType.sessionSnapshot,
          timestamp: '2026-01-01T00:00:10Z',
          nodeId: 'node-host-1',
        );
        final snap = projector.buildCatalogSnapshot(
          rawSnapshot: <String, Object?>{
            'header': _makeHeader('sess-utf8'),
            'seq': 3,
            'entries': entries,
            'configOptions': const <Object?>[],
            'pendingApprovals': const <Object?>[],
          },
          wireSeq: 3,
          shell: snapShell,
        );
        expect(
          snapShell.encodedByteLength(snap.toJson()),
          lessThanOrEqualTo(kMaxWirePageBytes),
        );
        expect(snap.hasMoreBefore, isTrue);
        expect(snap.nextBeforeCursor, isNotNull);

        final reassemblers = <String, TextSliceReassembler>{};
        final seenOrder = <int, String>{};
        void ingest(CatalogEntry entry) {
          seenOrder[entry.seq] = entry.id;
          if (entry is UserPromptCatalogEntry) {
            reassemblers
                .putIfAbsent(entry.id, TextSliceReassembler.new)
                .addSlice(entry.text, entry.textSlice);
          } else if (entry is AssistantMessageCatalogEntry) {
            reassemblers
                .putIfAbsent(entry.id, TextSliceReassembler.new)
                .addSlice(entry.text, entry.textSlice);
          }
        }

        for (final e in snap.entries) {
          ingest(e);
        }

        var cursor = snap.nextBeforeCursor;
        var pageCount = 0;
        while (cursor != null) {
          pageCount++;
          expect(pageCount, lessThan(20));
          final pageShell = HubEnvelopeShell(
            id: 'env-page-$pageCount',
            type: HubMessageType.sessionEntriesPageResult,
            timestamp: '2026-01-01T00:00:11Z',
            nodeId: 'node-host-1',
          );
          // Window-only slice: only load entries up to cursor.entrySeq!
          final windowEnd = cursor.textEndByte != null
              ? cursor.entrySeq + 1
              : cursor.entrySeq;
          final windowStart = (windowEnd - 10).clamp(0, windowEnd);
          final window = entries.sublist(windowStart, windowEnd);

          final page = projector.buildCatalogEntriesPageFromWindow(
            sessionId: 'sess-utf8',
            windowBaseSeq: windowStart,
            windowEntries: window,
            totalEntryCount: entries.length,
            beforeCursor: cursor,
            maxEntries: 10,
            shell: pageShell,
          );
          expect(
            pageShell.encodedByteLength(page.toJson()),
            lessThanOrEqualTo(kMaxWirePageBytes),
          );
          for (final e in page.entries) {
            ingest(e);
          }
          cursor = page.hasMoreBefore ? page.nextBeforeCursor : null;
        }

        expect(seenOrder.keys.toList()..sort(), equals(<int>[0, 1, 2]));
        final reassembler1 = reassemblers['e-1']!;
        expect(reassembler1.isComplete, isTrue);
        expect(reassembler1.isIncomplete, isFalse);
        expect(reassembler1.buildText(), equals(hugeProse));
        expect(reassemblers['e-0']!.buildText(), equals('start'));
        expect(reassemblers['e-2']!.buildText(), equals('tail'));
      },
    );

    test(
      'detail pagination handles prefix continuation, mid-stream replacement, origin preservation, and ifNoneMatchTag',
      () {
        final projector = CatalogProjectionState();
        final detailShell = HubEnvelopeShell(
          id: 'env-detail-1',
          type: HubMessageType.sessionEntryDetailResult,
          timestamp: '2026-01-01T00:00:12Z',
          nodeId: 'node-host-1',
        );

        // 1. Entry with ONLY content[] text (no rawOutput) preserves origin=content_text.
        final contentOnlyTool = _makeRawToolCall(
          'tc-content-only',
          content: <Map<String, Object?>>[
            <String, Object?>{
              'type': 'content',
              'content': <String, Object?>{
                'type': 'text',
                'text': 'hello from content',
              },
            },
          ],
        );
        final contentOnlyRes = projector.buildEntryDetailPage(
          sessionId: 'sess-det',
          target: const EntryDetailTarget(entryId: 'tc-content-only'),
          source: EntryDetailSource(
            entryId: 'tc-content-only',
            rawEntry: contentOnlyTool,
          ),
          kindsFilter: null,
          cursor: null,
          ifNoneMatchTag: null,
          shell: detailShell,
        );
        final contentOut =
            contentOnlyRes.items.whereType<ToolOutputDetailItem>().single;
        expect(contentOut.origin, ToolOutputOrigin.contentText);
        expect(contentOut.data, 'hello from content');

        // 2. Running tool grows by prefix -> continuation succeeds without reset.
        final runningV1 = _makeRawToolCall(
          'tc-run',
          status: 'in_progress',
          rawOutput: 'line-1\nline-2\n',
        );
        final p1 = projector.buildEntryDetailPage(
          sessionId: 'sess-det',
          target: const EntryDetailTarget(entryId: 'tc-run'),
          source: EntryDetailSource(entryId: 'tc-run', rawEntry: runningV1),
          kindsFilter: null,
          cursor: null,
          ifNoneMatchTag: null,
          shell: detailShell,
        );
        final out1 = p1.items.whereType<ToolOutputDetailItem>().single;
        expect(out1.origin, ToolOutputOrigin.rawOutput);
        expect(p1.resetToStart, isFalse);

        // Conditional ifNoneMatchTag short-circuits to notModified.
        final notMod = projector.buildEntryDetailPage(
          sessionId: 'sess-det',
          target: const EntryDetailTarget(entryId: 'tc-run'),
          source: EntryDetailSource(entryId: 'tc-run', rawEntry: runningV1),
          kindsFilter: null,
          cursor: null,
          ifNoneMatchTag: p1.detailTag,
          shell: detailShell,
        );
        expect(notMod.notModified, isTrue);
        expect(notMod.items, isEmpty);

        // Prefix append continues cleanly from prior byte offset.
        final runningV2 = _makeRawToolCall(
          'tc-run',
          status: 'in_progress',
          rawOutput: 'line-1\nline-2\nline-3\n',
        );
        final p2 = projector.buildEntryDetailPage(
          sessionId: 'sess-det',
          target: const EntryDetailTarget(entryId: 'tc-run'),
          source: EntryDetailSource(entryId: 'tc-run', rawEntry: runningV2),
          kindsFilter: null,
          cursor: DetailPageCursor(
            partIndex: out1.partIndex,
            partGeneration: out1.partGeneration,
            byteOffset: utf8.encode('line-1\nline-2\n').length,
          ),
          ifNoneMatchTag: p1.detailTag,
          shell: detailShell,
        );
        expect(p2.resetToStart, isFalse);
        final out2 = p2.items.whereType<ToolOutputDetailItem>().single;
        expect(out2.replaced, isFalse);
        expect(out2.data, 'line-3\n');

        // 3. Whole-part replacement in place invalidates generation, sets
        // replaced=true on that part, and restarts that part from byte 0.
        final runningReplaced = _makeRawToolCall(
          'tc-run',
          status: 'in_progress',
          rawOutput: 'COMPLETELY REPLACED OUTPUT',
        );
        final p3 = projector.buildEntryDetailPage(
          sessionId: 'sess-det',
          target: const EntryDetailTarget(entryId: 'tc-run'),
          source: EntryDetailSource(
            entryId: 'tc-run',
            rawEntry: runningReplaced,
          ),
          kindsFilter: null,
          cursor: DetailPageCursor(
            partIndex: out2.partIndex,
            partGeneration: out2.partGeneration,
            byteOffset: utf8.encode('line-1\nline-2\nline-3\n').length,
          ),
          ifNoneMatchTag: p2.detailTag,
          shell: detailShell,
        );
        expect(p3.resetToStart, isFalse);
        final out3 = p3.items.whereType<ToolOutputDetailItem>().single;
        expect(out3.replaced, isTrue);
        expect(out3.partGeneration, isNot(out2.partGeneration));
        expect(out3.slice.offsetBytes, 0);
        expect(out3.data, 'COMPLETELY REPLACED OUTPUT');

        // 4. Structural part shift (e.g. a new tool_input part inserted ahead of
        // tool_output) sets resetToStart=true and restarts from part 0.
        final shiftedEntry = _makeRawToolCall(
          'tc-run',
          status: 'in_progress',
          rawInput: const <String, Object?>{'cmd': 'echo hi'},
          rawOutput: 'COMPLETELY REPLACED OUTPUT',
        );
        final p4 = projector.buildEntryDetailPage(
          sessionId: 'sess-det',
          target: const EntryDetailTarget(entryId: 'tc-run'),
          source: EntryDetailSource(
            entryId: 'tc-run',
            rawEntry: shiftedEntry,
          ),
          kindsFilter: null,
          cursor: DetailPageCursor(
            partIndex: out3.partIndex,
            partGeneration: out3.partGeneration,
            byteOffset: 5,
          ),
          ifNoneMatchTag: p3.detailTag,
          shell: detailShell,
        );
        expect(p4.resetToStart, isTrue);
        expect(p4.items.first.partIndex, 0);
      },
    );

    test(
      'oversized permission, cross-session dispatch, and PendingQuestionPayload paginate and preserve metadata',
      () {
        final projector = CatalogProjectionState();
        final hugeDiff = List<String>.filled(40000, '+added line of code\n').join();
        final rawPermApproval = <String, Object?>{
          'approvalId': 'apr-big-perm',
          'nodeId': 'node-host-1',
          'sessionId': 'sess-apr',
          'kind': 'permission',
          'receivedAt': '2026-01-01T00:00:20Z',
          'permission': <String, Object?>{
            'toolCall': <String, Object?>{
              'toolCallId': 'call-edit-1',
              'title': 'Edit large file',
              'kind': 'edit',
              'content': <Map<String, Object?>>[
                <String, Object?>{
                  'type': 'diff',
                  'path': 'lib/big.dart',
                  'oldText': 'old\n',
                  'newText': hugeDiff,
                },
              ],
            },
            'options': <Map<String, Object?>>[
              <String, Object?>{
                'optionId': 'allow_once',
                'name': 'Allow once',
                'kind': 'allow_once',
              },
            ],
          },
        };
        final permShell = HubEnvelopeShell(
          id: 'env-apr-perm',
          type: HubMessageType.approvalRequested,
          timestamp: '2026-01-01T00:00:20Z',
          nodeId: 'node-host-1',
        );
        final permEvent = projector.buildPaginatedApprovalRequested(
          rawApproval: rawPermApproval,
          shell: permShell,
        );
        expect(
          permShell.encodedByteLength(permEvent.toJson()),
          lessThanOrEqualTo(kMaxWirePageBytes),
        );
        expect(permEvent.permission, isNotNull);
        expect(permEvent.permission!.hasMoreDetail, isTrue);
        expect(permEvent.permission!.nextDetailCursor, isNotNull);

        // Fetch page 2 of approval via session.entry.detail.get target=approval.
        final permPage2 = projector.buildEntryDetailPage(
          sessionId: 'sess-apr',
          target: const ApprovalDetailTarget(approvalId: 'apr-big-perm'),
          source: ApprovalDetailSource(rawApproval: rawPermApproval),
          kindsFilter: null,
          cursor: permEvent.permission!.nextDetailCursor,
          ifNoneMatchTag: null,
          shell: HubEnvelopeShell(
            id: 'env-apr-p2',
            type: HubMessageType.sessionEntryDetailResult,
            timestamp: '2026-01-01T00:00:21Z',
            nodeId: 'node-host-1',
          ),
        );
        expect(permPage2.items, isNotEmpty);

        // Oversized cross-session dispatch prompt
        final hugePrompt = List<String>.filled(35000, 'delegated task ').join();
        final rawDispatchApproval = <String, Object?>{
          'approvalId': 'apr-big-dispatch',
          'nodeId': 'node-host-1',
          'sessionId': 'sess-apr',
          'kind': 'cross_session_dispatch',
          'receivedAt': '2026-01-01T00:00:22Z',
          'crossSessionDispatch': <String, Object?>{
            'targetNodeId': 'node-host-1',
            'prompt': hugePrompt,
            'waitForTurn': true,
            'timeoutSec': 30,
          },
        };
        final dispatchEvent = projector.buildPaginatedApprovalRequested(
          rawApproval: rawDispatchApproval,
          shell: permShell,
        );
        expect(
          permShell.encodedByteLength(dispatchEvent.toJson()),
          lessThanOrEqualTo(kMaxWirePageBytes),
        );
        expect(dispatchEvent.crossSessionDispatch!.hasMoreDetail, isTrue);
        expect(dispatchEvent.crossSessionDispatch!.nextDetailCursor, isNotNull);

        // Question elicitation preserves noteFieldId, otherSentinelValue, isSecret
        final rawQuestionApproval = <String, Object?>{
          'approvalId': 'apr-q-1',
          'nodeId': 'node-host-1',
          'sessionId': 'sess-apr',
          'kind': 'question',
          'receivedAt': '2026-01-01T00:00:23Z',
          'question': <String, Object?>{
            'elicitationId': 'elicit-99',
            'mode': 'form',
            'message': 'Choose deployment target',
            'requestedSchema': <String, Object?>{
              'type': 'object',
              'properties': <String, Object?>{
                'env': <String, Object?>{
                  'type': 'string',
                  'title': 'Environment',
                  'enum': <String>['staging', 'None of the above'],
                },
                'env_note': <String, Object?>{
                  'type': 'string',
                  'title': 'Extra note',
                },
                'api_token': <String, Object?>{
                  'type': 'string',
                  'title': 'API Token',
                  '_meta': <String, Object?>{
                    'codex': <String, Object?>{'isSecret': true},
                  },
                },
              },
            },
          },
        };
        final qEvent = projector.buildPaginatedApprovalRequested(
          rawApproval: rawQuestionApproval,
          shell: permShell,
        );
        final wireQ = qEvent.question!;
        final envItem = wireQ.questions.firstWhere((q) => q.id == 'env');
        expect(envItem.noteFieldId, 'env_note');
        expect(envItem.otherSentinelValue, 'None of the above');
        final secretItem = wireQ.questions.firstWhere((q) => q.id == 'api_token');
        expect(secretItem.isSecret, isTrue);

        // Client-side conversion back to PendingQuestionPrompt preserves metadata.
        final prompt = PendingQuestionPrompt.fromWirePayload(
          wireQ,
          now: DateTime.utc(2026, 1, 1),
        );
        final promptEnv = prompt.questions.firstWhere((q) => q.id == 'env');
        expect(promptEnv.noteFieldId, 'env_note');
        expect(promptEnv.otherSentinelValue, 'None of the above');
        final promptSecret =
            prompt.questions.firstWhere((q) => q.id == 'api_token');
        expect(promptSecret.isSecret, isTrue);
      },
    );
  });

  group('HubWireSessionBridge & HubOutboundFrameScheduler (ADR §4.4)', () {
    test(
      'tool spam throttle, affinities_replace, and oversized text split yield 0 resyncs and 0 suppressed projections',
      () {
        var now = DateTime.utc(2026, 1, 1, 0, 0, 0);
        final bridge = HubWireSessionBridge(clock: () => now);
        final receiver = _StrictLastPlusOneReceiver();

        const sid = 'sess-bridge-1';
        var toolOutput = '';
        var lookupCount = 0;

        // 1. Initial snapshot (engine seq 1)
        final snapRouted = bridge.translateSnapshot(
          rawSnapshot: <String, Object?>{
            'header': _makeHeader(sid),
            'seq': 1,
            'entries': <Map<String, Object?>>[
              _makeRawToolCall('tc-1', status: 'in_progress', rawOutput: ''),
            ],
            'configOptions': const <Object?>[],
            'pendingApprovals': const <Object?>[],
          },
          effectiveNodeId: 'node-host-1',
        );
        receiver.applySnapshot(
          CatalogSessionSnapshot.fromJson(snapRouted.pageFrames.single.payload),
        );

        // 2. Burst of 50 running tool_call_patch updates within 250 ms.
        for (var i = 1; i <= 50; i++) {
          now = now.add(const Duration(milliseconds: 2));
          toolOutput = '$toolOutput chunk-$i';
          final routed = bridge.translateDelta(
            sessionId: sid,
            effectiveNodeId: 'node-host-1',
            engineSeq: 1 + i,
            rawOps: <Map<String, Object?>>[
              <String, Object?>{
                'op': 'tool_call_patch',
                'entryId': 'tc-1',
                'status': 'in_progress',
                'rawOutput': toolOutput,
              },
            ],
            lookupEntry: (id) {
              lookupCount++;
              return (
                entry: _makeRawToolCall(
                  id,
                  status: 'in_progress',
                  rawOutput: toolOutput,
                ),
                seq: 0,
              );
            },
          );
          for (final frame in routed.deltaFrames) {
            expect(
              receiver.applyDelta(CatalogSessionDelta.fromJson(frame.payload)),
              isFalse,
            );
          }
        }
        // Only the very first chunk in the 250 ms window projected/looked up!
        expect(lookupCount, 1);
        expect(bridge.nextThrottleDeadline, isNotNull);

        // 3. affinities_replace (dropped from wire) must NOT create a wire seq gap!
        final affRouted = bridge.translateDelta(
          sessionId: sid,
          effectiveNodeId: 'node-host-1',
          engineSeq: 52,
          rawOps: const <Map<String, Object?>>[
            <String, Object?>{
              'op': 'affinities_replace',
              'affinities': <String, Object?>{},
            },
          ],
          lookupEntry: (_) => null,
        );
        expect(affRouted.deltaFrames, isEmpty);

        // 4. Advance past 250 ms throttle window and flush latest state once.
        now = now.add(const Duration(milliseconds: 300));
        final flushed = bridge.flushDueThrottled(
          lookupEntry: (sessionId, id) {
            lookupCount++;
            return (
              entry: _makeRawToolCall(
                id,
                status: 'in_progress',
                rawOutput: toolOutput,
              ),
              seq: 0,
            );
          },
        );
        expect(lookupCount, 2);
        expect(flushed.length, 1);
        expect(
          receiver.applyDelta(
            CatalogSessionDelta.fromJson(flushed.single.payload),
          ),
          isFalse,
        );

        // 5. Oversized text_append split across multiple frames gets strictly +1 seq per frame.
        final hugeAppend = List<String>.filled(45000, 'abcdefghi\n').join();
        final appendRouted = bridge.translateDelta(
          sessionId: sid,
          effectiveNodeId: 'node-host-1',
          engineSeq: 53,
          rawOps: <Map<String, Object?>>[
            <String, Object?>{
              'op': 'entry_append',
              'entry': _makeRawAssistant('a-1', '', isStreaming: true),
            },
            <String, Object?>{
              'op': 'text_append',
              'entryId': 'a-1',
              'delta': hugeAppend,
            },
          ],
          lookupEntry: (_) => null,
        );
        expect(appendRouted.deltaFrames.length, greaterThan(1));
        for (final frame in appendRouted.deltaFrames) {
          expect(
            utf8.encode(jsonEncode(frame.toJson())).length,
            lessThanOrEqualTo(kMaxWirePageBytes),
          );
          expect(
            receiver.applyDelta(CatalogSessionDelta.fromJson(frame.payload)),
            isFalse,
          );
        }

        expect(receiver.resyncCount, 0);
        expect(receiver.proseByEntryId['a-1'], equals(hugeAppend));
        // Verify strictly contiguous +1 wire seqs across all delivered frames.
        for (var i = 1; i < receiver.appliedDeltaSeqs.length; i++) {
          expect(
            receiver.appliedDeltaSeqs[i],
            receiver.appliedDeltaSeqs[i - 1] + 1,
          );
        }
      },
    );

    test(
      'dropped engine delta and stale snapshot expose visible wire seq gap triggering receiver resync',
      () {
        final bridge = HubWireSessionBridge();
        final receiver = _StrictLastPlusOneReceiver();
        const sid = 'sess-gap';

        // Baseline snapshot at engine seq 5.
        final snap = bridge.translateSnapshot(
          rawSnapshot: <String, Object?>{
            'header': _makeHeader(sid),
            'seq': 5,
            'entries': <Map<String, Object?>>[_makeRawAssistant('a-1', 'hi')],
            'configOptions': const <Object?>[],
            'pendingApprovals': const <Object?>[],
          },
          effectiveNodeId: 'node-host-1',
        );
        receiver.applySnapshot(
          CatalogSessionSnapshot.fromJson(snap.pageFrames.single.payload),
        );

        // (a) Drop engine seq 6; engine seq 7 arrives -> bridge MUST expose gap!
        final afterGap = bridge.translateDelta(
          sessionId: sid,
          effectiveNodeId: 'node-host-1',
          engineSeq: 7,
          rawOps: const <Map<String, Object?>>[
            <String, Object?>{
              'op': 'text_append',
              'entryId': 'a-1',
              'delta': ' world',
            },
          ],
          lookupEntry: (_) => null,
        );
        final gapDetected = receiver.applyDelta(
          CatalogSessionDelta.fromJson(afterGap.deltaFrames.single.payload),
        );
        expect(gapDetected, isTrue);
        expect(receiver.resyncCount, 1);

        // Receiver resyncs with fresh snapshot at engine seq 7.
        final resyncSnap = bridge.translateSnapshot(
          rawSnapshot: <String, Object?>{
            'header': _makeHeader(sid),
            'seq': 7,
            'entries': <Map<String, Object?>>[
              _makeRawAssistant('a-1', 'hi [missed] world'),
            ],
            'configOptions': const <Object?>[],
            'pendingApprovals': const <Object?>[],
          },
          effectiveNodeId: 'node-host-1',
        );
        receiver.applySnapshot(
          CatalogSessionSnapshot.fromJson(resyncSnap.pageFrames.single.payload),
        );
        expect(receiver.proseByEntryId['a-1'], 'hi [missed] world');

        // (b) Engine delta 8 arrives BEFORE stale snapshot 7 -> stale snapshot must
        // NOT allow delta 9 to appear contiguous!
        final d8 = bridge.translateDelta(
          sessionId: sid,
          effectiveNodeId: 'node-host-1',
          engineSeq: 8,
          rawOps: const <Map<String, Object?>>[
            <String, Object?>{
              'op': 'text_append',
              'entryId': 'a-1',
              'delta': '!',
            },
          ],
          lookupEntry: (_) => null,
        );
        expect(
          receiver.applyDelta(
            CatalogSessionDelta.fromJson(d8.deltaFrames.single.payload),
          ),
          isFalse,
        );

        final staleSnap = bridge.translateSnapshot(
          rawSnapshot: <String, Object?>{
            'header': _makeHeader(sid),
            'seq': 7,
            'entries': <Map<String, Object?>>[
              _makeRawAssistant('a-1', 'hi [missed] world'),
            ],
            'configOptions': const <Object?>[],
            'pendingApprovals': const <Object?>[],
          },
          effectiveNodeId: 'node-host-1',
        );
        receiver.applySnapshot(
          CatalogSessionSnapshot.fromJson(staleSnap.pageFrames.single.payload),
        );

        final d9 = bridge.translateDelta(
          sessionId: sid,
          effectiveNodeId: 'node-host-1',
          engineSeq: 9,
          rawOps: const <Map<String, Object?>>[
            <String, Object?>{
              'op': 'text_append',
              'entryId': 'a-1',
              'delta': '?',
            },
          ],
          lookupEntry: (_) => null,
        );
        final staleGapDetected = receiver.applyDelta(
          CatalogSessionDelta.fromJson(d9.deltaFrames.single.payload),
        );
        expect(staleGapDetected, isTrue);
        expect(receiver.resyncCount, 2);
      },
    );

    test(
      'HubOutboundFrameScheduler writes same-session snapshot before delta without blocking other sessions',
      () {
        final scheduler = HubOutboundFrameScheduler();
        final snapS1 = HubEnvelope(
          id: 'snap-s1',
          type: HubMessageType.sessionSnapshot,
          payload: <String, Object?>{'header': _makeHeader('s1')},
        );
        final deltaS1 = HubEnvelope(
          id: 'delta-s1',
          type: HubMessageType.sessionDelta,
          payload: const <String, Object?>{'sessionId': 's1', 'seq': 2},
        );
        final deltaS2 = HubEnvelope(
          id: 'delta-s2',
          type: HubMessageType.sessionDelta,
          payload: const <String, Object?>{'sessionId': 's2', 'seq': 1},
        );
        final approval = HubEnvelope(
          id: 'apr-1',
          type: HubMessageType.approvalRequested,
          payload: const <String, Object?>{'approvalId': 'apr-1'},
        );

        scheduler.enqueuePage(snapS1);
        scheduler.enqueueDelta(deltaS1);
        scheduler.enqueueDelta(deltaS2);
        scheduler.enqueueControl(approval);

        final drained = scheduler.drainAll().map((e) => e.id).toList();

        // Urgent approval goes first; s2 delta is NOT blocked by s1 snapshot;
        // s1 snapshot MUST precede s1 delta.
        expect(drained.first, 'apr-1');
        expect(drained.indexOf('snap-s1'), lessThan(drained.indexOf('delta-s1')));
        expect(drained.indexOf('delta-s2'), lessThan(drained.indexOf('delta-s1')));
      },
    );
  });
}
