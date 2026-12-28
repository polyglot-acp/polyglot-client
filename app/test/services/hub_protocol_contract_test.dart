import 'dart:convert';
import 'dart:io';

import 'package:acp/acp.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot/agents/composer_attachment.dart';
import 'package:polyglot/infra/hub_protocol.dart';
import 'package:polyglot/services/relay/relay_host_handler.dart';
import 'package:polyglot/session/hooks/hook_models.dart';
import 'package:polyglot/session/hub_session_mapper.dart';
import 'package:polyglot/session/transcript_models.dart';

Map<String, Map<String, Object?>> _loadGoldenCases() {
  final file = File(p.join('test', 'fixtures', 'hub_protocol_v1_golden.json'));
  expect(file.existsSync(), isTrue, reason: 'pinned golden fixture missing');
  final decoded = jsonDecode(file.readAsStringSync()) as Map<String, Object?>;
  final rawCases = decoded['cases']! as Map<String, Object?>;
  return rawCases.map(
    (key, value) => MapEntry(
      key,
      (value! as Map<Object?, Object?>).map(
        (k, v) => MapEntry(k.toString(), v),
      ),
    ),
  );
}

void main() {
  group('Hub Protocol v1 golden contract fixtures', () {
    test(
      'pinned golden fixtures match upstream polyglot-acpd SoT when sibling repo is checked out',
      () {
        final pinned = File(
          p.join('test', 'fixtures', 'hub_protocol_v1_golden.json'),
        );
        final upstream = File(
          p.join(
            '..',
            '..',
            'polyglot-acpd',
            'spec',
            'fixtures',
            'hub_protocol_v1_golden.json',
          ),
        );
        if (!upstream.existsSync()) {
          markTestSkipped(
            'Sibling polyglot-acpd checkout not present at ${upstream.path}; '
            'vendored golden fixture integrity is validated independently.',
          );
          return;
        }
        expect(
          pinned.readAsStringSync().replaceAll('\r\n', '\n'),
          equals(upstream.readAsStringSync().replaceAll('\r\n', '\n')),
          reason:
              'Pinned app/test/fixtures/hub_protocol_v1_golden.json drifted from polyglot-acpd/spec/fixtures/hub_protocol_v1_golden.json',
        );
      },
    );

    test(
      'all golden envelopes parse via HubEnvelope.fromJson and remote image attachments persist cleanly',
      () async {
        final cases = _loadGoldenCases();
        for (final entry in cases.entries) {
          final env = HubEnvelope.fromJson(entry.value);
          expect(env.version, 1, reason: 'case ${entry.key}');
          expect(env.id, isNotEmpty, reason: 'case ${entry.key}');
          expect(env.type, isNotEmpty, reason: 'case ${entry.key}');
        }

        final imgEnv = HubEnvelope.fromJson(cases['prompt_send_web_image_only']!);
        expect(imgEnv.type, HubMessageType.promptSend);
        final tmpDir = Directory.systemTemp.createTempSync('hub_contract_img_');
        addTearDown(() {
          if (tmpDir.existsSync()) {
            tmpDir.deleteSync(recursive: true);
          }
        });
        final persisted = await RelayHostHandler.persistRemoteImageAttachments(
          imgEnv,
          cacheDirectory: tmpDir,
        );
        final atts = persisted.payload['attachments']! as List<Object?>;
        expect(atts, hasLength(1));
        final att = atts.first! as Map<String, Object?>;
        expect(att['kind'], 'image');
        expect(att['mimeType'], 'image/png');
        expect((att['bytesBase64'] as String?)?.isNotEmpty, isTrue);
        final localPath = att['path'] as String?;
        expect(localPath, isNotNull);
        expect(File(localPath!).existsSync(), isTrue);

        expect(
          HubEnvelope.fromJson(cases['node_file_transfer_init']!).type,
          HubMessageType.nodeFileTransferInit,
        );
        expect(
          HubEnvelope.fromJson(cases['node_file_transfer_chunk']!).type,
          HubMessageType.nodeFileTransferChunk,
        );
        expect(
          HubEnvelope.fromJson(cases['node_file_transfer_commit']!).type,
          HubMessageType.nodeFileTransferCommit,
        );
        expect(
          HubEnvelope.fromJson(cases['node_file_transfer_abort']!).type,
          HubMessageType.nodeFileTransferAbort,
        );
      },
    );

    test(
      'HubSessionMapper applies golden snapshot, queue_replace, and settlement deltas faithfully',
      () {
        final cases = _loadGoldenCases();
        final snapEnv = HubEnvelope.fromJson(cases['session_snapshot_active']!);
        const initial = SessionSnapshot(
          id: 'sess-golden-1',
          agentProfileId: 'agy',
          workspacePath: '/repo',
        );

        final snapped = HubSessionMapper.applySnapshot(initial, snapEnv.payload);
        expect(snapped.state.status, SessionStatus.running);
        expect(snapped.state.entries, hasLength(4));
        expect(snapped.state.isQueuePaused, isTrue);
        expect(snapped.state.queuePauseReason, PromptQueuePauseReason.manual);
        expect(snapped.state.queuedPrompts, hasLength(1));
        expect(snapped.state.queuedPrompts.first.id, 'q-1');

        final queueEnv = HubEnvelope.fromJson(
          cases['session_delta_queue_replace']!,
        );
        final queueOps = (queueEnv.payload['ops']! as List<Object?>)
            .whereType<Map<Object?, Object?>>()
            .map((m) => m.map((k, v) => MapEntry(k.toString(), v)))
            .toList(growable: false);
        final afterQueue = HubSessionMapper.applyDeltaOps(
          snapped.state,
          queueOps,
        );
        expect(afterQueue.state.isQueuePaused, isTrue);
        expect(
          afterQueue.state.queuePauseReason,
          PromptQueuePauseReason.manual,
        );
        expect(afterQueue.state.queuedPrompts, hasLength(2));
        expect(afterQueue.state.queuedPrompts[0].id, 'q-2');
        expect(
          afterQueue.state.queuedPrompts[0].isChildCompletionNotification,
          isFalse,
        );
        expect(afterQueue.state.queuedPrompts[1].id, 'q-3');
        expect(
          afterQueue.state.queuedPrompts[1].sourceSessionId,
          'child-golden-1',
        );
        expect(
          afterQueue.state.queuedPrompts[1].sourceSessionTitle,
          'Benchmark Worker',
        );
        expect(
          afterQueue.state.queuedPrompts[1].isChildCompletionNotification,
          isTrue,
        );
        expect(
          afterQueue.state.queuedPrompts[1].createdAt.millisecondsSinceEpoch,
          1797314425000,
        );

        final settleEnv = HubEnvelope.fromJson(
          cases['session_delta_settlement']!,
        );
        final settleOps = (settleEnv.payload['ops']! as List<Object?>)
            .whereType<Map<Object?, Object?>>()
            .map((m) => m.map((k, v) => MapEntry(k.toString(), v)))
            .toList(growable: false);
        final settled = HubSessionMapper.applyDeltaOps(
          afterQueue.state,
          settleOps,
        );
        expect(settled.state.status, SessionStatus.idle);
        final thought = settled.state.entries[1] as ThoughtEntry;
        expect(thought.completedAt, isNotNull);
        final tool = settled.state.entries[2] as ToolCallEntry;
        expect(tool.status, ToolCallStatus.completed);
        final assistant = settled.state.entries[3] as AssistantMessageEntry;
        expect(assistant.isStreaming, isFalse);

        // HubRemoteTranscriptEntry preserves bounded rawInput across canonical
        // ToolCallEntry JSON wire round-trips.
        final mcpTool = ToolCallEntry(
          id: 'ent-tc-mcp',
          timestamp: DateTime.utc(2026, 12, 26, 1, 0),
          toolCallId: 'call-mcp-read',
          title: 'call_mcp_tool',
          kind: 'execute',
          status: ToolCallStatus.completed,
          rawInput: const <String, Object?>{
            'ServerName': 'polyglot_app',
            'ToolName': 'polyglot_read_session',
            'Arguments': <String, Object?>{
              'id': 'session-remote-01',
              'nodeId': 'dev_desktop_1',
            },
          },
        );
        final wireJson = HubSessionMapper.entryToJson(mcpTool);
        final remoteEntry = HubRemoteTranscriptEntry.fromJson(wireJson);
        expect(remoteEntry.rawInput, equals(mcpTool.rawInput));
        expect(remoteEntry.toolCallId, 'call-mcp-read');
      },
    );

    test(
      'HubSessionMapper preserves cross-turn quote sourceEntryIds, endTurnIndex, and comment',
      () {
        const initial = SessionSnapshot(
          id: 'sess-quote-contract-1',
          agentProfileId: 'agy',
          workspacePath: '/repo',
        );
        final deltaOps = <Map<String, Object?>>[
          {
            'op': 'entry_append',
            'entry': {
              'id': 'ent-user-quote-1',
              'timestamp': '2026-12-15T06:00:05Z',
              'type': 'user_prompt',
              'text': '',
              'attachments': [
                {
                  'kind': 'quote',
                  'displayName': 'Turn 1–2',
                  'sourceSessionId': 'sess-quote-contract-1',
                  'sourceEntryId': 'ent-1',
                  'sourceEntryIds': ['ent-1', 'ent-2'],
                  'turnIndex': 1,
                  'endTurnIndex': 2,
                  'quotedText': 'First line\n\nSecond line',
                  'comment': 'Please check both turns.',
                },
              ],
            },
          },
        ];

        final applied = HubSessionMapper.applyDeltaOps(initial, deltaOps);
        expect(applied.state.entries, hasLength(1));
        final prompt = applied.state.entries.single as UserPromptEntry;
        expect(prompt.attachments, hasLength(1));
        final att = prompt.attachments.single;
        expect(att.kind, ComposerAttachmentKind.quote);
        expect(att.sourceEntryId, 'ent-1');
        expect(att.sourceEntryIds, ['ent-1', 'ent-2']);
        expect(att.turnIndex, 1);
        expect(att.endTurnIndex, 2);
        expect(att.comment, 'Please check both turns.');
        expect(att.turnSpanLabel, 'Turn 1–2');
      },
    );

    test(
      'all 44 golden envelopes parse cleanly and v2 convergence, summarization, reset, and landedTrace cases match contract',
      () {
        final cases = _loadGoldenCases();
        expect(cases.length, greaterThanOrEqualTo(44));

        final resetInc = HubEnvelope.fromJson(
          cases['session_mainline_reset_include_anchor']!,
        );
        expect(resetInc.type, HubMessageType.sessionMainlineReset);
        expect(resetInc.payload['includeAnchor'], isTrue);
        expect(resetInc.payload['anchorEntryId'], 'entry-u2');

        final resetV2Res = HubEnvelope.fromJson(
          cases['session_mainline_reset_result_v2']!,
        );
        expect(resetV2Res.type, HubMessageType.sessionMainlineResetResult);
        expect(
          resetV2Res.payload['unlandedBranchIds'],
          const <String>['br-u1-1'],
        );
        expect(resetV2Res.payload['noOp'], isFalse);

        final resetNoOp = HubEnvelope.fromJson(
          cases['session_mainline_reset_result_noop']!,
        );
        expect(resetNoOp.type, HubMessageType.sessionMainlineResetResult);
        expect(resetNoOp.payload['noOp'], isTrue);
        expect(resetNoOp.payload['detachedEntryIds'], isEmpty);

        final landV2 = HubEnvelope.fromJson(cases['session_branch_land_v2']!);
        expect(landV2.type, HubMessageType.sessionBranchLand);
        expect(landV2.payload['mergeGroupId'], 'mg-golden-0001');
        expect(landV2.payload['skipSummarization'], isTrue);

        final landV2Res = HubEnvelope.fromJson(
          cases['session_branch_land_result_v2']!,
        );
        expect(landV2Res.type, HubMessageType.sessionBranchLandResult);
        expect(landV2Res.payload['mergeGroupId'], 'mg-golden-0001');
        expect(landV2Res.payload['summarized'], isTrue);

        final batchV2 = HubEnvelope.fromJson(
          cases['session_branch_land_batch_v2']!,
        );
        expect(batchV2.type, HubMessageType.sessionBranchLandBatch);
        expect(batchV2.payload['mergeGroupId'], 'mg-golden-0002');
        expect(batchV2.payload['skipSummarization'], isFalse);

        final batchV2Res = HubEnvelope.fromJson(
          cases['session_branch_land_batch_result_v2']!,
        );
        expect(batchV2Res.type, HubMessageType.sessionBranchLandBatchResult);
        expect(batchV2Res.payload['mergeGroupId'], 'mg-golden-0002');
        final batchItems = batchV2Res.payload['items']! as List<Object?>;
        expect(batchItems, hasLength(2));
        expect((batchItems[0]! as Map)['summarized'], isTrue);
        expect((batchItems[1]! as Map)['summarized'], isFalse);

        final deltaEnv = HubEnvelope.fromJson(
          cases['session_delta_v2_convergence_and_reset']!,
        );
        expect(deltaEnv.type, HubMessageType.sessionDelta);

        final t0 = DateTime.utc(2026, 12, 17, 4, 0, 0);
        final initial = SessionSnapshot(
          id: 'sess-golden-1',
          agentProfileId: 'agy',
          workspacePath: '/repo',
          mainlineEpoch: 2,
          entries: <TranscriptEntry>[
            UserPromptEntry(id: 'entry-u1', timestamp: t0, text: 'First turn'),
            UserPromptEntry(id: 'entry-u2', timestamp: t0, text: 'Second turn'),
          ],
          entriesLoaded: true,
        );

        final ops = (deltaEnv.payload['ops']! as List<Object?>)
            .whereType<Map<Object?, Object?>>()
            .map((m) => m.map((k, v) => MapEntry(k.toString(), v)))
            .toList(growable: false);
        expect(ops, hasLength(3));

        // Step 1 + 2: convergence entry_update + side_branches_replace carry mergeGroupId.
        final converged = HubSessionMapper.applyDeltaOps(
          initial,
          ops.sublist(0, 2),
        );
        final landedEntry = converged.state.entries
            .whereType<AssistantMessageEntry>()
            .firstWhere((e) => e.id == 'land_1');
        expect(landedEntry.mergeGroupId, 'mg-golden-0002');
        expect(landedEntry.summaryOfBranchId, 'br-agy-1');
        expect(converged.state.sideBranches.single.status, SideBranchStatus.landed);
        expect(converged.state.sideBranches.single.mergeGroupId, 'mg-golden-0002');

        // Step 3: mainline_reset detaches entry-u2 + land_1 and un-lands br-agy-1.
        final afterReset = HubSessionMapper.applyDeltaOps(
          converged.state,
          ops.sublist(2),
        );
        expect(afterReset.state.mainlineEpoch, 3);
        expect(
          afterReset.state.entries.firstWhere((e) => e.id == 'land_1').detached,
          isTrue,
        );
        final reverted = afterReset.state.sideBranches.single;
        expect(reverted.status, SideBranchStatus.active);
        expect(reverted.summaryEntryId, isNull);
        expect(reverted.mergeGroupId, isNull);
        expect(reverted.landedBy, isNull);

        // ADR 0003 §2.3: immutable landedTrace snapshot on tool-only landed entry.
        final traceDeltaEnv = HubEnvelope.fromJson(
          cases['session_delta_landed_trace_snapshot']!,
        );
        expect(traceDeltaEnv.type, HubMessageType.sessionDelta);
        final traceOps = (traceDeltaEnv.payload['ops']! as List<Object?>)
            .whereType<Map<Object?, Object?>>()
            .map((m) => m.map((k, v) => MapEntry(k.toString(), v)))
            .toList(growable: false);
        final afterTrace = HubSessionMapper.applyDeltaOps(
          afterReset.state,
          traceOps,
        );
        final landedToolOnly = afterTrace.state.entries
            .whereType<AssistantMessageEntry>()
            .firstWhere((e) => e.id == 'land_trace_1');
        expect(landedToolOnly.text, isEmpty);
        expect(landedToolOnly.summaryOfBranchId, 'br-agy-tool-only');
        expect(landedToolOnly.landedTrace, hasLength(2));
        expect(landedToolOnly.landedTrace[0], isA<ThoughtEntry>());
        expect(landedToolOnly.landedTrace[1], isA<ToolCallEntry>());

        // Round-trip serialization preserves landedTrace and empty text.
        final roundTripped = HubSessionMapper.entryFromJson(
          HubSessionMapper.entryToJson(landedToolOnly),
        ) as AssistantMessageEntry;
        expect(roundTripped.text, isEmpty);
        expect(roundTripped.landedTrace, hasLength(2));
        expect(roundTripped.landedTrace[0], isA<ThoughtEntry>());
        expect(
          (roundTripped.landedTrace[1] as ToolCallEntry).toolCallId,
          'call_001',
        );
      },
    );

    test(
      'ADR 0008 host.hook.invoke and host.hook.result golden fixtures round-trip cleanly',
      () {
        final cases = _loadGoldenCases();
        final invokeEnv = HubEnvelope.fromJson(cases['host_hook_invoke']!);
        expect(invokeEnv.type, HubMessageType.hostHookInvoke);
        final invokePayload = HostHookInvokePayload.tryFromJson(
          invokeEnv.payload,
        );
        expect(invokePayload, isNotNull);
        expect(invokePayload!.invocationId, 'hk_golden_001');
        expect(invokePayload.event, ProtocolHookEvent.beforePrompt);
        expect(invokePayload.sessionId, 'sess-golden-1');
        expect(invokePayload.timeoutMs, 2000);
        expect(invokePayload.failurePolicy, HookFailurePolicy.failOpen);

        final resultEnv = HubEnvelope.fromJson(cases['host_hook_result']!);
        expect(resultEnv.type, HubMessageType.hostHookResult);
        final resultPayload = HostHookResultPayload(
          invocationId: resultEnv.payload['invocationId']! as String,
          sessionId: resultEnv.payload['sessionId']! as String,
          action: HookAction.fromWire(resultEnv.payload['action'] as String?),
          prompt: resultEnv.payload['prompt'] as String?,
        );
        final encoded = resultPayload.toJson();
        expect(encoded['invocationId'], 'hk_golden_001');
        expect(encoded['sessionId'], 'sess-golden-1');
        expect(encoded['action'], 'continue');
      },
    );

    test(
      'pinned golden compaction request and compaction/usage delta match contract',
      () {
        final cases = _loadGoldenCases();
        expect(cases.length, greaterThanOrEqualTo(48));

        final compactReq = HubEnvelope.fromJson(
          cases['session_compact_manual']!,
        );
        expect(compactReq.type, HubMessageType.sessionCompact);
        expect(compactReq.payload['sessionId'], 'sess-golden-1');
        expect(compactReq.payload['trigger'], 'manual');
        expect(
          compactReq.payload['instructions'],
          'Keep open TODOs and protocol decisions.',
        );

        final compactDelta = HubEnvelope.fromJson(
          cases['session_delta_compaction_and_usage']!,
        );
        expect(compactDelta.type, HubMessageType.sessionDelta);
        final ops = (compactDelta.payload['ops']! as List<Object?>)
            .whereType<Map<Object?, Object?>>()
            .map((m) => m.map((k, v) => MapEntry(k.toString(), v)))
            .toList(growable: false);
        const initial = SessionSnapshot(
          id: 'sess-golden-1',
          agentProfileId: 'agy',
          workspacePath: '/repo',
          entriesLoaded: true,
        );
        final applied = HubSessionMapper.applyDeltaOps(initial, ops);
        final compaction = applied.state.entries
            .whereType<CompactionEntry>()
            .single;
        expect(compaction.id, 'compact_1');
        expect(compaction.status, CompactionStatus.completed);
        expect(compaction.trigger, CompactionTrigger.manual);
        expect(compaction.tokensBefore, 180000);
        expect(compaction.tokensAfter, 24000);
        expect(applied.state.usage.contextUsed, 24000);
        expect(applied.state.usage.contextSize, 1000000);
        expect(applied.state.usage.compactionInProgress, isFalse);
      },
    );

    test(
      'pinned golden child_completion delta and orchestration.child_completed childTitle match contract',
      () {
        final cases = _loadGoldenCases();

        final notifyEnv = HubEnvelope.fromJson(
          cases['orchestration_child_completed_notify']!,
        );
        expect(notifyEnv.type, HubMessageType.orchestrationChildCompleted);
        expect(notifyEnv.payload['childTitle'], 'Acme Utils CI Audit');
        expect(notifyEnv.payload['status'], 'failed');

        final ccDeltaEnv = HubEnvelope.fromJson(
          cases['session_delta_child_completion']!,
        );
        expect(ccDeltaEnv.type, HubMessageType.sessionDelta);
        final ops = (ccDeltaEnv.payload['ops']! as List<Object?>)
            .whereType<Map<Object?, Object?>>()
            .map((m) => m.map((k, v) => MapEntry(k.toString(), v)))
            .toList(growable: false);

        const initial = SessionSnapshot(
          id: 'sess-golden-1',
          agentProfileId: 'agy',
          workspacePath: '/repo',
          entriesLoaded: true,
        );
        final applied = HubSessionMapper.applyDeltaOps(initial, ops);
        final entries = applied.state.entries
            .whereType<ChildCompletionEntry>()
            .toList(growable: false);
        expect(entries, hasLength(2));

        final completed = entries[0];
        expect(completed.id, 'child_completion_1');
        expect(completed.childSessionId, 'sess-child-99');
        expect(completed.childTitle, 'Integration Audit Worker');
        expect(completed.sourceNodeId, 'node-worker-2');
        expect(completed.status, ChildCompletionStatus.completed);
        expect(
          completed.summary,
          'All 14 integration checks passed with zero regressions.',
        );
        expect(completed.error, isNull);

        final failed = entries[1];
        expect(failed.id, 'child_completion_2');
        expect(failed.childSessionId, 'sess-child-100');
        expect(failed.childTitle, 'Acme Utils CI Audit');
        expect(failed.sourceNodeId, 'node-worker-2');
        expect(failed.status, ChildCompletionStatus.failed);
        expect(failed.summary, isNull);
        expect(
          failed.error,
          'Build failed: missing lockfile entry for acme-utils.',
        );

        // Round-trip via HubSessionMapper.entryToJson -> entryFromJson and HubRemoteTranscriptEntry.
        for (final entry in entries) {
          final wire = HubSessionMapper.entryToJson(entry);
          expect(wire['type'], 'child_completion');
          final rt =
              HubSessionMapper.entryFromJson(wire) as ChildCompletionEntry;
          expect(rt.id, entry.id);
          expect(rt.childSessionId, entry.childSessionId);
          expect(rt.childTitle, entry.childTitle);
          expect(rt.sourceNodeId, entry.sourceNodeId);
          expect(rt.status, entry.status);
          expect(rt.summary, entry.summary);
          expect(rt.error, entry.error);

          final remote = HubRemoteTranscriptEntry.fromJson(wire);
          expect(remote.type, 'child_completion');
          expect(remote.childSessionId, entry.childSessionId);
          expect(remote.childTitle, entry.childTitle);
          expect(remote.sourceNodeId, entry.sourceNodeId);
          expect(remote.status, entry.status.wireValue);
          expect(remote.summary, entry.summary);
          expect(remote.error, entry.error);
        }

        // Replaying the exact same delta ops deduplicates by entry id.
        final replayed = HubSessionMapper.applyDeltaOps(applied.state, ops);
        expect(
          replayed.state.entries.whereType<ChildCompletionEntry>(),
          hasLength(2),
        );
      },
    );
  });
}
