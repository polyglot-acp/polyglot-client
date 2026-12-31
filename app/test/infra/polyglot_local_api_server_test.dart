import 'dart:convert';
import 'dart:io';

import 'package:acp/acp.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot/infra/acpd_ffi_service.dart';
import 'package:polyglot/infra/local_api/local_api_mcp_tool_schemas.dart';
import 'package:polyglot/infra/local_mcp_extension.dart';
import 'package:polyglot/infra/polyglot_local_api_server.dart';
import 'package:polyglot_core/polyglot_core.dart';

typedef _DelegateCall = ({String method, Map<String, Object?> args});
typedef _DelegateResponder =
    Future<LocalApiResponse> Function(Map<String, Object?> args);

final class _FakePolyglotLocalApiDelegate implements PolyglotLocalApiDelegate {
  @override
  final String appVersion = '2.3.4-test';

  final Map<String, Object?> memoryMetrics = const <String, Object?>{
    'sessionCount': 3,
    'activeEngineCount': 1,
  };
  bool showChainOfThought = true;

  final List<_DelegateCall> calls = <_DelegateCall>[];
  final Map<String, _DelegateResponder> responders =
      <String, _DelegateResponder>{};

  Future<LocalApiResponse> _record(
    String method,
    Map<String, Object?> args, {
    LocalApiResponse? defaultResponse,
  }) async {
    calls.add((method: method, args: Map<String, Object?>.unmodifiable(args)));
    final responder = responders[method];
    if (responder != null) {
      return responder(args);
    }
    return defaultResponse ??
        LocalApiResponse.ok(<String, Object?>{'ok': true, 'method': method});
  }

  @override
  Map<String, Object?> healthMemoryMetrics() => memoryMetrics;

  @override
  Future<LocalApiResponse> listProjects({bool refreshWorktrees = false}) =>
      _record('listProjects', <String, Object?>{
        'refreshWorktrees': refreshWorktrees,
      });

  @override
  Future<LocalApiResponse> addProject({
    required String path,
    String? name,
    bool createIfMissing = false,
    bool selectActive = false,
    bool pinned = false,
  }) => _record(
    'addProject',
    <String, Object?>{
      'path': path,
      'name': name,
      'createIfMissing': createIfMissing,
      'selectActive': selectActive,
      'pinned': pinned,
    },
    defaultResponse: const LocalApiResponse.created(<String, Object?>{
      'ok': true,
      'project': <String, Object?>{'id': 'proj-1'},
    }),
  );

  @override
  Future<LocalApiResponse> updateProject({
    required String idOrPath,
    String? name,
    bool clearName = false,
    bool? pinned,
  }) => _record('updateProject', <String, Object?>{
    'idOrPath': idOrPath,
    'name': name,
    'clearName': clearName,
    'pinned': pinned,
  });

  @override
  Future<LocalApiResponse> removeProject({required String idOrPath}) =>
      _record('removeProject', <String, Object?>{'idOrPath': idOrPath});

  @override
  Future<LocalApiResponse> listWorktrees({
    required String projectIdOrPath,
    bool refresh = true,
  }) => _record('listWorktrees', <String, Object?>{
    'projectIdOrPath': projectIdOrPath,
    'refresh': refresh,
  });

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
  }) => _record(
    'createWorktree',
    <String, Object?>{
      'projectIdOrPath': projectIdOrPath,
      'branch': branch,
      'worktreePath': worktreePath,
      'baseRef': baseRef,
      'createBranch': createBranch,
      'selectActive': selectActive,
      'kind': kind,
      'createIfMissing': createIfMissing,
    },
    defaultResponse: const LocalApiResponse.created(<String, Object?>{
      'ok': true,
    }),
  );

  @override
  Future<LocalApiResponse> listSessions({
    String? projectId,
    String? workspacePath,
    bool? pinned,
    int? limit,
  }) => _record('listSessions', <String, Object?>{
    'projectId': projectId,
    'workspacePath': workspacePath,
    'pinned': pinned,
    'limit': limit,
  });

  @override
  Future<LocalApiResponse> getSession({required String sessionId}) =>
      _record('getSession', <String, Object?>{'sessionId': sessionId});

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
    String? callerNodeId,
    String? callerSessionId,
    bool? notifyParentOnComplete,
    bool select = true,
    bool createFolderIfMissing = false,
  }) => _record(
    'createSession',
    <String, Object?>{
      'projectId': projectId,
      'workspacePath': workspacePath,
      'agentId': agentId,
      'title': title,
      'modelId': modelId,
      'thoughtLevel': thoughtLevel,
      'modeId': modeId,
      'initialPrompt': initialPrompt,
      'reasoningEffort': reasoningEffort,
      'callerNodeId': callerNodeId,
      'callerSessionId': callerSessionId,
      'notifyParentOnComplete': notifyParentOnComplete,
      'select': select,
      'createFolderIfMissing': createFolderIfMissing,
    },
    defaultResponse: const LocalApiResponse.created(<String, Object?>{
      'ok': true,
      'session': <String, Object?>{'id': 'sess-created-1'},
    }),
  );

  @override
  Future<LocalApiResponse> updateSession({
    required String sessionId,
    String? title,
    bool? pinned,
    String? workspacePath,
    bool? select,
  }) => _record('updateSession', <String, Object?>{
    'sessionId': sessionId,
    'title': title,
    'pinned': pinned,
    'workspacePath': workspacePath,
    'select': select,
  });

  @override
  Future<LocalApiResponse> deleteSession({required String sessionId}) =>
      _record('deleteSession', <String, Object?>{'sessionId': sessionId});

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
  }) => _record(
    'readSession',
    <String, Object?>{
      'sessionId': sessionId,
      'tailTurns': tailTurns,
      'fromEntry': fromEntry,
      'maxEntries': maxEntries,
      'includeThoughts': includeThoughts,
      'includeToolOutput': includeToolOutput,
      'includePlan': includePlan,
      'includeDiffs': includeDiffs,
      'maxCharsPerEntry': maxCharsPerEntry,
      'scope': scope,
      'branchId': branchId,
      'callerNodeId': callerNodeId,
      'callerSessionId': callerSessionId,
    },
    defaultResponse: LocalApiResponse.ok(<String, Object?>{
      'ok': true,
      'session': <String, Object?>{'id': sessionId},
    }),
  );

  @override
  Future<LocalApiResponse> searchSessions({
    required String query,
    String? projectId,
    int? limit,
    String scope = 'mainline',
    String? branchId,
  }) => _record('searchSessions', <String, Object?>{
    'query': query,
    'projectId': projectId,
    'limit': limit,
    'scope': scope,
    'branchId': branchId,
  });

  @override
  Future<LocalApiResponse> readSessionDiffs({
    required String sessionId,
    bool includeContent = false,
    int? maxCharsPerDiff,
  }) => _record(
    'readSessionDiffs',
    <String, Object?>{
      'sessionId': sessionId,
      'includeContent': includeContent,
      'maxCharsPerDiff': maxCharsPerDiff,
    },
    defaultResponse: LocalApiResponse.ok(<String, Object?>{
      'ok': true,
      'session': <String, Object?>{'id': sessionId},
      'diffs': const <Object?>[],
    }),
  );

  @override
  Future<LocalApiResponse> sendToSession({
    String? sessionId,
    String? projectId,
    String? workspacePath,
    String? agentId,
    String? title,
    required String prompt,
    String? callerNodeId,
    String? callerSessionId,
    bool? notifyParentOnComplete,
    String? dispatchId,
    bool waitForTurn = false,
    int? timeoutSec,
    bool queueIfBusy = true,
    bool select = false,
  }) => _record(
    'sendToSession',
    <String, Object?>{
      'sessionId': sessionId,
      'projectId': projectId,
      'workspacePath': workspacePath,
      'agentId': agentId,
      'title': title,
      'prompt': prompt,
      'callerNodeId': callerNodeId,
      'callerSessionId': callerSessionId,
      'notifyParentOnComplete': notifyParentOnComplete,
      'waitForTurn': waitForTurn,
      'timeoutSec': timeoutSec,
      'queueIfBusy': queueIfBusy,
      'select': select,
    },
    defaultResponse: LocalApiResponse.ok(<String, Object?>{
      'ok': true,
      'session': <String, Object?>{'id': sessionId ?? 'sess-spawned-1'},
    }),
  );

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
  }) => _record('branchFanout', <String, Object?>{
    'sessionId': sessionId,
    'prompt': prompt,
    'targets': targets,
    'anchorEntryId': anchorEntryId,
    'autoLand': autoLand,
    'returnPolicy': returnPolicy,
    'fanoutDepth': fanoutDepth,
    'waitForCompletion': waitForCompletion,
    'timeoutSec': timeoutSec,
  });

  @override
  Future<LocalApiResponse> branchReturn({
    required String sessionId,
    required String branchId,
    String? summary,
    bool disposeUpstream = true,
    bool switchAdopted = false,
    String? landedBy,
  }) => _record('branchReturn', <String, Object?>{
    'sessionId': sessionId,
    'branchId': branchId,
    'summary': summary,
    'disposeUpstream': disposeUpstream,
    'switchAdopted': switchAdopted,
    'landedBy': landedBy,
  });

  @override
  Future<LocalApiResponse> branchPeek({
    required String sessionId,
    String? branchId,
    String? sinceEntryId,
    bool includeSiblingSummaries = true,
    String? readBranchId,
  }) => _record('branchPeek', <String, Object?>{
    'sessionId': sessionId,
    'branchId': branchId,
    'sinceEntryId': sinceEntryId,
    'includeSiblingSummaries': includeSiblingSummaries,
    'readBranchId': readBranchId,
  });

  @override
  Future<LocalApiResponse> setChainOfThoughtVisibility({bool? visible}) async {
    final previous = showChainOfThought;
    if (visible != null) {
      showChainOfThought = visible;
    }
    final changed = showChainOfThought != previous;
    return _record(
      'setChainOfThoughtVisibility',
      <String, Object?>{'visible': visible},
      defaultResponse: LocalApiResponse.ok(<String, Object?>{
        'ok': true,
        'showChainOfThought': showChainOfThought,
        'previous': previous,
        'changed': changed,
      }),
    );
  }

  @override
  Future<LocalApiResponse> reapIdleSessions({
    bool includeActive = false,
    bool unloadCold = true,
    bool forceEligibleNow = true,
  }) => _record('reapIdleSessions', <String, Object?>{
    'includeActive': includeActive,
    'unloadCold': unloadCold,
    'forceEligibleNow': forceEligibleNow,
  });
}

final class _FakeMcpExtension implements LocalMcpExtensionProvider {
  _FakeMcpExtension({
    this.toolName = 'polyglot_ext_echo',
    this.customToolDefinitions,
    LocalApiResponse? response,
  }) : response =
           response ??
           const LocalApiResponse.ok(<String, Object?>{
             'ok': true,
             'fromExtension': true,
           });

  final String toolName;
  final List<Map<String, Object?>>? customToolDefinitions;
  final LocalApiResponse response;
  final List<
    ({
      String toolName,
      Map<String, Object?> args,
      String? callerSessionId,
      String? callerBranchId,
    })
  >
  calls =
      <
        ({
          String toolName,
          Map<String, Object?> args,
          String? callerSessionId,
          String? callerBranchId,
        })
      >[];

  @override
  List<Map<String, Object?>> get toolDefinitions =>
      customToolDefinitions ??
      <Map<String, Object?>>[
        <String, Object?>{
          'name': toolName,
          'description': 'Synthetic extension tool for unit tests.',
          'inputSchema': <String, Object?>{
            'type': 'object',
            'properties': <String, Object?>{
              'value': <String, Object?>{'type': 'string'},
            },
          },
        },
      ];

  @override
  bool handlesTool(String name) => name == toolName;

  @override
  Future<LocalApiResponse?> handleToolCall({
    required String toolName,
    required Map<String, Object?> args,
    String? callerSessionId,
    String? callerBranchId,
  }) async {
    if (toolName != this.toolName) return null;
    calls.add((
      toolName: toolName,
      args: Map<String, Object?>.of(args),
      callerSessionId: callerSessionId,
      callerBranchId: callerBranchId,
    ));
    return response;
  }
}

Future<({int statusCode, String rawBody, Map<String, Object?>? jsonBody})>
_sendRaw(
  HttpClient client,
  String method,
  String url, {
  String? authHeader,
  String? rawBody,
  Map<String, String>? extraHeaders,
}) async {
  final req = await client.openUrl(method, Uri.parse(url));
  if (rawBody != null) {
    req.headers.contentType = ContentType.json;
  }
  if (authHeader != null) {
    req.headers.set(HttpHeaders.authorizationHeader, authHeader);
  }
  extraHeaders?.forEach((k, v) => req.headers.set(k, v));
  if (rawBody != null) {
    req.write(rawBody);
  }
  final resp = await req.close();
  final text = await utf8.decoder.bind(resp).join();
  Map<String, Object?>? decoded;
  if (text.trim().isNotEmpty) {
    try {
      final parsed = jsonDecode(text);
      if (parsed is Map<Object?, Object?>) {
        decoded = parsed.cast<String, Object?>();
      }
    } on FormatException {
      decoded = null;
    }
  }
  return (statusCode: resp.statusCode, rawBody: text, jsonBody: decoded);
}

Future<({int statusCode, Map<String, Object?> jsonBody})> _postMcpRpc(
  HttpClient client,
  PolyglotLocalApiServer server, {
  String path = '/mcp',
  required Map<String, Object?> payload,
  Map<String, String>? extraHeaders,
}) async {
  final resp = await _sendRaw(
    client,
    'POST',
    '${server.baseUrl!}$path',
    authHeader: 'Bearer ${server.authToken!}',
    rawBody: jsonEncode(payload),
    extraHeaders: extraHeaders,
  );
  return (
    statusCode: resp.statusCode,
    jsonBody: resp.jsonBody ?? const <String, Object?>{},
  );
}

Future<({bool isError, Map<String, Object?> body})> _callMcpTool(
  HttpClient client,
  PolyglotLocalApiServer server, {
  String path = '/mcp',
  required String name,
  Map<String, Object?> arguments = const <String, Object?>{},
  Map<String, String>? extraHeaders,
  Object id = 1,
}) async {
  final resp = await _postMcpRpc(
    client,
    server,
    path: path,
    extraHeaders: extraHeaders,
    payload: <String, Object?>{
      'jsonrpc': '2.0',
      'id': id,
      'method': 'tools/call',
      'params': <String, Object?>{'name': name, 'arguments': arguments},
    },
  );
  expect(resp.statusCode, HttpStatus.ok);
  expect(resp.jsonBody['error'], isNull, reason: '${resp.jsonBody}');
  final result = (resp.jsonBody['result']! as Map<Object?, Object?>)
      .cast<String, Object?>();
  final content = (result['content']! as List<Object?>).first!
      as Map<Object?, Object?>;
  final decoded = (jsonDecode(content['text']! as String)
          as Map<Object?, Object?>)
      .cast<String, Object?>();
  return (isError: result['isError'] == true, body: decoded);
}

void main() {
  group('PolyglotLocalApiServer lifecycle, concurrency, and api.json', () {
    late Directory tempRoot;

    setUp(() async {
      tempRoot = await Directory.systemTemp.createTemp(
        'polyglot_local_api_char_',
      );
    });

    tearDown(() async {
      if (tempRoot.existsSync()) {
        await tempRoot.delete(recursive: true);
      }
    });

    test(
      'coalesces concurrent ensureStarted() calls onto one bind and stays idempotent',
      () async {
        final discoveryPath = p.join(tempRoot.path, 'nested', 'api.json');
        final delegate = _FakePolyglotLocalApiDelegate();
        final server = PolyglotLocalApiServer(
          delegate: delegate,
          discoveryFilePath: discoveryPath,
        );
        addTearDown(server.close);

        expect(server.isRunning, isFalse);
        expect(server.port, isNull);
        expect(server.baseUrl, isNull);
        expect(server.mcpServerConfig(), isNull);
        expect(server.mcpServerConfigForSession('sess-1'), isNull);

        await Future.wait<void>(
          List<Future<void>>.generate(8, (_) => server.ensureStarted()),
        );

        expect(server.isRunning, isTrue);
        final firstPort = server.port;
        final firstToken = server.authToken;
        expect(firstPort, isNotNull);
        expect(firstToken, isNotNull);
        expect(server.baseUrl, 'http://127.0.0.1:$firstPort');

        // Repeated ensureStarted() after bind is a no-op.
        await server.ensureStarted();
        expect(server.port, firstPort);
        expect(server.authToken, firstToken);

        // Atomic discovery file contains complete metadata and leaves no .tmp artifact.
        final discoveryFile = File(discoveryPath);
        expect(discoveryFile.existsSync(), isTrue);
        expect(File('$discoveryPath.$pid.tmp').existsSync(), isFalse);
        final json = (jsonDecode(await discoveryFile.readAsString())
                as Map<Object?, Object?>)
            .cast<String, Object?>();
        expect(json['version'], 1);
        expect(json['app'], 'polyglot');
        expect(json['appVersion'], '2.3.4-test');
        expect(json['pid'], pid);
        expect(json['host'], '127.0.0.1');
        expect(json['port'], firstPort);
        expect(json['baseUrl'], 'http://127.0.0.1:$firstPort');
        expect(json['mcpUrl'], 'http://127.0.0.1:$firstPort/mcp');
        expect(json['token'], firstToken);
        expect(DateTime.tryParse(json['startedAt']! as String), isNotNull);

        if (!Platform.isWindows && File('/bin/chmod').existsSync()) {
          final mode = discoveryFile.statSync().mode & 0x1ff;
          expect(mode, 0x180, reason: 'api.json must be chmod 0600 on POSIX');
        }
      },
    );

    test(
      'handles close() racing with in-flight ensureStarted() and keeps server closed afterwards',
      () async {
        final discoveryPath = p.join(tempRoot.path, 'race_api.json');
        final server = PolyglotLocalApiServer(
          delegate: _FakePolyglotLocalApiDelegate(),
          discoveryFilePath: discoveryPath,
        );

        final startFuture = server.ensureStarted();
        final closeFuture = server.close();
        await Future.wait<void>(<Future<void>>[startFuture, closeFuture]);

        expect(server.isRunning, isFalse);
        expect(server.port, isNull);
        expect(server.baseUrl, isNull);
        expect(server.mcpServerConfig(), isNull);
        expect(server.mcpServerConfigForSession('sess-1'), isNull);
        expect(File(discoveryPath).existsSync(), isFalse);

        // Subsequent ensureStarted() and close() after close() remain safe no-ops.
        await server.ensureStarted();
        expect(server.isRunning, isFalse);
        expect(server.port, isNull);
        await server.close();
      },
    );

    test(
      'close() never deletes api.json after another process overwrites it with a different pid',
      () async {
        final discoveryPath = p.join(tempRoot.path, 'shared_api.json');
        final server = PolyglotLocalApiServer(
          delegate: _FakePolyglotLocalApiDelegate(),
          discoveryFilePath: discoveryPath,
        );
        await server.ensureStarted();

        final discoveryFile = File(discoveryPath);
        expect(discoveryFile.existsSync(), isTrue);

        // Simulate a newer Polyglot instance taking ownership of api.json.
        final foreignPayload = jsonEncode(<String, Object?>{
          'version': 1,
          'pid': pid + 99999,
          'port': 54321,
          'token': 'foreign-instance-token',
        });
        await discoveryFile.writeAsString(foreignPayload, flush: true);

        await server.close();

        expect(discoveryFile.existsSync(), isTrue);
        final remaining = (jsonDecode(await discoveryFile.readAsString())
                as Map<Object?, Object?>)
            .cast<String, Object?>();
        expect(remaining['pid'], pid + 99999);
        expect(remaining['token'], 'foreign-instance-token');
      },
    );

    test(
      'mcpServerConfigForSession falls back on blank id and encodes session & branch segments',
      () async {
        final server = PolyglotLocalApiServer(
          delegate: _FakePolyglotLocalApiDelegate(),
        );
        await server.ensureStarted();
        addTearDown(server.close);

        final blankCfg = server.mcpServerConfigForSession('   ')!;
        expect(blankCfg['url'], '${server.baseUrl}/mcp');
        final blankHeaders = (blankCfg['headers']! as List<Object?>)
            .cast<Map<Object?, Object?>>();
        expect(blankHeaders.map((h) => h['name']), <String>['Authorization']);

        final scopedCfg = server.mcpServerConfigForSession(
          'sess/a b',
          branchId: 'br/1 2',
        )!;
        expect(
          scopedCfg['url'],
          '${server.baseUrl}/mcp/sess%2Fa%20b/branches/br%2F1%202',
        );
        final scopedHeaders = <String, String>{
          for (final h in (scopedCfg['headers']! as List<Object?>)
              .cast<Map<Object?, Object?>>())
            h['name']! as String: h['value']! as String,
        };
        expect(scopedHeaders['Authorization'], 'Bearer ${server.authToken}');
        expect(scopedHeaders['X-Polyglot-Session-Id'], 'sess/a b');
        expect(scopedHeaders['X-Polyglot-Branch-Id'], 'br/1 2');
      },
    );
  });

  group('PolyglotLocalApiServer auth boundary and canonical REST contract', () {
    late _FakePolyglotLocalApiDelegate delegate;
    late PolyglotLocalApiServer server;
    late HttpClient client;

    setUp(() async {
      delegate = _FakePolyglotLocalApiDelegate();
      server = PolyglotLocalApiServer(delegate: delegate);
      await server.ensureStarted();
      client = HttpClient();
    });

    tearDown(() async {
      client.close(force: true);
      await server.close();
    });

    test(
      'enforces Bearer token auth before routing across /v1, /mcp, and unknown 404 paths',
      () async {
        final token = server.authToken!;
        final wrongSameLen =
            '${token.startsWith('A') ? 'B' : 'A'}${token.substring(1)}';
        final badHeaders = <String?>[
          null,
          '',
          'Bearer ',
          'Basic $token',
          'Bearer short',
          'Bearer $wrongSameLen',
        ];
        final routes = <({String method, String path})>[
          (method: 'GET', path: '/v1/health'),
          (method: 'GET', path: '/v1/projects'),
          (method: 'POST', path: '/mcp'),
          (method: 'POST', path: '/mcp/sess-1'),
          (method: 'GET', path: '/v1/does-not-exist'),
          (method: 'GET', path: '/completely-unknown'),
        ];

        for (final route in routes) {
          for (final header in badHeaders) {
            final resp = await _sendRaw(
              client,
              route.method,
              '${server.baseUrl!}${route.path}',
              authHeader: header,
              rawBody: route.method == 'POST' ? '{}' : null,
            );
            expect(
              resp.statusCode,
              HttpStatus.unauthorized,
              reason: '${route.method} ${route.path} with auth=$header',
            );
            expect(resp.jsonBody?['ok'], isFalse);
            expect(resp.jsonBody?['error'], 'Unauthorized');
          }
        }
        expect(delegate.calls, isEmpty);

        // Authenticated unknown routes return 404.
        final notFound = await _sendRaw(
          client,
          'GET',
          '${server.baseUrl!}/completely-unknown',
          authHeader: 'Bearer $token',
        );
        expect(notFound.statusCode, HttpStatus.notFound);
        expect(notFound.jsonBody?['ok'], isFalse);
        expect(notFound.jsonBody?['error'], contains('/completely-unknown'));
      },
    );

    test(
      'returns 405 on disallowed HTTP methods and 400 on malformed/incomplete canonical REST payloads',
      () async {
        final auth = 'Bearer ${server.authToken!}';

        const disallowed = <({String method, String path})>[
          (method: 'POST', path: '/v1/health'),
          (method: 'DELETE', path: '/v1/projects'),
          (method: 'GET', path: '/v1/projects/proj-1'),
          (method: 'DELETE', path: '/v1/projects/proj-1/worktrees'),
          (method: 'PUT', path: '/v1/sessions'),
          (method: 'POST', path: '/v1/sessions/search'),
          (method: 'GET', path: '/v1/sessions/reap-idle'),
          (method: 'PUT', path: '/v1/sessions/sess-1'),
          (method: 'POST', path: '/v1/sessions/sess-1/transcript'),
          (method: 'POST', path: '/v1/sessions/sess-1/diffs'),
          (method: 'GET', path: '/v1/sessions/sess-1/messages'),
        ];
        for (final req in disallowed) {
          final resp = await _sendRaw(
            client,
            req.method,
            '${server.baseUrl!}${req.path}',
            authHeader: auth,
          );
          expect(
            resp.statusCode,
            HttpStatus.methodNotAllowed,
            reason: '${req.method} ${req.path}',
          );
          expect(resp.jsonBody?['ok'], isFalse);
        }

        // Invalid JSON bodies and missing required fields -> 400 without calling delegate.
        const badPayloads = <({String method, String path, String? body})>[
          (method: 'POST', path: '/v1/projects', body: '{invalid'),
          (method: 'POST', path: '/v1/projects', body: '[]'),
          (method: 'POST', path: '/v1/projects', body: '{"path":"   "}'),
          (method: 'PATCH', path: '/v1/projects/proj-1', body: '[]'),
          (method: 'POST', path: '/v1/projects/proj-1/worktrees', body: '{bad'),
          (method: 'POST', path: '/v1/sessions', body: '[]'),
          (method: 'PATCH', path: '/v1/sessions/sess-1', body: '{bad'),
          (method: 'GET', path: '/v1/sessions/search', body: null),
          (method: 'GET', path: '/v1/sessions/search?q=%20%20', body: null),
          (method: 'POST', path: '/v1/sessions/sess-1/messages', body: '[]'),
          (
            method: 'POST',
            path: '/v1/sessions/sess-1/messages',
            body: '{"prompt":"   "}',
          ),
        ];
        for (final req in badPayloads) {
          final resp = await _sendRaw(
            client,
            req.method,
            '${server.baseUrl!}${req.path}',
            authHeader: auth,
            rawBody: req.body,
          );
          expect(
            resp.statusCode,
            HttpStatus.badRequest,
            reason: '${req.method} ${req.path} body=${req.body}',
          );
          expect(resp.jsonBody?['ok'], isFalse);
        }
        expect(delegate.calls, isEmpty);
      },
    );

    test(
      'translates canonical REST routes, query parameters, defaults, and caller headers accurately',
      () async {
        final auth = 'Bearer ${server.authToken!}';

        // GET /v1/health exposes canonical endpoints & merged memory metrics.
        final health = await _sendRaw(
          client,
          'GET',
          '${server.baseUrl!}/v1/health',
          authHeader: auth,
        );
        expect(health.statusCode, HttpStatus.ok);
        expect(health.jsonBody?['app'], 'polyglot');
        expect(health.jsonBody?['version'], '2.3.4-test');
        expect(health.jsonBody?['pid'], pid);
        final mem = (health.jsonBody?['memory']! as Map<Object?, Object?>)
            .cast<String, Object?>();
        expect(mem['rssBytes'], isA<int>());
        expect(mem['sessionCount'], 3);
        expect(mem['activeEngineCount'], 1);
        final endpoints =
            (health.jsonBody?['endpoints']! as Map<Object?, Object?>)
                .cast<String, Object?>();
        expect(endpoints, const <String, Object?>{
          'rest': '/v1',
          'projects': '/v1/projects',
          'sessions': '/v1/sessions',
          'reapIdle': '/v1/sessions/reap-idle',
          'mcp': '/mcp',
        });

        // PATCH /v1/projects/{id}: omitted name vs empty string vs null clearName semantics.
        await _sendRaw(
          client,
          'PATCH',
          '${server.baseUrl!}/v1/projects/proj%2F1',
          authHeader: auth,
          rawBody: jsonEncode(const <String, Object?>{'pinned': true}),
        );
        expect(delegate.calls.last.method, 'updateProject');
        expect(delegate.calls.last.args['idOrPath'], 'proj/1');
        expect(delegate.calls.last.args['clearName'], isFalse);
        expect(delegate.calls.last.args['pinned'], isTrue);

        await _sendRaw(
          client,
          'PATCH',
          '${server.baseUrl!}/v1/projects/proj-1',
          authHeader: auth,
          rawBody: jsonEncode(const <String, Object?>{'name': '   '}),
        );
        expect(delegate.calls.last.args['clearName'], isTrue);

        await _sendRaw(
          client,
          'PATCH',
          '${server.baseUrl!}/v1/projects/proj-1',
          authHeader: auth,
          rawBody: jsonEncode(const <String, Object?>{'name': null}),
        );
        expect(delegate.calls.last.args['clearName'], isTrue);

        // GET /v1/sessions/{id} + GET /v1/sessions with pinned=false & limit.
        await _sendRaw(
          client,
          'GET',
          '${server.baseUrl!}/v1/sessions/sess%2F42',
          authHeader: auth,
        );
        expect(delegate.calls.last.method, 'getSession');
        expect(delegate.calls.last.args['sessionId'], 'sess/42');

        await _sendRaw(
          client,
          'GET',
          '${server.baseUrl!}/v1/sessions?projectId=p1&workspacePath=%2Facme%2Fdemo&pinned=false&limit=15',
          authHeader: auth,
        );
        expect(delegate.calls.last.method, 'listSessions');
        expect(delegate.calls.last.args, const <String, Object?>{
          'projectId': 'p1',
          'workspacePath': '/acme/demo',
          'pinned': false,
          'limit': 15,
        });

        // POST /v1/sessions propagates X-Polyglot-Session-Id header as callerSessionId.
        await _sendRaw(
          client,
          'POST',
          '${server.baseUrl!}/v1/sessions',
          authHeader: auth,
          extraHeaders: const <String, String>{
            'X-Polyglot-Session-Id': 'sess-parent-hdr',
          },
          rawBody: jsonEncode(const <String, Object?>{
            'projectId': 'p1',
            'workspacePath': '/acme/demo',
            'modelId': 'model-x',
            'thoughtLevel': 'high',
            'modeId': 'plan',
            'initialPrompt': 'Inspect logs',
            'reasoningEffort': 'high',
            'select': false,
          }),
        );
        expect(delegate.calls.last.method, 'createSession');
        expect(delegate.calls.last.args['callerSessionId'], 'sess-parent-hdr');
        expect(delegate.calls.last.args['select'], isFalse);
        expect(delegate.calls.last.args['modelId'], 'model-x');
        expect(delegate.calls.last.args['thoughtLevel'], 'high');
        expect(delegate.calls.last.args['modeId'], 'plan');

        // POST /v1/sessions/{id}/messages caller precedence:
        // callerSessionId > X-Polyglot-Session-Id.
        await _sendRaw(
          client,
          'POST',
          '${server.baseUrl!}/v1/sessions/sess-target/messages',
          authHeader: auth,
          extraHeaders: const <String, String>{
            'X-Polyglot-Session-Id': 'from-header',
          },
          rawBody: jsonEncode(const <String, Object?>{
            'prompt': 'hello',
            'callerSessionId': 'from-body',
            'queueIfBusy': false,
            'timeoutSec': 45,
          }),
        );
        expect(delegate.calls.last.method, 'sendToSession');
        expect(delegate.calls.last.args['prompt'], 'hello');
        expect(delegate.calls.last.args['callerSessionId'], 'from-body');
        expect(delegate.calls.last.args['queueIfBusy'], isFalse);
        expect(delegate.calls.last.args['timeoutSec'], 45);

        await _sendRaw(
          client,
          'POST',
          '${server.baseUrl!}/v1/sessions/sess-target/messages',
          authHeader: auth,
          extraHeaders: const <String, String>{
            'X-Polyglot-Session-Id': 'from-header',
          },
          rawBody: jsonEncode(const <String, Object?>{'prompt': 'via header'}),
        );
        expect(delegate.calls.last.args['prompt'], 'via header');
        expect(delegate.calls.last.args['callerSessionId'], 'from-header');
        expect(delegate.calls.last.args['queueIfBusy'], isTrue);

        // POST /v1/sessions/reap-idle empty body defaults.
        await _sendRaw(
          client,
          'POST',
          '${server.baseUrl!}/v1/sessions/reap-idle',
          authHeader: auth,
        );
        expect(delegate.calls.last.method, 'reapIdleSessions');
        expect(delegate.calls.last.args, const <String, Object?>{
          'includeActive': false,
          'unloadCold': true,
          'forceEligibleNow': true,
        });
      },
    );

    test(
      'rejects removed deprecated REST aliases and ignores legacy fromSessionId',
      () async {
        final auth = 'Bearer ${server.authToken!}';

        // Removed /v1/folders resource and copy-paste project subroutes return 404.
        const removedNotFound = <({String method, String path, String? body})>[
          (method: 'GET', path: '/v1/folders', body: null),
          (method: 'GET', path: '/v1/folders/proj-1/worktrees', body: null),
          (method: 'GET', path: '/v1/projects/proj-1/workspaces', body: null),
          (method: 'POST', path: '/v1/projects/proj-1/workspaces', body: '{}'),
          (method: 'GET', path: '/v1/projects/proj-1/transcript', body: null),
          (method: 'GET', path: '/v1/projects/proj-1/diffs', body: null),
        ];
        for (final req in removedNotFound) {
          final resp = await _sendRaw(
            client,
            req.method,
            '${server.baseUrl!}${req.path}',
            authHeader: auth,
            rawBody: req.body,
          );
          expect(
            resp.statusCode,
            HttpStatus.notFound,
            reason: '${req.method} ${req.path}',
          );
          expect(resp.jsonBody?['ok'], isFalse);
        }

        // GET /v1/projects/search no longer aliases session search; it falls
        // through to /v1/projects/{id} where GET is 405 Method Not Allowed.
        final projectSearch = await _sendRaw(
          client,
          'GET',
          '${server.baseUrl!}/v1/projects/search?q=hello',
          authHeader: auth,
        );
        expect(projectSearch.statusCode, HttpStatus.methodNotAllowed);
        expect(projectSearch.jsonBody?['ok'], isFalse);
        expect(delegate.calls, isEmpty);

        // Legacy fromSessionId is ignored on REST POST /v1/sessions/{id}/messages.
        await _sendRaw(
          client,
          'POST',
          '${server.baseUrl!}/v1/sessions/sess-target/messages',
          authHeader: auth,
          rawBody: jsonEncode(const <String, Object?>{
            'prompt': 'legacy field ignored',
            'fromSessionId': 'sess-legacy',
          }),
        );
        expect(delegate.calls.last.method, 'sendToSession');
        expect(delegate.calls.last.args['callerSessionId'], isNull);
      },
    );
  });

  group('PolyglotLocalApiServer MCP Streamable HTTP & JSON-RPC 2.0 matrix', () {
    late _FakePolyglotLocalApiDelegate delegate;
    late PolyglotLocalApiServer server;
    late HttpClient client;

    setUp(() async {
      delegate = _FakePolyglotLocalApiDelegate();
      server = PolyglotLocalApiServer(delegate: delegate);
      await server.ensureStarted();
      client = HttpClient();
    });

    tearDown(() async {
      client.close(force: true);
      await server.close();
    });

    test(
      'enforces HTTP method framing (DELETE 204, GET/PUT 405, empty POST 202, notification 202)',
      () async {
        final auth = 'Bearer ${server.authToken!}';
        final mcpUrl = '${server.baseUrl!}/mcp';

        final delResp = await _sendRaw(
          client,
          'DELETE',
          mcpUrl,
          authHeader: auth,
        );
        expect(delResp.statusCode, HttpStatus.noContent);
        expect(delResp.rawBody, isEmpty);

        for (final method in const <String>['GET', 'PUT']) {
          final resp = await _sendRaw(client, method, mcpUrl, authHeader: auth);
          expect(resp.statusCode, HttpStatus.methodNotAllowed, reason: method);
        }

        // Empty and whitespace-only POST bodies -> 202 Accepted.
        for (final body in const <String>['', '   \n\t  ']) {
          final resp = await _sendRaw(
            client,
            'POST',
            mcpUrl,
            authHeader: auth,
            rawBody: body,
          );
          expect(resp.statusCode, HttpStatus.accepted);
        }

        // JSON-RPC notifications (omitted id or null id) -> 202 Accepted.
        for (final notif in const <Map<String, Object?>>[
          <String, Object?>{
            'jsonrpc': '2.0',
            'method': 'notifications/initialized',
          },
          <String, Object?>{
            'jsonrpc': '2.0',
            'id': null,
            'method': 'notifications/cancelled',
          },
        ]) {
          final resp = await _postMcpRpc(client, server, payload: notif);
          expect(resp.statusCode, HttpStatus.accepted);
        }
      },
    );

    test(
      'enforces JSON-RPC 2.0 error matrix (-32600, 500 invalid JSON, ping, initialize default, -32601, -32602)',
      () async {
        final auth = 'Bearer ${server.authToken!}';
        final mcpUrl = '${server.baseUrl!}/mcp';

        // Non-object valid JSON -> 200 with JSON-RPC -32600 Invalid Request.
        for (final nonObj in const <String>['[]', '"str"', '42', 'true']) {
          final resp = await _sendRaw(
            client,
            'POST',
            mcpUrl,
            authHeader: auth,
            rawBody: nonObj,
          );
          expect(resp.statusCode, HttpStatus.ok, reason: nonObj);
          expect(resp.jsonBody?['jsonrpc'], '2.0');
          expect(resp.jsonBody?['id'], isNull);
          final err = (resp.jsonBody?['error']! as Map<Object?, Object?>)
              .cast<String, Object?>();
          expect(err['code'], -32600);
          expect(err['message'], 'Invalid Request');
        }

        // Syntactically invalid JSON -> 500 Internal Server Error.
        final badJson = await _sendRaw(
          client,
          'POST',
          mcpUrl,
          authHeader: auth,
          rawBody: '{not valid json',
        );
        expect(badJson.statusCode, HttpStatus.internalServerError);
        expect(badJson.jsonBody?['ok'], isFalse);

        // ping supports both integer and string JSON-RPC ids.
        for (final id in const <Object>[7, 'req-ping-1']) {
          final ping = await _postMcpRpc(
            client,
            server,
            payload: <String, Object?>{
              'jsonrpc': '2.0',
              'id': id,
              'method': 'ping',
            },
          );
          expect(ping.statusCode, HttpStatus.ok);
          expect(ping.jsonBody['id'], id);
          expect(ping.jsonBody['result'], const <String, Object?>{});
        }

        // initialize defaults protocolVersion when omitted, echoes appVersion,
        // and includes canonical instructions from Rust acpd-ffi (ADR 0005).
        final initDefault = await _postMcpRpc(
          client,
          server,
          payload: const <String, Object?>{
            'jsonrpc': '2.0',
            'id': 10,
            'method': 'initialize',
          },
        );
        expect(initDefault.statusCode, HttpStatus.ok);
        final initResult =
            (initDefault.jsonBody['result']! as Map<Object?, Object?>)
                .cast<String, Object?>();
        expect(initResult['protocolVersion'], '2025-06-18');
        expect(
          ((initResult['capabilities']! as Map)['tools']!
              as Map)['listChanged'],
          isFalse,
        );
        final serverInfo =
            (initResult['serverInfo']! as Map<Object?, Object?>)
                .cast<String, Object?>();
        expect(serverInfo['name'], PolyglotLocalApiServer.mcpServerName);
        expect(serverInfo['version'], '2.3.4-test');
        expect(initResult['instructions'], isA<String>());
        expect(
          initResult['instructions']! as String,
          contains('ASYNC-FIRST DISPATCH RULE'),
        );
        expect(
          initResult['instructions']! as String,
          contains('bypassPermissions'),
        );

        // Unknown RPC method -> -32601.
        final unknownMethod = await _postMcpRpc(
          client,
          server,
          payload: const <String, Object?>{
            'jsonrpc': '2.0',
            'id': 11,
            'method': 'resources/list',
          },
        );
        expect(unknownMethod.statusCode, HttpStatus.ok);
        final methodErr =
            (unknownMethod.jsonBody['error']! as Map<Object?, Object?>)
                .cast<String, Object?>();
        expect(methodErr['code'], -32601);
        expect(methodErr['message'], contains('resources/list'));

        // Empty / missing / unknown tool name -> -32602.
        for (final params in const <Map<String, Object?>>[
          <String, Object?>{},
          <String, Object?>{'name': ''},
          <String, Object?>{'name': '   '},
          <String, Object?>{'name': 'polyglot_nonexistent_tool'},
        ]) {
          final resp = await _postMcpRpc(
            client,
            server,
            payload: <String, Object?>{
              'jsonrpc': '2.0',
              'id': 12,
              'method': 'tools/call',
              'params': params,
            },
          );
          expect(resp.statusCode, HttpStatus.ok);
          final err = (resp.jsonBody['error']! as Map<Object?, Object?>)
              .cast<String, Object?>();
          expect(err['code'], -32602);
          expect(err['message'], contains('Unknown tool'));
        }
      },
    );
  });

  group('PolyglotLocalApiServer MCP scope paths & anti-spoofing', () {
    late _FakePolyglotLocalApiDelegate delegate;
    late PolyglotLocalApiServer server;
    late HttpClient client;

    setUp(() async {
      delegate = _FakePolyglotLocalApiDelegate();
      server = PolyglotLocalApiServer(delegate: delegate);
      await server.ensureStarted();
      client = HttpClient();
    });

    tearDown(() async {
      client.close(force: true);
      await server.close();
    });

    test(
      'parses all 4 canonical scoped /mcp paths and strictly prioritizes URL path over spoofed headers',
      () async {
        final ext = _FakeMcpExtension();
        server.registerMcpExtension(ext);

        final cases =
            <
              ({
                String label,
                String path,
                Map<String, String> headers,
                String expectedSession,
                String? expectedBranch,
              })
            >[
              (
                label: 'short session path overrides spoofed session header',
                path: '/mcp/sess%2Fpath-1',
                headers: const <String, String>{
                  'X-Polyglot-Session-Id': 'sess-spoofed',
                },
                expectedSession: 'sess/path-1',
                expectedBranch: null,
              ),
              (
                label:
                    'short session+branch path overrides both spoofed headers',
                path: '/mcp/sess-path-2/branches/br%2Fpath-2',
                headers: const <String, String>{
                  'X-Polyglot-Session-Id': 'sess-spoofed',
                  'X-Polyglot-Branch-Id': 'br-spoofed',
                },
                expectedSession: 'sess-path-2',
                expectedBranch: 'br/path-2',
              ),
              (
                label: 'explicit /mcp/sessions/{id} overrides spoofed header',
                path: '/mcp/sessions/sess-path-3',
                headers: const <String, String>{
                  'X-Polyglot-Session-Id': 'sess-spoofed',
                },
                expectedSession: 'sess-path-3',
                expectedBranch: null,
              ),
              (
                label:
                    'explicit /mcp/sessions/{id}/branches/{bid} overrides both spoofed headers',
                path: '/mcp/sessions/sess-path-4/branches/br-path-4',
                headers: const <String, String>{
                  'X-Polyglot-Session-Id': 'sess-spoofed',
                  'X-Polyglot-Branch-Id': 'br-spoofed',
                },
                expectedSession: 'sess-path-4',
                expectedBranch: 'br-path-4',
              ),
            ];

        for (final c in cases) {
          ext.calls.clear();
          final res = await _callMcpTool(
            client,
            server,
            path: c.path,
            extraHeaders: c.headers,
            name: ext.toolName,
            arguments: const <String, Object?>{'value': 'probe'},
          );
          expect(res.isError, isFalse, reason: c.label);
          expect(ext.calls, hasLength(1), reason: c.label);
          expect(
            ext.calls.single.callerSessionId,
            c.expectedSession,
            reason: c.label,
          );
          expect(
            ext.calls.single.callerBranchId,
            c.expectedBranch,
            reason: c.label,
          );
        }

        // Unscoped /mcp falls back to X-Polyglot-Session-Id / X-Polyglot-Branch-Id headers.
        ext.calls.clear();
        await _callMcpTool(
          client,
          server,
          path: '/mcp',
          extraHeaders: const <String, String>{
            'X-Polyglot-Session-Id': 'sess-hdr-only',
            'X-Polyglot-Branch-Id': 'br-hdr-only',
          },
          name: ext.toolName,
        );
        expect(ext.calls.single.callerSessionId, 'sess-hdr-only');
        expect(ext.calls.single.callerBranchId, 'br-hdr-only');

        // On polyglot_send_to_session, URL-verified callerSessionId overrides
        // spoofed headers and legacy args.fromSessionId is ignored everywhere.
        delegate.calls.clear();
        await _callMcpTool(
          client,
          server,
          path: '/mcp/sessions/sess-verified',
          extraHeaders: const <String, String>{
            'X-Polyglot-Session-Id': 'sess-spoofed-header',
          },
          name: 'polyglot_send_to_session',
          arguments: const <String, Object?>{
            'sessionId': 'sess-target',
            'prompt': 'hi',
            'fromSessionId': 'sess-spoofed-arg',
          },
        );
        expect(delegate.calls.single.method, 'sendToSession');
        expect(delegate.calls.single.args['callerSessionId'], 'sess-verified');

        delegate.calls.clear();
        await _callMcpTool(
          client,
          server,
          path: '/mcp',
          name: 'polyglot_send_to_session',
          arguments: const <String, Object?>{
            'sessionId': 'sess-target',
            'prompt': 'unscoped without header',
            'fromSessionId': 'sess-legacy-ignored',
          },
        );
        expect(delegate.calls.single.method, 'sendToSession');
        expect(delegate.calls.single.args['callerSessionId'], isNull);
      },
    );
  });

  group('PolyglotLocalApiServer branch guardrails & canonical tool dispatch', () {
    late _FakePolyglotLocalApiDelegate delegate;
    late PolyglotLocalApiServer server;
    late HttpClient client;

    setUp(() async {
      delegate = _FakePolyglotLocalApiDelegate();
      server = PolyglotLocalApiServer(delegate: delegate);
      await server.ensureStarted();
      client = HttpClient();
    });

    tearDown(() async {
      client.close(force: true);
      await server.close();
    });

    test(
      'polyglot_branch_fanout blocks any non-empty callerBranchId with 409 without invoking delegate',
      () async {
        // 1. Direct executeLocalMcpTool returns HTTP 409 Conflict immediately.
        final direct = await PolyglotLocalApiServer.executeLocalMcpTool(
          delegate: delegate,
          toolName: 'polyglot_branch_fanout',
          args: const <String, Object?>{
            'sessionId': 'sess-1',
            'prompt': 'Nested fanout',
            'targets': <String>['codex'],
            'fanoutDepth': 0,
          },
          callerSessionId: 'sess-1',
          callerBranchId: 'br-child-1',
        );
        expect(direct, isNotNull);
        expect(direct!.statusCode, HttpStatus.conflict);
        expect(direct.body['ok'], isFalse);
        expect(direct.body['error'], contains('max_fanout_depth_exceeded'));
        expect(delegate.calls, isEmpty);

        // 2. HTTP /mcp rejects branch-scoped fanout across short path, /sessions path, and header.
        for (final entry in const <({String path, Map<String, String>? hdr})>[
          (path: '/mcp/sess-1/branches/br-1', hdr: null),
          (path: '/mcp/sessions/sess-1/branches/br-2', hdr: null),
          (
            path: '/mcp',
            hdr: <String, String>{'X-Polyglot-Branch-Id': 'br-hdr'},
          ),
        ]) {
          final res = await _callMcpTool(
            client,
            server,
            path: entry.path,
            extraHeaders: entry.hdr,
            name: 'polyglot_branch_fanout',
            arguments: const <String, Object?>{
              'sessionId': 'sess-1',
              'prompt': 'Nested fanout',
              'targets': <String>['codex'],
            },
          );
          expect(res.isError, isTrue, reason: entry.path);
          expect(res.body['ok'], isFalse);
          expect(res.body['error'], contains('max_fanout_depth_exceeded'));
        }
        expect(delegate.calls, isEmpty);

        // 3. Mainline fanout normalizes mixed string/object targets and defaults sessionId.
        final ok = await _callMcpTool(
          client,
          server,
          path: '/mcp/sess-main',
          name: 'polyglot_branch_fanout',
          arguments: const <String, Object?>{
            'prompt': 'Compare approaches',
            'targets': <Object?>[
              '  codex  ',
              <String, Object?>{'agentProfileId': 'agy', 'title': 'Second'},
            ],
            'anchorEntryId': 'u-1',
            'returnPolicy': 'manual',
            'waitForCompletion': true,
            'timeoutSec': 90,
          },
        );
        expect(ok.isError, isFalse);
        expect(delegate.calls.single.method, 'branchFanout');
        expect(delegate.calls.single.args['sessionId'], 'sess-main');
        expect(delegate.calls.single.args['targets'], <Map<String, Object?>>[
          <String, Object?>{'agentProfileId': 'codex'},
          <String, Object?>{'agentProfileId': 'agy', 'title': 'Second'},
        ]);
        expect(delegate.calls.single.args['anchorEntryId'], 'u-1');
        expect(delegate.calls.single.args['returnPolicy'], 'manual');
        expect(delegate.calls.single.args['waitForCompletion'], isTrue);
        expect(delegate.calls.single.args['timeoutSec'], 90);
      },
    );

    test(
      'polyglot_branch_return forces landedBy="agent" (tamper-proof) and resolves sessionId/branchId defaults',
      () async {
        // Attempt to spoof landedBy: 'user' -> delegate MUST still receive landedBy: 'agent'.
        final res = await _callMcpTool(
          client,
          server,
          path: '/mcp/sessions/sess-1/branches/br-default',
          name: 'polyglot_branch_return',
          arguments: const <String, Object?>{
            'summary': 'Agent branch conclusion',
            'landedBy': 'user',
            'switchAdopted': true,
          },
        );
        expect(res.isError, isFalse);
        expect(delegate.calls.single.method, 'branchReturn');
        expect(delegate.calls.single.args, const <String, Object?>{
          'sessionId': 'sess-1',
          'branchId': 'br-default',
          'summary': 'Agent branch conclusion',
          'disposeUpstream': true,
          'switchAdopted': true,
          'landedBy': 'agent',
        });

        // Missing branchId on unscoped /mcp -> 400 error without calling delegate.
        delegate.calls.clear();
        final missingBranch = await _callMcpTool(
          client,
          server,
          path: '/mcp/sess-1',
          name: 'polyglot_branch_return',
          arguments: const <String, Object?>{'summary': 'No branch id'},
        );
        expect(missingBranch.isError, isTrue);
        expect(missingBranch.body['error'], contains('branchId'));
        expect(delegate.calls, isEmpty);

        // polyglot_branch_peek resolves scoped sessionId/branchId and defaults includeSiblingSummaries=true.
        final peek = await _callMcpTool(
          client,
          server,
          path: '/mcp/sess-1/branches/br-peek',
          name: 'polyglot_branch_peek',
          arguments: const <String, Object?>{
            'sinceEntryId': 'e-5',
            'readBranchId': 'br-peer',
          },
        );
        expect(peek.isError, isFalse);
        expect(delegate.calls.single.method, 'branchPeek');
        expect(delegate.calls.single.args, const <String, Object?>{
          'sessionId': 'sess-1',
          'branchId': 'br-peek',
          'sinceEntryId': 'e-5',
          'includeSiblingSummaries': true,
          'readBranchId': 'br-peer',
        });
      },
    );

    test(
      'validates required arguments on canonical MCP tools before calling delegate',
      () async {
        const invalidCases = <({String tool, Map<String, Object?> args})>[
          (tool: 'polyglot_add_project', args: <String, Object?>{}),
          (tool: 'polyglot_update_project', args: <String, Object?>{}),
          (tool: 'polyglot_remove_project', args: <String, Object?>{}),
          (tool: 'polyglot_list_worktrees', args: <String, Object?>{}),
          (tool: 'polyglot_create_worktree', args: <String, Object?>{}),
          (tool: 'polyglot_update_session', args: <String, Object?>{}),
          (tool: 'polyglot_delete_session', args: <String, Object?>{}),
          (tool: 'polyglot_read_session', args: <String, Object?>{}),
          (tool: 'polyglot_search_sessions', args: <String, Object?>{}),
          (tool: 'polyglot_read_session_diffs', args: <String, Object?>{}),
          (
            tool: 'polyglot_send_to_session',
            args: <String, Object?>{'prompt': '  '},
          ),
          (
            tool: 'polyglot_branch_fanout',
            args: <String, Object?>{
              'sessionId': 'sess-1',
              'prompt': 'hi',
              'targets': <Object?>[],
            },
          ),
          (tool: 'polyglot_branch_peek', args: <String, Object?>{}),
        ];

        for (final c in invalidCases) {
          final res = await _callMcpTool(
            client,
            server,
            name: c.tool,
            arguments: c.args,
          );
          expect(res.isError, isTrue, reason: c.tool);
          expect(res.body['ok'], isFalse, reason: c.tool);
        }
        expect(delegate.calls, isEmpty);
      },
    );
  });

  group(
    'PolyglotLocalApiServer remote nodeId forwarding, enrichment, and ui_mode',
    () {
      late _FakePolyglotLocalApiDelegate delegate;
      late PolyglotLocalApiServer server;
      late HttpClient client;

      setUp(() async {
        delegate = _FakePolyglotLocalApiDelegate();
        server = PolyglotLocalApiServer(delegate: delegate);
        await server.ensureStarted();
        client = HttpClient();
      });

      tearDown(() async {
        client.close(force: true);
        await server.close();
      });

      test(
        'returns default disconnected polyglot_list_nodes and wraps unconfigured remote nodeId as 503 isError:true',
        () async {
          // Without attachRemoteMcpBridge, polyglot_list_nodes returns disconnected default.
          final nodes = await _callMcpTool(
            client,
            server,
            name: 'polyglot_list_nodes',
          );
          expect(nodes.isError, isFalse);
          expect(nodes.body, const <String, Object?>{
            'ok': true,
            'connected': false,
            'nodes': <Object?>[],
          });

          // Passing a remote nodeId without _remoteMcpForwarder returns 503 wrapped as isError: true.
          final remoteErr = await _callMcpTool(
            client,
            server,
            name: 'polyglot_list_projects',
            arguments: const <String, Object?>{'nodeId': 'node-remote-1'},
          );
          expect(remoteErr.isError, isTrue);
          expect(remoteErr.body['ok'], isFalse);
          expect(
            remoteErr.body['error'],
            'Remote Relay Hub bridge is not configured on this Polyglot instance.',
          );
          expect(delegate.calls, isEmpty);
        },
      );

      test(
        'strips nodeId when forwarding remote calls, filters delegationChain, enriches only successful session tools, and forwards remote extension tools',
        () async {
          final ext = _FakeMcpExtension();
          server.registerMcpExtension(ext);

          final forwarded =
              <
                ({
                  String nodeId,
                  String toolName,
                  Map<String, Object?> args,
                  String? callerSessionId,
                  List<String> delegationChain,
                })
              >[];
          var nextRemoteResponse = const LocalApiResponse.ok(<String, Object?>{
            'ok': true,
            'session': <String, Object?>{'id': 'sess-remote-1'},
          });

          server.attachRemoteMcpBridge(
            getLocalNodeId: () => 'node-local-paired',
            getLocalNodeIdentity: () => LocalNodeIdentity(
              localEngineNodeId: kDesktopLocalEngineNodeId,
              pairedDeviceId: 'node-local-paired',
            ),
            onListRemoteNodes: () => const <String, Object?>{
              'ok': true,
              'connected': true,
              'localNodeId': 'node-local-paired',
              'localDeviceName': 'Local Studio',
              'nodes': <Map<String, Object?>>[
                <String, Object?>{
                  'nodeId': 'node-remote-2',
                  'name': 'Remote Workstation',
                  'online': true,
                },
              ],
            },
            onForwardRemoteMcpTool:
                ({
                  required String nodeId,
                  required String toolName,
                  required Map<String, Object?> args,
                  String? callerSessionId,
                  List<String> delegationChain = const <String>[],
                }) async {
                  forwarded.add((
                    nodeId: nodeId,
                    toolName: toolName,
                    args: Map<String, Object?>.of(args),
                    callerSessionId: callerSessionId,
                    delegationChain: List<String>.of(delegationChain),
                  ));
                  return nextRemoteResponse;
                },
          );

          // 1. Remote session tool: nodeId is stripped from forwarded args, delegationChain keeps strings only,
          //    and successful response is enriched with target nodeId, session.nodeId, and nodeName.
          final remoteCreate = await _callMcpTool(
            client,
            server,
            path: '/mcp/sess-caller-1',
            name: 'polyglot_create_session',
            arguments: const <String, Object?>{
              'nodeId': '  node-remote-2  ',
              'title': 'Worker',
              'delegationChain': <Object?>['sess-0', 123, 'sess-1'],
            },
          );
          expect(remoteCreate.isError, isFalse);
          expect(delegate.calls, isEmpty);
          expect(forwarded, hasLength(1));
          expect(forwarded.single.nodeId, 'node-remote-2');
          expect(forwarded.single.toolName, 'polyglot_create_session');
          expect(forwarded.single.args.containsKey('nodeId'), isFalse);
          expect(forwarded.single.args['title'], 'Worker');
          expect(forwarded.single.callerSessionId, 'sess-caller-1');
          expect(forwarded.single.delegationChain, <String>[
            'sess-0',
            'sess-1',
          ]);
          expect(remoteCreate.body['nodeId'], 'node-remote-2');
          expect(remoteCreate.body['nodeName'], 'Remote Workstation');
          expect(
            (remoteCreate.body['session']! as Map<Object?, Object?>)['nodeId'],
            'node-remote-2',
          );

          // 2. Remote error response (!isSuccess) must NOT be enriched with nodeId/nodeName.
          forwarded.clear();
          nextRemoteResponse = LocalApiResponse.error(
            HttpStatus.serviceUnavailable,
            'peer offline',
          );
          final remoteFail = await _callMcpTool(
            client,
            server,
            name: 'polyglot_read_session',
            arguments: const <String, Object?>{
              'nodeId': 'node-remote-2',
              'id': 'sess-remote-1',
            },
          );
          expect(remoteFail.isError, isTrue);
          expect(remoteFail.body.containsKey('nodeId'), isFalse);
          expect(remoteFail.body.containsKey('nodeName'), isFalse);

          // 3. Non-session tool (polyglot_list_projects) must NOT receive session-portal nodeId/nodeName enrichment.
          forwarded.clear();
          nextRemoteResponse = const LocalApiResponse.ok(<String, Object?>{
            'ok': true,
            'projects': <Object?>[],
          });
          final remoteProjects = await _callMcpTool(
            client,
            server,
            name: 'polyglot_list_projects',
            arguments: const <String, Object?>{'nodeId': 'node-remote-2'},
          );
          expect(remoteProjects.isError, isFalse);
          expect(remoteProjects.body.containsKey('nodeId'), isFalse);
          expect(remoteProjects.body.containsKey('nodeName'), isFalse);

          // 4. Remote extension tool forwards to remote peer instead of running locally,
          //    and tools/list injects optional nodeId onto extension tool schemas.
          forwarded.clear();
          nextRemoteResponse = const LocalApiResponse.ok(<String, Object?>{
            'ok': true,
            'remoteExtension': true,
          });
          final remoteExt = await _callMcpTool(
            client,
            server,
            name: ext.toolName,
            arguments: const <String, Object?>{
              'nodeId': 'node-remote-2',
              'value': 'ping',
            },
          );
          expect(remoteExt.isError, isFalse);
          expect(remoteExt.body['remoteExtension'], isTrue);
          expect(ext.calls, isEmpty);
          expect(forwarded.single.toolName, ext.toolName);
          expect(forwarded.single.args.containsKey('nodeId'), isFalse);

          final listRpc = await _postMcpRpc(
            client,
            server,
            payload: const <String, Object?>{
              'jsonrpc': '2.0',
              'id': 99,
              'method': 'tools/list',
            },
          );
          final tools =
              ((listRpc.jsonBody['result']! as Map)['tools']! as List<Object?>)
                  .cast<Map<Object?, Object?>>();
          final extToolDef = tools.singleWhere(
            (t) => t['name'] == ext.toolName,
          );
          final extProps =
              ((extToolDef['inputSchema']! as Map)['properties']!
                      as Map<Object?, Object?>)
                  .cast<String, Object?>();
          expect(extProps.containsKey('nodeId'), isTrue);

          // 5. Local session tool preserves pre-existing non-empty nodeId/nodeName without overwriting.
          delegate.responders['readSession'] = (_) async =>
              const LocalApiResponse.ok(<String, Object?>{
                'ok': true,
                'nodeId': 'node-already-set',
                'nodeName': 'Custom Name',
                'session': <String, Object?>{
                  'id': 'sess-1',
                  'nodeId': 'node-session-preserved',
                },
              });
          final preserved = await _callMcpTool(
            client,
            server,
            name: 'polyglot_read_session',
            arguments: const <String, Object?>{'id': 'sess-1'},
          );
          expect(preserved.isError, isFalse);
          expect(preserved.body['nodeId'], 'node-already-set');
          expect(preserved.body['nodeName'], 'Custom Name');
          expect(
            (preserved.body['session']! as Map<Object?, Object?>)['nodeId'],
            'node-session-preserved',
          );
        },
      );

      test(
        'polyglot_set_ui_mode returns complete canonical fields, normalizes mode, handles minimal delegate & error passthrough',
        () async {
          // 1. Query mode (no args): omits forced, includes previousShowChainOfThought.
          final query = await _callMcpTool(
            client,
            server,
            name: 'polyglot_set_ui_mode',
          );
          expect(query.isError, isFalse);
          expect(query.body, const <String, Object?>{
            'ok': true,
            'mode': 'studio',
            'currentMode': 'studio',
            'previousMode': 'studio',
            'applied': false,
            'changed': false,
            'visible': true,
            'showChainOfThought': true,
            'previousShowChainOfThought': true,
          });
          expect(query.body.containsKey('forced'), isFalse);

          // 2. Normalized mode ('  ROOM  ') with force: false omits forced and flips to room.
          final toRoom = await _callMcpTool(
            client,
            server,
            name: 'polyglot_set_ui_mode',
            arguments: const <String, Object?>{
              'mode': '  ROOM  ',
              'force': false,
            },
          );
          expect(toRoom.isError, isFalse);
          expect(toRoom.body, const <String, Object?>{
            'ok': true,
            'mode': 'room',
            'currentMode': 'room',
            'previousMode': 'studio',
            'applied': true,
            'changed': true,
            'visible': false,
            'showChainOfThought': false,
            'previousShowChainOfThought': true,
          });
          expect(toRoom.body.containsKey('forced'), isFalse);

          // 3. Switch to studio with force: true includes forced: true and complete fields.
          final toStudioForced = await _callMcpTool(
            client,
            server,
            name: 'polyglot_set_ui_mode',
            arguments: const <String, Object?>{'mode': 'Studio', 'force': true},
          );
          expect(toStudioForced.isError, isFalse);
          expect(toStudioForced.body, const <String, Object?>{
            'ok': true,
            'mode': 'studio',
            'currentMode': 'studio',
            'previousMode': 'room',
            'applied': true,
            'changed': true,
            'visible': true,
            'showChainOfThought': true,
            'previousShowChainOfThought': false,
            'forced': true,
          });

          // 4. Minimal delegate response (missing showChainOfThought/previous/changed) falls back deterministically.
          delegate.responders['setChainOfThoughtVisibility'] = (_) async =>
              const LocalApiResponse.ok(<String, Object?>{'ok': true});
          final fallbackRoom = await _callMcpTool(
            client,
            server,
            name: 'polyglot_set_ui_mode',
            arguments: const <String, Object?>{'mode': 'room'},
          );
          expect(fallbackRoom.isError, isFalse);
          expect(fallbackRoom.body, const <String, Object?>{
            'ok': true,
            'mode': 'room',
            'currentMode': 'room',
            'previousMode': 'room',
            'applied': true,
            'changed': false,
            'visible': false,
            'showChainOfThought': false,
            'previousShowChainOfThought': false,
          });

          // 5. Delegate error passes through verbatim as isError: true.
          delegate.responders['setChainOfThoughtVisibility'] = (_) async =>
              LocalApiResponse.error(
                HttpStatus.internalServerError,
                'settings write failed',
              );
          final delegateErr = await _callMcpTool(
            client,
            server,
            name: 'polyglot_set_ui_mode',
            arguments: const <String, Object?>{'mode': 'studio'},
          );
          expect(delegateErr.isError, isTrue);
          expect(delegateErr.body, const <String, Object?>{
            'ok': false,
            'error': 'settings write failed',
          });

          // 6. Non-string mode, invalid mode string, and non-bool force fail validation without calling delegate.
          delegate.calls.clear();
          for (final badArgs in const <Map<String, Object?>>[
            <String, Object?>{'mode': 123},
            <String, Object?>{'mode': 'zen'},
            <String, Object?>{'mode': 'room', 'force': 'true'},
          ]) {
            final res = await _callMcpTool(
              client,
              server,
              name: 'polyglot_set_ui_mode',
              arguments: badArgs,
            );
            expect(res.isError, isTrue, reason: '$badArgs');
            expect(res.body['ok'], isFalse, reason: '$badArgs');
          }
          expect(delegate.calls, isEmpty);
        },
      );

      test(
        'sources core MCP tool schemas and polyglot_set_ui_mode from Rust acpd-ffi while preserving Desktop overlays and custom extension nodeId bounds',
        () async {
          final rustSpec = AcpdFfiService.tryLoadSharedMcpProtocolSpec();
          expect(
            rustSpec,
            isNotNull,
            reason:
                'Pinned acpd-ffi shared library must be staged for Desktop MCP SoT tests',
          );

          final customNodeIdExt = _FakeMcpExtension(
            toolName: 'polyglot_ext_custom_node',
            customToolDefinitions: const <Map<String, Object?>>[
              <String, Object?>{
                'name': 'polyglot_ext_custom_node',
                'description': 'Extension with custom bounded nodeId.',
                'inputSchema': <String, Object?>{
                  'type': 'object',
                  'properties': <String, Object?>{
                    'nodeId': <String, Object?>{
                      'type': 'string',
                      'maxLength': 128,
                    },
                  },
                },
              },
            ],
          );
          server.registerMcpExtension(customNodeIdExt);

          final listRpc = await _postMcpRpc(
            client,
            server,
            payload: const <String, Object?>{
              'jsonrpc': '2.0',
              'id': 101,
              'method': 'tools/list',
            },
          );
          expect(listRpc.statusCode, HttpStatus.ok);
          final tools =
              ((listRpc.jsonBody['result']! as Map)['tools']! as List<Object?>)
                  .cast<Map<Object?, Object?>>();
          final byName = <String, Map<String, Object?>>{
            for (final t in tools)
              t['name']! as String: t.cast<String, Object?>(),
          };
          expect(byName.length, tools.length, reason: 'No duplicate tool names');
          expect(
            byName.length,
            rustSpec!.coreTools.length + 2,
            reason:
                '18 Rust core tools + polyglot_set_ui_mode + 1 registered host extension',
          );
          expect(byName.containsKey('polyglot_set_cot_visibility'), isFalse);

          // Rust SoT permission symmetry + Desktop additive orchestration overlay.
          final createProps =
              ((byName['polyglot_create_session']!['inputSchema']!
                      as Map)['properties']!
                  as Map<Object?, Object?>);
          expect(
            createProps.keys,
            containsAll(<String>[
              'bypassPermissions',
              'initialPrompt',
              'reasoningEffort',
              'notifyParentOnComplete',
              'nodeId',
            ]),
          );
          final sendProps =
              ((byName['polyglot_send_to_session']!['inputSchema']!
                      as Map)['properties']!
                  as Map<Object?, Object?>);
          expect(
            sendProps.keys,
            containsAll(<String>[
              'bypassPermissions',
              'notifyParentOnComplete',
              'nodeId',
            ]),
          );

          // polyglot_set_ui_mode comes from Rust standardExtensionTools (includes showCot & nodeId).
          final uiModeProps =
              ((byName['polyglot_set_ui_mode']!['inputSchema']!
                      as Map)['properties']!
                  as Map<Object?, Object?>);
          expect(
            uiModeProps.keys,
            containsAll(<String>['mode', 'force', 'showCot', 'nodeId']),
          );

          // Extension declaring its own bounded nodeId retains its custom constraints.
          final extNodeId =
              (((byName[customNodeIdExt.toolName]!['inputSchema']!
                              as Map)['properties']!
                          as Map)['nodeId']!
                      as Map<Object?, Object?>)
                  .cast<String, Object?>();
          expect(extNodeId['maxLength'], 128);
        },
      );

      test(
        'supports stubbed or unavailable mcpProtocolSpecProvider cleanly for initialize and host extensions',
        () async {
          final stubSpec = AcpdMcpProtocolSpec(
            serverName: 'polyglot_app',
            defaultProtocolVersion: '2026-01-01',
            instructions: 'Stubbed Rust MCP instructions.',
            coreTools: const <Map<String, Object?>>[
              <String, Object?>{
                'name': 'polyglot_list_nodes',
                'description': 'Stub list nodes.',
                'inputSchema': <String, Object?>{
                  'type': 'object',
                  'properties': <String, Object?>{},
                },
              },
            ],
            standardExtensionTools: const <String, Map<String, Object?>>{},
          );

          final stubServer = PolyglotLocalApiServer(
            delegate: delegate,
            mcpProtocolSpecProvider: () => stubSpec,
          )..registerMcpExtension(_FakeMcpExtension());
          await stubServer.ensureStarted();
          addTearDown(stubServer.close);

          final stubInit = await _postMcpRpc(
            client,
            stubServer,
            payload: const <String, Object?>{
              'jsonrpc': '2.0',
              'id': 1,
              'method': 'initialize',
            },
          );
          final stubInitResult =
              (stubInit.jsonBody['result']! as Map<Object?, Object?>)
                  .cast<String, Object?>();
          expect(stubInitResult['protocolVersion'], '2026-01-01');
          expect(
            stubInitResult['instructions'],
            'Stubbed Rust MCP instructions.',
          );

          final stubList = await _postMcpRpc(
            client,
            stubServer,
            payload: const <String, Object?>{
              'jsonrpc': '2.0',
              'id': 2,
              'method': 'tools/list',
            },
          );
          final stubTools =
              ((stubList.jsonBody['result']! as Map)['tools']! as List<Object?>)
                  .cast<Map<Object?, Object?>>();
          expect(
            stubTools.map((t) => t['name']),
            equals(<String>['polyglot_list_nodes', 'polyglot_ext_echo']),
          );

          // Unavailable FFI (spec == null) falls back cleanly without crashing.
          final nullSpecServer = PolyglotLocalApiServer(
            delegate: delegate,
            mcpProtocolSpecProvider: () => null,
          )..registerMcpExtension(_FakeMcpExtension());
          await nullSpecServer.ensureStarted();
          addTearDown(nullSpecServer.close);

          final nullInit = await _postMcpRpc(
            client,
            nullSpecServer,
            payload: const <String, Object?>{
              'jsonrpc': '2.0',
              'id': 3,
              'method': 'initialize',
            },
          );
          final nullInitResult =
              (nullInit.jsonBody['result']! as Map<Object?, Object?>)
                  .cast<String, Object?>();
          expect(
            nullInitResult['protocolVersion'],
            kFallbackLocalApiMcpProtocolVersion,
          );
          expect(nullInitResult.containsKey('instructions'), isFalse);

          final nullList = await _postMcpRpc(
            client,
            nullSpecServer,
            payload: const <String, Object?>{
              'jsonrpc': '2.0',
              'id': 4,
              'method': 'tools/list',
            },
          );
          final nullTools =
              ((nullList.jsonBody['result']! as Map)['tools']! as List<Object?>)
                  .cast<Map<Object?, Object?>>();
          expect(
            nullTools.map((t) => t['name']),
            equals(<String>['polyglot_ext_echo']),
          );
        },
      );
    },
  );
}
