import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot/agents/agent_registry.dart';
import 'package:polyglot/infra/json_store.dart';
import 'package:polyglot/infra/keyring/keyring_sidecar_service.dart';
import 'package:polyglot/infra/polyglot_local_api_server.dart';
import 'package:polyglot/services/app_settings.dart';
import 'package:polyglot/services/external_mcp_service.dart';
import 'package:polyglot/session/polyglot_db.dart';
import 'package:polyglot/session/session_manager.dart';
import 'package:polyglot_core/polyglot_core.dart';

import '../helpers/test_fakes.dart';

final class _MinimalDelegate extends PolyglotLocalApiDelegate {
  _MinimalDelegate({this.callerStateResolver});

  final McpCallerSessionState? Function({
    required String sessionId,
    String? branchId,
  })?
  callerStateResolver;

  @override
  String get appVersion => '1.0.0-test';

  @override
  McpCallerSessionState? resolveCallerSessionState({
    required String sessionId,
    String? branchId,
  }) => callerStateResolver?.call(sessionId: sessionId, branchId: branchId);

  @override
  Future<LocalApiResponse> addProject({
    required String path,
    String? name,
    bool createIfMissing = false,
    bool selectActive = false,
    bool pinned = false,
  }) async => const LocalApiResponse.ok(<String, Object?>{'ok': true});

  @override
  Future<LocalApiResponse> branchFanout({
    required String sessionId,
    required String prompt,
    required List<Map<String, Object?>> targets,
    String? anchorEntryId,
    bool? autoLand,
    String? returnPolicy,
    int fanoutDepth = 0,
    bool waitForCompletion = false,
    int? timeoutSec,
  }) async => const LocalApiResponse.ok(<String, Object?>{'ok': true});

  @override
  Future<LocalApiResponse> branchPeek({
    required String sessionId,
    String? branchId,
    String? sinceEntryId,
    bool includeSiblingSummaries = true,
    String? readBranchId,
  }) async => const LocalApiResponse.ok(<String, Object?>{'ok': true});

  @override
  Future<LocalApiResponse> branchReturn({
    required String sessionId,
    required String branchId,
    String? summary,
    bool disposeUpstream = true,
    bool switchAdopted = false,
    String? landedBy,
  }) async => const LocalApiResponse.ok(<String, Object?>{'ok': true});

  @override
  Future<LocalApiResponse> createSession({
    String? projectId,
    String? workspacePath,
    String? agentId,
    String? title,
    String? modelId,
    String? thoughtLevel,
    String? modeId,
    String? initialPrompt,
    String? reasoningEffort,
    bool bypassPermissions = false,
    String? callerNodeId,
    String? callerSessionId,
    bool? notifyParentOnComplete,
    bool select = true,
    bool createFolderIfMissing = false,
  }) async => const LocalApiResponse.ok(<String, Object?>{'ok': true});

  @override
  Future<LocalApiResponse> createWorktree({
    required String projectIdOrPath,
    String? branch,
    String? worktreePath,
    String? baseRef,
    bool createBranch = true,
    bool selectActive = false,
    String? kind,
    bool createIfMissing = false,
  }) async => const LocalApiResponse.ok(<String, Object?>{'ok': true});

  @override
  Future<LocalApiResponse> deleteSession({required String sessionId}) async =>
      const LocalApiResponse.ok(<String, Object?>{'ok': true});

  @override
  Future<LocalApiResponse> getSession({required String sessionId}) async =>
      const LocalApiResponse.ok(<String, Object?>{'ok': true});

  @override
  Map<String, Object?> healthMemoryMetrics() => const <String, Object?>{};

  @override
  Future<LocalApiResponse> listProjects({bool refreshWorktrees = false}) async =>
      const LocalApiResponse.ok(<String, Object?>{'ok': true});

  @override
  Future<LocalApiResponse> listSessions({
    String? projectId,
    String? workspacePath,
    bool? pinned,
    int? limit,
    bool allNodes = false,
  }) async => const LocalApiResponse.ok(<String, Object?>{'ok': true});

  @override
  Future<LocalApiResponse> listWorktrees({
    required String projectIdOrPath,
    bool refresh = true,
  }) async => const LocalApiResponse.ok(<String, Object?>{'ok': true});

  @override
  Future<LocalApiResponse> readSession({
    required String sessionId,
    int? tailTurns,
    int? fromEntry,
    int? maxEntries,
    bool includeThoughts = false,
    bool includeToolOutput = false,
    bool includePlan = true,
    bool includeDiffs = false,
    int? maxCharsPerEntry,
    String scope = 'mainline',
    String? branchId,
    String? callerNodeId,
    String? callerSessionId,
    bool isRemoteCaller = false,
  }) async => const LocalApiResponse.ok(<String, Object?>{'ok': true});

  @override
  Future<LocalApiResponse> readSessionDiffs({
    required String sessionId,
    bool includeContent = false,
    int? maxCharsPerDiff,
  }) async => const LocalApiResponse.ok(<String, Object?>{'ok': true});

  @override
  Future<LocalApiResponse> reapIdleSessions({
    bool includeActive = false,
    bool unloadCold = true,
    bool forceEligibleNow = true,
  }) async => const LocalApiResponse.ok(<String, Object?>{'ok': true});

  @override
  Future<LocalApiResponse> removeProject({required String idOrPath}) async =>
      const LocalApiResponse.ok(<String, Object?>{'ok': true});

  @override
  Future<LocalApiResponse> searchSessions({
    required String query,
    String? projectId,
    int? limit,
    String scope = 'mainline',
    String? branchId,
    bool allNodes = false,
    String? callerSessionId,
  }) async => const LocalApiResponse.ok(<String, Object?>{'ok': true});

  @override
  Future<LocalApiResponse> sendToSession({
    String? sessionId,
    String? projectId,
    String? workspacePath,
    String? agentId,
    String? title,
    required String prompt,
    bool? effectiveBypassPermissions,
    String? callerNodeId,
    String? callerSessionId,
    bool? notifyParentOnComplete,
    String? dispatchId,
    bool waitForTurn = false,
    int? timeoutSec,
    bool queueIfBusy = true,
    bool select = false,
    bool isRemoteCaller = false,
  }) async => const LocalApiResponse.ok(<String, Object?>{'ok': true});

  @override
  Future<LocalApiResponse> setChainOfThoughtVisibility({bool? visible}) async =>
      const LocalApiResponse.ok(<String, Object?>{'ok': true});

  @override
  Future<LocalApiResponse> updateProject({
    required String idOrPath,
    String? name,
    bool clearName = false,
    bool? pinned,
  }) async => const LocalApiResponse.ok(<String, Object?>{'ok': true});

  @override
  Future<LocalApiResponse> updateSession({
    required String sessionId,
    String? title,
    bool? pinned,
    String? workspacePath,
    bool? select,
  }) async => const LocalApiResponse.ok(<String, Object?>{'ok': true});
}

final class _FakeGatewayClient implements KeyringGatewayClient {
  KeyringSearchToolsRequest? lastSearch;
  final List<KeyringCallerContext> seenCallers = <KeyringCallerContext>[];
  final List<String> issuedDigests = <String>[];
  final Map<String, KeyringConnectorSummary> connectorsById =
      <String, KeyringConnectorSummary>{};
  final List<KeyringUpsertConnectorRequest> upsertCalls =
      <KeyringUpsertConnectorRequest>[];
  bool requireApprovalFirst = false;

  @override
  Future<KeyringSearchToolsResult> searchExternalTools(
    KeyringSearchToolsRequest request,
  ) async {
    lastSearch = request;
    return KeyringSearchToolsResult(
      tools: <KeyringToolDescriptor>[
        KeyringToolDescriptor(
          connectorId: 'acme-issues',
          connectorName: 'Acme Issues',
          name: 'list_tickets',
          description: 'List project tickets',
          inputSchema: const <String, Object?>{'type': 'object'},
          annotations: const KeyringToolAnnotations(readOnlyHint: true),
        ),
      ],
      totalMatched: 1,
    );
  }

  @override
  Future<KeyringCallToolOutcome> callExternalTool({
    required KeyringCallerContext caller,
    required String connectorId,
    required String toolName,
    Map<String, Object?> arguments = const <String, Object?>{},
  }) async {
    seenCallers.add(caller);
    if (requireApprovalFirst && caller.approvalToken == null) {
      return const KeyringCallToolApprovalRequired(
        challenge: KeyringApprovalChallenge(
          connectorId: 'acme-issues',
          toolName: 'create_ticket',
          destructive: false,
          summary: 'Create ticket in Acme Issues',
          bindingDigest: 'sha256:ticket-1',
        ),
      );
    }
    return KeyringCallToolCompleted(
      content: const <Object?>[
        <String, Object?>{'type': 'text', 'text': 'ticket-created'},
      ],
      structuredContent: const <String, Object?>{'ticketId': 'ACME-1'},
    );
  }

  @override
  Future<String> issueApprovalToken(String bindingDigest) async {
    issuedDigests.add(bindingDigest);
    return 'one-time-token-999';
  }

  @override
  Future<void> close() async {}

  @override
  Future<KeyringConnectorSummary> completeOAuthCallback({
    required String state,
    required String code,
    String? iss,
  }) => throw UnimplementedError();

  @override
  Future<KeyringDeleteConnectorResult> deleteConnector(String connectorId) =>
      throw UnimplementedError();

  @override
  Future<List<KeyringConnectorSummary>> listConnectors() async =>
      connectorsById.values.toList(growable: false);

  @override
  Future<KeyringOAuthStatusResult> oauthStatus(String state) =>
      throw UnimplementedError();

  @override
  Future<KeyringRevokeOutcome> revokeConnector(String connectorId) =>
      throw UnimplementedError();

  @override
  Future<KeyringConnectorSummary> setApiKey({
    required String connectorId,
    required String apiKey,
  }) => throw UnimplementedError();

  @override
  Future<KeyringConnectorSummary> setPolicy({
    required String connectorId,
    required KeyringPermissionPolicy policy,
  }) => throw UnimplementedError();

  @override
  Future<KeyringOAuthStartResult> startOAuth(String connectorId) =>
      throw UnimplementedError();

  @override
  Future<KeyringSyncCatalogResult> syncCatalog(String connectorId) =>
      throw UnimplementedError();

  @override
  Future<KeyringUpsertConnectorResult> upsertConnector(
    KeyringUpsertConnectorRequest request,
  ) async {
    upsertCalls.add(request);
    final existing = connectorsById[request.id];
    final now = DateTime.utc(2026, 2, 1);
    final invalidated =
        existing != null &&
        (existing.config.endpointUrl != request.endpointUrl ||
            existing.config.authMode != request.authMode);
    final summary = KeyringConnectorSummary(
      config: KeyringConnectorConfig(
        id: request.id,
        name: request.name,
        endpointUrl: request.endpointUrl,
        authMode: request.authMode,
        policy: request.policy,
        apiKeyHeaderName: request.apiKeyHeaderName,
        apiKeyPrefix: request.apiKeyPrefix,
        oauthScopes: request.oauthScopes,
        staticClientId: request.staticClientId,
        credentialEpoch: existing == null
            ? 1
            : (invalidated
                  ? existing.config.credentialEpoch + 1
                  : existing.config.credentialEpoch),
        createdAt: existing?.config.createdAt ?? now,
        updatedAt: now,
      ),
      authStatus: (existing == null || invalidated)
          ? KeyringAuthStatus.unauthenticated
          : existing.authStatus,
      expiresAt: invalidated ? null : existing?.expiresAt,
      cachedToolCount: invalidated ? 0 : (existing?.cachedToolCount ?? 0),
    );
    connectorsById[request.id] = summary;
    return KeyringUpsertConnectorResult(
      connector: summary,
      credentialsInvalidated: invalidated,
    );
  }

  @override
  Future<KeyringVaultStatus> vaultStatus() async => KeyringVaultStatus(
    backendId: 'windows-dpapi-v1',
    securityLevel: KeyringSecurityLevel.windowsDpapi,
    keyId: 'kek-test-001',
    connectorCount: connectorsById.length,
  );
}

final class _FakeIOSink implements IOSink {
  final Completer<void> _done = Completer<void>();

  @override
  Encoding encoding = utf8;

  @override
  void add(List<int> data) {}

  @override
  void addError(Object error, [StackTrace? stackTrace]) {}

  @override
  Future<dynamic> addStream(Stream<List<int>> stream) async {}

  @override
  Future<void> close() async {
    if (!_done.isCompleted) _done.complete();
  }

  @override
  Future<void> get done => _done.future;

  @override
  Future<void> flush() async {}

  @override
  void write(Object? object) {}

  @override
  void writeAll(Iterable<dynamic> objects, [String separator = '']) {}

  @override
  void writeCharCode(int charCode) {}

  @override
  void writeln([Object? object = '']) {}
}

final class _FakeSidecarProcess implements Process {
  final StreamController<List<int>> _stdout = StreamController<List<int>>();
  final StreamController<List<int>> _stderr = StreamController<List<int>>();
  final _FakeIOSink _stdin = _FakeIOSink();
  final Completer<int> _exitCode = Completer<int>();

  _FakeSidecarProcess() {
    unawaited(
      _stdin.done.then((_) {
        if (!_exitCode.isCompleted) _exitCode.complete(0);
      }),
    );
  }

  void emitStderr(String line) => _stderr.add(utf8.encode('$line\n'));

  @override
  Future<int> get exitCode => _exitCode.future;

  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    if (!_exitCode.isCompleted) _exitCode.complete(0);
    return true;
  }

  @override
  int get pid => 51515;

  @override
  Stream<List<int>> get stderr => _stderr.stream;

  @override
  IOSink get stdin => _stdin;

  @override
  Stream<List<int>> get stdout => _stdout.stream;
}

Future<Map<String, Object?>> _postRpc(
  HttpClient client,
  PolyglotLocalApiServer server,
  String path,
  Map<String, Object?> payload,
) async {
  final req = await client.postUrl(Uri.parse('${server.baseUrl}$path'));
  req.headers.set(
    HttpHeaders.authorizationHeader,
    'Bearer ${server.authToken}',
  );
  req.headers.contentType = ContentType.json;
  req.write(jsonEncode(payload));
  final resp = await req.close();
  expect(resp.statusCode, HttpStatus.ok);
  final raw = await utf8.decoder.bind(resp).join();
  return (jsonDecode(raw) as Map<Object?, Object?>).cast<String, Object?>();
}

Map<String, Object?> _decodeToolBody(Map<String, Object?> rpcResp) {
  final result = (rpcResp['result']! as Map<Object?, Object?>)
      .cast<String, Object?>();
  final content = (result['content']! as List<Object?>);
  final text = ((content.first! as Map<Object?, Object?>)['text']! as String);
  return (jsonDecode(text) as Map<Object?, Object?>).cast<String, Object?>();
}

void main() {
  group('PolyglotLocalApiServer external MCP tools (PLG-9)', () {
    test(
      'exposes exact PLG-8 schemas and executes search/call with host CallerContext and approval replay',
      () async {
        final fakeGateway = _FakeGatewayClient()..requireApprovalFirst = true;
        final dispatcher = ExternalMcpGatewayDispatcher(
          dataClient: fakeGateway,
          controlClient: fakeGateway,
        );
        final remoteForwarded = <String>[];
        var approvalPrompts = 0;

        final server = PolyglotLocalApiServer(
          delegate: _MinimalDelegate(
            callerStateResolver: ({
              required sessionId,
              branchId,
            }) => McpCallerSessionState(
              providerId: 'codex',
              bypassPermissions: sessionId == 'sess-bypass',
              readOnly: branchId != null && branchId.trim().isNotEmpty,
            ),
          ),
          mcpProtocolSpecProvider: () => null,
        )
          ..attachRemoteMcpBridge(
            onForwardRemoteMcpTool: ({
              required nodeId,
              required toolName,
              required args,
              callerSessionId,
              delegationChain = const <String>[],
            }) async {
              remoteForwarded.add('$nodeId:$toolName');
              return const LocalApiResponse.ok(<String, Object?>{'ok': true});
            },
            onListRemoteNodes: () => const <String, Object?>{'ok': true},
            getLocalNodeId: () => 'desktop-node-1',
          )
          ..attachExternalMcpBridge(
            McpExternalKeyringBinding(
              getDispatcher: () => dispatcher,
              onApprovalRequired: ({required challenge, callerSessionId}) async {
                approvalPrompts++;
                expect(callerSessionId, 'sess-std');
                expect(challenge.bindingDigest, 'sha256:ticket-1');
                return true;
              },
            ),
          );
        await server.ensureStarted();
        addTearDown(server.close);

        final client = HttpClient();
        addTearDown(() => client.close(force: true));

        // 1. tools/list exposes exact PLG-8/PLG-9 schemas without apiKey/nodeId/bypassPermissions/approvalToken.
        final listResp = await _postRpc(client, server, '/mcp/sess-std', const {
          'jsonrpc': '2.0',
          'id': 1,
          'method': 'tools/list',
        });
        final tools = ((listResp['result']! as Map)['tools']! as List<Object?>)
            .cast<Map<Object?, Object?>>();
        final searchTool = tools.firstWhere(
          (t) => t['name'] == kToolExternalMcpSearch,
        );
        final callTool = tools.firstWhere(
          (t) => t['name'] == kToolExternalMcpCall,
        );
        final configureTool = tools.firstWhere(
          (t) => t['name'] == kToolExternalMcpConfigure,
        );

        final searchSchema =
            (searchTool['inputSchema']! as Map<Object?, Object?>);
        final searchProps =
            (searchSchema['properties']! as Map<Object?, Object?>);
        expect(searchSchema['additionalProperties'], isFalse);
        expect(searchProps.containsKey('nodeId'), isFalse);
        expect(searchProps.containsKey('bypassPermissions'), isFalse);
        expect(searchProps.containsKey('approvalToken'), isFalse);

        final callSchema = (callTool['inputSchema']! as Map<Object?, Object?>);
        final callProps = (callSchema['properties']! as Map<Object?, Object?>);
        expect(callSchema['additionalProperties'], isFalse);
        expect(callProps.containsKey('nodeId'), isFalse);
        expect(callProps.containsKey('bypassPermissions'), isFalse);
        expect(callProps.containsKey('approvalToken'), isFalse);

        final configureSchema =
            (configureTool['inputSchema']! as Map<Object?, Object?>);
        final configureProps =
            (configureSchema['properties']! as Map<Object?, Object?>);
        expect(configureSchema['additionalProperties'], isFalse);
        for (final forbidden in <String>[
          'apiKey',
          'nodeId',
          'bypassPermissions',
          'approvalToken',
          'sessionId',
          'plane',
        ]) {
          expect(configureProps.containsKey(forbidden), isFalse);
        }

        // 2. polyglot_external_mcp_search passes host-verified CallerContext.
        final searchRpc = await _postRpc(client, server, '/mcp/sess-std', const {
          'jsonrpc': '2.0',
          'id': 2,
          'method': 'tools/call',
          'params': <String, Object?>{
            'name': kToolExternalMcpSearch,
            'arguments': <String, Object?>{'query': 'tickets'},
          },
        });
        expect((searchRpc['result']! as Map)['isError'], isFalse);
        expect(fakeGateway.lastSearch?.caller.nodeId, 'desktop-node-1');
        expect(fakeGateway.lastSearch?.caller.sessionId, 'sess-std');
        expect(fakeGateway.lastSearch?.caller.providerId, 'codex');
        expect(fakeGateway.lastSearch?.caller.bypassPermissions, isFalse);

        // 3. Spoofed nodeId is rejected locally (never forwarded remotely).
        final spoofRpc = await _postRpc(client, server, '/mcp/sess-std', const {
          'jsonrpc': '2.0',
          'id': 3,
          'method': 'tools/call',
          'params': <String, Object?>{
            'name': kToolExternalMcpCall,
            'arguments': <String, Object?>{
              'connectorId': 'acme-issues',
              'toolName': 'create_ticket',
              'nodeId': 'remote-peer-node',
            },
          },
        });
        expect((spoofRpc['result']! as Map)['isError'], isTrue);
        expect(_decodeToolBody(spoofRpc)['code'], 'invalid_request');
        expect(remoteForwarded, isEmpty);

        // 4. polyglot_external_mcp_call executes approval replay once on approval_required.
        final callRpc = await _postRpc(client, server, '/mcp/sess-std', const {
          'jsonrpc': '2.0',
          'id': 4,
          'method': 'tools/call',
          'params': <String, Object?>{
            'name': kToolExternalMcpCall,
            'arguments': <String, Object?>{
              'connectorId': 'acme-issues',
              'toolName': 'create_ticket',
              'arguments': <String, Object?>{'title': 'Fix bug'},
            },
          },
        });
        expect((callRpc['result']! as Map)['isError'], isFalse);
        expect(approvalPrompts, 1);
        expect(fakeGateway.issuedDigests, equals(<String>['sha256:ticket-1']));
        expect(fakeGateway.seenCallers, hasLength(2));
        expect(fakeGateway.seenCallers[0].approvalToken, isNull);
        expect(fakeGateway.seenCallers[1].approvalToken, 'one-time-token-999');
        final callBody = _decodeToolBody(callRpc);
        expect(callBody['structured_content'], equals({'ticketId': 'ACME-1'}));

        // 5. Spoofed nodeId on polyglot_external_mcp_configure is rejected locally
        // (never forwarded remotely) and inbound remote executeLocalMcpTool returns null.
        final spoofConfigureRpc = await _postRpc(
          client,
          server,
          '/mcp/sess-bypass',
          const {
            'jsonrpc': '2.0',
            'id': 5,
            'method': 'tools/call',
            'params': <String, Object?>{
              'name': kToolExternalMcpConfigure,
              'arguments': <String, Object?>{
                'id': 'acme-docs',
                'name': 'Acme Docs',
                'endpointUrl': 'https://docs.example.com/mcp',
                'authMode': 'oauth21',
                'nodeId': 'remote-peer-node',
              },
            },
          },
        );
        expect((spoofConfigureRpc['result']! as Map)['isError'], isTrue);
        expect(_decodeToolBody(spoofConfigureRpc)['code'], 'invalid_request');
        expect(remoteForwarded, isEmpty);

        final remoteRelayAttempt = await server.mcpRouter.invokeToolDirect(
          toolName: kToolExternalMcpConfigure,
          args: const <String, Object?>{
            'id': 'acme-docs',
            'name': 'Acme Docs',
            'endpointUrl': 'https://docs.example.com/mcp',
            'authMode': 'oauth21',
          },
          context: const McpCallContext(
            callerNodeId: 'remote-peer',
            callerSessionId: 'sess-remote',
            allowRemoteRouting: false,
          ),
        );
        expect(remoteRelayAttempt?.statusCode, HttpStatus.forbidden);

        // 6. Local polyglot_external_mcp_configure succeeds under bypassPermissions: true.
        final configureRpc = await _postRpc(
          client,
          server,
          '/mcp/sess-bypass',
          const {
            'jsonrpc': '2.0',
            'id': 6,
            'method': 'tools/call',
            'params': <String, Object?>{
              'name': kToolExternalMcpConfigure,
              'arguments': <String, Object?>{
                'id': 'acme-docs',
                'name': 'Acme Docs',
                'endpointUrl': 'https://docs.example.com/mcp',
                'authMode': 'oauth21',
              },
            },
          },
        );
        expect((configureRpc['result']! as Map)['isError'], isFalse);
        final configureBody = _decodeToolBody(configureRpc);
        expect(configureBody['created'], isTrue);
        expect(configureBody['nextStep'], contains('Authorize'));
        expect(fakeGateway.connectorsById.containsKey('acme-docs'), isTrue);
      },
    );

    test(
      'ExternalMcpService wires controlClient and auto-refreshes connectors after polyglot_external_mcp_configure',
      () async {
        final tmp = Directory.systemTemp.createTempSync('polyglot_ext_cfg_');
        addTearDown(() {
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });

        final fakeBin = File(
          p.join(
            tmp.path,
            Platform.isWindows ? 'polyglot-keyring.exe' : 'polyglot-keyring',
          ),
        )..writeAsStringSync('stub');
        final dataDir = p.join(tmp.path, 'keyring');
        final fakeGateway = _FakeGatewayClient();
        final fakeProc = _FakeSidecarProcess();

        final sidecar = KeyringSidecarService(
          dataDirPath: dataDir,
          environment: <String, String>{
            'POLYGLOT_KEYRING_BIN': fakeBin.path,
            'PATH': '',
          },
          resolvedExecutablePath: p.join(tmp.path, 'bin', 'polyglot'),
          processStarter: (executable, arguments, {environment}) async {
            Directory(dataDir).createSync(recursive: true);
            File(p.join(dataDir, 'loopback.token')).writeAsStringSync(
              'ephemeral-token-e2e\n',
            );
            scheduleMicrotask(() {
              fakeProc.emitStderr(
                'polyglot-keyring loopback HTTP listening on http://127.0.0.1:49200',
              );
            });
            return fakeProc;
          },
          clientFactory: (uri, token) => (
            controlClient: fakeGateway,
            dataClient: fakeGateway,
          ),
        );

        final settingsService = SettingsService(
          store: JsonStore(filePath: p.join(tmp.path, 'settings.json')),
        );
        await settingsService.load();
        final database = PolyglotDatabase.inMemory();
        final agentRegistry = AgentRegistry(
          processRunner: const NoopProcessRunner(),
          settingsService: settingsService,
          database: database,
        );
        final eventBus = AgentStateEventBus();
        final sessionManager = SessionManager(
          processRunner: const NoopProcessRunner(),
          eventBus: eventBus,
          database: database,
          agentRegistry: agentRegistry,
        );

        final seenApprovals = <PendingExternalMcpApproval>[];
        final externalMcpService = ExternalMcpService(
          sidecar: sidecar,
          getSessionManager: () => sessionManager,
          approvalHandler: (pending) async {
            seenApprovals.add(pending);
            return true;
          },
        );
        final server = PolyglotLocalApiServer(
          delegate: _MinimalDelegate(),
          mcpProtocolSpecProvider: () => null,
        )..attachExternalMcpBridge(
          externalMcpService.buildLocalApiBridgeBinding(),
        );

        addTearDown(() async {
          await server.close();
          externalMcpService.dispose();
          await sidecar.stop();
          sidecar.dispose();
          await sessionManager.closeAll();
          sessionManager.dispose();
          await eventBus.dispose();
          agentRegistry.dispose();
          database.close();
          settingsService.dispose();
        });

        await server.ensureStarted();
        await externalMcpService.startInBackground();
        expect(externalMcpService.connectors, isEmpty);

        final client = HttpClient();
        addTearDown(() => client.close(force: true));

        // Agent configures a new API-key connector with trailing-space prefix.
        final configureRpc = await _postRpc(
          client,
          server,
          '/mcp/sess-live-1',
          const {
            'jsonrpc': '2.0',
            'id': 1,
            'method': 'tools/call',
            'params': <String, Object?>{
              'name': kToolExternalMcpConfigure,
              'arguments': <String, Object?>{
                'id': 'acme-notes',
                'name': 'Acme Notes',
                'endpointUrl': 'https://notes.example.com/mcp',
                'authMode': 'api_key',
                'apiKeyHeaderName': 'Authorization',
                'apiKeyPrefix': 'Token ',
              },
            },
          },
        );

        expect((configureRpc['result']! as Map)['isError'], isFalse);
        expect(seenApprovals, hasLength(1));
        expect(seenApprovals.single.configureChallenge, isNotNull);
        expect(seenApprovals.single.configureChallenge!.connectorId, 'acme-notes');

        // ExternalMcpService auto-refreshed via onConfigured without manual Refresh.
        expect(externalMcpService.connectors, hasLength(1));
        final configured = externalMcpService.connectors.single;
        expect(configured.config.id, 'acme-notes');
        expect(configured.config.name, 'Acme Notes');
        expect(configured.config.apiKeyPrefix, 'Token ');
        expect(configured.authStatus, KeyringAuthStatus.unauthenticated);
        expect(externalMcpService.vaultStatus?.connectorCount, 1);

        // High-risk endpointUrl update sets credentialsWillBeInvalidated & destructive card flag.
        final updateRpc = await _postRpc(
          client,
          server,
          '/mcp/sess-live-1',
          const {
            'jsonrpc': '2.0',
            'id': 2,
            'method': 'tools/call',
            'params': <String, Object?>{
              'name': kToolExternalMcpConfigure,
              'arguments': <String, Object?>{
                'id': 'acme-notes',
                'name': 'Acme Notes',
                'endpointUrl': 'https://notes-v2.example.com/mcp',
                'authMode': 'api_key',
              },
            },
          },
        );
        expect((updateRpc['result']! as Map)['isError'], isFalse);
        expect(seenApprovals, hasLength(2));
        expect(
          seenApprovals.last.configureChallenge!.credentialsWillBeInvalidated,
          isTrue,
        );
        expect(seenApprovals.last.challenge.destructive, isTrue);
        expect(
          externalMcpService.connectors.single.config.endpointUrl,
          'https://notes-v2.example.com/mcp',
        );
      },
    );

    test('returns 503 vault_unavailable cleanly when keyring dispatcher is null', () async {
      final server = PolyglotLocalApiServer(
        delegate: _MinimalDelegate(),
        mcpProtocolSpecProvider: () => null,
      )..attachExternalMcpBridge(
        McpExternalKeyringBinding(
          getDispatcher: () => null,
          getUnavailableMessage: () => 'polyglot-keyring binary missing',
        ),
      );
      await server.ensureStarted();
      addTearDown(server.close);

      final client = HttpClient();
      addTearDown(() => client.close(force: true));

      final resp = await _postRpc(client, server, '/mcp/sess-1', const {
        'jsonrpc': '2.0',
        'id': 1,
        'method': 'tools/call',
        'params': <String, Object?>{
          'name': kToolExternalMcpSearch,
          'arguments': <String, Object?>{'query': 'docs'},
        },
      });
      expect((resp['result']! as Map)['isError'], isTrue);
      final body = _decodeToolBody(resp);
      expect(body['code'], 'vault_unavailable');
      expect(body['error'], contains('polyglot-keyring binary missing'));
    });
  });
}
