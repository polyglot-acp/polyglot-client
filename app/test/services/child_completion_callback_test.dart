import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot/agents/agent_profile.dart';
import 'package:polyglot/agents/agent_registry.dart';
import 'package:polyglot/infra/acpd_ffi_service.dart';
import 'package:polyglot/infra/hub_protocol.dart';
import 'package:polyglot/infra/json_store.dart';
import 'package:polyglot/infra/log_buffer.dart';
import 'package:polyglot/infra/polyglot_local_api_server.dart';
import 'package:polyglot/services/app_settings.dart';
import 'package:polyglot/services/hub_relay_service.dart';
import 'package:polyglot/services/local_api_service.dart';
import 'package:polyglot/services/shell_assistant_service.dart';
import 'package:polyglot/services/skills_registry.dart';
import 'package:polyglot/services/workspace_service.dart';
import 'package:polyglot/session/agent_state_event.dart';
import 'package:polyglot/session/polyglot_db.dart';
import 'package:polyglot/session/session_controller.dart';

import '../helpers/fake_acpd_engine_bridge.dart';
import '../helpers/test_fakes.dart';
import '../helpers/test_hub_server.dart';

final class _NodeHarness {
  _NodeHarness._({
    required this.tmpDir,
    required this.projectDir,
    required this.settingsService,
    required this.database,
    required this.workspaceService,
    required this.fakeEngine,
    required this.agentRegistry,
    required this.eventBus,
    required this.logBuffer,
    required this.sessionManager,
    required this.localApiService,
    required this.localApiServer,
    required this.shellAssistant,
    required this.skillsRegistry,
    required this.relayService,
  });

  static Future<_NodeHarness> create({
    required String label,
    required TestHubServer hub,
    required bool shareThisDevice,
  }) async {
    final tmpDir = Directory.systemTemp.createTempSync(
      'polyglot_child_cb_$label',
    );
    final projectDir = Directory(p.join(tmpDir.path, 'workspace'))
      ..createSync(recursive: true);
    final settingsService = SettingsService(
      store: JsonStore(filePath: p.join(tmpDir.path, 'settings.json')),
    );
    await settingsService.load();
    await settingsService.setCrossSessionSendPolicy(
      CrossSessionSendPolicy.allowAll,
    );
    final database = PolyglotDatabase.inMemory();
    final workspaceService = WorkspaceService(settingsService: settingsService);
    await workspaceService.addProjectFolder(projectDir.path, name: 'Repo');
    final runner = const NoopProcessRunner(executablePrefix: '/fake/bin/');
    final fakeEngine = FakeAcpdEngineBridge(
      autoEchoPrompt: false,
      onPrompt: (eng, sess, payload, corrId) async {
        sess.status = 'running';
        sess.activityState = 'thinking';
        eng.emitAck(corrId, {'detail': 'accepted', 'sessionId': sess.id});
        scheduleMicrotask(() {
          eng.completeTurn(sess, assistantText: 'Done: ${payload['prompt']}');
        });
      },
    );
    final logBuffer = LogBuffer();
    final registry = AgentRegistry(
      processRunner: runner,
      settingsService: settingsService,
      database: database,
      logBuffer: logBuffer,
    )..attachAcpdEngineBridge(fakeEngine.bridge);
    final eventBus = AgentStateEventBus();
    late final SessionManager sessionManager;
    final localApiService = PolyglotLocalApiService(
      workspaceService: workspaceService,
      settingsService: settingsService,
      agentRegistry: registry,
      getSessionManager: () => sessionManager,
    );
    final localApiServer = PolyglotLocalApiServer(delegate: localApiService);
    await localApiServer.ensureStarted();
    sessionManager = SessionManager(
      processRunner: runner,
      eventBus: eventBus,
      logBuffer: logBuffer,
      database: database,
      agentRegistry: registry,
      acpdEngineBridge: fakeEngine.bridge,
      localApiServer: localApiServer,
      shouldAttachLocalApiMcp: () => true,
    );
    final shellAssistant = ShellAssistantService(enableZshBridge: false);
    final skillsRegistry = SkillsRegistry(homeDirectoryOverride: tmpDir.path);
    final relayService = HubRelayService(
      settingsService: settingsService,
      workspaceService: workspaceService,
      agentRegistry: registry,
      getSessionManager: () => sessionManager,
      localApiService: localApiService,
      shellAssistant: shellAssistant,
      skillsRegistry: skillsRegistry,
      logBuffer: logBuffer,
      acpdEngineBridge: fakeEngine.bridge,
      autoReconnect: false,
    );
    relayService.attachSessionManager();

    await settingsService.setHubRelayConfig(shareLocalNode: shareThisDevice);
    await relayService.pairWithCode(
      serverUrl: hub.baseUrl,
      pairingCode: 'TEST-PAIR-1234',
      deviceName: label,
      role: shareThisDevice ? 'dual' : 'client',
    );
    await _waitUntil(() => relayService.isConnected);

    return _NodeHarness._(
      tmpDir: tmpDir,
      projectDir: projectDir,
      settingsService: settingsService,
      database: database,
      workspaceService: workspaceService,
      fakeEngine: fakeEngine,
      agentRegistry: registry,
      eventBus: eventBus,
      logBuffer: logBuffer,
      sessionManager: sessionManager,
      localApiService: localApiService,
      localApiServer: localApiServer,
      shellAssistant: shellAssistant,
      skillsRegistry: skillsRegistry,
      relayService: relayService,
    );
  }

  final Directory tmpDir;
  final Directory projectDir;
  final SettingsService settingsService;
  final PolyglotDatabase database;
  final WorkspaceService workspaceService;
  final FakeAcpdEngineBridge fakeEngine;
  final AgentRegistry agentRegistry;
  final AgentStateEventBus eventBus;
  final LogBuffer logBuffer;
  final SessionManager sessionManager;
  final PolyglotLocalApiService localApiService;
  final PolyglotLocalApiServer localApiServer;
  final ShellAssistantService shellAssistant;
  final SkillsRegistry skillsRegistry;
  final HubRelayService relayService;

  String get deviceId => relayService.localNodeId;

  Future<void> dispose() async {
    await relayService.disconnect();
    relayService.dispose();
    await localApiServer.close();
    localApiService.dispose();
    shellAssistant.dispose();
    skillsRegistry.dispose();
    await sessionManager.closeAll();
    sessionManager.dispose();
    fakeEngine.dispose();
    await eventBus.dispose();
    agentRegistry.dispose();
    workspaceService.dispose();
    settingsService.dispose();
    database.close();
    if (tmpDir.existsSync()) {
      tmpDir.deleteSync(recursive: true);
    }
  }
}

Future<void> _waitUntil(
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 5),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) {
      throw TimeoutException('Condition not met within $timeout');
    }
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

void main() {
  group('Symmetric Cross-Device orchestration.child_completed (Desktop)', () {
    late TestHubServer hub;
    late _NodeHarness desktopHost;
    late _NodeHarness remotePeer;

    setUp(() async {
      hub = await TestHubServer.start();
      desktopHost = await _NodeHarness.create(
        label: 'desktop-host',
        hub: hub,
        shareThisDevice: true,
      );
      remotePeer = await _NodeHarness.create(
        label: 'phone-peer',
        hub: hub,
        shareThisDevice: true,
      );
      await _waitUntil(
        () => remotePeer.relayService.remoteNodes.any(
          (n) => n.nodeId == desktopHost.deviceId,
        ),
      );
    });

    tearDown(() async {
      await remotePeer.dispose();
      await desktopHost.dispose();
      await hub.close();
    });

    test(
      'remote node.mcp.call preserves callerNodeId, callerSessionId, and notifyParentOnComplete into acpd-core',
      () async {
        // 1. Remote peer delegates via polyglot_create_session(initialPrompt).
        final createResp = await remotePeer.relayService.callRemoteMcpTool(
          nodeId: desktopHost.deviceId,
          toolName: 'polyglot_create_session',
          args: <String, Object?>{
            'project': desktopHost.projectDir.path,
            'title': 'Delegated Worker',
            'initialPrompt': 'Run checks and report back',
          },
          callerSessionId: 'sess-phone-parent-1',
        );
        final createdSessionId = createResp.body['sessionId'] as String?;
        expect(createdSessionId, isNotNull);

        await _waitUntil(
          () => desktopHost.fakeEngine.sentEnvelopes.any(
            (e) =>
                e['type'] == HubMessageType.promptSend &&
                (e['payload'] as Map)['sessionId'] == createdSessionId,
          ),
        );

        final createEnv = desktopHost.fakeEngine.sentEnvelopes.lastWhere(
          (e) =>
              e['type'] == HubMessageType.sessionCreate &&
              (e['payload'] as Map)['sessionId'] == createdSessionId,
        );
        final createPayload = (createEnv['payload']! as Map)
            .cast<String, Object?>();
        expect(createPayload['parentSessionId'], 'sess-phone-parent-1');
        expect(createPayload['parentNodeId'], remotePeer.deviceId);
        expect(createPayload['notifyParentOnComplete'], isTrue);

        final promptEnv = desktopHost.fakeEngine.sentEnvelopes.lastWhere(
          (e) =>
              e['type'] == HubMessageType.promptSend &&
              (e['payload'] as Map)['sessionId'] == createdSessionId,
        );
        final promptPayload = (promptEnv['payload']! as Map)
            .cast<String, Object?>();
        expect(promptPayload['sourceSessionId'], 'sess-phone-parent-1');
        expect(promptPayload['sourceNodeId'], remotePeer.deviceId);
        expect(promptPayload['notifyParentOnComplete'], isTrue);

        // 2. Remote peer delegates via polyglot_send_to_session(waitForTurn: false).
        desktopHost.fakeEngine.sentEnvelopes.clear();
        await remotePeer.relayService.callRemoteMcpTool(
          nodeId: desktopHost.deviceId,
          toolName: 'polyglot_send_to_session',
          args: <String, Object?>{
            'sessionId': createdSessionId,
            'prompt': 'Follow-up delegated turn',
            'waitForTurn': false,
          },
          callerSessionId: 'sess-phone-parent-2',
        );

        await _waitUntil(
          () => desktopHost.fakeEngine.sentEnvelopes.any(
            (e) =>
                e['type'] == HubMessageType.promptSend &&
                (e['payload'] as Map)['sessionId'] == createdSessionId,
          ),
        );
        final sendPromptEnv = desktopHost.fakeEngine.sentEnvelopes.lastWhere(
          (e) =>
              e['type'] == HubMessageType.promptSend &&
              (e['payload'] as Map)['sessionId'] == createdSessionId,
        );
        final sendPromptPayload = (sendPromptEnv['payload']! as Map)
            .cast<String, Object?>();
        expect(sendPromptPayload['sourceSessionId'], 'sess-phone-parent-2');
        expect(sendPromptPayload['sourceNodeId'], remotePeer.deviceId);
        expect(sendPromptPayload['notifyParentOnComplete'], isTrue);
      },
    );

    test(
      'remote session.create(initialPrompt) and orchestration.send_to_session forward parent provenance to acpd-core',
      () async {
        final created = await remotePeer.relayService.createRemoteSession(
          nodeId: desktopHost.deviceId,
          workspacePath: desktopHost.projectDir.path,
          agentId: 'agy',
          title: 'RPC Child',
          initialPrompt: 'Start directly via RPC',
          parentSessionId: 'sess-rpc-parent',
          parentNodeId: remotePeer.deviceId,
          notifyParentOnComplete: true,
        );
        final createdId = created.id;
        expect(createdId, isNotEmpty);

        await _waitUntil(
          () => desktopHost.fakeEngine.sentEnvelopes.any(
            (e) =>
                e['type'] == HubMessageType.promptSend &&
                (e['payload'] as Map)['sessionId'] == createdId,
          ),
        );
        final createEnv = desktopHost.fakeEngine.sentEnvelopes.lastWhere(
          (e) =>
              e['type'] == HubMessageType.sessionCreate &&
              (e['payload'] as Map)['sessionId'] == createdId,
        );
        final createPayload = (createEnv['payload']! as Map)
            .cast<String, Object?>();
        expect(createPayload['parentSessionId'], 'sess-rpc-parent');
        expect(createPayload['parentNodeId'], remotePeer.deviceId);
        expect(createPayload['notifyParentOnComplete'], isTrue);

        desktopHost.fakeEngine.sentEnvelopes.clear();
        await remotePeer.relayService.dispatchToRemoteSession(
          targetNodeId: desktopHost.deviceId,
          sessionId: createdId,
          prompt: 'Second turn via orchestration.send_to_session',
          callerSessionId: 'sess-rpc-parent',
          notifyParentOnComplete: true,
        );

        await _waitUntil(
          () => desktopHost.fakeEngine.sentEnvelopes.any(
            (e) =>
                e['type'] == HubMessageType.promptSend &&
                (e['payload'] as Map)['sessionId'] == createdId,
          ),
        );
        final promptEnv = desktopHost.fakeEngine.sentEnvelopes.lastWhere(
          (e) =>
              e['type'] == HubMessageType.promptSend &&
              (e['payload'] as Map)['sessionId'] == createdId,
        );
        final promptPayload = (promptEnv['payload']! as Map)
            .cast<String, Object?>();
        expect(promptPayload['sourceSessionId'], 'sess-rpc-parent');
        expect(promptPayload['sourceNodeId'], remotePeer.deviceId);
        expect(promptPayload['notifyParentOnComplete'], isTrue);
      },
    );

    test(
      'symmetric Hub round-trip: outbound desktop-ffi child_completed forwards to remote peer, inbound rewrites parentNodeId to localEngineNodeId, empty sourceNodeId falls back, and echo loops log WARN without forwarding',
      () async {
        // Create a real local parent session on remotePeer so hydration succeeds.
        final parentController = remotePeer.sessionManager.createSession(
          profile: AgentPresets.agy(),
          workspacePath: remotePeer.projectDir.path,
          initialTitle: 'Remote Parent Session',
        );
        final parentSessionId = parentController.state.id;

        // 1. Desktop acpd-core emits orchestration.child_completed using real
        // Desktop engine nodeId ('desktop-ffi') targeting remotePeer.
        desktopHost.fakeEngine.emit(<String, Object?>{
          'version': kHubProtocolVersion,
          'id': generateHubMessageId(),
          'type': HubMessageType.orchestrationChildCompleted,
          'payload': <String, Object?>{
            'parentNodeId': remotePeer.deviceId,
            'parentSessionId': parentSessionId,
            'childSessionId': 'sess-desktop-child-1',
            'sourceNodeId': kDesktopLocalEngineNodeId,
            'sourceSessionId': 'sess-desktop-child-1',
            'status': 'completed',
            'summary': 'Desktop child finished cleanly.',
            'completedAt': '2026-12-27T17:10:00Z',
            'notifyParentOnComplete': true,
          },
        });

        // Hub should receive sourceNodeId rewritten from 'desktop-ffi' to desktopHost.deviceId.
        await _waitUntil(() => hub.childCompletedPayloads.isNotEmpty);
        expect(
          hub.childCompletedPayloads.single['sourceNodeId'],
          desktopHost.deviceId,
        );
        expect(
          hub.childCompletedPayloads.single['parentNodeId'],
          remotePeer.deviceId,
        );

        // remotePeer's acpd-core should receive orchestration.child_completed
        // with parentNodeId rewritten to its localEngineNodeId ('desktop-ffi').
        await _waitUntil(
          () => remotePeer.fakeEngine.sentEnvelopes.any(
            (e) => e['type'] == HubMessageType.orchestrationChildCompleted,
          ),
        );
        final inboundEnv = remotePeer.fakeEngine.sentEnvelopes.singleWhere(
          (e) => e['type'] == HubMessageType.orchestrationChildCompleted,
        );
        final inboundPayload = (inboundEnv['payload']! as Map)
            .cast<String, Object?>();
        expect(inboundPayload['parentNodeId'], kDesktopLocalEngineNodeId);
        expect(inboundPayload['parentSessionId'], parentSessionId);
        expect(inboundPayload['sourceNodeId'], desktopHost.deviceId);
        expect(inboundPayload['notifyParentOnComplete'], isTrue);

        // 2. Empty sourceNodeId falls back to desktopHost.deviceId and forwards.
        final hubCountBeforeEmpty = hub.childCompletedPayloads.length;
        desktopHost.fakeEngine.emit(<String, Object?>{
          'version': kHubProtocolVersion,
          'id': generateHubMessageId(),
          'type': HubMessageType.orchestrationChildCompleted,
          'payload': <String, Object?>{
            'parentNodeId': remotePeer.deviceId,
            'parentSessionId': parentSessionId,
            'childSessionId': 'sess-desktop-child-empty-src',
            'sourceNodeId': '',
            'sourceSessionId': 'sess-desktop-child-empty-src',
            'status': 'completed',
            'summary': 'Empty sourceNodeId fallback.',
            'completedAt': '2026-12-27T17:10:30Z',
            'notifyParentOnComplete': true,
          },
        });
        await _waitUntil(
          () => hub.childCompletedPayloads.length > hubCountBeforeEmpty,
        );
        expect(
          hub.childCompletedPayloads.last['sourceNodeId'],
          desktopHost.deviceId,
        );
        expect(
          hub.childCompletedPayloads.last['childSessionId'],
          'sess-desktop-child-empty-src',
        );

        // 3. Echo-loop guard: if desktopHost's acpd-core re-emits a remote-originated
        // child_completed (sourceNodeId != desktop-ffi / desktopHost.deviceId),
        // Desktop must NOT re-forward it to Hub AND must emit an explicit WARN log.
        final hubCountBeforeEcho = hub.childCompletedPayloads.length;
        desktopHost.fakeEngine.emit(<String, Object?>{
          'version': kHubProtocolVersion,
          'id': generateHubMessageId(),
          'type': HubMessageType.orchestrationChildCompleted,
          'payload': <String, Object?>{
            'parentNodeId': desktopHost.deviceId,
            'parentSessionId': 'sess-desktop-parent',
            'childSessionId': 'sess-phone-child-echo',
            'sourceNodeId': remotePeer.deviceId,
            'sourceSessionId': 'sess-phone-child-echo',
            'status': 'completed',
            'summary': 'Should not bounce back to Hub',
            'completedAt': '2026-12-27T17:11:00Z',
            'notifyParentOnComplete': true,
          },
        });
        await _waitUntil(
          () => desktopHost.logBuffer.entries.any(
            (e) =>
                e.message.contains('WARN') &&
                e.message.contains('sess-phone-child-echo'),
          ),
        );
        await Future<void>.delayed(const Duration(milliseconds: 120));
        expect(hub.childCompletedPayloads.length, hubCountBeforeEcho);

        final warnLog = desktopHost.logBuffer.entries.lastWhere(
          (e) =>
              e.message.contains('WARN') &&
              e.message.contains('sess-phone-child-echo'),
        );
        expect(warnLog.message, contains('sourceNodeId=${remotePeer.deviceId}'));
        expect(warnLog.message, contains('localNodeId=${desktopHost.deviceId}'));
        expect(
          warnLog.message,
          contains('localEngineNodeId=$kDesktopLocalEngineNodeId'),
        );
        expect(warnLog.message, contains('parentNodeId=${desktopHost.deviceId}'));
        expect(warnLog.message, contains('childSessionId=sess-phone-child-echo'));
      },
    );

    test(
      'Desktop MCP tool definitions advertise automatic orchestration.child_completed parent wakeup',
      () async {
        final mcpCfg = desktopHost.localApiServer.mcpServerConfigForSession(
          'sess-mcp-check',
        );
        expect(mcpCfg, isNotNull);
        final httpClient = HttpClient();
        try {
          final req = await httpClient.postUrl(
            Uri.parse(mcpCfg!['url']! as String),
          );
          req.headers.contentType = ContentType.json;
          final rawHeaders = mcpCfg['headers'];
          if (rawHeaders is List) {
            for (final item in rawHeaders.whereType<Map<Object?, Object?>>()) {
              final name = item['name'] as String?;
              final value = item['value'] as String?;
              if (name != null && value != null) {
                req.headers.set(name, value);
              }
            }
          } else if (rawHeaders is Map) {
            rawHeaders.forEach((k, v) => req.headers.set('$k', '$v'));
          }
          req.write(
            jsonEncode(<String, Object?>{
              'jsonrpc': '2.0',
              'id': 1,
              'method': 'tools/list',
              'params': const <String, Object?>{},
            }),
          );
          final resp = await req.close();
          final body =
              (jsonDecode(await utf8.decoder.bind(resp).join())
                      as Map<Object?, Object?>)
                  .cast<String, Object?>();
          final tools = ((body['result']! as Map)['tools']! as List)
              .whereType<Map<Object?, Object?>>();

          for (final toolName in const <String>[
            'polyglot_create_session',
            'polyglot_send_to_session',
          ]) {
            final tool = tools.singleWhere((t) => t['name'] == toolName);
            final description = (tool['description'] as String?) ?? '';
            expect(description, contains('orchestration.child_completed'));
            expect(description.toLowerCase(), contains('do not poll'));
            final props =
                ((tool['inputSchema']! as Map)['properties']! as Map);
            expect(props.containsKey('notifyParentOnComplete'), isTrue);
          }
        } finally {
          httpClient.close(force: true);
        }
      },
    );

    test(
      'PLG-44 caller-host gate: First-Wins waitForTurn parks racing child_completed, and read_session watermark suppresses stale turns without blocking active turns or post-reset epochs',
      () async {
        final parentController = remotePeer.sessionManager.createSession(
          profile: AgentPresets.agy(),
          workspacePath: remotePeer.projectDir.path,
          initialTitle: 'PLG-44 Parent',
        );
        final parentSessionId = parentController.state.id;

        // Create a remote child session on desktopHost.
        final childController = desktopHost.sessionManager.createSession(
          profile: AgentPresets.agy(),
          workspacePath: desktopHost.projectDir.path,
          initialTitle: 'PLG-44 Child',
        );
        final childSessionId = childController.state.id;

        // 1. Register an in-flight waitForTurn=true dispatch on remotePeer's
        // wakeupGate and verify racing orchestration.child_completed is parked
        // (forwarded with notifyParentOnComplete: false for backgroundTasks UI).
        remotePeer.fakeEngine.sentEnvelopes.clear();
        const raceDispatchId = 'disp_race_sync_1';
        remotePeer.localApiService.wakeupGate.registerDispatch(
          dispatchId: raceDispatchId,
          parentSessionId: parentSessionId,
          childNodeId: desktopHost.deviceId,
          childSessionId: childSessionId,
          waitForTurn: true,
        );

        desktopHost.fakeEngine.emit(<String, Object?>{
          'version': kHubProtocolVersion,
          'id': generateHubMessageId(),
          'type': HubMessageType.orchestrationChildCompleted,
          'payload': <String, Object?>{
            'parentNodeId': remotePeer.deviceId,
            'parentSessionId': parentSessionId,
            'childSessionId': childSessionId,
            'sourceNodeId': kDesktopLocalEngineNodeId,
            'sourceSessionId': childSessionId,
            'status': 'completed',
            'summary': 'Completed synchronously',
            'completedAt': '2027-01-01T00:00:10Z',
            'notifyParentOnComplete': true,
            'dispatchId': raceDispatchId,
            'childTurnIndex': 1,
            'childMainlineEpoch': 0,
          },
        });

        await _waitUntil(
          () => remotePeer.fakeEngine.sentEnvelopes.any(
            (e) =>
                e['type'] == HubMessageType.orchestrationChildCompleted &&
                (e['payload'] as Map)['dispatchId'] == raceDispatchId,
          ),
        );
        final parkedEnv = remotePeer.fakeEngine.sentEnvelopes.lastWhere(
          (e) =>
              e['type'] == HubMessageType.orchestrationChildCompleted &&
              (e['payload'] as Map)['dispatchId'] == raceDispatchId,
        );
        expect(
          (parkedEnv['payload']! as Map)['notifyParentOnComplete'],
          isFalse,
        );

        // Sync reply completes -> consumes dispatchId and discards parked wakeup.
        final releasedOnSuccess = remotePeer.localApiService.wakeupGate
            .completeSyncDispatch(
              dispatchId: raceDispatchId,
              completed: true,
              childNodeId: desktopHost.deviceId,
              childSessionId: childSessionId,
              observedMainlineEpoch: 0,
              observedTurnIndex: 1,
            );
        expect(releasedOnSuccess, isNull);

        // 2. polyglot_read_session advances the monotonic watermark across the Hub.
        // Populate 2 settled mainline UserPrompts on desktopHost child session.
        desktopHost.fakeEngine.emit(<String, Object?>{
          'version': kHubProtocolVersion,
          'id': generateHubMessageId(),
          'type': HubMessageType.sessionDelta,
          'payload': <String, Object?>{
            'sessionId': childSessionId,
            'seq': 1,
            'ops': <Map<String, Object?>>[
              <String, Object?>{
                'op': 'entry_append',
                'entry': <String, Object?>{
                  'type': 'user_prompt',
                  'id': 'u-1',
                  'timestamp': '2027-01-01T00:00:01Z',
                  'text': 'Turn 1',
                },
              },
              <String, Object?>{
                'op': 'entry_append',
                'entry': <String, Object?>{
                  'type': 'user_prompt',
                  'id': 'u-2',
                  'timestamp': '2027-01-01T00:00:02Z',
                  'text': 'Turn 2',
                },
              },
            ],
          },
        });
        await _waitUntil(() => childController.state.entries.length >= 2);

        // 2a. Paginated read (hasMore: true) must NOT advance watermark on
        // remotePeer and must NOT pollute desktopHost's local watermark table.
        final targetWatermarksBefore =
            desktopHost.localApiService.wakeupGate.trackedWatermarkCount;
        final pagedRes = await remotePeer.relayService.callRemoteMcpTool(
          nodeId: desktopHost.deviceId,
          toolName: 'polyglot_read_session',
          args: <String, Object?>{
            'id': childSessionId,
            'fromEntry': 0,
            'maxEntries': 1,
          },
          callerSessionId: parentSessionId,
        );
        expect(pagedRes.statusCode, HttpStatus.ok);
        expect(pagedRes.body['hasMore'], isTrue);
        expect(
          desktopHost.localApiService.wakeupGate.trackedWatermarkCount,
          targetWatermarksBefore,
        );
        expect(
          remotePeer.localApiService.wakeupGate.trackedWatermarkCount,
          1, // Only the Turn 1 sync completion from Step 1, NOT Turn 2!
        );

        // 2b. Full tail polyglot_read_session (hasMore: false) advances watermark
        // on remotePeer ONLY (target desktopHost remains untouched).
        final readRes = await remotePeer.relayService.callRemoteMcpTool(
          nodeId: desktopHost.deviceId,
          toolName: 'polyglot_read_session',
          args: <String, Object?>{'id': childSessionId},
          callerSessionId: parentSessionId,
        );
        expect(readRes.statusCode, HttpStatus.ok);
        expect(readRes.body['hasMore'], isFalse);
        expect(readRes.body['totalTurns'], 2);
        expect(
          desktopHost.localApiService.wakeupGate.trackedWatermarkCount,
          targetWatermarksBefore,
        );

        // Delayed Turn 2 completion is suppressed by the observed watermark.
        remotePeer.fakeEngine.sentEnvelopes.clear();
        desktopHost.fakeEngine.emit(<String, Object?>{
          'version': kHubProtocolVersion,
          'id': generateHubMessageId(),
          'type': HubMessageType.orchestrationChildCompleted,
          'payload': <String, Object?>{
            'parentNodeId': remotePeer.deviceId,
            'parentSessionId': parentSessionId,
            'childSessionId': childSessionId,
            'sourceNodeId': kDesktopLocalEngineNodeId,
            'sourceSessionId': childSessionId,
            'status': 'completed',
            'summary': 'Stale Turn 2',
            'completedAt': '2027-01-01T00:00:20Z',
            'notifyParentOnComplete': true,
            'dispatchId': 'disp_stale_t2',
            'childTurnIndex': 2,
            'childMainlineEpoch': 0,
          },
        });
        await _waitUntil(
          () => remotePeer.fakeEngine.sentEnvelopes.any(
            (e) =>
                e['type'] == HubMessageType.orchestrationChildCompleted &&
                (e['payload'] as Map)['dispatchId'] == 'disp_stale_t2',
          ),
        );
        final staleEnv = remotePeer.fakeEngine.sentEnvelopes.lastWhere(
          (e) =>
              e['type'] == HubMessageType.orchestrationChildCompleted &&
              (e['payload'] as Map)['dispatchId'] == 'disp_stale_t2',
        );
        expect(
          (staleEnv['payload']! as Map)['notifyParentOnComplete'],
          isFalse,
        );

        // Post-mainline-reset Turn 1 at epoch 1 is NOT suppressed!
        desktopHost.fakeEngine.emit(<String, Object?>{
          'version': kHubProtocolVersion,
          'id': generateHubMessageId(),
          'type': HubMessageType.orchestrationChildCompleted,
          'payload': <String, Object?>{
            'parentNodeId': remotePeer.deviceId,
            'parentSessionId': parentSessionId,
            'childSessionId': childSessionId,
            'sourceNodeId': kDesktopLocalEngineNodeId,
            'sourceSessionId': childSessionId,
            'status': 'completed',
            'summary': 'Fresh Epoch 1 Turn 1',
            'completedAt': '2027-01-01T00:00:30Z',
            'notifyParentOnComplete': true,
            'dispatchId': 'disp_fresh_e1_t1',
            'childTurnIndex': 1,
            'childMainlineEpoch': 1,
          },
        });
        await _waitUntil(
          () => remotePeer.fakeEngine.sentEnvelopes.any(
            (e) =>
                e['type'] == HubMessageType.orchestrationChildCompleted &&
                (e['payload'] as Map)['dispatchId'] == 'disp_fresh_e1_t1',
          ),
        );
        final freshEnv = remotePeer.fakeEngine.sentEnvelopes.lastWhere(
          (e) =>
              e['type'] == HubMessageType.orchestrationChildCompleted &&
              (e['payload'] as Map)['dispatchId'] == 'disp_fresh_e1_t1',
        );
        expect(
          (freshEnv['payload']! as Map)['notifyParentOnComplete'],
          isTrue,
        );
      },
    );
  });
}
