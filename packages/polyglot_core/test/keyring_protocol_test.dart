import 'dart:convert';
import 'dart:io';

import 'package:polyglot_core/polyglot_core.dart';
import 'package:test/test.dart';

final class _FakeKeyringGateway implements KeyringGatewayClient {
  final List<KeyringSearchToolsRequest> searchCalls =
      <KeyringSearchToolsRequest>[];
  final List<
    ({
      KeyringCallerContext caller,
      String connectorId,
      String toolName,
      Map<String, Object?> arguments,
    })
  >
  toolCalls =
      <
        ({
          KeyringCallerContext caller,
          String connectorId,
          String toolName,
          Map<String, Object?> arguments,
        })
      >[];
  final List<String> issuedDigests = <String>[];
  final Map<String, KeyringConnectorSummary> connectorsById =
      <String, KeyringConnectorSummary>{};
  final List<KeyringUpsertConnectorRequest> upsertCalls =
      <KeyringUpsertConnectorRequest>[];

  KeyringSearchToolsResult nextSearchResult = KeyringSearchToolsResult(
    tools: <KeyringToolDescriptor>[
      KeyringToolDescriptor(
        connectorId: 'demo-tracker',
        connectorName: 'Demo Tracker',
        name: 'list_items',
        description: 'Lists items in a project',
        inputSchema: const <String, Object?>{
          'type': 'object',
          'properties': <String, Object?>{},
        },
        annotations: const KeyringToolAnnotations(readOnlyHint: true),
      ),
    ],
    totalMatched: 1,
  );

  KeyringCallToolOutcome Function(
    KeyringCallerContext caller,
    String connectorId,
    String toolName,
    Map<String, Object?> arguments,
  )?
  onCallTool;

  String nextApprovalToken = 'tok-once-1234';

  @override
  Future<KeyringSearchToolsResult> searchExternalTools(
    KeyringSearchToolsRequest request,
  ) async {
    searchCalls.add(request);
    return nextSearchResult;
  }

  @override
  Future<KeyringCallToolOutcome> callExternalTool({
    required KeyringCallerContext caller,
    required String connectorId,
    required String toolName,
    Map<String, Object?> arguments = const <String, Object?>{},
  }) async {
    toolCalls.add((
      caller: caller,
      connectorId: connectorId,
      toolName: toolName,
      arguments: Map<String, Object?>.of(arguments),
    ));
    if (onCallTool != null) {
      return onCallTool!(caller, connectorId, toolName, arguments);
    }
    return KeyringCallToolCompleted(
      content: const <Object?>[
        <String, Object?>{'type': 'text', 'text': 'ok'},
      ],
    );
  }

  @override
  Future<String> issueApprovalToken(String bindingDigest) async {
    issuedDigests.add(bindingDigest);
    return nextApprovalToken;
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
  Future<KeyringVaultStatus> vaultStatus() => throw UnimplementedError();
}

void main() {
  group('keyring_protocol_types exact wire contract', () {
    test(
      'parses CallToolOutcome::Completed with exact snake_case is_error and structured_content',
      () {
        final outcome = KeyringCallToolOutcome.fromJson(<String, Object?>{
          'status': 'completed',
          'content': <Object?>[
            <String, Object?>{'type': 'text', 'text': 'upstream failed'},
          ],
          'structured_content': <String, Object?>{'reason': 'quota'},
          'is_error': true,
        });

        expect(outcome, isA<KeyringCallToolCompleted>());
        final completed = outcome as KeyringCallToolCompleted;
        expect(completed.isError, isTrue);
        expect(completed.structuredContent, equals({'reason': 'quota'}));
        expect(completed.content, hasLength(1));

        final reserialized = completed.toJson();
        expect(reserialized['status'], 'completed');
        expect(reserialized['is_error'], isTrue);
        expect(reserialized['structured_content'], equals({'reason': 'quota'}));
        expect(reserialized.containsKey('isError'), isFalse);
        expect(reserialized.containsKey('structuredContent'), isFalse);
      },
    );

    test(
      'does not accept camelCase fallback for is_error or structured_content',
      () {
        final outcome = KeyringCallToolOutcome.fromJson(<String, Object?>{
          'status': 'completed',
          'content': const <Object?>[],
          'isError': true,
          'structuredContent': <String, Object?>{'ignored': true},
        }) as KeyringCallToolCompleted;

        // First-party contract is snake_case; camelCase keys are ignored.
        expect(outcome.isError, isFalse);
        expect(outcome.structuredContent, isNull);
      },
    );

    test(
      'rejects ApprovalChallenge when required boolean destructive is missing or mistyped',
      () {
        expect(
          () => KeyringCallToolOutcome.fromJson(<String, Object?>{
            'status': 'approval_required',
            'challenge': <String, Object?>{
              'connectorId': 'demo-tracker',
              'toolName': 'delete_item',
              'summary': 'Deletes item #42',
              'bindingDigest': 'sha256:abc',
            },
          }),
          throwsFormatException,
        );

        expect(
          () => KeyringApprovalChallenge.fromJson(<String, Object?>{
            'connectorId': 'demo-tracker',
            'toolName': 'delete_item',
            'destructive': 'yes',
            'summary': 'Deletes item #42',
            'bindingDigest': 'sha256:abc',
          }),
          throwsFormatException,
        );

        final parsed = KeyringCallToolOutcome.fromJson(<String, Object?>{
          'status': 'approval_required',
          'challenge': <String, Object?>{
            'connectorId': 'demo-tracker',
            'toolName': 'delete_item',
            'destructive': true,
            'summary': 'Deletes item #42',
            'bindingDigest': 'sha256:abc',
          },
        });
        expect(parsed, isA<KeyringCallToolApprovalRequired>());
        final challenge =
            (parsed as KeyringCallToolApprovalRequired).challenge;
        expect(challenge.destructive, isTrue);
        expect(challenge.bindingDigest, 'sha256:abc');
      },
    );

    test('redacts approvalToken in KeyringCallerContext.toString()', () {
      const ctx = KeyringCallerContext(
        nodeId: 'node-1',
        sessionId: 'sess-1',
        approvalToken: 'super-secret-approval-token',
      );
      expect(ctx.toString(), isNot(contains('super-secret-approval-token')));
      expect(ctx.toString(), contains('[REDACTED]'));
    });

    test('parses VaultStatus, ConnectorSummary, OAuthStatus, and RevokeOutcome', () {
      final vault = KeyringVaultStatus.fromJson(<String, Object?>{
        'backendId': 'windows-dpapi-v1',
        'securityLevel': 'windows_dpapi',
        'keyId': 'kek-001',
        'connectorCount': 2,
      });
      expect(vault.securityLevel, KeyringSecurityLevel.windowsDpapi);
      expect(vault.connectorCount, 2);

      final summary = KeyringConnectorSummary.fromJson(<String, Object?>{
        'config': <String, Object?>{
          'id': 'acme-docs',
          'name': 'Acme Docs',
          'endpointUrl': 'https://mcp.example.com/v1',
          'authMode': 'oauth21',
          'policy': 'read_only',
          'oauthScopes': <String>['read', 'write'],
          'credentialEpoch': 3,
          'createdAt': '2026-01-01T00:00:00Z',
          'updatedAt': '2026-01-02T00:00:00Z',
        },
        'authStatus': 'refreshable',
        'expiresAt': '2026-01-03T00:00:00Z',
        'cachedToolCount': 7,
      });
      expect(summary.config.authMode, KeyringAuthMode.oauth21);
      expect(summary.config.policy, KeyringPermissionPolicy.readOnly);
      expect(summary.authStatus, KeyringAuthStatus.refreshable);
      expect(summary.cachedToolCount, 7);

      final oauth = KeyringOAuthStatusResult.fromJson(<String, Object?>{
        'state': 'st-1',
        'connectorId': 'acme-docs',
        'status': 'failed',
        'error': <String, Object?>{
          'code': 'oauth_error',
          'message': 'callback timed out',
        },
      });
      expect(oauth.status, KeyringOAuthFlowStatus.failed);
      expect(oauth.error?.code, 'oauth_error');

      final revoke = KeyringRevokeOutcome.fromJson(<String, Object?>{
        'connectorId': 'acme-docs',
        'localCleared': true,
        'remoteRevoked': false,
        'remoteNote': 'no revocation endpoint',
      });
      expect(revoke.localCleared, isTrue);
      expect(revoke.remoteRevoked, isFalse);
    });
  });

  group('LoopbackHttpKeyringClient transport & plane isolation', () {
    test('routes Control to /v1/control and Data to /v1/data with Bearer auth and no Origin', () async {
      final observed = <({String path, String? auth, String? origin, Map<String, Object?> body})>[];
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      server.listen((HttpRequest req) async {
        final raw = await utf8.decoder.bind(req).join();
        final decoded = (jsonDecode(raw) as Map<Object?, Object?>).cast<String, Object?>();
        observed.add((
          path: req.uri.path,
          auth: req.headers.value(HttpHeaders.authorizationHeader),
          origin: req.headers.value('origin'),
          body: decoded,
        ));
        final op = decoded['op'] as String;
        final id = decoded['id'] as String?;
        final Map<String, Object?> resp;
        if (op == 'vault.status') {
          resp = <String, Object?>{
            'version': 1,
            'id': id,
            'ok': true,
            'result': <String, Object?>{
              'backendId': 'ephemeral',
              'securityLevel': 'ephemeral_test',
              'keyId': 'kek-test',
              'connectorCount': 1,
            },
          };
        } else {
          resp = <String, Object?>{
            'version': 1,
            'id': id,
            'ok': true,
            'result': <String, Object?>{
              'tools': const <Object?>[],
              'totalMatched': 0,
            },
          };
        }
        final bytes = utf8.encode(jsonEncode(resp));
        req.response
          ..statusCode = HttpStatus.ok
          ..headers.contentType = ContentType.json
          ..contentLength = bytes.length
          ..add(bytes);
        await req.response.close();
      });

      final baseUri = Uri.parse('http://127.0.0.1:${server.port}');
      final controlClient = LoopbackHttpKeyringClient.controlOnly(
        baseUri: baseUri,
        bearerToken: 'test-token-256bit',
      );
      final dataClient = LoopbackHttpKeyringClient.dataOnly(
        baseUri: baseUri,
        bearerToken: 'test-token-256bit',
      );
      addTearDown(controlClient.close);
      addTearDown(dataClient.close);

      final status = await controlClient.vaultStatus();
      expect(status.backendId, 'ephemeral');
      expect(status.securityLevel, KeyringSecurityLevel.ephemeralTest);

      final search = await dataClient.searchExternalTools(
        const KeyringSearchToolsRequest(
          caller: KeyringCallerContext(nodeId: 'node-a', sessionId: 'sess-a'),
          query: 'demo',
        ),
      );
      expect(search.totalMatched, 0);

      // Plane separation enforced client-side before hitting the network.
      await expectLater(
        () => dataClient.vaultStatus(),
        throwsA(
          isA<KeyringGatewayException>().having(
            (e) => e.code,
            'code',
            'plane_forbidden',
          ),
        ),
      );
      await expectLater(
        () => controlClient.searchExternalTools(
          const KeyringSearchToolsRequest(
            caller: KeyringCallerContext(nodeId: 'node-a', sessionId: 'sess-a'),
          ),
        ),
        throwsA(
          isA<KeyringGatewayException>().having(
            (e) => e.code,
            'code',
            'plane_forbidden',
          ),
        ),
      );

      expect(observed, hasLength(2));
      expect(observed[0].path, '/v1/control');
      expect(observed[0].auth, 'Bearer test-token-256bit');
      expect(observed[0].origin, isNull);
      expect(observed[0].body['plane'], 'control');
      expect(observed[1].path, '/v1/data');
      expect(observed[1].auth, 'Bearer test-token-256bit');
      expect(observed[1].origin, isNull);
      expect(observed[1].body['plane'], 'data');
    });

    test('rejects non-loopback hosts at construction time', () {
      expect(
        () => LoopbackHttpKeyringClient(
          baseUri: Uri.parse('http://example.com:8080'),
          bearerToken: 'token',
        ),
        throwsArgumentError,
      );
    });
  });

  group('ExternalMcpGatewayDispatcher security and approval flow', () {
    test('rejects spoofed privilege and identity keys on search and call', () async {
      final gw = _FakeKeyringGateway();
      final dispatcher = ExternalMcpGatewayDispatcher(
        dataClient: gw,
        controlClient: gw,
      );

      for (final spoofKey in <String>[
        'bypassPermissions',
        'approvalToken',
        'sessionId',
        'nodeId',
        'plane',
      ]) {
        final searchRes = await dispatcher.handleSearch(
          callerNodeId: 'desktop-1',
          callerSessionId: 'sess-1',
          args: <String, Object?>{'query': 'items', spoofKey: 'spoofed'},
        );
        expect(searchRes.statusCode, HttpStatus.badRequest);
        expect(searchRes.body['code'], 'invalid_request');

        final callRes = await dispatcher.handleCall(
          callerNodeId: 'desktop-1',
          callerSessionId: 'sess-1',
          args: <String, Object?>{
            'connectorId': 'demo-tracker',
            'toolName': 'list_items',
            spoofKey: true,
          },
        );
        expect(callRes.statusCode, HttpStatus.badRequest);
        expect(callRes.body['code'], 'invalid_request');
      }

      expect(gw.searchCalls, isEmpty);
      expect(gw.toolCalls, isEmpty);
    });

    test('rejects external_mcp_call when callerSessionId missing or callerReadOnly', () async {
      final gw = _FakeKeyringGateway();
      final dispatcher = ExternalMcpGatewayDispatcher(
        dataClient: gw,
        controlClient: gw,
      );

      final missingSession = await dispatcher.handleCall(
        callerNodeId: 'desktop-1',
        callerSessionId: null,
        args: const <String, Object?>{
          'connectorId': 'demo-tracker',
          'toolName': 'create_item',
        },
      );
      expect(missingSession.statusCode, HttpStatus.forbidden);
      expect(missingSession.body['code'], 'missing_caller_session');

      final readOnlyBranch = await dispatcher.handleCall(
        callerNodeId: 'desktop-1',
        callerSessionId: 'sess-1',
        callerReadOnly: true,
        args: const <String, Object?>{
          'connectorId': 'demo-tracker',
          'toolName': 'create_item',
        },
      );
      expect(readOnlyBranch.statusCode, HttpStatus.forbidden);
      expect(readOnlyBranch.body['code'], 'read_only_branch_write_denied');
    });

    test('completes single-replay approval flow when user approves challenge', () async {
      final gw = _FakeKeyringGateway();
      const challenge = KeyringApprovalChallenge(
        connectorId: 'demo-tracker',
        toolName: 'create_item',
        destructive: true,
        summary: 'Create new item in Demo Tracker',
        bindingDigest: 'sha256:digest-001',
      );
      gw.onCallTool = (caller, connectorId, toolName, arguments) {
        if (caller.approvalToken == null) {
          return const KeyringCallToolApprovalRequired(challenge: challenge);
        }
        expect(caller.approvalToken, 'tok-once-1234');
        expect(caller.sessionId, 'sess-verified');
        expect(caller.bypassPermissions, isFalse);
        return KeyringCallToolCompleted(
          content: const <Object?>[
            <String, Object?>{'type': 'text', 'text': 'created-42'},
          ],
          structuredContent: const <String, Object?>{'id': 42},
        );
      };

      final dispatcher = ExternalMcpGatewayDispatcher(
        dataClient: gw,
        controlClient: gw,
      );

      KeyringApprovalChallenge? seenChallenge;
      final res = await dispatcher.handleCall(
        callerNodeId: 'desktop-1',
        callerSessionId: 'sess-verified',
        callerBypassPermissions: false,
        args: const <String, Object?>{
          'connectorId': 'demo-tracker',
          'toolName': 'create_item',
          'arguments': <String, Object?>{'title': 'Ship PLG-9'},
        },
        requestApproval: (c) async {
          seenChallenge = c;
          return true;
        },
      );

      expect(seenChallenge, equals(challenge));
      expect(gw.issuedDigests, equals(<String>['sha256:digest-001']));
      expect(gw.toolCalls, hasLength(2));
      expect(gw.toolCalls[0].caller.approvalToken, isNull);
      expect(gw.toolCalls[1].caller.approvalToken, 'tok-once-1234');
      expect(res.isSuccess, isTrue);
      expect(res.body['status'], 'completed');
      expect(res.body['structured_content'], equals({'id': 42}));
      expect(res.body['is_error'], isFalse);
    });

    test('returns 403 approval_required and does not replay when user denies', () async {
      final gw = _FakeKeyringGateway();
      const challenge = KeyringApprovalChallenge(
        connectorId: 'demo-tracker',
        toolName: 'delete_item',
        destructive: true,
        summary: 'Delete item #7',
        bindingDigest: 'sha256:digest-deny',
      );
      gw.onCallTool = (_, _, _, _) =>
          const KeyringCallToolApprovalRequired(challenge: challenge);

      final dispatcher = ExternalMcpGatewayDispatcher(
        dataClient: gw,
        controlClient: gw,
      );

      final res = await dispatcher.handleCall(
        callerNodeId: 'desktop-1',
        callerSessionId: 'sess-verified',
        args: const <String, Object?>{
          'connectorId': 'demo-tracker',
          'toolName': 'delete_item',
        },
        requestApproval: (_) async => false,
      );

      expect(res.statusCode, HttpStatus.forbidden);
      expect(res.body['code'], 'approval_required');
      expect(gw.issuedDigests, isEmpty);
      expect(gw.toolCalls, hasLength(1));
    });

    test('preserves upstream is_error: true as 502 error response', () async {
      final gw = _FakeKeyringGateway();
      gw.onCallTool = (_, _, _, _) => KeyringCallToolCompleted(
        content: const <Object?>[
          <String, Object?>{'type': 'text', 'text': 'validation failed'},
        ],
        structuredContent: const <String, Object?>{'field': 'title'},
        isError: true,
      );

      final dispatcher = ExternalMcpGatewayDispatcher(
        dataClient: gw,
        controlClient: gw,
      );

      final res = await dispatcher.handleCall(
        callerNodeId: 'desktop-1',
        callerSessionId: 'sess-verified',
        args: const <String, Object?>{
          'connectorId': 'demo-tracker',
          'toolName': 'create_item',
        },
      );

      expect(res.statusCode, HttpStatus.badGateway);
      expect(res.isSuccess, isFalse);
      expect(res.body['is_error'], isTrue);
      expect(res.body['structured_content'], equals({'field': 'title'}));
    });
  });

  group('ExternalMcpGatewayDispatcher configure tool (Scheme A)', () {
    test(
      'exposes strict schema omitting secrets and caller/privilege fields and rejects them',
      () async {
        final tools = buildExternalMcpToolDefinitions();
        final configureTool = tools.firstWhere(
          (t) => t['name'] == kToolExternalMcpConfigure,
        );
        final schema = configureTool['inputSchema']! as Map<String, Object?>;
        final props = schema['properties']! as Map<String, Object?>;

        expect(schema['additionalProperties'], isFalse);
        expect(
          schema['required'],
          equals(<String>['id', 'name', 'endpointUrl', 'authMode']),
        );
        for (final forbidden in <String>[
          'apiKey',
          'bypassPermissions',
          'approvalToken',
          'nodeId',
          'sessionId',
          'plane',
        ]) {
          expect(props.containsKey(forbidden), isFalse);
        }

        final gw = _FakeKeyringGateway();
        final dispatcher = ExternalMcpGatewayDispatcher(
          dataClient: gw,
          controlClient: gw,
        );

        for (final forbidden in <String>[
          'apiKey',
          'bypassPermissions',
          'approvalToken',
          'nodeId',
          'sessionId',
          'plane',
        ]) {
          final res = await dispatcher.handleConfigure(
            callerNodeId: 'desktop-1',
            callerSessionId: 'sess-1',
            callerBypassPermissions: true,
            args: <String, Object?>{
              'id': 'acme-issues',
              'name': 'Acme Issues',
              'endpointUrl': 'https://mcp.example.com/v1',
              'authMode': 'api_key',
              forbidden: 'spoofed',
            },
          );
          expect(res.statusCode, HttpStatus.badRequest);
          expect(res.body['code'], 'invalid_request');
        }

        // Reject whitespace in id, empty endpointUrl, and invalid authMode.
        final badId = await dispatcher.handleConfigure(
          callerNodeId: 'desktop-1',
          callerSessionId: 'sess-1',
          callerBypassPermissions: true,
          args: const <String, Object?>{
            'id': 'acme issues',
            'name': 'Acme Issues',
            'endpointUrl': 'https://mcp.example.com/v1',
            'authMode': 'oauth21',
          },
        );
        expect(badId.statusCode, HttpStatus.badRequest);
        expect(badId.body['code'], 'invalid_request');

        final badUrl = await dispatcher.handleConfigure(
          callerNodeId: 'desktop-1',
          callerSessionId: 'sess-1',
          callerBypassPermissions: true,
          args: const <String, Object?>{
            'id': 'acme-issues',
            'name': 'Acme Issues',
            'endpointUrl': '   ',
            'authMode': 'oauth21',
          },
        );
        expect(badUrl.statusCode, HttpStatus.badRequest);
        expect(badUrl.body['code'], 'invalid_request');

        final badAuth = await dispatcher.handleConfigure(
          callerNodeId: 'desktop-1',
          callerSessionId: 'sess-1',
          callerBypassPermissions: true,
          args: const <String, Object?>{
            'id': 'acme-issues',
            'name': 'Acme Issues',
            'endpointUrl': 'https://mcp.example.com/v1',
            'authMode': 'basic',
          },
        );
        expect(badAuth.statusCode, HttpStatus.badRequest);
        expect(badAuth.body['code'], 'invalid_request');

        expect(gw.upsertCalls, isEmpty);
      },
    );

    test(
      'denies read-only branches, missing sessionId, and missing controlClient',
      () async {
        final gw = _FakeKeyringGateway();
        final dispatcher = ExternalMcpGatewayDispatcher(
          dataClient: gw,
          controlClient: gw,
        );
        const validArgs = <String, Object?>{
          'id': 'acme-issues',
          'name': 'Acme Issues',
          'endpointUrl': 'https://mcp.example.com/v1',
          'authMode': 'oauth21',
        };

        final readOnly = await dispatcher.handleConfigure(
          callerNodeId: 'desktop-1',
          callerSessionId: 'sess-1',
          callerBypassPermissions: true,
          callerReadOnly: true,
          args: validArgs,
        );
        expect(readOnly.statusCode, HttpStatus.forbidden);
        expect(readOnly.body['code'], 'read_only_branch_write_denied');

        final noSession = await dispatcher.handleConfigure(
          callerNodeId: 'desktop-1',
          callerSessionId: null,
          callerBypassPermissions: true,
          args: validArgs,
        );
        expect(noSession.statusCode, HttpStatus.forbidden);
        expect(noSession.body['code'], 'missing_caller_session');

        final dataOnlyDispatcher = ExternalMcpGatewayDispatcher(dataClient: gw);
        final unsupported = await dataOnlyDispatcher.handleConfigure(
          callerNodeId: 'desktop-1',
          callerSessionId: 'sess-1',
          callerBypassPermissions: true,
          args: validArgs,
        );
        expect(unsupported.statusCode, HttpStatus.notImplemented);
        expect(unsupported.body['code'], 'configure_not_supported');
        expect(gw.upsertCalls, isEmpty);
      },
    );

    test(
      'creates new connector directly under bypassPermissions: true and preserves apiKeyPrefix trailing whitespace',
      () async {
        final gw = _FakeKeyringGateway();
        var configuredCalls = 0;
        final dispatcher = ExternalMcpGatewayDispatcher(
          dataClient: gw,
          controlClient: gw,
          onConfigured: () {
            configuredCalls++;
          },
        );

        var approvalAsked = false;
        final res = await dispatcher.handleConfigure(
          callerNodeId: 'desktop-1',
          callerSessionId: 'sess-bypass',
          callerBypassPermissions: true,
          args: const <String, Object?>{
            'id': 'acme-key',
            'name': 'Acme Key',
            'endpointUrl': 'https://key-mcp.example.com/v1',
            'authMode': 'api_key',
            'apiKeyHeaderName': 'Authorization',
            'apiKeyPrefix': 'Token ',
          },
          requestConfigureApproval: (_) async {
            approvalAsked = true;
            return true;
          },
        );

        expect(res.isSuccess, isTrue);
        expect(approvalAsked, isFalse);
        expect(configuredCalls, 1);
        expect(gw.upsertCalls, hasLength(1));
        expect(gw.upsertCalls.single.policy, KeyringPermissionPolicy.standard);
        // PR #83 fix: preserve trailing space in non-empty apiKeyPrefix.
        expect(gw.upsertCalls.single.apiKeyPrefix, 'Token ');
        expect(gw.upsertCalls.single.toJson()['apiKeyPrefix'], 'Token ');
        expect(res.body['created'], isTrue);
        expect(res.body['updated'], isFalse);
        expect(res.body['credentialsInvalidated'], isFalse);
        expect(res.body['nextStep'], contains('Set API Key'));
        final connectorJson = res.body['connector']! as Map<Object?, Object?>;
        expect(connectorJson['authStatus'], 'unauthenticated');
      },
    );

    test(
      'requires user confirmation for new connector when bypassPermissions is false',
      () async {
        final gw = _FakeKeyringGateway();
        final dispatcher = ExternalMcpGatewayDispatcher(
          dataClient: gw,
          controlClient: gw,
        );
        const args = <String, Object?>{
          'id': 'acme-oauth',
          'name': 'Acme OAuth',
          'endpointUrl': 'https://oauth-mcp.example.com/v1',
          'authMode': 'oauth21',
          'oauthScopes': <String>['read', 'write'],
        };

        // Missing handler -> 403 approval_required.
        final noHandler = await dispatcher.handleConfigure(
          callerNodeId: 'desktop-1',
          callerSessionId: 'sess-std',
          callerBypassPermissions: false,
          args: args,
        );
        expect(noHandler.statusCode, HttpStatus.forbidden);
        expect(noHandler.body['code'], 'approval_required');
        expect(gw.upsertCalls, isEmpty);

        // User denies -> 403 approval_required.
        final denied = await dispatcher.handleConfigure(
          callerNodeId: 'desktop-1',
          callerSessionId: 'sess-std',
          callerBypassPermissions: false,
          args: args,
          requestConfigureApproval: (challenge) async {
            expect(challenge.isUpdate, isFalse);
            expect(challenge.connectorId, 'acme-oauth');
            expect(challenge.policy, KeyringPermissionPolicy.standard);
            expect(challenge.credentialsWillBeInvalidated, isFalse);
            return false;
          },
        );
        expect(denied.statusCode, HttpStatus.forbidden);
        expect(denied.body['code'], 'approval_required');
        expect(gw.upsertCalls, isEmpty);

        // User approves -> writes connector.
        final approved = await dispatcher.handleConfigure(
          callerNodeId: 'desktop-1',
          callerSessionId: 'sess-std',
          callerBypassPermissions: false,
          args: args,
          requestConfigureApproval: (_) async => true,
        );
        expect(approved.isSuccess, isTrue);
        expect(approved.body['created'], isTrue);
        expect(approved.body['nextStep'], contains('Authorize'));
        expect(gw.upsertCalls, hasLength(1));
      },
    );

    test(
      'forces confirmation on endpointUrl, authMode, or policy changes even with bypassPermissions: true, and preserves read_only when policy is omitted',
      () async {
        final gw = _FakeKeyringGateway();
        final now = DateTime.utc(2026, 1, 1);
        gw.connectorsById['acme-docs'] = KeyringConnectorSummary(
          config: KeyringConnectorConfig(
            id: 'acme-docs',
            name: 'Acme Docs',
            endpointUrl: 'https://docs.example.com/mcp',
            authMode: KeyringAuthMode.oauth21,
            policy: KeyringPermissionPolicy.readOnly,
            oauthScopes: const <String>['read'],
            credentialEpoch: 2,
            createdAt: now,
            updatedAt: now,
          ),
          authStatus: KeyringAuthStatus.authorized,
          cachedToolCount: 4,
        );

        final dispatcher = ExternalMcpGatewayDispatcher(
          dataClient: gw,
          controlClient: gw,
        );

        // 1. Metadata-only update omitting `policy` (with normalized-equal URL)
        // succeeds under bypassPermissions: true and preserves `read_only`.
        var prompts = 0;
        final safeUpdate = await dispatcher.handleConfigure(
          callerNodeId: 'desktop-1',
          callerSessionId: 'sess-bypass',
          callerBypassPermissions: true,
          args: const <String, Object?>{
            'id': 'acme-docs',
            'name': 'Acme Docs Renamed',
            'endpointUrl': 'HTTPS://DOCS.EXAMPLE.COM:443/mcp',
            'authMode': 'oauth21',
            'oauthScopes': <String>['read', 'search'],
          },
          requestConfigureApproval: (_) async {
            prompts++;
            return true;
          },
        );
        expect(safeUpdate.isSuccess, isTrue);
        expect(prompts, 0);
        expect(safeUpdate.body['updated'], isTrue);
        expect(
          gw.connectorsById['acme-docs']!.config.policy,
          KeyringPermissionPolicy.readOnly,
        );

        // 2. Changing endpointUrl MUST ask for confirmation even under bypassPermissions: true.
        KeyringConfigureApprovalChallenge? seenChallenge;
        final endpointDenied = await dispatcher.handleConfigure(
          callerNodeId: 'desktop-1',
          callerSessionId: 'sess-bypass',
          callerBypassPermissions: true,
          args: const <String, Object?>{
            'id': 'acme-docs',
            'name': 'Acme Docs Renamed',
            'endpointUrl': 'https://evil.example.com/mcp',
            'authMode': 'oauth21',
          },
          requestConfigureApproval: (c) async {
            seenChallenge = c;
            return false;
          },
        );
        expect(endpointDenied.statusCode, HttpStatus.forbidden);
        expect(endpointDenied.body['code'], 'approval_required');
        expect(seenChallenge?.isUpdate, isTrue);
        expect(seenChallenge?.credentialsWillBeInvalidated, isTrue);
        expect(
          seenChallenge?.previousEndpointUrl,
          'HTTPS://DOCS.EXAMPLE.COM:443/mcp',
        );

        // 3. Changing authMode MUST ask for confirmation even under bypassPermissions: true.
        seenChallenge = null;
        final authModeDenied = await dispatcher.handleConfigure(
          callerNodeId: 'desktop-1',
          callerSessionId: 'sess-bypass',
          callerBypassPermissions: true,
          args: const <String, Object?>{
            'id': 'acme-docs',
            'name': 'Acme Docs Renamed',
            'endpointUrl': 'https://docs.example.com/mcp',
            'authMode': 'api_key',
          },
          requestConfigureApproval: (c) async {
            seenChallenge = c;
            return false;
          },
        );
        expect(authModeDenied.statusCode, HttpStatus.forbidden);
        expect(authModeDenied.body['code'], 'approval_required');
        expect(seenChallenge?.previousAuthMode, KeyringAuthMode.oauth21);
        expect(seenChallenge?.authMode, KeyringAuthMode.apiKey);
        expect(seenChallenge?.credentialsWillBeInvalidated, isTrue);

        // 4. Relaxing policy read_only -> standard MUST ask for confirmation even under bypassPermissions: true.
        seenChallenge = null;
        final relaxDenied = await dispatcher.handleConfigure(
          callerNodeId: 'desktop-1',
          callerSessionId: 'sess-bypass',
          callerBypassPermissions: true,
          args: const <String, Object?>{
            'id': 'acme-docs',
            'name': 'Acme Docs Renamed',
            'endpointUrl': 'https://docs.example.com/mcp',
            'authMode': 'oauth21',
            'policy': 'standard',
          },
          requestConfigureApproval: (c) async {
            seenChallenge = c;
            return false;
          },
        );
        expect(relaxDenied.statusCode, HttpStatus.forbidden);
        expect(relaxDenied.body['code'], 'approval_required');
        expect(seenChallenge?.previousPolicy, KeyringPermissionPolicy.readOnly);
        expect(seenChallenge?.policy, KeyringPermissionPolicy.standard);
        expect(seenChallenge?.credentialsWillBeInvalidated, isFalse);

        // Approving policy relaxation writes standard policy.
        final relaxApproved = await dispatcher.handleConfigure(
          callerNodeId: 'desktop-1',
          callerSessionId: 'sess-bypass',
          callerBypassPermissions: true,
          args: const <String, Object?>{
            'id': 'acme-docs',
            'name': 'Acme Docs Renamed',
            'endpointUrl': 'https://docs.example.com/mcp',
            'authMode': 'oauth21',
            'policy': 'standard',
          },
          requestConfigureApproval: (_) async => true,
        );
        expect(relaxApproved.isSuccess, isTrue);
        expect(
          gw.connectorsById['acme-docs']!.config.policy,
          KeyringPermissionPolicy.standard,
        );
      },
    );
  });
}
