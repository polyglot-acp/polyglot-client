import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot/agents/agent_registry.dart';
import 'package:polyglot/infra/hub_protocol.dart';
import 'package:polyglot/infra/json_store.dart';
import 'package:polyglot/infra/log_buffer.dart';
import 'package:polyglot/infra/polyglot_db.dart';
import 'package:polyglot/infra/process_runner.dart';
import 'package:polyglot/services/app_settings.dart';
import 'package:polyglot/services/relay/relay_host_handler.dart';
import 'package:polyglot/services/workspace_service.dart';
import 'package:polyglot/session/agent_state_event.dart';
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

void main() {
  group('RelayHostHandler C2C pagination & cold subscribe fast-path', () {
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
      tmpDir = Directory.systemTemp.createTempSync('relay_host_page_');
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
      'serves cold-restored idle session tail snapshot directly from SQLite and pages older entries via session.entries.page',
      () async {
        final now = DateTime(2026, 12, 14, 2, 45);
        final hugeOutput =
            'X' * (RelayHostHandler.maxSnapshotEntryFieldChars + 500);
        final entries = <TranscriptEntry>[
          for (var i = 0; i < 6; i++)
            UserPromptEntry(
              id: 'u-$i',
              timestamp: now.add(Duration(seconds: i)),
              text: 'Cold message #$i',
            ),
          LocalShellEntry(
            id: 'sh-6',
            timestamp: now.add(const Duration(seconds: 6)),
            command: 'cat huge.log',
            workingDirectory: tmpDir.path,
            stdout: hugeOutput,
            exitCode: 0,
          ),
        ];
        db.saveSession(
          SessionSnapshot(
            id: 'sess-cold-1',
            agentProfileId: 'agy',
            workspacePath: tmpDir.path,
            title: 'Cold Large Session',
            status: SessionStatus.idle,
            entries: entries,
            createdAt: now,
            updatedAt: now.add(const Duration(seconds: 10)),
          ),
        );
        // Restore only headers (cold state: entriesLoaded == false).
        sessionManager.restoreFromDatabase(lazyLoadEntries: true);
        final ctrl = sessionManager.sessionById('sess-cold-1')!;
        expect(ctrl.state.entriesLoaded, isFalse);
        expect(ctrl.state.isColdRestored, isTrue);

        // 1. Subscribe with tailLimit=3 -> instant SQLite snapshot, entries stay cold in RAM!
        await handler.handleSessionSubscribe(
          HubEnvelope(
            id: 'sub-1',
            type: HubMessageType.sessionSubscribe,
            payload: const <String, Object?>{
              'sessionId': 'sess-cold-1',
              'tailLimit': 3,
            },
          ),
        );

        expect(ctrl.state.entriesLoaded, isFalse);
        expect(sent, hasLength(1));
        final snapEnv = sent.single;
        expect(snapEnv.type, HubMessageType.sessionSnapshot);
        expect(snapEnv.correlationId, 'sub-1');
        expect(snapEnv.payload['totalEntryCount'], 7);
        expect(snapEnv.payload['hasMoreBefore'], isTrue);
        expect(snapEnv.payload['oldestSeq'], 4);

        final snapEntries = (snapEnv.payload['entries'] as List<Object?>)
            .cast<Map<String, Object?>>();
        expect(snapEntries, hasLength(3));
        expect(snapEntries[0]['text'], 'Cold message #4');
        expect(snapEntries[1]['text'], 'Cold message #5');
        expect(
          (snapEntries[2]['stdout'] as String).length,
          lessThan(hugeOutput.length),
        );
        expect(snapEntries[2]['truncated'], isTrue);

        // 2. Fetch older page via session.entries.page(beforeSeq=4, limit=3).
        sent.clear();
        await handler.handleSessionEntriesPage(
          HubEnvelope(
            id: 'page-1',
            type: HubMessageType.sessionEntriesPage,
            payload: const <String, Object?>{
              'sessionId': 'sess-cold-1',
              'beforeSeq': 4,
              'limit': 3,
            },
          ),
        );

        expect(ctrl.state.entriesLoaded, isFalse);
        expect(sent, hasLength(1));
        final ack = sent.single;
        expect(ack.type, HubMessageType.ack);
        expect(ack.correlationId, 'page-1');
        expect(ack.payload['ok'], isTrue);
        expect(ack.payload['totalEntryCount'], 7);
        expect(ack.payload['hasMoreBefore'], isTrue);
        expect(ack.payload['oldestSeq'], 1);
        final olderEntries = (ack.payload['entries'] as List<Object?>)
            .cast<Map<String, Object?>>();
        expect(
          olderEntries.map((e) => e['text']).toList(),
          equals(['Cold message #1', 'Cold message #2', 'Cold message #3']),
        );
      },
    );

    test(
      'returns structured error instead of silent hang when subscribing to missing session',
      () async {
        await handler.handleSessionSubscribe(
          HubEnvelope(
            id: 'sub-missing',
            type: HubMessageType.sessionSubscribe,
            payload: const <String, Object?>{'sessionId': 'does-not-exist'},
          ),
        );

        expect(sent, hasLength(1));
        expect(sent.single.type, HubMessageType.error);
        expect(sent.single.correlationId, 'sub-missing');
        expect(sent.single.payload['code'], 'session_not_found');
      },
    );

    test(
      'caps node.inventory sessions and serves full history via node.sessions.list pagination',
      () async {
        final base = DateTime(2026, 12, 14, 1, 0);
        for (var i = 0; i < 62; i++) {
          db.saveSession(
            SessionSnapshot(
              id: 'sess-$i',
              agentProfileId: 'agy',
              workspacePath: tmpDir.path,
              title: 'Historical Session #$i',
              status: SessionStatus.idle,
              entries: const [],
              createdAt: base.add(Duration(minutes: i)),
              updatedAt: base.add(Duration(minutes: i)),
            ),
          );
        }
        sessionManager.restoreFromDatabase(lazyLoadEntries: true);

        handler.sendNodeInventory();
        expect(sent, hasLength(1));
        final inv = sent.single;
        expect(inv.type, HubMessageType.nodeInventory);
        expect(
          (inv.payload['sessions'] as List<Object?>).length,
          RelayHostHandler.defaultInventorySessionLimit,
        );
        expect(inv.payload['totalSessionCount'], 62);
        expect(inv.payload['hasMoreSessions'], isTrue);

        // Fetch remainder via node.sessions.list(offset=50, limit=20).
        sent.clear();
        await handler.handleNodeSessionsList(
          HubEnvelope(
            id: 'list-2',
            type: HubMessageType.nodeSessionsList,
            payload: const <String, Object?>{'offset': 50, 'limit': 20},
          ),
        );
        expect(sent, hasLength(1));
        final ack = sent.single;
        expect(ack.type, HubMessageType.ack);
        expect(ack.correlationId, 'list-2');
        expect(ack.payload['totalCount'], 62);
        expect((ack.payload['sessions'] as List<Object?>).length, 12);
        expect(ack.payload['hasMore'], isFalse);
        expect(ack.payload['nextOffset'], 62);
      },
    );
  });
}
