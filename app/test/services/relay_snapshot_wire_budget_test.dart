import 'dart:convert';
import 'dart:io';

import 'package:acp/acp.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot/agents/agent_registry.dart';
import 'package:polyglot/infra/hub_protocol.dart';
import 'package:polyglot/infra/json_store.dart';
import 'package:polyglot/infra/log_buffer.dart';
import 'package:polyglot/infra/process_runner.dart';
import 'package:polyglot/services/app_settings.dart';
import 'package:polyglot/services/relay/relay_host_handler.dart';
import 'package:polyglot/services/workspace_service.dart';
import 'package:polyglot/session/agent_state_event.dart';
import 'package:polyglot/session/hub_session_mapper.dart';
import 'package:polyglot/session/polyglot_db.dart';
import 'package:polyglot/session/session_controller.dart';
import 'package:polyglot/session/transcript_models.dart';

final class _FakeProcessRunner implements ProcessRunner {
  @override
  Future<String?> findExecutable(
    String command, {
    List<String> extraSearchPaths = const <String>[],
  }) async => null;

  @override
  Future<CommandOutput> run(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
    Duration? timeout,
  }) async => const CommandOutput(exitCode: 0, stdout: '', stderr: '');

  @override
  Future<ManagedProcess> start(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
  }) async => throw UnsupportedError('Not used in unit tests');
}

int _envelopeUtf8Bytes(HubEnvelope env) =>
    utf8.encode(jsonEncode(env.toJson())).length;

ToolCallEntry _makeImageToolCall({
  required String id,
  required DateTime timestamp,
  required int imageBytesEach,
}) {
  // Mirrors real-world inline image tool_call duplicating base64 in both
  // content[].content.data and rawOutput.result without matching field-name hacks.
  final blob = 'A' * imageBytesEach;
  return ToolCallEntry(
    id: id,
    timestamp: timestamp,
    toolCallId: id,
    title: 'generate_image',
    kind: 'other',
    status: ToolCallStatus.completed,
    content: <ToolCallContent>[
      ToolCallBlockContent(
        ContentBlock.fromJson(<String, Object?>{
          'type': 'image',
          'data': blob,
          'mimeType': 'image/png',
        }),
      ),
    ],
    rawOutput: <String, Object?>{'result': blob},
  );
}

void main() {
  const hubMaxFrameBytes = 16 * 1024 * 1024;
  // Snapshot budget must remain well below 16 MiB with headroom for the outer envelope.
  const expectedSnapshotCeilingBytes = 12 * 1024 * 1024;

  group('RelayHostHandler UTF-8 snapshot & pagination wire budget', () {
    late Directory tmpDir;
    late PolyglotDatabase db;
    late SettingsService settings;
    late WorkspaceService workspace;
    late AgentRegistry registry;
    late AgentStateEventBus eventBus;
    late SessionManager sessionManager;
    late List<HubEnvelope> sent;
    late RelayHostHandler handler;

    setUp(() async {
      tmpDir = Directory.systemTemp.createTempSync('relay_wire_budget_');
      db = PolyglotDatabase.inMemory();
      settings = SettingsService(
        store: JsonStore(filePath: p.join(tmpDir.path, 'settings.json')),
      );
      await settings.load();
      workspace = WorkspaceService(settingsService: settings);
      final runner = _FakeProcessRunner();
      final logBuffer = LogBuffer();
      registry = AgentRegistry(
        processRunner: runner,
        settingsService: settings,
        database: db,
        logBuffer: logBuffer,
      );
      eventBus = AgentStateEventBus();
      sessionManager = SessionManager(
        processRunner: runner,
        eventBus: eventBus,
        logBuffer: logBuffer,
        agentRegistry: registry,
        database: db,
      );
      sent = <HubEnvelope>[];
      handler = RelayHostHandler(
        settingsService: settings,
        workspaceService: workspace,
        agentRegistry: registry,
        getSessionManager: () => sessionManager,
        appVersion: '0.1.0-test',
        isConnected: () => true,
        isRegisteredAsNode: () => true,
        getLocalNodeId: () => 'node-local',
        getLocalDeviceName: () => 'Test Desktop',
        sendEnvelope: sent.add,
      );
    });

    tearDown(() {
      handler.dispose();
      sessionManager.dispose();
      eventBus.dispose();
      db.close();
      if (tmpDir.existsSync()) {
        tmpDir.deleteSync(recursive: true);
      }
    });

    test(
      'caps multi-image session.snapshot well below 16 MiB by dropping oldest entries while preserving oldestSeq, hasMoreBefore, and totalEntryCount',
      () async {
        final now = DateTime(2026, 12, 30, 0, 32);
        // 3 tool_call entries x ~6 MiB each (~18 MiB total, reproducing production).
        final entries = <TranscriptEntry>[
          UserPromptEntry(id: 'u-0', timestamp: now, text: 'start'),
          _makeImageToolCall(
            id: 'tool-1',
            timestamp: now.add(const Duration(seconds: 1)),
            imageBytesEach: 3 * 1024 * 1024,
          ),
          _makeImageToolCall(
            id: 'tool-2',
            timestamp: now.add(const Duration(seconds: 2)),
            imageBytesEach: 3 * 1024 * 1024,
          ),
          _makeImageToolCall(
            id: 'tool-3',
            timestamp: now.add(const Duration(seconds: 3)),
            imageBytesEach: 3 * 1024 * 1024,
          ),
          AssistantMessageEntry(
            id: 'a-4',
            timestamp: now.add(const Duration(seconds: 4)),
            text: 'done',
            isStreaming: false,
          ),
        ];
        db.saveSession(
          SessionSnapshot(
            id: 'sess-multi-image',
            agentProfileId: 'agy',
            workspacePath: tmpDir.path,
            title: 'Multi Image Session',
            status: SessionStatus.idle,
            entries: entries,
            createdAt: now,
            updatedAt: now.add(const Duration(seconds: 10)),
          ),
        );
        sessionManager.restoreFromDatabase(lazyLoadEntries: true);

        await handler.handleSessionSubscribe(
          HubEnvelope(
            id: 'sub-img',
            type: HubMessageType.sessionSubscribe,
            payload: const <String, Object?>{
              'sessionId': 'sess-multi-image',
              'tailLimit': 50,
            },
          ),
        );

        expect(sent, hasLength(1));
        final snap = sent.single;
        expect(snap.type, HubMessageType.sessionSnapshot);
        final wireBytes = _envelopeUtf8Bytes(snap);
        expect(wireBytes, lessThan(expectedSnapshotCeilingBytes));
        expect(wireBytes, lessThan(hubMaxFrameBytes));

        final snapEntries = (snap.payload['entries'] as List<Object?>)
            .cast<Map<String, Object?>>();
        expect(snapEntries, isNotEmpty);
        expect(snapEntries.last['id'], 'a-4');
        expect(snap.payload['totalEntryCount'], 5);
        expect(snap.payload['hasMoreBefore'], isTrue);
        expect(snap.payload['oldestSeq'], snapEntries.first['index']);
        expect((snap.payload['oldestSeq'] as int), greaterThan(0));
      },
    );

    test(
      'replaces a single oversized entry with an omission placeholder preserving id, type, and sequence so session remains openable',
      () async {
        final now = DateTime(2026, 12, 30, 0, 40);
        // Single entry ~17 MiB (8.5 MiB x 2) exceeds both snapshot budget and Hub 16 MiB limit.
        final entries = <TranscriptEntry>[
          UserPromptEntry(id: 'u-0', timestamp: now, text: 'prompt'),
          _makeImageToolCall(
            id: 'tool-giant',
            timestamp: now.add(const Duration(seconds: 1)),
            imageBytesEach: (8.5 * 1024 * 1024).round(),
          ),
        ];
        db.saveSession(
          SessionSnapshot(
            id: 'sess-single-giant',
            agentProfileId: 'agy',
            workspacePath: tmpDir.path,
            title: 'Single Giant Entry',
            status: SessionStatus.idle,
            entries: entries,
            createdAt: now,
            updatedAt: now.add(const Duration(seconds: 5)),
          ),
        );
        sessionManager.restoreFromDatabase(lazyLoadEntries: true);

        await handler.handleSessionSubscribe(
          HubEnvelope(
            id: 'sub-giant',
            type: HubMessageType.sessionSubscribe,
            payload: const <String, Object?>{
              'sessionId': 'sess-single-giant',
              'tailLimit': 50,
            },
          ),
        );

        expect(sent, hasLength(1));
        final snap = sent.single;
        expect(snap.type, HubMessageType.sessionSnapshot);
        expect(_envelopeUtf8Bytes(snap), lessThan(expectedSnapshotCeilingBytes));

        final snapEntries = (snap.payload['entries'] as List<Object?>)
            .cast<Map<String, Object?>>();
        expect(snapEntries, isNotEmpty);
        final giant = snapEntries.last;
        expect(giant['id'], 'tool-giant');
        expect(giant['type'], 'tool_call');
        expect(giant['index'], 1);
        expect(giant['omitted'], isTrue);

        // Must decode cleanly on remote clients without throwing.
        final remoteDecoded = HubRemoteTranscriptEntry.fromJson(giant);
        expect(remoteDecoded.id, 'tool-giant');
        expect(remoteDecoded.type, 'tool_call');
        final mapped = HubSessionMapper.entryFromJson(giant);
        expect(mapped.id, 'tool-giant');
      },
    );

    test(
      'backward pagination applies the same UTF-8 budget and always advances past single oversized entries until history completes',
      () async {
        final now = DateTime(2026, 12, 30, 0, 45);
        final entries = <TranscriptEntry>[
          UserPromptEntry(id: 'u-0', timestamp: now, text: 'oldest'),
          // Single ~10 MiB entry at seq=1 that exceeds budget on its own.
          _makeImageToolCall(
            id: 'tool-giant-1',
            timestamp: now.add(const Duration(seconds: 1)),
            imageBytesEach: 5 * 1024 * 1024,
          ),
          // Two ~5 MiB entries at seq=2 and seq=3.
          _makeImageToolCall(
            id: 'tool-med-2',
            timestamp: now.add(const Duration(seconds: 2)),
            imageBytesEach: (2.5 * 1024 * 1024).round(),
          ),
          _makeImageToolCall(
            id: 'tool-med-3',
            timestamp: now.add(const Duration(seconds: 3)),
            imageBytesEach: (2.5 * 1024 * 1024).round(),
          ),
          AssistantMessageEntry(
            id: 'a-4',
            timestamp: now.add(const Duration(seconds: 4)),
            text: 'newest',
            isStreaming: false,
          ),
        ];
        db.saveSession(
          SessionSnapshot(
            id: 'sess-page-walk',
            agentProfileId: 'agy',
            workspacePath: tmpDir.path,
            title: 'Pagination Walk',
            status: SessionStatus.idle,
            entries: entries,
            createdAt: now,
            updatedAt: now.add(const Duration(seconds: 10)),
          ),
        );
        sessionManager.restoreFromDatabase(lazyLoadEntries: true);

        // Step 1: initial subscribe
        await handler.handleSessionSubscribe(
          HubEnvelope(
            id: 'sub-walk',
            type: HubMessageType.sessionSubscribe,
            payload: const <String, Object?>{
              'sessionId': 'sess-page-walk',
              'tailLimit': 50,
            },
          ),
        );
        expect(sent, hasLength(1));
        final firstSnap = sent.single;
        expect(
          _envelopeUtf8Bytes(firstSnap),
          lessThan(expectedSnapshotCeilingBytes),
        );

        final collectedIds = <String>[];
        final collectedSeqs = <int>[];
        void recordEntries(List<Object?> raw) {
          final list = raw.cast<Map<String, Object?>>();
          collectedIds.insertAll(
            0,
            list.map((e) => e['id'] as String),
          );
          collectedSeqs.insertAll(
            0,
            list.map((e) => e['index'] as int),
          );
        }

        recordEntries(firstSnap.payload['entries'] as List<Object?>);
        var hasMore = firstSnap.payload['hasMoreBefore'] == true;
        var cursor = firstSnap.payload['oldestSeq'] as int;
        var pages = 0;

        while (hasMore) {
          pages++;
          expect(pages, lessThanOrEqualTo(10), reason: 'pagination must not loop');
          sent.clear();
          await handler.handleSessionEntriesPage(
            HubEnvelope(
              id: 'page-$pages',
              type: HubMessageType.sessionEntriesPage,
              payload: <String, Object?>{
                'sessionId': 'sess-page-walk',
                'beforeSeq': cursor,
                'limit': 50,
              },
            ),
          );
          expect(sent, hasLength(1));
          final pageAck = sent.single;
          expect(pageAck.type, HubMessageType.ack);
          expect(
            _envelopeUtf8Bytes(pageAck),
            lessThan(expectedSnapshotCeilingBytes),
          );
          final nextEntries = pageAck.payload['entries'] as List<Object?>;
          expect(nextEntries, isNotEmpty);
          final nextOldest = pageAck.payload['oldestSeq'] as int;
          expect(
            nextOldest,
            lessThan(cursor),
            reason: 'each page must strictly advance past oversized entries',
          );
          recordEntries(nextEntries);
          cursor = nextOldest;
          hasMore = pageAck.payload['hasMoreBefore'] == true;
        }

        expect(
          collectedIds,
          equals(['u-0', 'tool-giant-1', 'tool-med-2', 'tool-med-3', 'a-4']),
        );
        expect(collectedSeqs, equals([0, 1, 2, 3, 4]));
      },
    );

    test(
      'counts multi-byte Chinese text by UTF-8 byte length rather than UTF-16 code units',
      () async {
        final now = DateTime(2026, 12, 30, 0, 50);
        // Each Chinese character is 1 UTF-16 code unit but 3 UTF-8 bytes.
        // 3 entries x 1,300,000 Chinese chars = 3.9M UTF-16 chars, but ~11.7 MiB in UTF-8!
        final cjkBlock = '汉' * 1300000;
        final entries = <TranscriptEntry>[
          AssistantMessageEntry(
            id: 'cjk-0',
            timestamp: now,
            text: cjkBlock,
            isStreaming: false,
          ),
          AssistantMessageEntry(
            id: 'cjk-1',
            timestamp: now.add(const Duration(seconds: 1)),
            text: cjkBlock,
            isStreaming: false,
          ),
          AssistantMessageEntry(
            id: 'cjk-2',
            timestamp: now.add(const Duration(seconds: 2)),
            text: cjkBlock,
            isStreaming: false,
          ),
        ];
        db.saveSession(
          SessionSnapshot(
            id: 'sess-cjk-utf8',
            agentProfileId: 'agy',
            workspacePath: tmpDir.path,
            title: 'Chinese UTF-8 Budget',
            status: SessionStatus.idle,
            entries: entries,
            createdAt: now,
            updatedAt: now.add(const Duration(seconds: 5)),
          ),
        );
        sessionManager.restoreFromDatabase(lazyLoadEntries: true);

        await handler.handleSessionSubscribe(
          HubEnvelope(
            id: 'sub-cjk',
            type: HubMessageType.sessionSubscribe,
            payload: const <String, Object?>{
              'sessionId': 'sess-cjk-utf8',
              'tailLimit': 50,
            },
          ),
        );

        expect(sent, hasLength(1));
        final snap = sent.single;
        final utf8Bytes = _envelopeUtf8Bytes(snap);
        expect(utf8Bytes, lessThan(9 * 1024 * 1024));
        expect(snap.payload['hasMoreBefore'], isTrue);
        expect(snap.payload['totalEntryCount'], 3);
        final snapEntries = (snap.payload['entries'] as List<Object?>)
            .cast<Map<String, Object?>>();
        expect(snapEntries.length, lessThan(3));
        expect(snapEntries.last['id'], 'cjk-2');
      },
    );

    test(
      'triggerSessionResync emits a budgeted uncorrelated session.snapshot and warm in-memory pagination advances cleanly',
      () async {
        final now = DateTime(2026, 12, 30, 0, 55);
        final entries = <TranscriptEntry>[
          UserPromptEntry(id: 'w-0', timestamp: now, text: 'first'),
          _makeImageToolCall(
            id: 'w-giant-1',
            timestamp: now.add(const Duration(seconds: 1)),
            imageBytesEach: (8.5 * 1024 * 1024).round(),
          ),
          AssistantMessageEntry(
            id: 'w-2',
            timestamp: now.add(const Duration(seconds: 2)),
            text: 'latest',
            isStreaming: false,
          ),
        ];
        db.saveSession(
          SessionSnapshot(
            id: 'sess-warm-resync',
            agentProfileId: 'agy',
            workspacePath: tmpDir.path,
            title: 'Warm Resync Session',
            status: SessionStatus.idle,
            entries: entries,
            createdAt: now,
            updatedAt: now.add(const Duration(seconds: 5)),
          ),
        );
        // Load entries into RAM (warm path).
        sessionManager.restoreFromDatabase(lazyLoadEntries: false);

        handler.triggerSessionResync('sess-warm-resync');
        expect(sent, hasLength(1));
        final resyncSnap = sent.single;
        expect(resyncSnap.type, HubMessageType.sessionSnapshot);
        expect(resyncSnap.correlationId, isNull);
        expect(
          _envelopeUtf8Bytes(resyncSnap),
          lessThan(expectedSnapshotCeilingBytes),
        );
        expect(resyncSnap.payload['hasMoreBefore'], isTrue);
        expect(resyncSnap.payload['oldestSeq'], 2);

        // Page backward on warm in-memory entries past the 17 MiB entry at seq=1.
        sent.clear();
        await handler.handleSessionEntriesPage(
          HubEnvelope(
            id: 'warm-page-1',
            type: HubMessageType.sessionEntriesPage,
            payload: const <String, Object?>{
              'sessionId': 'sess-warm-resync',
              'beforeSeq': 2,
              'limit': 50,
            },
          ),
        );
        expect(sent, hasLength(1));
        final pageAck = sent.single;
        expect(pageAck.type, HubMessageType.ack);
        expect(
          _envelopeUtf8Bytes(pageAck),
          lessThan(expectedSnapshotCeilingBytes),
        );
        expect(pageAck.payload['hasMoreBefore'], isFalse);
        expect(pageAck.payload['oldestSeq'], 0);
        final pageEntries = (pageAck.payload['entries'] as List<Object?>)
            .cast<Map<String, Object?>>();
        expect(pageEntries.map((e) => e['id']).toList(), equals(['w-0', 'w-giant-1']));
        expect(pageEntries[1]['omitted'], isTrue);
      },
    );
  });
}
