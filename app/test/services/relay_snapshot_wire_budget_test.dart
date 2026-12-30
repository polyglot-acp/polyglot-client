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
  // content[].content.data and rawOutput.result.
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
  group('RelayHostHandler ADR 0007 256 KiB UTF-8 wire budget', () {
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
      'projects multi-image tool_call session into a single <= 256 KiB catalog snapshot without inline base64',
      () async {
        final now = DateTime(2026, 12, 30, 0, 32);
        // 3 tool_call entries x ~6 MiB each (~18 MiB raw).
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
        expect(_envelopeUtf8Bytes(snap), lessThanOrEqualTo(kMaxWirePageBytes));

        final parsed = CatalogSessionSnapshot.fromJson(snap.payload);
        expect(parsed.totalEntryCount, 5);
        expect(parsed.hasMoreBefore, isFalse);
        expect(parsed.entries.map((e) => e.id).toList(), <String>[
          'u-0',
          'tool-1',
          'tool-2',
          'tool-3',
          'a-4',
        ]);
        for (final entry in parsed.entries.whereType<ToolCallCatalogEntry>()) {
          expect(entry.details, isNotEmpty);
          expect(entry.detailTag, isNotEmpty);
        }
      },
    );

    test(
      'projects a single 17 MiB tool_call into a strict <= 256 KiB catalog entry and serves paginated detail on demand',
      () async {
        final now = DateTime(2026, 12, 30, 0, 40);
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
        expect(_envelopeUtf8Bytes(snap), lessThanOrEqualTo(kMaxWirePageBytes));

        final parsed = CatalogSessionSnapshot.fromJson(snap.payload);
        expect(parsed.entries, hasLength(2));
        final giant = parsed.entries.last as ToolCallCatalogEntry;
        expect(giant.id, 'tool-giant');
        expect(giant.seq, 1);
        expect(giant.details.any((d) => d.kind == DetailKind.image), isTrue);
        expect(giant.details.any((d) => d.kind == DetailKind.toolOutput), isTrue);

        // On-demand detail fetch stays strictly <= 256 KiB per page.
        sent.clear();
        await handler.handleSessionEntryDetailGet(
          HubEnvelope(
            id: 'det-giant',
            type: HubMessageType.sessionEntryDetailGet,
            payload: const <String, Object?>{
              'nodeId': 'node-local',
              'sessionId': 'sess-single-giant',
              'target': <String, Object?>{
                'kind': 'entry',
                'entryId': 'tool-giant',
                'traceEntryId': null,
              },
              'cursor': null,
            },
          ),
        );
        expect(sent, hasLength(1));
        expect(sent.single.type, HubMessageType.sessionEntryDetailResult);
        expect(
          _envelopeUtf8Bytes(sent.single),
          lessThanOrEqualTo(kMaxWirePageBytes),
        );
      },
    );

    test(
      'backward pagination splits multi-byte Chinese prose strictly under 256 KiB UTF-8 and reassembles losslessly',
      () async {
        final now = DateTime(2026, 12, 30, 0, 50);
        // Each Chinese character is 3 UTF-8 bytes: 120,000 chars ~= 360 KiB (> 256 KiB).
        final cjkBlock = '汉' * 120000;
        final entries = <TranscriptEntry>[
          UserPromptEntry(id: 'u-0', timestamp: now, text: 'start'),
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
        final snapEnv = sent.single;
        expect(
          _envelopeUtf8Bytes(snapEnv),
          lessThanOrEqualTo(kMaxWirePageBytes),
        );
        final snap = CatalogSessionSnapshot.fromJson(snapEnv.payload);
        expect(snap.hasMoreBefore, isTrue);
        expect(snap.totalEntryCount, 3);
        expect(snap.nextBeforeCursor, isNotNull);

        final reassemblers = <String, TextSliceReassembler>{};
        void ingest(List<CatalogEntry> list) {
          for (final e in list) {
            if (e is AssistantMessageCatalogEntry) {
              reassemblers
                  .putIfAbsent(e.id, TextSliceReassembler.new)
                  .addSlice(e.text, e.textSlice);
            } else if (e is UserPromptCatalogEntry) {
              reassemblers
                  .putIfAbsent(e.id, TextSliceReassembler.new)
                  .addSlice(e.text, e.textSlice);
            }
          }
        }

        ingest(snap.entries);
        var hasMore = snap.hasMoreBefore;
        var cursor = snap.nextBeforeCursor;
        var pages = 0;

        while (hasMore) {
          pages++;
          expect(pages, lessThanOrEqualTo(20), reason: 'pagination must finish');
          expect(cursor, isNotNull);
          sent.clear();
          await handler.handleSessionEntriesPage(
            HubEnvelope(
              id: 'page-cjk-$pages',
              type: HubMessageType.sessionEntriesPage,
              payload: <String, Object?>{
                'nodeId': 'node-local',
                'sessionId': 'sess-cjk-utf8',
                'beforeCursor': cursor!.toJson(),
                'maxEntries': 50,
              },
            ),
          );
          expect(sent, hasLength(1));
          final pageEnv = sent.single;
          expect(pageEnv.type, HubMessageType.sessionEntriesPageResult);
          expect(
            _envelopeUtf8Bytes(pageEnv),
            lessThanOrEqualTo(kMaxWirePageBytes),
          );
          final pageRes = SessionEntriesPageResult.fromJson(pageEnv.payload);
          ingest(pageRes.entries);
          hasMore = pageRes.hasMoreBefore;
          cursor = pageRes.nextBeforeCursor;
        }

        expect(reassemblers['u-0']?.buildText(), 'start');
        expect(reassemblers['cjk-1']?.isComplete, isTrue);
        expect(reassemblers['cjk-1']?.buildText(), cjkBlock);
        expect(reassemblers['cjk-2']?.isComplete, isTrue);
        expect(reassemblers['cjk-2']?.buildText(), cjkBlock);
      },
    );

    test(
      'triggerSessionResync emits a <= 256 KiB uncorrelated catalog snapshot and warm in-memory pagination advances cleanly',
      () async {
        final now = DateTime(2026, 12, 30, 0, 55);
        final hugeProse = 'X' * 300000;
        final entries = <TranscriptEntry>[
          UserPromptEntry(id: 'w-0', timestamp: now, text: 'first'),
          AssistantMessageEntry(
            id: 'w-giant-1',
            timestamp: now.add(const Duration(seconds: 1)),
            text: hugeProse,
            isStreaming: false,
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
        final resyncSnapEnv = sent.single;
        expect(resyncSnapEnv.type, HubMessageType.sessionSnapshot);
        expect(resyncSnapEnv.correlationId, isNull);
        expect(
          _envelopeUtf8Bytes(resyncSnapEnv),
          lessThanOrEqualTo(kMaxWirePageBytes),
        );
        final resyncSnap = CatalogSessionSnapshot.fromJson(
          resyncSnapEnv.payload,
        );
        expect(resyncSnap.hasMoreBefore, isTrue);
        expect(resyncSnap.nextBeforeCursor, isNotNull);

        // Page backward on warm in-memory entries until history completes.
        var cursor = resyncSnap.nextBeforeCursor;
        var hasMore = resyncSnap.hasMoreBefore;
        final seenIds = <String>{
          for (final e in resyncSnap.entries) e.id,
        };
        var pages = 0;
        while (hasMore) {
          pages++;
          expect(pages, lessThanOrEqualTo(10));
          sent.clear();
          await handler.handleSessionEntriesPage(
            HubEnvelope(
              id: 'warm-page-$pages',
              type: HubMessageType.sessionEntriesPage,
              payload: <String, Object?>{
                'nodeId': 'node-local',
                'sessionId': 'sess-warm-resync',
                'beforeCursor': cursor!.toJson(),
                'maxEntries': 50,
              },
            ),
          );
          expect(sent, hasLength(1));
          final pageEnv = sent.single;
          expect(pageEnv.type, HubMessageType.sessionEntriesPageResult);
          expect(
            _envelopeUtf8Bytes(pageEnv),
            lessThanOrEqualTo(kMaxWirePageBytes),
          );
          final pageRes = SessionEntriesPageResult.fromJson(pageEnv.payload);
          for (final e in pageRes.entries) {
            seenIds.add(e.id);
          }
          cursor = pageRes.nextBeforeCursor;
          hasMore = pageRes.hasMoreBefore;
        }
        expect(seenIds, containsAll(<String>['w-0', 'w-giant-1', 'w-2']));
      },
    );
  });
}
