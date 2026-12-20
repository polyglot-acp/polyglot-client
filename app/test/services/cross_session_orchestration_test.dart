import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot/agents/agent_profile.dart';
import 'package:polyglot/agents/agent_registry.dart';
import 'package:polyglot/infra/json_store.dart';
import 'package:polyglot/infra/polyglot_local_api_server.dart';
import 'package:polyglot/infra/process_runner.dart';
import 'package:polyglot/services/app_settings.dart';
import 'package:polyglot/services/local_api_service.dart';
import 'package:polyglot/services/workspace_service.dart';
import 'package:polyglot/session/agent_state_event.dart';
import 'package:polyglot/session/polyglot_db.dart';
import 'package:polyglot/session/session_controller.dart';
import 'package:polyglot/session/transcript_models.dart';

import '../helpers/fake_acpd_engine_bridge.dart';

final class _StubProcessRunner implements ProcessRunner {
  @override
  Future<String?> findExecutable(
    String command, {
    List<String> extraSearchPaths = const <String>[],
  }) async => '/fake/bin/$command';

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
  }) => throw UnsupportedError('Pure-Dart ACP subprocess spawn is retired');
}

String _extractWireText(Map<String, Object?> payload) {
  final rawBlocks = payload['blocks'];
  if (rawBlocks is List && rawBlocks.isNotEmpty) {
    final buf = StringBuffer();
    for (final b in rawBlocks.whereType<Map<Object?, Object?>>()) {
      final t = b['text'];
      if (t is String) buf.write(t);
    }
    if (buf.isNotEmpty) return buf.toString();
  }
  return (payload['prompt'] as String?) ?? '';
}

Future<({int statusCode, Map<String, Object?> body})> _sendJson(
  HttpClient client,
  String method,
  String url, {
  required String bearerToken,
  Map<String, Object?>? payload,
  Map<String, String>? extraHeaders,
}) async {
  final req = await client.openUrl(method, Uri.parse(url));
  req.headers.contentType = ContentType.json;
  req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $bearerToken');
  extraHeaders?.forEach((k, v) => req.headers.set(k, v));
  if (payload != null) {
    req.write(jsonEncode(payload));
  }
  final resp = await req.close();
  final raw = await utf8.decoder.bind(resp).join();
  final decoded = raw.trim().isEmpty
      ? const <String, Object?>{}
      : (jsonDecode(raw) as Map<Object?, Object?>).cast<String, Object?>();
  return (statusCode: resp.statusCode, body: decoded);
}

Future<Map<String, Object?>> _callMcpTool(
  HttpClient client,
  String mcpUrl, {
  required String bearerToken,
  required String toolName,
  required Map<String, Object?> arguments,
}) async {
  final resp = await _sendJson(
    client,
    'POST',
    mcpUrl,
    bearerToken: bearerToken,
    payload: <String, Object?>{
      'jsonrpc': '2.0',
      'id': 1,
      'method': 'tools/call',
      'params': <String, Object?>{'name': toolName, 'arguments': arguments},
    },
  );
  expect(resp.statusCode, HttpStatus.ok);
  final result = (resp.body['result']! as Map<Object?, Object?>)
      .cast<String, Object?>();
  final content = (result['content']! as List<Object?>).first!
      as Map<Object?, Object?>;
  return (jsonDecode(content['text']! as String) as Map<Object?, Object?>)
      .cast<String, Object?>();
}

void main() {
  group('M4.5 Phase 3 — Guarded Cross-Session Orchestration', () {
    late Directory tempRoot;
    late Directory projectAlphaDir;
    late Directory projectBetaDir;
    late SettingsService settingsService;
    late WorkspaceService workspaceService;
    late AgentRegistry agentRegistry;
    late PolyglotDatabase db;
    late AgentStateEventBus eventBus;
    late _StubProcessRunner processRunner;
    late FakeAcpdEngineBridge fakeEngine;
    late bool autoCompletePrompts;
    late List<String> receivedPrompts;
    late SessionManager sessionManager;
    late PolyglotLocalApiService apiService;
    late PolyglotLocalApiServer apiServer;
    late HttpClient httpClient;
    CrossSessionApprovalDecision? nextDecision;
    final recordedApprovalRequests = <PendingCrossSessionDispatch>[];

    setUp(() async {
      tempRoot = await Directory.systemTemp.createTemp('polyglot_m45_p3_');
      projectAlphaDir = await Directory(
        p.join(tempRoot.path, 'alpha'),
      ).create(recursive: true);
      projectBetaDir = await Directory(
        p.join(tempRoot.path, 'beta'),
      ).create(recursive: true);

      settingsService = SettingsService(
        store: JsonStore(filePath: p.join(tempRoot.path, 'settings.json')),
      );
      await settingsService.load();
      workspaceService = WorkspaceService(settingsService: settingsService);
      await workspaceService.addProjectFolder(
        projectAlphaDir.path,
        name: 'Alpha',
      );
      await workspaceService.addProjectFolder(
        projectBetaDir.path,
        name: 'Beta',
      );

      db = PolyglotDatabase.inMemory();
      eventBus = AgentStateEventBus();
      processRunner = _StubProcessRunner();
      autoCompletePrompts = true;
      receivedPrompts = <String>[];
      var entrySeq = 0;
      fakeEngine = FakeAcpdEngineBridge(
        autoEchoPrompt: false,
        onPrompt: (eng, sess, payload, corrId) async {
          final wireText = _extractWireText(payload);
          final displayText = (payload['prompt'] as String?) ?? wireText;
          receivedPrompts.add(wireText);
          final userEntry = <String, Object?>{
            'id': '${sess.id}-u-${++entrySeq}',
            'type': 'user_prompt',
            'timestamp': DateTime.now().toUtc().toIso8601String(),
            'text': displayText,
            if (payload['sourceSessionId'] is String)
              'sourceSessionId': payload['sourceSessionId'],
            if (payload['sourceSessionTitle'] is String)
              'sourceSessionTitle': payload['sourceSessionTitle'],
            if (payload['delegationDepth'] is num)
              'delegationDepth': (payload['delegationDepth']! as num).toInt(),
          };
          sess.entries.add(userEntry);
          sess.status = 'running';
          sess.activityState = 'thinking';
          eng.emitAck(corrId, {'detail': 'accepted', 'sessionId': sess.id});
          eng.emitDelta(sess.id, [
            {'op': 'entry_append', 'entry': userEntry},
            {
              'op': 'status_update',
              'status': 'running',
              'activityState': 'thinking',
            },
          ]);
          if (autoCompletePrompts) {
            await Future<void>.delayed(Duration.zero);
            eng.completeTurn(
              sess,
              assistantText: 'ACK: ${wireText.split('\n').last}',
            );
          }
        },
      );
      agentRegistry = AgentRegistry(
        processRunner: processRunner,
        settingsService: settingsService,
        database: db,
      )..attachAcpdEngineBridge(fakeEngine.bridge);

      nextDecision = null;
      recordedApprovalRequests.clear();

      late SessionManager managerRef;
      apiService = PolyglotLocalApiService(
        workspaceService: workspaceService,
        settingsService: settingsService,
        agentRegistry: agentRegistry,
        getSessionManager: () => managerRef,
        approvalHandler: (req) async {
          recordedApprovalRequests.add(req);
          return nextDecision ?? CrossSessionApprovalDecision.deny;
        },
      );
      apiServer = PolyglotLocalApiServer(delegate: apiService);
      await apiServer.ensureStarted();

      managerRef = SessionManager(
        processRunner: processRunner,
        eventBus: eventBus,
        database: db,
        agentRegistry: agentRegistry,
        acpdEngineBridge: fakeEngine.bridge,
        localApiServer: apiServer,
        shouldAttachLocalApiMcp: () => true,
      );
      sessionManager = managerRef;
      httpClient = HttpClient();
    });

    tearDown(() async {
      httpClient.close(force: true);
      await apiServer.close();
      apiService.dispose();
      await sessionManager.closeAll();
      sessionManager.dispose();
      fakeEngine.dispose();
      await eventBus.dispose();
      agentRegistry.dispose();
      workspaceService.dispose();
      settingsService.dispose();
      db.close();
      if (tempRoot.existsSync()) {
        await tempRoot.delete(recursive: true);
      }
    });

    test(
      'MCP polyglot_send_to_session dispatches with verified caller attribution, waits for turn, and persists provenance',
      () async {
        await settingsService.setCrossSessionSendPolicy(
          CrossSessionSendPolicy.allowAll,
        );
        final sessionA = sessionManager.createSession(
          profile: AgentPresets.agy(),
          workspacePath: projectAlphaDir.path,
          initialTitle: 'Coordinator Alpha',
        );
        final sessionB = sessionManager.createSession(
          profile: AgentPresets.agy(),
          workspacePath: projectBetaDir.path,
          initialTitle: 'Worker Beta',
          select: false,
        );

        // Verify session-scoped MCP config embeds caller sessionId in path.
        final mcpCfg = apiServer.mcpServerConfigForSession(sessionA.state.id);
        expect(mcpCfg, isNotNull);
        final mcpUrl = mcpCfg!['url']! as String;
        expect(mcpUrl, endsWith('/mcp/${Uri.encodeComponent(sessionA.state.id)}'));

        final result = await _callMcpTool(
          httpClient,
          mcpUrl,
          bearerToken: apiServer.authToken!,
          toolName: 'polyglot_send_to_session',
          arguments: <String, Object?>{
            'sessionId': sessionB.state.id,
            'prompt': 'Run schema validation',
            'waitForTurn': true,
            'timeoutSec': 10,
          },
        );

        expect(result['ok'], isTrue);
        expect(result['dispatched'], isTrue);
        expect(result['completed'], isTrue);
        expect(result['timedOut'], isFalse);
        expect(result['delegationDepth'], 1);
        expect(result['delegationChain'], <String>[sessionA.state.id]);
        expect(
          result['assistantReply'],
          contains('ACK: Run schema validation'),
        );

        // Target wire prompt carries structured cross-session provenance tag.
        expect(receivedPrompts, hasLength(1));
        expect(
          receivedPrompts.single,
          allOf(
            contains('<polyglot_cross_session_message'),
            contains('from_session_id="${sessionA.state.id}"'),
            contains('from_session_title="Coordinator Alpha"'),
            contains('depth="1"'),
            contains('Run schema validation'),
          ),
        );

        // Target UserPromptEntry persists provenance cleanly in SQLite.
        final userEntry = sessionB.state.entries
            .whereType<UserPromptEntry>()
            .single;
        expect(userEntry.isCrossSessionDispatched, isTrue);
        expect(userEntry.sourceSessionId, sessionA.state.id);
        expect(userEntry.sourceSessionTitle, 'Coordinator Alpha');
        expect(userEntry.delegationDepth, 1);

        final reloadedEntries = db.loadSessionEntries(sessionB.state.id);
        final reloadedPrompt = reloadedEntries
            .whereType<UserPromptEntry>()
            .single;
        expect(reloadedPrompt.sourceSessionId, sessionA.state.id);
        expect(reloadedPrompt.sourceSessionTitle, 'Coordinator Alpha');
        expect(reloadedPrompt.delegationDepth, 1);
      },
    );

    test(
      'enforces disabled toggle, approval policies, and avoids creating orphan session on deny',
      () async {
        final sessionA = sessionManager.createSession(
          profile: AgentPresets.agy(),
          workspacePath: projectAlphaDir.path,
          initialTitle: 'Alpha One',
        );
        final sessionA2 = sessionManager.createSession(
          profile: AgentPresets.agy(),
          workspacePath: projectAlphaDir.path,
          initialTitle: 'Alpha Two',
          select: false,
        );
        final sessionB = sessionManager.createSession(
          profile: AgentPresets.agy(),
          workspacePath: projectBetaDir.path,
          initialTitle: 'Beta One',
          select: false,
        );

        // 1. Master toggle disabled -> 403 disabled.
        await settingsService.setCrossSessionSendEnabled(false);
        final disabledResp = await apiService.sendToSession(
          sessionId: sessionA2.state.id,
          callerSessionId: sessionA.state.id,
          prompt: 'Should be blocked',
        );
        expect(disabledResp.statusCode, HttpStatus.forbidden);
        expect(disabledResp.body['code'], 'disabled');

        // 2. Re-enable with default `alwaysAsk` -> deny blocks & creates no orphan session.
        await settingsService.setCrossSessionSendEnabled(true);
        await settingsService.setCrossSessionSendPolicy(
          CrossSessionSendPolicy.alwaysAsk,
        );
        nextDecision = CrossSessionApprovalDecision.deny;
        final sessionCountBefore = sessionManager.sessions.length;
        final betaProject = workspaceService.resolveProjectForWorkspace(
          projectBetaDir.path,
        )!;
        final deniedCreate = await apiService.sendToSession(
          projectId: betaProject.id,
          title: 'Should Not Exist',
          callerSessionId: sessionA.state.id,
          prompt: 'Start task',
        );
        expect(deniedCreate.statusCode, HttpStatus.forbidden);
        expect(deniedCreate.body['denied'], isTrue);
        expect(sessionManager.sessions.length, sessionCountBefore);
        expect(recordedApprovalRequests.last.willCreateSession, isTrue);

        // 3. Approving with `allowSameProject` upgrades policy & auto-allows sibling in same Project.
        nextDecision = CrossSessionApprovalDecision.allowSameProject;
        final upgraded = await apiService.sendToSession(
          sessionId: sessionA2.state.id,
          callerSessionId: sessionA.state.id,
          prompt: 'Same-project task 1',
          waitForTurn: true,
        );
        expect(upgraded.isSuccess, isTrue);
        expect(
          settingsService.settings.crossSessionSendPolicy,
          CrossSessionSendPolicy.sameProjectAuto,
        );

        // Second same-project dispatch auto-allows without prompting again.
        final approvalsBeforeAuto = recordedApprovalRequests.length;
        final autoSameProject = await apiService.sendToSession(
          sessionId: sessionA2.state.id,
          callerSessionId: sessionA.state.id,
          prompt: 'Same-project task 2',
          waitForTurn: true,
        );
        expect(autoSameProject.isSuccess, isTrue);
        expect(recordedApprovalRequests.length, approvalsBeforeAuto);

        // Cross-project dispatch under `sameProjectAuto` STILL asks!
        nextDecision = CrossSessionApprovalDecision.allowOnce;
        final crossProject = await apiService.sendToSession(
          sessionId: sessionB.state.id,
          callerSessionId: sessionA.state.id,
          prompt: 'Cross-project task',
          waitForTurn: true,
        );
        expect(crossProject.isSuccess, isTrue);
        expect(recordedApprovalRequests.length, approvalsBeforeAuto + 1);
        expect(recordedApprovalRequests.last.isSameProject, isFalse);
      },
    );

    test(
      'fails closed when approval is required and no UI listener or handler is attached',
      () async {
        final headlessApi = PolyglotLocalApiService(
          workspaceService: workspaceService,
          settingsService: settingsService,
          agentRegistry: agentRegistry,
          getSessionManager: () => sessionManager,
        );
        addTearDown(headlessApi.dispose);

        final sessionA = sessionManager.createSession(
          profile: AgentPresets.agy(),
          workspacePath: projectAlphaDir.path,
          initialTitle: 'Alpha',
        );
        final sessionB = sessionManager.createSession(
          profile: AgentPresets.agy(),
          workspacePath: projectBetaDir.path,
          initialTitle: 'Beta',
          select: false,
        );

        final resp = await headlessApi.sendToSession(
          sessionId: sessionB.state.id,
          callerSessionId: sessionA.state.id,
          prompt: 'Must fail closed',
        );
        expect(resp.statusCode, HttpStatus.forbidden);
        expect(resp.body['code'], 'approval_required');
      },
    );

    test(
      'blocks self-dispatch, detects A -> B -> A cycles, and enforces max delegation depth',
      () async {
        await settingsService.setCrossSessionSendPolicy(
          CrossSessionSendPolicy.allowAll,
        );
        await settingsService.setCrossSessionMaxDepth(2);
        autoCompletePrompts = false;

        final sessionA = sessionManager.createSession(
          profile: AgentPresets.agy(),
          workspacePath: projectAlphaDir.path,
          initialTitle: 'Session A',
        );
        final sessionB = sessionManager.createSession(
          profile: AgentPresets.agy(),
          workspacePath: projectAlphaDir.path,
          initialTitle: 'Session B',
          select: false,
        );
        final sessionC = sessionManager.createSession(
          profile: AgentPresets.agy(),
          workspacePath: projectAlphaDir.path,
          initialTitle: 'Session C',
          select: false,
        );
        final sessionD = sessionManager.createSession(
          profile: AgentPresets.agy(),
          workspacePath: projectAlphaDir.path,
          initialTitle: 'Session D',
          select: false,
        );

        // Self-dispatch -> 400.
        final selfResp = await apiService.sendToSession(
          sessionId: sessionA.state.id,
          callerSessionId: sessionA.state.id,
          prompt: 'Loop to self',
        );
        expect(selfResp.statusCode, HttpStatus.badRequest);
        expect(selfResp.body['code'], 'self_dispatch');

        // Depth 1: A -> B (async, held open in-flight).
        final hop1 = await apiService.sendToSession(
          sessionId: sessionB.state.id,
          callerSessionId: sessionA.state.id,
          prompt: 'Hop 1',
        );
        expect(hop1.statusCode, HttpStatus.accepted);
        expect(hop1.body['delegationDepth'], 1);

        // Wait until B's fake process actually receives the prompt (so B is actively in-flight).
        await Future<void>.delayed(const Duration(milliseconds: 40));
        expect(sessionB.activeDelegationChain, <String>[sessionA.state.id]);

        // Cycle check: B -> A while B is running A's turn -> 409 cycle_detected!
        final cycleResp = await apiService.sendToSession(
          sessionId: sessionA.state.id,
          callerSessionId: sessionB.state.id,
          prompt: 'Ping pong back to A',
        );
        expect(cycleResp.statusCode, HttpStatus.conflict);
        expect(cycleResp.body['code'], 'cycle_detected');

        // Depth 2: B -> C (allowed since maxDepth == 2).
        final hop2 = await apiService.sendToSession(
          sessionId: sessionC.state.id,
          callerSessionId: sessionB.state.id,
          prompt: 'Hop 2',
        );
        expect(hop2.statusCode, HttpStatus.accepted);
        expect(hop2.body['delegationDepth'], 2);

        await Future<void>.delayed(const Duration(milliseconds: 40));
        expect(sessionC.activeDelegationChain, <String>[
          sessionA.state.id,
          sessionB.state.id,
        ]);

        // Depth 3: C -> D exceeds maxDepth == 2 -> 409 max_depth_exceeded!
        final hop3 = await apiService.sendToSession(
          sessionId: sessionD.state.id,
          callerSessionId: sessionC.state.id,
          prompt: 'Hop 3 too deep',
        );
        expect(hop3.statusCode, HttpStatus.conflict);
        expect(hop3.body['code'], 'max_depth_exceeded');
        expect(hop3.body['delegationDepth'], 3);
        expect(hop3.body['maxDelegationDepth'], 2);

        // Busy target with queueIfBusy=false -> 409 target_busy; queueIfBusy=true -> 202 queued.
        final busyReject = await apiService.sendToSession(
          sessionId: sessionB.state.id,
          callerSessionId: sessionD.state.id,
          prompt: 'Reject while busy',
          queueIfBusy: false,
        );
        expect(busyReject.statusCode, HttpStatus.conflict);
        expect(busyReject.body['code'], 'target_busy');

        final busyQueued = await apiService.sendToSession(
          sessionId: sessionB.state.id,
          callerSessionId: sessionD.state.id,
          prompt: 'Queue while busy',
          queueIfBusy: true,
        );
        expect(busyQueued.statusCode, HttpStatus.accepted);
        expect(busyQueued.body['queued'], isTrue);
        await Future<void>.delayed(const Duration(milliseconds: 30));
        expect(sessionB.state.queuedPrompts, hasLength(1));
        expect(
          sessionB.state.queuedPrompts.single.sourceSessionId,
          sessionD.state.id,
        );
        expect(
          sessionB.state.queuedPrompts.single.sourceSessionTitle,
          'Session D',
        );
      },
    );

    test(
      'REST POST /v1/sessions/{id}/messages and create-and-dispatch via projectId work end-to-end',
      () async {
        await settingsService.setCrossSessionSendPolicy(
          CrossSessionSendPolicy.allowAll,
        );
        final sessionA = sessionManager.createSession(
          profile: AgentPresets.agy(),
          workspacePath: projectAlphaDir.path,
          initialTitle: 'Alpha',
        );
        final sessionB = sessionManager.createSession(
          profile: AgentPresets.agy(),
          workspacePath: projectBetaDir.path,
          initialTitle: 'Beta',
          select: false,
        );

        final restResp = await _sendJson(
          httpClient,
          'POST',
          '${apiServer.baseUrl}/v1/sessions/${sessionB.state.id}/messages',
          bearerToken: apiServer.authToken!,
          payload: <String, Object?>{
            'prompt': 'Hello via REST',
            'fromSessionId': sessionA.state.id,
            'waitForTurn': true,
          },
        );
        expect(restResp.statusCode, HttpStatus.ok);
        expect(restResp.body['ok'], isTrue);
        expect(restResp.body['completed'], isTrue);
        expect(restResp.body['assistantReply'], contains('ACK: Hello via REST'));

        // Create-and-dispatch new sibling session in Beta project via MCP.
        final betaProject = workspaceService.resolveProjectForWorkspace(
          projectBetaDir.path,
        )!;
        final createdAndSent = await _callMcpTool(
          httpClient,
          '${apiServer.baseUrl}/mcp/${Uri.encodeComponent(sessionA.state.id)}',
          bearerToken: apiServer.authToken!,
          toolName: 'polyglot_send_to_session',
          arguments: <String, Object?>{
            'projectId': betaProject.id,
            'title': 'Spawned Worker',
            'prompt': 'Bootstrap new repo',
            'waitForTurn': true,
          },
        );
        expect(createdAndSent['ok'], isTrue);
        expect(createdAndSent['createdSession'], isTrue);
        expect(createdAndSent['completed'], isTrue);
        final createdSessionJson =
            (createdAndSent['session']! as Map<Object?, Object?>)
                .cast<String, Object?>();
        expect(createdSessionJson['title'], 'Spawned Worker');
      },
    );
  });
}
