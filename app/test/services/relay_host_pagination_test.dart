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
        final hugeOutput = 'X' * 65536;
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
        final oldestCursor =
            snapEnv.payload['nextBeforeCursor'] as Map<String, Object?>?;
        expect(oldestCursor, isNotNull);
        expect(oldestCursor!['entrySeq'], 4);
        expect(
          utf8.encode(jsonEncode(snapEnv.toJson())).length,
          lessThanOrEqualTo(kMaxWirePageBytes),
        );

        final snapEntries = (snapEnv.payload['entries'] as List<Object?>)
            .cast<Map<String, Object?>>();
        expect(snapEntries, hasLength(3));
        expect(snapEntries[0]['text'], 'Cold message #4');
        expect(snapEntries[1]['text'], 'Cold message #5');
        // Catalog format omits shell stdout body and advertises detail parts.
        expect(snapEntries[2].containsKey('stdout'), isFalse);
        expect(snapEntries[2]['detailTag'], isA<String>());
        expect(snapEntries[2]['details'], isA<List<Object?>>());
        expect(snapEntries[2]['details'] as List<Object?>, isNotEmpty);

        // 2. Fetch older page via session.entries.page(beforeCursor, maxEntries=3).
        sent.clear();
        await handler.handleSessionEntriesPage(
          HubEnvelope(
            id: 'page-1',
            type: HubMessageType.sessionEntriesPage,
            payload: <String, Object?>{
              'nodeId': 'node-host',
              'sessionId': 'sess-cold-1',
              'beforeCursor': oldestCursor,
              'maxEntries': 3,
            },
          ),
        );

        expect(ctrl.state.entriesLoaded, isFalse);
        expect(sent, hasLength(1));
        final pageRes = sent.single;
        expect(pageRes.type, HubMessageType.sessionEntriesPageResult);
        expect(pageRes.correlationId, 'page-1');
        expect(pageRes.payload['totalEntryCount'], 7);
        expect(pageRes.payload['hasMoreBefore'], isTrue);
        final nextCursor =
            pageRes.payload['nextBeforeCursor'] as Map<String, Object?>?;
        expect(nextCursor, isNotNull);
        expect(nextCursor!['entrySeq'], 1);
        final olderEntries = (pageRes.payload['entries'] as List<Object?>)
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

    test(
      'advertises agent capabilities on register, omits unchanged agents on routine inventory, and re-emits when dirty',
      () async {
        const modelOpt = ConfigOption(
          id: 'model',
          name: 'Model',
          category: 'model',
          type: 'select',
          currentValue: 'gemini-3-pro',
          options: [
            ConfigOptionChoice(value: 'gemini-3-pro', name: 'Gemini 3 Pro'),
            ConfigOptionChoice(
              value: 'gemini-3-flash',
              name: 'Gemini 3 Flash',
            ),
          ],
        );
        const thoughtOpt = ConfigOption(
          id: 'thought_level',
          name: 'Thinking',
          category: 'thought_level',
          type: 'select',
          currentValue: 'high',
          options: [
            ConfigOptionChoice(value: 'low', name: 'Low'),
            ConfigOptionChoice(value: 'high', name: 'High'),
          ],
        );
        const modeOpt = ConfigOption(
          id: 'mode',
          name: 'Mode',
          category: 'mode',
          type: 'select',
          currentValue: 'default',
          options: [
            ConfigOptionChoice(value: 'default', name: 'Default'),
            ConfigOptionChoice(value: 'auto', name: 'Auto'),
          ],
        );

        registry.recordLiveCapabilities(
          agentId: 'agy',
          configOptions: const [modelOpt, thoughtOpt, modeOpt],
          thoughtLevelByModel: const {
            'gemini-3-pro': thoughtOpt,
            'gemini-3-flash': null,
          },
          commands: const [
            AvailableCommand(name: 'review', description: 'Code review'),
          ],
        );

        sent.clear();
        handler.sendNodeRegister();
        expect(sent, hasLength(1));
        final regPayload = sent.single.payload;
        final agents = (regPayload['agents'] as List<Object?>)
            .cast<Map<String, Object?>>();
        final agy = agents.firstWhere((a) => a['id'] == 'agy');
        final parsed = HubRemoteAgent.fromJson(agy);
        expect(parsed.configOptions.map((c) => c.id), contains('model'));
        expect(parsed.modelConfigOptions.containsKey('gemini-3-pro'), isTrue);
        expect(parsed.modelConfigOptions['gemini-3-pro'], hasLength(1));
        expect(
          parsed.modelConfigOptions.containsKey('gemini-3-flash'),
          isTrue,
        );
        expect(parsed.modelConfigOptions['gemini-3-flash'], isEmpty);
        expect(parsed.availableCommands.map((c) => c.name), contains('review'));

        // Attach host listeners; initial routine inventory should omit agents.
        handler.attachSessionManager();
        sent.clear();
        handler.sendNodeInventory();
        expect(sent, hasLength(1));
        expect(sent.single.payload.containsKey('agents'), isFalse);

        // Mutating AgentRegistry flips _agentsDirty and emits agents once.
        sent.clear();
        registry.recordLiveCapabilities(
          agentId: 'agy',
          configOptions: const [modelOpt, thoughtOpt, modeOpt],
          commands: const [
            AvailableCommand(name: 'review', description: 'Code review'),
            AvailableCommand(name: 'plan', description: 'Create a plan'),
          ],
        );
        await Future<void>.delayed(const Duration(milliseconds: 220));
        expect(sent, isNotEmpty);
        expect(sent.last.type, HubMessageType.nodeInventory);
        expect(sent.last.payload.containsKey('agents'), isTrue);

        // Subsequent routine inventory omits agents again (O(1) dirty reset).
        sent.clear();
        handler.sendNodeInventory();
        expect(sent, hasLength(1));
        expect(sent.single.payload.containsKey('agents'), isFalse);
      },
    );

    test(
      'applies modelId, thoughtLevel, and modeId on session.create and triggers inventory on discrete metadata changes',
      () async {
        const modelOpt = ConfigOption(
          id: 'model',
          name: 'Model',
          category: 'model',
          type: 'select',
          currentValue: 'gemini-3-pro',
          options: [
            ConfigOptionChoice(value: 'gemini-3-pro', name: 'Gemini 3 Pro'),
            ConfigOptionChoice(value: 'claude-4-sonnet', name: 'Claude 4'),
          ],
        );
        const thoughtOpt = ConfigOption(
          id: 'thought_level',
          name: 'Thinking',
          category: 'thought_level',
          type: 'select',
          currentValue: 'medium',
          options: [
            ConfigOptionChoice(value: 'low', name: 'Low'),
            ConfigOptionChoice(value: 'medium', name: 'Medium'),
            ConfigOptionChoice(value: 'high', name: 'High'),
          ],
        );
        const modeOpt = ConfigOption(
          id: 'mode',
          name: 'Mode',
          category: 'mode',
          type: 'select',
          currentValue: 'default',
          options: [
            ConfigOptionChoice(value: 'default', name: 'Default'),
            ConfigOptionChoice(value: 'auto', name: 'Auto'),
          ],
        );

        registry.recordLiveCapabilities(
          agentId: 'agy',
          configOptions: const [modelOpt, thoughtOpt, modeOpt],
        );

        await handler.handleSessionCreate(
          HubEnvelope(
            id: 'create-1',
            type: HubMessageType.sessionCreate,
            payload: <String, Object?>{
              'agentId': 'agy',
              'workspacePath': tmpDir.path,
              'modelId': 'claude-4-sonnet',
              'thoughtLevel': 'high',
              'modeId': SessionSnapshot.bypassPermissionsModeId,
            },
          ),
        );

        expect(sent, isNotEmpty);
        final ack = sent.firstWhere((e) => e.type == HubMessageType.ack);
        final sessionId =
            (ack.payload['session']! as Map<Object?, Object?>)['id']! as String;
        final created = sessionManager.sessionById(sessionId)!;
        expect(created.state.currentModelId, 'claude-4-sonnet');
        expect(created.state.thoughtLevelConfigOption?.currentValue, 'high');
        expect(
          created.state.currentModeId,
          SessionSnapshot.bypassPermissionsModeId,
        );
        expect(created.state.bypassPermissions, isTrue);

        // Discrete metadata updates (pin / rename) push debounced inventory.
        handler.attachSessionManager();
        sent.clear();
        created.setPinned(true);
        await Future<void>.delayed(const Duration(milliseconds: 220));
        expect(
          sent.any((e) => e.type == HubMessageType.nodeInventory),
          isTrue,
        );
      },
    );

    test(
      'handlePromptSend accepts empty prompt text when image attachments are present',
      () async {
        sent.clear();
        // Without a backing Rust engine in this unit harness, passing the empty-prompt
        // guard reaches the session/engine validation and emits an error envelope
        // instead of silently returning early.
        await handler.handlePromptSend(
          HubEnvelope(
            id: 'prompt-img-only',
            type: HubMessageType.promptSend,
            payload: <String, Object?>{
              'sessionId': 'sess-nonexistent',
              'prompt': '',
              'attachments': <Map<String, Object?>>[
                <String, Object?>{
                  'id': 'att_img_1',
                  'kind': 'image',
                  'displayName': 'image.png',
                  'mimeType': 'image/png',
                  'bytesBase64': 'iVBORw0KGgo=',
                },
              ],
            },
          ),
        );
        expect(sent, hasLength(1));
        expect(sent.single.type, HubMessageType.error);
        expect(sent.single.payload['code'], 'session_not_found');

        // Truly empty prompt without attachments or workflowModeName is still ignored.
        sent.clear();
        await handler.handlePromptSend(
          HubEnvelope(
            id: 'prompt-empty',
            type: HubMessageType.promptSend,
            payload: <String, Object?>{
              'sessionId': 'sess-nonexistent',
              'prompt': '   ',
            },
          ),
        );
        expect(sent, isEmpty);
      },
    );

    test(
      'persistRemoteImageAttachments writes inline base64 images to local cache and fills path',
      () async {
        // Minimal 1x1 transparent PNG payload.
        const tinyPngBase64 =
            'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==';
        final env = HubEnvelope(
          id: 'prompt-img-persist',
          type: HubMessageType.promptSend,
          payload: <String, Object?>{
            'sessionId': 'sess-1',
            'prompt': 'see screenshot',
            'attachments': <Map<String, Object?>>[
              <String, Object?>{
                'id': 'att_img_1',
                'kind': 'image',
                'displayName': 'image.png',
                'mimeType': 'image/png',
                'bytesBase64': tinyPngBase64,
              },
              <String, Object?>{
                'id': 'att_file_1',
                'kind': 'file',
                'displayName': 'main.dart',
                'path': '/tmp/main.dart',
              },
            ],
          },
        );

        final updated = await RelayHostHandler.persistRemoteImageAttachments(
          env,
          cacheDirectory: tmpDir,
        );
        final updatedAtts = updated.payload['attachments']! as List<Object?>;
        expect(updatedAtts, hasLength(2));

        final imgAtt = updatedAtts[0]! as Map<String, Object?>;
        final savedPath = imgAtt['path'] as String?;
        expect(savedPath, isNotNull);
        expect(savedPath!, startsWith(tmpDir.path));
        expect(savedPath, endsWith('.png'));
        expect(File(savedPath).existsSync(), isTrue);
        expect(imgAtt['bytesBase64'], tinyPngBase64);

        final fileAtt = updatedAtts[1]! as Map<String, Object?>;
        expect(fileAtt['path'], '/tmp/main.dart');
      },
    );

    test(
      'omits ToolCall rawInput/rawOutput on cold catalog snapshots while preserving portal metadata and serving detail on demand',
      () async {
        final now = DateTime(2026, 12, 26, 10, 0);
        final mcpReadInput = <String, Object?>{
          'ServerName': 'polyglot_app',
          'ToolName': 'polyglot_read_session',
          'Arguments': <String, Object?>{
            'id': 'session-target-42',
            'nodeId': 'dev_desktop_1',
          },
        };
        final hugeWriteInput = <String, Object?>{
          'Path': '/repo/lib/huge.dart',
          'Overwrite': true,
          'Content': 'A' * 20000,
        };
        db.saveSession(
          SessionSnapshot(
            id: 'sess-cold-raw-input',
            agentProfileId: 'agy',
            workspacePath: tmpDir.path,
            title: 'Cold RawInput Session',
            status: SessionStatus.idle,
            entries: <TranscriptEntry>[
              ToolCallEntry(
                id: 'tc-mcp',
                timestamp: now,
                toolCallId: 'call-mcp',
                title: 'call_mcp_tool',
                kind: 'execute',
                status: ToolCallStatus.completed,
                rawInput: mcpReadInput,
                rawOutput:
                    'The output was large and was saved to: file:///tmp/out.txt',
              ),
              ToolCallEntry(
                id: 'tc-write',
                timestamp: now.add(const Duration(seconds: 1)),
                toolCallId: 'call-write',
                title: 'write_file',
                kind: 'edit',
                status: ToolCallStatus.completed,
                rawInput: hugeWriteInput,
              ),
            ],
            createdAt: now,
            updatedAt: now.add(const Duration(seconds: 2)),
          ),
        );
        sessionManager.restoreFromDatabase(lazyLoadEntries: true);

        await handler.handleSessionSubscribe(
          HubEnvelope(
            id: 'sub-raw-input',
            type: HubMessageType.sessionSubscribe,
            payload: const <String, Object?>{
              'sessionId': 'sess-cold-raw-input',
              'tailLimit': 10,
            },
          ),
        );

        expect(sent, hasLength(1));
        expect(
          utf8.encode(jsonEncode(sent.single.toJson())).length,
          lessThanOrEqualTo(kMaxWirePageBytes),
        );
        final entries = (sent.single.payload['entries'] as List<Object?>)
            .cast<Map<String, Object?>>();
        expect(entries, hasLength(2));
        expect(entries[0].containsKey('rawInput'), isFalse);
        expect(entries[0].containsKey('rawOutput'), isFalse);
        expect(entries[0]['toolName'], 'polyglot_read_session');
        expect(entries[0]['portal'], isA<Map<String, Object?>>());
        expect(entries[1].containsKey('rawInput'), isFalse);
        expect(entries[1]['details'], isNotEmpty);

        // Fetch tc-write details on demand via session.entry.detail.get.
        sent.clear();
        await handler.handleSessionEntryDetailGet(
          HubEnvelope(
            id: 'det-1',
            type: HubMessageType.sessionEntryDetailGet,
            payload: const <String, Object?>{
              'nodeId': 'node-host',
              'sessionId': 'sess-cold-raw-input',
              'target': <String, Object?>{
                'kind': 'entry',
                'entryId': 'tc-write',
                'traceEntryId': null,
              },
              'cursor': null,
            },
          ),
        );
        expect(sent, hasLength(1));
        expect(sent.single.type, HubMessageType.sessionEntryDetailResult);
        expect(
          utf8.encode(jsonEncode(sent.single.toJson())).length,
          lessThanOrEqualTo(kMaxWirePageBytes),
        );
        final detailRes = SessionEntryDetailResult.fromJson(sent.single.payload);
        expect(detailRes.items, isNotEmpty);
      },
    );
  });
}
