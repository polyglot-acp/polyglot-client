import 'dart:convert';
import 'dart:io';

import 'package:acp/acp.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot/infra/hub_protocol.dart';
import 'package:polyglot/services/relay/relay_host_handler.dart';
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
          // Independent CI checkout without sibling polyglot-acpd repo.
          return;
        }
        expect(
          pinned.readAsStringSync(),
          equals(upstream.readAsStringSync()),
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
        expect(afterQueue.state.queuedPrompts, hasLength(1));
        expect(afterQueue.state.queuedPrompts.first.id, 'q-2');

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
      },
    );
  });
}
