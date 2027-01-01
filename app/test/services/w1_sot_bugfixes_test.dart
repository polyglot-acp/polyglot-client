import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:acp/acp.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot/agents/agent_error.dart';
import 'package:polyglot/agents/agent_profile.dart';
import 'package:polyglot/agents/agent_registry.dart';
import 'package:polyglot/infra/acpd_ffi_service.dart';
import 'package:polyglot/infra/hub_protocol.dart';
import 'package:polyglot/infra/json_store.dart';
import 'package:polyglot/infra/log_buffer.dart';
import 'package:polyglot/infra/polyglot_local_api_server.dart';
import 'package:polyglot/services/acpd_engine_bridge.dart';
import 'package:polyglot/services/app_settings.dart';
import 'package:polyglot/services/local_api_service.dart';
import 'package:polyglot/services/relay/relay_host_handler.dart';
import 'package:polyglot/services/workspace_service.dart';
import 'package:polyglot/session/agent_state_event.dart';
import 'package:polyglot/session/polyglot_db.dart';
import 'package:polyglot/session/runtime/session_config_coordinator.dart';
import 'package:polyglot/session/session_controller.dart';
import 'package:polyglot/session/session_manager.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart' as ui_kit;

import '../helpers/fake_acpd_engine_bridge.dart';
import '../helpers/test_fakes.dart';

void main() {
  group('SessionConfigCoordinator & UI Kit ApprovalModeKind SoT parity', () {
    PermissionRequest makeReq(String kind) => PermissionRequest(
      sessionId: 'sess-1',
      toolCall: <String, Object?>{'kind': kind, 'title': 'Edit file'},
      options: const <PermissionOption>[
        PermissionOption(
          optionId: 'allow_once',
          name: 'Allow once',
          kind: 'allow_once',
        ),
      ],
    );

    test('auto-approves edit tool calls for workspace-access and auto-edit', () {
      for (final modeId in const <String>[
        'accept-edits',
        'acceptEdits',
        'auto-edit',
        'workspace-write',
        'workspace-access',
      ]) {
        expect(
          ui_kit.approvalModeKindForId(modeId),
          ui_kit.ApprovalModeKind.acceptEdits,
          reason: modeId,
        );
        expect(
          SessionConfigCoordinator.shouldAutoApproveForMode(
            modeId,
            makeReq('edit'),
          ),
          isTrue,
          reason: '$modeId should auto-approve edit',
        );
        expect(
          SessionConfigCoordinator.shouldAutoApproveForMode(
            modeId,
            makeReq('execute'),
          ),
          isFalse,
          reason: '$modeId must not auto-approve execute',
        );
      }

      for (final modeId in const <String>[
        'default',
        'plan',
        'read-only',
        'workspace-readonly',
        'ask-edits',
        'confirm-edits',
        'workspace-ask',
        'no-auto-edit',
        'agent',
        'custom-auto-edit',
        'auto',
        'bypass-permissions',
      ]) {
        expect(
          SessionConfigCoordinator.shouldAutoApproveForMode(
            modeId,
            makeReq('edit'),
          ),
          isFalse,
          reason: '$modeId should not trigger local edit auto-approve',
        );
      }
    });
  });

  group('classifyAgentError structured code classification', () {
    const profile = AgentProfile(
      id: 'codex',
      name: 'Codex',
      command: 'codex',
      loginCommandHint: 'codex login',
    );

    test('never misclassifies free-text messages containing auth substrings', () {
      for (final msg in const <String>[
        'Failed to read author.md from workspace',
        'Please check unauthorized_file.txt syntax',
        'Token count exceeded context window',
        'sign in banner failed to render',
      ]) {
        final classified = classifyAgentError(
          HubRelayException(msg, code: 'tool_error'),
          profile,
        );
        expect(classified.isAuthError, isFalse, reason: msg);
      }

      final plainException = classifyAgentError(
        Exception('Could not parse author.md login section'),
        profile,
      );
      expect(plainException.isAuthError, isFalse);
    });

    test('classifies structured auth error codes, provider_auth_failed, ACP -32000 probe failure, and HTTP 401 as auth errors', () {
      for (final code in const <String>[
        'auth_required',
        'unauthorized',
        'unauthenticated',
        'provider_auth_failed',
        'AUTH_REQUIRED',
      ]) {
        final classified = classifyAgentError(
          HubRelayException('Session rejected', code: code),
          profile,
        );
        expect(classified.isAuthError, isTrue, reason: code);
        expect(classified.fixHint, contains('codex login'));
      }

      final acpProbeAuth = classifyAgentError(
        const HubRelayException(
          'ACP RPC "initialize" failed (-32000): Authentication required',
          code: 'provider_probe_failed',
        ),
        profile,
      );
      expect(acpProbeAuth.isAuthError, isTrue);

      final genericProbeFailure = classifyAgentError(
        const HubRelayException(
          'Failed to spawn provider binary at author.md',
          code: 'provider_probe_failed',
        ),
        profile,
      );
      expect(genericProbeFailure.isAuthError, isFalse);

      final http401 = classifyAgentError(
        const HubRelayException('Bearer rejected', statusCode: 401),
        profile,
      );
      expect(http401.isAuthError, isTrue);
    });
  });

  group('PolyglotLocalApiServer LocalNodeIdentity routing', () {
    late Directory tmpDir;
    late SettingsService settingsService;
    late PolyglotDatabase database;
    late WorkspaceService workspaceService;
    late AgentRegistry registry;
    late SessionManager sessionManager;
    late PolyglotLocalApiServer apiServer;
    late FakeAcpdEngineBridge fakeEngine;
    final remoteCalls = <({String nodeId, String tool})>[];

    setUp(() async {
      tmpDir = Directory.systemTemp.createTempSync('polyglot_w1_local_id_');
      final projectDir = Directory(p.join(tmpDir.path, 'repo'))
        ..createSync(recursive: true);
      settingsService = SettingsService(
        store: JsonStore(filePath: p.join(tmpDir.path, 'settings.json')),
      );
      await settingsService.load();
      database = PolyglotDatabase.inMemory();
      workspaceService = WorkspaceService(settingsService: settingsService);
      await workspaceService.addProjectFolder(projectDir.path, name: 'Repo');
      fakeEngine = FakeAcpdEngineBridge();
      final logBuffer = LogBuffer();
      registry = AgentRegistry(
        processRunner: const NoopProcessRunner(executablePrefix: '/fake/bin/'),
        settingsService: settingsService,
        database: database,
        logBuffer: logBuffer,
      )..attachAcpdEngineBridge(fakeEngine.bridge);
      final localApiService = PolyglotLocalApiService(
        workspaceService: workspaceService,
        settingsService: settingsService,
        agentRegistry: registry,
        getSessionManager: () => sessionManager,
      );
      apiServer = PolyglotLocalApiServer(delegate: localApiService);
      await apiServer.ensureStarted();
      sessionManager = SessionManager(
        processRunner: const NoopProcessRunner(executablePrefix: '/fake/bin/'),
        eventBus: AgentStateEventBus(),
        logBuffer: logBuffer,
        database: database,
        agentRegistry: registry,
        acpdEngineBridge: fakeEngine.bridge,
        localApiServer: apiServer,
      );
      remoteCalls.clear();
      apiServer.attachRemoteMcpBridge(
        getLocalNodeId: () => 'dev_desktop_paired',
        getLocalNodeIdentity: () => LocalNodeIdentity(
          localEngineNodeId: kDesktopLocalEngineNodeId,
          pairedDeviceId: 'dev_desktop_paired',
        ),
        onListRemoteNodes: () => const <String, Object?>{'nodes': <Object?>[]},
        onForwardRemoteMcpTool: ({
          required String nodeId,
          required String toolName,
          required Map<String, Object?> args,
          String? callerSessionId,
          List<String> delegationChain = const <String>[],
        }) async {
          remoteCalls.add((nodeId: nodeId, tool: toolName));
          return const LocalApiResponse.ok(<String, Object?>{'remote': true});
        },
      );
    });

    tearDown(() async {
      await apiServer.close();
      sessionManager.dispose();
      fakeEngine.dispose();
      registry.dispose();
      workspaceService.dispose();
      database.close();
      settingsService.dispose();
      if (tmpDir.existsSync()) {
        tmpDir.deleteSync(recursive: true);
      }
    });

    Future<Map<String, Object?>> callMcpListProjects({String? nodeId}) async {
      final client = HttpClient();
      try {
        final req = await client.postUrl(
          Uri.parse('http://127.0.0.1:${apiServer.port}/mcp'),
        );
        req.headers.contentType = ContentType.json;
        req.headers.set(
          HttpHeaders.authorizationHeader,
          'Bearer ${apiServer.authToken}',
        );
        req.write(
          jsonEncode(<String, Object?>{
            'jsonrpc': '2.0',
            'id': 1,
            'method': 'tools/call',
            'params': <String, Object?>{
              'name': 'polyglot_list_projects',
              'arguments': <String, Object?>{
                'nodeId': ?nodeId,
              },
            },
          }),
        );
        final resp = await req.close();
        final raw = await utf8.decoder.bind(resp).join();
        return (jsonDecode(raw) as Map<Object?, Object?>)
            .cast<String, Object?>();
      } finally {
        client.close(force: true);
      }
    }

    test('executes desktop-ffi and pairedDeviceId locally, forwards remote nodeId', () async {
      await callMcpListProjects(nodeId: kDesktopLocalEngineNodeId);
      expect(remoteCalls, isEmpty);

      await callMcpListProjects(nodeId: 'dev_desktop_paired');
      expect(remoteCalls, isEmpty);

      await callMcpListProjects(nodeId: 'dev_remote_mac');
      expect(remoteCalls.length, 1);
      expect(remoteCalls.single.nodeId, 'dev_remote_mac');
      expect(remoteCalls.single.tool, 'polyglot_list_projects');
    });
  });

  group('RelayHostHandler generic correlated reply forwarding', () {
    late Directory tmpDir;
    late String projectDir;
    late SettingsService settingsService;
    late PolyglotDatabase database;
    late WorkspaceService workspaceService;
    late AgentRegistry registry;
    late SessionManager sessionManager;
    late FakeAcpdEngineBridge fakeEngine;
    late RelayHostHandler handler;
    final sentToHub = <HubEnvelope>[];

    setUp(() async {
      tmpDir = Directory.systemTemp.createTempSync('polyglot_w1_relay_host_');
      projectDir = (Directory(p.join(tmpDir.path, 'repo'))
            ..createSync(recursive: true))
          .path;
      settingsService = SettingsService(
        store: JsonStore(filePath: p.join(tmpDir.path, 'settings.json')),
      );
      await settingsService.load();
      database = PolyglotDatabase.inMemory();
      workspaceService = WorkspaceService(settingsService: settingsService);
      await workspaceService.addProjectFolder(projectDir, name: 'Repo');
      fakeEngine = FakeAcpdEngineBridge(validateWireParity: false);
      final logBuffer = LogBuffer();
      registry = AgentRegistry(
        processRunner: const NoopProcessRunner(executablePrefix: '/fake/bin/'),
        settingsService: settingsService,
        database: database,
        logBuffer: logBuffer,
      )..attachAcpdEngineBridge(fakeEngine.bridge);
      sessionManager = SessionManager(
        processRunner: const NoopProcessRunner(executablePrefix: '/fake/bin/'),
        eventBus: AgentStateEventBus(),
        logBuffer: logBuffer,
        database: database,
        agentRegistry: registry,
        acpdEngineBridge: fakeEngine.bridge,
      );
      sentToHub.clear();
      handler = RelayHostHandler(
        settingsService: settingsService,
        workspaceService: workspaceService,
        agentRegistry: registry,
        getSessionManager: () => sessionManager,
        appVersion: '0.1.0-test',
        isConnected: () => true,
        isRegisteredAsNode: () => true,
        getLocalNodeId: () => 'dev_desktop_host',
        getLocalDeviceName: () => 'Desktop',
        sendEnvelope: sentToHub.add,
        acpdEngineBridge: fakeEngine.bridge,
      );
    });

    tearDown(() {
      handler.dispose();
      sessionManager.dispose();
      fakeEngine.dispose();
      registry.dispose();
      workspaceService.dispose();
      database.close();
      settingsService.dispose();
      if (tmpDir.existsSync()) {
        tmpDir.deleteSync(recursive: true);
      }
    });

    test('forwards arbitrary tracked correlationId results without injecting undeclared payload nodeId, and keeps error payload clean', () async {
      final session = sessionManager.createSession(
        profile: registry.adapters.first.profile,
        workspacePath: projectDir,
      );
      await session.ensureRustEngineHydrated();

      // Inbound Hub command tracks correlationId via _forwardToRustEngine.
      await handler.handleSessionBranchOrMainlineRpc(
        HubEnvelope(
          id: 'corr-custom-1',
          type: HubMessageType.sessionBranchPeek,
          nodeId: 'dev_desktop_host',
          payload: <String, Object?>{'sessionId': session.state.id},
        ),
      );
      sentToHub.clear();

      // Emit a custom future `*.result` event using the tracked correlationId.
      // Outer HubEnvelope.nodeId is stamped while payload stays schema-clean
      // (no undeclared `nodeId` injected into `additionalProperties: false`
      // result payloads).
      fakeEngine.emit(const <String, Object?>{
        'version': kHubProtocolVersion,
        'id': 'evt-1',
        'type': 'session.future_feature.result',
        'correlationId': 'corr-custom-1',
        'payload': <String, Object?>{'ok': true, 'value': 42},
      });
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(sentToHub.length, 1);
      expect(sentToHub.single.type, 'session.future_feature.result');
      expect(sentToHub.single.correlationId, 'corr-custom-1');
      expect(sentToHub.single.nodeId, 'dev_desktop_host');
      expect(sentToHub.single.payload.containsKey('nodeId'), isFalse);
      expect(sentToHub.single.payload['value'], 42);

      // Untracked correlationId must not be forwarded to Hub.
      sentToHub.clear();
      fakeEngine.emit(const <String, Object?>{
        'version': kHubProtocolVersion,
        'id': 'evt-2',
        'type': 'session.future_feature.result',
        'correlationId': 'corr-desktop-local-only',
        'payload': <String, Object?>{'ok': true},
      });
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(sentToHub, isEmpty);

      // Tracked error reply must forward without injecting nodeId into ErrorPayload.
      await handler.handleSessionBranchOrMainlineRpc(
        HubEnvelope(
          id: 'corr-err-1',
          type: HubMessageType.sessionBranchPeek,
          nodeId: 'dev_desktop_host',
          payload: <String, Object?>{'sessionId': session.state.id},
        ),
      );
      sentToHub.clear();
      fakeEngine.emitError('corr-err-1', 'branch_not_found', 'No such branch');
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(sentToHub.length, 1);
      expect(sentToHub.single.type, HubMessageType.error);
      expect(sentToHub.single.payload.containsKey('nodeId'), isFalse);
      expect(sentToHub.single.payload['code'], 'branch_not_found');
    });
  });

  group('SessionBranchOrchestrator.landBranches structured fallback', () {
    Future<({SessionController controller, List<Map<String, Object?>> sent})>
    createOrchestratorHarness({
      required String batchErrorCode,
      required String batchErrorMessage,
    }) async {
      final tmpDir = Directory.systemTemp.createTempSync('polyglot_w1_land_');
      addTearDown(() {
        if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
      });
      final projectDir = Directory(p.join(tmpDir.path, 'repo'))
        ..createSync(recursive: true);
      final settingsService = SettingsService(
        store: JsonStore(filePath: p.join(tmpDir.path, 'settings.json')),
      );
      await settingsService.load();
      addTearDown(settingsService.dispose);
      final database = PolyglotDatabase.inMemory();
      addTearDown(database.close);
      final workspaceService = WorkspaceService(
        settingsService: settingsService,
      );
      await workspaceService.addProjectFolder(projectDir.path, name: 'Repo');
      addTearDown(workspaceService.dispose);

      final events = StreamController<Map<String, Object?>>.broadcast();
      addTearDown(events.close);
      final sent = <Map<String, Object?>>[];
      final bridge = AcpdEngineBridge.custom(
        events: events.stream,
        sendEnvelope: (Map<String, Object?> env) {
          sent.add(env);
          final id = env['id'] as String?;
          final type = env['type'] as String? ?? '';
          final payload =
              (env['payload'] as Map<Object?, Object?>?)
                  ?.cast<String, Object?>() ??
              const <String, Object?>{};
          Future<void>.microtask(() {
            if (type == HubMessageType.sessionBranchLandBatch) {
              events.add(<String, Object?>{
                'type': HubMessageType.error,
                'correlationId': id,
                'payload': <String, Object?>{
                  'code': batchErrorCode,
                  'message': batchErrorMessage,
                },
              });
            } else if (type == HubMessageType.sessionBranchLand) {
              events.add(<String, Object?>{
                'type': HubMessageType.sessionBranchLandResult,
                'correlationId': id,
                'payload': <String, Object?>{
                  'branchId': payload['branchId'] ?? 'br-1',
                  'summaryEntryId': 'land-${payload['branchId']}',
                  'directInserted': false,
                  'disposedUpstream': true,
                  'mergeGroupId': payload['mergeGroupId'] ?? 'mg-1',
                  'summarized': true,
                  'mainlineEpoch': 1,
                },
              });
            } else {
              events.add(<String, Object?>{
                'type': HubMessageType.ack,
                'correlationId': id,
                'payload': const <String, Object?>{'ok': true},
              });
            }
          });
          return true;
        },
      );
      addTearDown(bridge.dispose);

      final logBuffer = LogBuffer();
      final registry = AgentRegistry(
        processRunner: const NoopProcessRunner(executablePrefix: '/fake/bin/'),
        settingsService: settingsService,
        database: database,
        logBuffer: logBuffer,
      )..attachAcpdEngineBridge(bridge);
      addTearDown(registry.dispose);

      final sessionManager = SessionManager(
        processRunner: const NoopProcessRunner(executablePrefix: '/fake/bin/'),
        eventBus: AgentStateEventBus(),
        logBuffer: logBuffer,
        database: database,
        agentRegistry: registry,
        acpdEngineBridge: bridge,
      );
      addTearDown(sessionManager.dispose);

      final controller = sessionManager.createSession(
        profile: registry.adapters.first.profile,
        workspacePath: projectDir.path,
      );
      return (controller: controller, sent: sent);
    }

    test('rethrows branch_not_found even when message contains "not found"', () async {
      final harness = await createOrchestratorHarness(
        batchErrorCode: 'branch_not_found',
        batchErrorMessage: 'Branch br-1 not found',
      );
      harness.sent.clear();

      await expectLater(
        harness.controller.landBranches(branchIds: const <String>['br-1']),
        throwsA(
          isA<HubRelayException>().having(
            (e) => e.code,
            'code',
            'branch_not_found',
          ),
        ),
      );
      expect(
        harness.sent.where((e) => e['type'] == HubMessageType.sessionBranchLand),
        isEmpty,
      );
    });

    test('falls back to sequential landBranch on unsupported_type error code', () async {
      final harness = await createOrchestratorHarness(
        batchErrorCode: 'unsupported_type',
        batchErrorMessage: 'Unknown command type session.branch.land_batch',
      );
      harness.sent.clear();

      final batch = await harness.controller.landBranches(
        branchIds: const <String>['br-1', 'br-2'],
      );
      expect(batch, isNotNull);
      expect(batch!.items.map((i) => i.branchId), equals(<String>['br-1', 'br-2']));
      expect(
        harness.sent
            .where((e) => e['type'] == HubMessageType.sessionBranchLand)
            .length,
        2,
      );
    });
  });
}
