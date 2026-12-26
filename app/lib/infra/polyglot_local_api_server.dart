import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

/// Structured response returned by [PolyglotLocalApiDelegate] methods and
/// translated into either HTTP+JSON REST responses or MCP tool results.
final class LocalApiResponse {
  const LocalApiResponse({
    required this.statusCode,
    required this.body,
  });

  const LocalApiResponse.ok(Map<String, Object?> payload)
    : statusCode = HttpStatus.ok,
      body = payload;

  const LocalApiResponse.created(Map<String, Object?> payload)
    : statusCode = HttpStatus.created,
      body = payload;

  factory LocalApiResponse.error(int statusCode, String message) =>
      LocalApiResponse(
        statusCode: statusCode,
        body: <String, Object?>{'ok': false, 'error': message},
      );

  final int statusCode;
  final Map<String, Object?> body;

  bool get isSuccess => statusCode >= 200 && statusCode < 300;
}

/// Service-layer bridge implemented by `PolyglotLocalApiService` so the
/// loopback server never imports Services, Session, or UI layers (ADR 0003).
abstract interface class PolyglotLocalApiDelegate {
  String get appVersion;

  Future<LocalApiResponse> listProjects({bool refreshWorktrees = false});

  Future<LocalApiResponse> addProject({
    required String path,
    String? name,
    bool createIfMissing = false,
    bool selectActive = false,
    bool pinned = false,
  });

  Future<LocalApiResponse> updateProject({
    required String idOrPath,
    String? name,
    bool clearName = false,
    bool? pinned,
  });

  Future<LocalApiResponse> removeProject({required String idOrPath});

  Future<LocalApiResponse> listWorktrees({
    required String projectIdOrPath,
    bool refresh = true,
  });

  Future<LocalApiResponse> createWorktree({
    required String projectIdOrPath,
    String? branch,
    String? worktreePath,
    String? baseRef,
    bool createBranch = true,
    bool selectActive = false,
    String? kind,
    bool createIfMissing = false,
  });

  Future<LocalApiResponse> listSessions({
    String? projectId,
    String? workspacePath,
    bool? pinned,
    int? limit,
  });

  Future<LocalApiResponse> getSession({required String sessionId});

  Future<LocalApiResponse> createSession({
    String? projectId,
    String? workspacePath,
    String? agentId,
    String? title,
    String? modelId,
    String? thoughtLevel,
    String? modeId,
    bool select = true,
    bool createFolderIfMissing = false,
  });

  Future<LocalApiResponse> updateSession({
    required String sessionId,
    String? title,
    bool? pinned,
    String? workspacePath,
    bool? select,
  });

  Future<LocalApiResponse> deleteSession({required String sessionId});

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
  });

  Future<LocalApiResponse> searchSessions({
    required String query,
    String? projectId,
    int? limit,
    String scope = 'mainline',
    String? branchId,
  });

  Future<LocalApiResponse> readSessionDiffs({
    required String sessionId,
    bool includeContent = false,
    int? maxCharsPerDiff,
  });

  Future<LocalApiResponse> sendToSession({
    String? sessionId,
    String? projectId,
    String? workspacePath,
    String? agentId,
    String? title,
    required String prompt,
    String? callerSessionId,
    bool waitForTurn = false,
    int? timeoutSec,
    bool queueIfBusy = true,
    bool select = false,
  });

  /// Agent-initiated parallel side-branch fan-out (`polyglot_branch_fanout`, ADR 0007 M2).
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
  });

  /// Side-branch explicit return to mainline (`polyglot_branch_return`, ADR 0007 M2/M3).
  Future<LocalApiResponse> branchReturn({
    required String sessionId,
    required String branchId,
    String? summary,
    bool disposeUpstream = true,
    bool switchAdopted = false,
    String? landedBy,
  });

  /// Pull-on-demand mainline delta, sibling summaries, and optional peer read (`polyglot_branch_peek`, ADR 0007 M2/M3).
  Future<LocalApiResponse> branchPeek({
    required String sessionId,
    String? branchId,
    String? sinceEntryId,
    bool includeSiblingSummaries = true,
    String? readBranchId,
  });

  /// Queries or toggles the global UI chain-of-thought (`ThoughtEntry`) display
  /// preference (`polyglot_set_cot_visibility`) without mutating stored history.
  Future<LocalApiResponse> setChainOfThoughtVisibility({bool? visible});

  /// Returns host memory & session lifecycle telemetry for `GET /v1/health` (`ADR 0015`).
  Map<String, Object?> healthMemoryMetrics() => const <String, Object?>{};

  /// Reaps eligible idle local sessions without touching SQLite history (`ADR 0015`).
  Future<LocalApiResponse> reapIdleSessions({
    bool includeActive = false,
    bool unloadCold = true,
    bool forceEligibleNow = true,
  }) async => LocalApiResponse.error(HttpStatus.notImplemented, 'Unsupported');
}

/// Callback forwarding a Polyglot MCP tool call (`polyglot_*`) to a connected
/// remote peer node over the Relay Hub when `nodeId` is specified.
typedef RemoteMcpToolForwarder =
    Future<LocalApiResponse> Function({
      required String nodeId,
      required String toolName,
      required Map<String, Object?> args,
      String? callerSessionId,
      List<String> delegationChain,
    });

/// Callback returning online remote peer nodes and local node identity for the
/// `polyglot_list_nodes` MCP tool.
typedef RemoteNodesSummaryProvider = Map<String, Object?> Function();

/// Unified local loopback control server (`127.0.0.1:0`) exposing:
/// 1. Authenticated HTTP+JSON REST endpoints (`/v1/health`, `/v1/projects`,
///    `/v1/projects/{id}/worktrees`, `/v1/sessions`, plus legacy `/v1/folders`
///    aliases) discoverable by external scripts and agents via a user-only
///    (`0600`) `api.json` file in Polyglot's app data directory.
/// 2. Streamable HTTP MCP endpoint (`/mcp`, server name `polyglot_app`)
///    attached directly to ACP sessions running inside Polyglot.
///
/// Security:
/// - Listens strictly on `127.0.0.1` (ephemeral loopback port, never exposed).
/// - Requires a per-launch cryptographically random Bearer token on every
///   REST and MCP request (constant-time token check).
/// - Writes discovery metadata atomically with `0600` POSIX permissions and
///   removes it on shutdown.
final class PolyglotLocalApiServer {
  PolyglotLocalApiServer({
    required this.delegate,
    this.discoveryFilePath,
  });

  static const String mcpServerName = 'polyglot_app';

  final PolyglotLocalApiDelegate delegate;

  /// Optional path where `{version, pid, host, port, baseUrl, mcpUrl, token}`
  /// is written while the server is running (e.g. `AppPaths.localApiDiscoveryFilePath`).
  final String? discoveryFilePath;

  HttpServer? _server;
  String? _authToken;
  Future<void>? _starting;
  bool _closed = false;
  bool _wroteDiscoveryFile = false;
  RemoteMcpToolForwarder? _remoteMcpForwarder;
  RemoteNodesSummaryProvider? _remoteNodesProvider;
  String Function()? _localNodeIdProvider;

  /// Attaches optional cross-device Relay Hub callbacks so agents can discover
  /// online peer nodes via `polyglot_list_nodes` and target any remote desktop
  /// by passing `nodeId` to any `polyglot_*` MCP tool.
  void attachRemoteMcpBridge({
    required RemoteMcpToolForwarder onForwardRemoteMcpTool,
    required RemoteNodesSummaryProvider onListRemoteNodes,
    required String Function() getLocalNodeId,
  }) {
    _remoteMcpForwarder = onForwardRemoteMcpTool;
    _remoteNodesProvider = onListRemoteNodes;
    _localNodeIdProvider = getLocalNodeId;
  }

  bool get isRunning => _server != null && !_closed;
  int? get port => _server?.port;
  String? get authToken => _authToken;

  String? get baseUrl {
    final p = _server?.port;
    return (p != null && !_closed) ? 'http://127.0.0.1:$p' : null;
  }

  /// ACP `mcpServers` entry for `session/new` / `session/resume`.
  Map<String, Object?>? mcpServerConfig() {
    final server = _server;
    final token = _authToken;
    if (server == null || token == null || _closed) return null;
    return <String, Object?>{
      'type': 'http',
      'name': mcpServerName,
      'url': 'http://127.0.0.1:${server.port}/mcp',
      'headers': <Map<String, Object?>>[
        <String, Object?>{'name': 'Authorization', 'value': 'Bearer $token'},
      ],
    };
  }

  /// Session-scoped (and optionally branch-scoped) ACP `mcpServers` entry
  /// embedding [sessionId] (and optional [branchId]) in the MCP endpoint path so
  /// cross-session orchestration (`polyglot_send_to_session`) and side-branch
  /// guardrails (`polyglot_branch_fanout`/`return`/`peek`) receive server-verified
  /// caller identity.
  Map<String, Object?>? mcpServerConfigForSession(
    String sessionId, {
    String? branchId,
  }) {
    final server = _server;
    final token = _authToken;
    if (server == null || token == null || _closed) return null;
    final trimmed = sessionId.trim();
    if (trimmed.isEmpty) return mcpServerConfig();
    final encodedId = Uri.encodeComponent(trimmed);
    final trimmedBranch = branchId?.trim();
    final hasBranch = trimmedBranch != null && trimmedBranch.isNotEmpty;
    final path = hasBranch
        ? '/mcp/$encodedId/branches/${Uri.encodeComponent(trimmedBranch)}'
        : '/mcp/$encodedId';
    return <String, Object?>{
      'type': 'http',
      'name': mcpServerName,
      'url': 'http://127.0.0.1:${server.port}$path',
      'headers': <Map<String, Object?>>[
        <String, Object?>{'name': 'Authorization', 'value': 'Bearer $token'},
        <String, Object?>{'name': 'X-Polyglot-Session-Id', 'value': trimmed},
        if (hasBranch)
          <String, Object?>{
            'name': 'X-Polyglot-Branch-Id',
            'value': trimmedBranch,
          },
      ],
    };
  }

  /// Lazily binds `127.0.0.1:0`, writes `api.json` (if configured), and starts
  /// serving REST and MCP requests.
  Future<void> ensureStarted() {
    if (_closed) return Future<void>.value();
    if (_server != null) return Future<void>.value();
    return _starting ??= _start();
  }

  Future<void> _start() async {
    try {
      final rng = Random.secure();
      final bytes = List<int>.generate(24, (_) => rng.nextInt(256));
      _authToken = base64UrlEncode(bytes);
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      if (_closed) {
        await server.close(force: true);
        return;
      }
      _server = server;
      server.listen(
        _handleHttpRequest,
        onError: (Object error) {
          debugPrint('PolyglotLocalApiServer error: $error');
        },
      );
      await _writeDiscoveryFile(server.port, _authToken!);
    } catch (error) {
      debugPrint('PolyglotLocalApiServer failed to start: $error');
    } finally {
      _starting = null;
    }
  }

  Future<void> _writeDiscoveryFile(int boundPort, String token) async {
    final targetPath = discoveryFilePath;
    if (targetPath == null || targetPath.trim().isEmpty) return;
    try {
      final dir = Directory(p.dirname(targetPath));
      if (!dir.existsSync()) {
        await dir.create(recursive: true);
      }
      final payload = jsonEncode(<String, Object?>{
        'version': 1,
        'app': 'polyglot',
        'appVersion': delegate.appVersion,
        'pid': pid,
        'host': '127.0.0.1',
        'port': boundPort,
        'baseUrl': 'http://127.0.0.1:$boundPort',
        'mcpUrl': 'http://127.0.0.1:$boundPort/mcp',
        'token': token,
        'startedAt': DateTime.now().toUtc().toIso8601String(),
      });
      final tmpFile = File('$targetPath.$pid.tmp');
      await tmpFile.writeAsString('$payload\n', flush: true);
      if (!Platform.isWindows) {
        try {
          await Process.run('/bin/chmod', <String>['600', tmpFile.path]);
        } catch (_) {
          // Best-effort POSIX permission hardening.
        }
      }
      await tmpFile.rename(targetPath);
      _wroteDiscoveryFile = true;
    } catch (error) {
      debugPrint('PolyglotLocalApiServer failed to write discovery file: $error');
    }
  }

  Future<void> _removeDiscoveryFile() async {
    if (!_wroteDiscoveryFile) return;
    _wroteDiscoveryFile = false;
    final targetPath = discoveryFilePath;
    if (targetPath == null || targetPath.trim().isEmpty) return;
    try {
      final file = File(targetPath);
      if (!file.existsSync()) return;
      final raw = await file.readAsString();
      final decoded = jsonDecode(raw);
      if (decoded is Map<Object?, Object?> && decoded['pid'] == pid) {
        await file.delete();
      }
    } catch (_) {
      // Ignore cleanup errors on shutdown.
    }
  }

  static bool _constantTimeEquals(String a, String b) {
    final aBytes = utf8.encode(a);
    final bBytes = utf8.encode(b);
    if (aBytes.length != bBytes.length) return false;
    var diff = 0;
    for (var i = 0; i < aBytes.length; i++) {
      diff |= aBytes[i] ^ bBytes[i];
    }
    return diff == 0;
  }

  Future<void> _handleHttpRequest(HttpRequest request) async {
    try {
      final token = _authToken;
      final expectedAuth = token != null ? 'Bearer $token' : null;
      final providedAuth = request.headers.value(HttpHeaders.authorizationHeader);
      if (expectedAuth == null ||
          providedAuth == null ||
          !_constantTimeEquals(providedAuth, expectedAuth)) {
        await _writeJson(
          request.response,
          <String, Object?>{'ok': false, 'error': 'Unauthorized'},
          statusCode: HttpStatus.unauthorized,
        );
        return;
      }

      final segments = request.uri.pathSegments;
      if (segments.isNotEmpty && segments.first == 'mcp') {
        String? rawPathSessionId;
        String? rawPathBranchId;
        if (segments.length >= 3 && segments[1] == 'sessions') {
          rawPathSessionId = Uri.decodeComponent(segments[2]).trim();
          if (segments.length >= 5 && segments[3] == 'branches') {
            rawPathBranchId = Uri.decodeComponent(segments[4]).trim();
          }
        } else if (segments.length >= 2) {
          rawPathSessionId = Uri.decodeComponent(segments[1]).trim();
          if (segments.length >= 4 && segments[2] == 'branches') {
            rawPathBranchId = Uri.decodeComponent(segments[3]).trim();
          }
        }
        final headerSessionId =
            request.headers.value('x-polyglot-session-id')?.trim();
        final headerBranchId =
            request.headers.value('x-polyglot-branch-id')?.trim();
        final callerSessionId =
            (rawPathSessionId != null && rawPathSessionId.isNotEmpty)
            ? rawPathSessionId
            : (headerSessionId != null && headerSessionId.isNotEmpty
                  ? headerSessionId
                  : null);
        final callerBranchId =
            (rawPathBranchId != null && rawPathBranchId.isNotEmpty)
            ? rawPathBranchId
            : (headerBranchId != null && headerBranchId.isNotEmpty
                  ? headerBranchId
                  : null);
        await _handleMcpRequest(
          request,
          callerSessionId: callerSessionId,
          callerBranchId: callerBranchId,
        );
        return;
      }

      if (segments.length >= 2 && segments.first == 'v1') {
        await _handleRestRequest(request, segments.sublist(1));
        return;
      }

      await _writeJson(
        request.response,
        <String, Object?>{
          'ok': false,
          'error': 'Unknown route: ${request.uri.path}',
        },
        statusCode: HttpStatus.notFound,
      );
    } catch (error) {
      try {
        await _writeJson(
          request.response,
          <String, Object?>{'ok': false, 'error': error.toString()},
          statusCode: HttpStatus.internalServerError,
        );
      } catch (_) {
        // Ignore broken client socket.
      }
      debugPrint('PolyglotLocalApiServer request failed: $error');
    }
  }

  Future<Map<String, Object?>?> _readOptionalJsonBody(
    HttpRequest request,
  ) async {
    final raw = await utf8.decoder.bind(request).join();
    if (raw.trim().isEmpty) return const <String, Object?>{};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<Object?, Object?>) return null;
      return decoded.cast<String, Object?>();
    } on FormatException {
      return null;
    }
  }

  Future<void> _handleRestRequest(
    HttpRequest request,
    List<String> restSegments,
  ) async {
    final resource = restSegments.first;
    final method = request.method.toUpperCase();

    if (resource == 'health' && restSegments.length == 1) {
      if (method != 'GET') {
        await _writeJson(
          request.response,
          <String, Object?>{'ok': false, 'error': 'Method not allowed'},
          statusCode: HttpStatus.methodNotAllowed,
        );
        return;
      }
      await _writeJson(request.response, <String, Object?>{
        'ok': true,
        'app': 'polyglot',
        'version': delegate.appVersion,
        'pid': pid,
        'memory': <String, Object?>{
          'rssBytes': ProcessInfo.currentRss,
          ...delegate.healthMemoryMetrics(),
        },
        'endpoints': const <String, String>{
          'rest': '/v1',
          'projects': '/v1/projects',
          'sessions': '/v1/sessions',
          'reapIdle': '/v1/sessions/reap-idle',
          'mcp': '/mcp',
        },
      });
      return;
    }

    if (resource == 'projects' || resource == 'folders') {
      if (restSegments.length == 1) {
        if (method == 'GET') {
          final refresh =
              request.uri.queryParameters['refresh']?.toLowerCase() == 'true';
          final resp = await delegate.listProjects(refreshWorktrees: refresh);
          await _writeJson(request.response, resp.body, statusCode: resp.statusCode);
          return;
        }
        if (method == 'POST') {
          final body = await _readOptionalJsonBody(request);
          if (body == null) {
            await _writeJson(
              request.response,
              <String, Object?>{'ok': false, 'error': 'Expected JSON object body'},
              statusCode: HttpStatus.badRequest,
            );
            return;
          }
          final path = body['rootPath'] ?? body['path'];
          if (path is! String || path.trim().isEmpty) {
            await _writeJson(
              request.response,
              <String, Object?>{'ok': false, 'error': 'Missing required string field "path" (or "rootPath")'},
              statusCode: HttpStatus.badRequest,
            );
            return;
          }
          final resp = await delegate.addProject(
            path: path,
            name: body['name'] is String ? body['name']! as String : null,
            createIfMissing: body['createIfMissing'] == true,
            selectActive: body['selectActive'] == true,
            pinned: body['pinned'] == true,
          );
          await _writeJson(request.response, resp.body, statusCode: resp.statusCode);
          return;
        }
        await _writeJson(
          request.response,
          <String, Object?>{'ok': false, 'error': 'Method not allowed'},
          statusCode: HttpStatus.methodNotAllowed,
        );
        return;
      }

      if (restSegments.length == 2 && restSegments[1] == 'search') {
        if (method != 'GET') {
          await _writeJson(
            request.response,
            <String, Object?>{'ok': false, 'error': 'Method not allowed'},
            statusCode: HttpStatus.methodNotAllowed,
          );
          return;
        }
        final qp = request.uri.queryParameters;
        final query = (qp['q'] ?? qp['query'] ?? '').trim();
        if (query.isEmpty) {
          await _writeJson(
            request.response,
            <String, Object?>{
              'ok': false,
              'error': 'Missing required query parameter "q" (or "query").',
            },
            statusCode: HttpStatus.badRequest,
          );
          return;
        }
        final resp = await delegate.searchSessions(
          query: query,
          projectId: qp['projectId'],
          limit: qp['limit'] != null ? int.tryParse(qp['limit']!) : null,
          scope: qp['scope'] ?? 'mainline',
          branchId: qp['branchId'],
        );
        await _writeJson(
          request.response,
          resp.body,
          statusCode: resp.statusCode,
        );
        return;
      }

      if (restSegments.length == 2) {
        final id = Uri.decodeComponent(restSegments[1]);
        if (method == 'PATCH') {
          final body = await _readOptionalJsonBody(request);
          if (body == null) {
            await _writeJson(
              request.response,
              <String, Object?>{'ok': false, 'error': 'Expected JSON object body'},
              statusCode: HttpStatus.badRequest,
            );
            return;
          }
          final hasNameKey = body.containsKey('name');
          final rawName = body['name'];
          final resp = await delegate.updateProject(
            idOrPath: id,
            name: rawName is String ? rawName : null,
            clearName:
                hasNameKey &&
                (rawName == null || (rawName is String && rawName.trim().isEmpty)),
            pinned: body['pinned'] is bool ? body['pinned']! as bool : null,
          );
          await _writeJson(request.response, resp.body, statusCode: resp.statusCode);
          return;
        }
        if (method == 'DELETE') {
          final resp = await delegate.removeProject(idOrPath: id);
          await _writeJson(request.response, resp.body, statusCode: resp.statusCode);
          return;
        }
        await _writeJson(
          request.response,
          <String, Object?>{'ok': false, 'error': 'Method not allowed'},
          statusCode: HttpStatus.methodNotAllowed,
        );
        return;
      }

      if (restSegments.length == 3 &&
          (restSegments[2] == 'worktrees' || restSegments[2] == 'workspaces')) {
        final id = Uri.decodeComponent(restSegments[1]);
        if (method == 'GET') {
          final refresh =
              request.uri.queryParameters['refresh']?.toLowerCase() != 'false';
          final resp = await delegate.listWorktrees(
            projectIdOrPath: id,
            refresh: refresh,
          );
          await _writeJson(request.response, resp.body, statusCode: resp.statusCode);
          return;
        }
        if (method == 'POST') {
          final body = await _readOptionalJsonBody(request);
          if (body == null) {
            await _writeJson(
              request.response,
              <String, Object?>{'ok': false, 'error': 'Expected JSON object body'},
              statusCode: HttpStatus.badRequest,
            );
            return;
          }
          final resp = await delegate.createWorktree(
            projectIdOrPath: id,
            branch: body['branch'] is String ? body['branch']! as String : null,
            worktreePath: body['path'] is String ? body['path']! as String : null,
            baseRef: body['baseRef'] is String ? body['baseRef']! as String : null,
            createBranch: body['createBranch'] is bool
                ? body['createBranch']! as bool
                : true,
            selectActive: body['selectActive'] == true,
            kind: body['kind'] is String ? body['kind']! as String : null,
            createIfMissing: body['createIfMissing'] == true,
          );
          await _writeJson(request.response, resp.body, statusCode: resp.statusCode);
          return;
        }
        await _writeJson(
          request.response,
          <String, Object?>{'ok': false, 'error': 'Method not allowed'},
          statusCode: HttpStatus.methodNotAllowed,
        );
        return;
      }

      if (restSegments.length == 3) {
        final sessionId = Uri.decodeComponent(restSegments[1]);
        final sub = restSegments[2];
        if (sub == 'transcript') {
          if (method != 'GET') {
            await _writeJson(
              request.response,
              <String, Object?>{'ok': false, 'error': 'Method not allowed'},
              statusCode: HttpStatus.methodNotAllowed,
            );
            return;
          }
          final qp = request.uri.queryParameters;
          final resp = await delegate.readSession(
            sessionId: sessionId,
            tailTurns: qp['tailTurns'] != null
                ? int.tryParse(qp['tailTurns']!)
                : null,
            fromEntry: qp['fromEntry'] != null
                ? int.tryParse(qp['fromEntry']!)
                : null,
            maxEntries: qp['maxEntries'] != null
                ? int.tryParse(qp['maxEntries']!)
                : null,
            includeThoughts: qp['includeThoughts']?.toLowerCase() == 'true',
            includeToolOutput: qp['includeToolOutput']?.toLowerCase() == 'true',
            includePlan: qp['includePlan']?.toLowerCase() != 'false',
            includeDiffs: qp['includeDiffs']?.toLowerCase() == 'true',
            maxCharsPerEntry: qp['maxCharsPerEntry'] != null
                ? int.tryParse(qp['maxCharsPerEntry']!)
                : null,
            scope: qp['scope'] ?? 'mainline',
            branchId: qp['branchId'],
          );
          await _writeJson(
            request.response,
            resp.body,
            statusCode: resp.statusCode,
          );
          return;
        }
        if (sub == 'diffs') {
          if (method != 'GET') {
            await _writeJson(
              request.response,
              <String, Object?>{'ok': false, 'error': 'Method not allowed'},
              statusCode: HttpStatus.methodNotAllowed,
            );
            return;
          }
          final qp = request.uri.queryParameters;
          final resp = await delegate.readSessionDiffs(
            sessionId: sessionId,
            includeContent: qp['includeContent']?.toLowerCase() == 'true',
            maxCharsPerDiff: qp['maxCharsPerDiff'] != null
                ? int.tryParse(qp['maxCharsPerDiff']!)
                : null,
          );
          await _writeJson(
            request.response,
            resp.body,
            statusCode: resp.statusCode,
          );
          return;
        }
      }
    }

    if (resource == 'sessions') {
      if (restSegments.length == 1) {
        if (method == 'GET') {
          final qp = request.uri.queryParameters;
          final rawPinned = qp['pinned'];
          final pinned = rawPinned == null
              ? null
              : (rawPinned.toLowerCase() == 'true'
                    ? true
                    : (rawPinned.toLowerCase() == 'false' ? false : null));
          final limit = qp['limit'] != null ? int.tryParse(qp['limit']!) : null;
          final resp = await delegate.listSessions(
            projectId: qp['projectId'],
            workspacePath: qp['workspacePath'] ?? qp['folderPath'],
            pinned: pinned,
            limit: limit,
          );
          await _writeJson(request.response, resp.body, statusCode: resp.statusCode);
          return;
        }
        if (method == 'POST') {
          final body = await _readOptionalJsonBody(request);
          if (body == null) {
            await _writeJson(
              request.response,
              <String, Object?>{'ok': false, 'error': 'Expected JSON object body'},
              statusCode: HttpStatus.badRequest,
            );
            return;
          }
          final rawWs = body['workspacePath'] ?? body['folderPath'];
          final resp = await delegate.createSession(
            projectId: body['projectId'] is String
                ? body['projectId']! as String
                : null,
            workspacePath: rawWs is String ? rawWs : null,
            agentId: body['agentId'] is String ? body['agentId']! as String : null,
            title: body['title'] is String ? body['title']! as String : null,
            modelId: body['modelId'] is String ? body['modelId']! as String : null,
            thoughtLevel: body['thoughtLevel'] is String
                ? body['thoughtLevel']! as String
                : null,
            modeId: body['modeId'] is String ? body['modeId']! as String : null,
            select: body['select'] is bool ? body['select']! as bool : true,
            createFolderIfMissing: body['createFolderIfMissing'] == true,
          );
          await _writeJson(request.response, resp.body, statusCode: resp.statusCode);
          return;
        }
        await _writeJson(
          request.response,
          <String, Object?>{'ok': false, 'error': 'Method not allowed'},
          statusCode: HttpStatus.methodNotAllowed,
        );
        return;
      }

      if (restSegments.length == 2 && restSegments[1] == 'search') {
        if (method != 'GET') {
          await _writeJson(
            request.response,
            <String, Object?>{'ok': false, 'error': 'Method not allowed'},
            statusCode: HttpStatus.methodNotAllowed,
          );
          return;
        }
        final qp = request.uri.queryParameters;
        final query = (qp['q'] ?? qp['query'] ?? '').trim();
        if (query.isEmpty) {
          await _writeJson(
            request.response,
            <String, Object?>{
              'ok': false,
              'error': 'Missing required query parameter "q" (or "query").',
            },
            statusCode: HttpStatus.badRequest,
          );
          return;
        }
        final resp = await delegate.searchSessions(
          query: query,
          projectId: qp['projectId'],
          limit: qp['limit'] != null ? int.tryParse(qp['limit']!) : null,
          scope: qp['scope'] ?? 'mainline',
          branchId: qp['branchId'],
        );
        await _writeJson(
          request.response,
          resp.body,
          statusCode: resp.statusCode,
        );
        return;
      }

      if (restSegments.length == 2 && restSegments[1] == 'reap-idle') {
        if (method != 'POST') {
          await _writeJson(request.response, const <String, Object?>{'ok': false, 'error': 'Method not allowed'}, statusCode: HttpStatus.methodNotAllowed);
          return;
        }
        final body = await _readOptionalJsonBody(request);
        if (body == null) {
          await _writeJson(
            request.response,
            const <String, Object?>{'ok': false, 'error': 'Expected JSON object body'},
            statusCode: HttpStatus.badRequest,
          );
          return;
        }
        final resp = await delegate.reapIdleSessions(
          includeActive: body['includeActive'] == true,
          unloadCold: body['unloadCold'] != false,
          forceEligibleNow: body['forceEligibleNow'] != false,
        );
        await _writeJson(request.response, resp.body, statusCode: resp.statusCode);
        return;
      }

      if (restSegments.length == 2) {
        final sessionId = Uri.decodeComponent(restSegments[1]);
        if (method == 'GET') {
          final resp = await delegate.getSession(sessionId: sessionId);
          await _writeJson(request.response, resp.body, statusCode: resp.statusCode);
          return;
        }
        if (method == 'PATCH') {
          final body = await _readOptionalJsonBody(request);
          if (body == null) {
            await _writeJson(
              request.response,
              <String, Object?>{'ok': false, 'error': 'Expected JSON object body'},
              statusCode: HttpStatus.badRequest,
            );
            return;
          }
          final rawWs = body['workspacePath'] ?? body['folderPath'];
          final resp = await delegate.updateSession(
            sessionId: sessionId,
            title: body['title'] is String ? body['title']! as String : null,
            pinned: body['pinned'] is bool ? body['pinned']! as bool : null,
            workspacePath: rawWs is String ? rawWs : null,
            select: body['select'] is bool ? body['select']! as bool : null,
          );
          await _writeJson(request.response, resp.body, statusCode: resp.statusCode);
          return;
        }
        if (method == 'DELETE') {
          final resp = await delegate.deleteSession(sessionId: sessionId);
          await _writeJson(request.response, resp.body, statusCode: resp.statusCode);
          return;
        }
        await _writeJson(
          request.response,
          <String, Object?>{'ok': false, 'error': 'Method not allowed'},
          statusCode: HttpStatus.methodNotAllowed,
        );
        return;
      }

      if (restSegments.length == 3) {
        final sessionId = Uri.decodeComponent(restSegments[1]);
        final sub = restSegments[2];
        if (sub == 'transcript') {
          if (method != 'GET') {
            await _writeJson(
              request.response,
              <String, Object?>{'ok': false, 'error': 'Method not allowed'},
              statusCode: HttpStatus.methodNotAllowed,
            );
            return;
          }
          final qp = request.uri.queryParameters;
          final resp = await delegate.readSession(
            sessionId: sessionId,
            tailTurns: qp['tailTurns'] != null
                ? int.tryParse(qp['tailTurns']!)
                : null,
            fromEntry: qp['fromEntry'] != null
                ? int.tryParse(qp['fromEntry']!)
                : null,
            maxEntries: qp['maxEntries'] != null
                ? int.tryParse(qp['maxEntries']!)
                : null,
            includeThoughts: qp['includeThoughts']?.toLowerCase() == 'true',
            includeToolOutput: qp['includeToolOutput']?.toLowerCase() == 'true',
            includePlan: qp['includePlan']?.toLowerCase() != 'false',
            includeDiffs: qp['includeDiffs']?.toLowerCase() == 'true',
            maxCharsPerEntry: qp['maxCharsPerEntry'] != null
                ? int.tryParse(qp['maxCharsPerEntry']!)
                : null,
            scope: qp['scope'] ?? 'mainline',
            branchId: qp['branchId'],
          );
          await _writeJson(
            request.response,
            resp.body,
            statusCode: resp.statusCode,
          );
          return;
        }
        if (sub == 'diffs') {
          if (method != 'GET') {
            await _writeJson(
              request.response,
              <String, Object?>{'ok': false, 'error': 'Method not allowed'},
              statusCode: HttpStatus.methodNotAllowed,
            );
            return;
          }
          final qp = request.uri.queryParameters;
          final resp = await delegate.readSessionDiffs(
            sessionId: sessionId,
            includeContent: qp['includeContent']?.toLowerCase() == 'true',
            maxCharsPerDiff: qp['maxCharsPerDiff'] != null
                ? int.tryParse(qp['maxCharsPerDiff']!)
                : null,
          );
          await _writeJson(
            request.response,
            resp.body,
            statusCode: resp.statusCode,
          );
          return;
        }
        if (sub == 'messages') {
          if (method != 'POST') {
            await _writeJson(
              request.response,
              <String, Object?>{'ok': false, 'error': 'Method not allowed'},
              statusCode: HttpStatus.methodNotAllowed,
            );
            return;
          }
          final body = await _readOptionalJsonBody(request);
          if (body == null) {
            await _writeJson(
              request.response,
              <String, Object?>{'ok': false, 'error': 'Expected JSON object body'},
              statusCode: HttpStatus.badRequest,
            );
            return;
          }
          final prompt = body['prompt'] ?? body['message'] ?? body['text'];
          if (prompt is! String || prompt.trim().isEmpty) {
            await _writeJson(
              request.response,
              <String, Object?>{
                'ok': false,
                'error': 'Missing required non-empty string field "prompt".',
              },
              statusCode: HttpStatus.badRequest,
            );
            return;
          }
          final rawFrom =
              body['fromSessionId'] ??
              body['callerSessionId'] ??
              request.headers.value('x-polyglot-session-id');
          final rawTimeout = body['timeoutSec'];
          final resp = await delegate.sendToSession(
            sessionId: sessionId,
            prompt: prompt,
            callerSessionId: rawFrom is String && rawFrom.trim().isNotEmpty
                ? rawFrom.trim()
                : null,
            waitForTurn: body['waitForTurn'] == true,
            timeoutSec: rawTimeout is num ? rawTimeout.toInt() : null,
            queueIfBusy: body['queueIfBusy'] is bool
                ? body['queueIfBusy']! as bool
                : true,
            select: body['select'] == true,
          );
          await _writeJson(
            request.response,
            resp.body,
            statusCode: resp.statusCode,
          );
          return;
        }
      }
    }

    await _writeJson(
      request.response,
      <String, Object?>{
        'ok': false,
        'error': 'Unknown route: ${request.uri.path}',
      },
      statusCode: HttpStatus.notFound,
    );
  }

  Future<void> _handleMcpRequest(
    HttpRequest request, {
    String? callerSessionId,
    String? callerBranchId,
  }) async {
    if (request.method == 'DELETE') {
      request.response.statusCode = HttpStatus.noContent;
      await request.response.close();
      return;
    }
    if (request.method != 'POST') {
      request.response.statusCode = HttpStatus.methodNotAllowed;
      await request.response.close();
      return;
    }

    final body = await utf8.decoder.bind(request).join();
    if (body.trim().isEmpty) {
      request.response.statusCode = HttpStatus.accepted;
      await request.response.close();
      return;
    }

    final decoded = jsonDecode(body);
    if (decoded is! Map<Object?, Object?>) {
      await _writeJson(request.response, <String, Object?>{
        'jsonrpc': '2.0',
        'id': null,
        'error': const <String, Object?>{
          'code': -32600,
          'message': 'Invalid Request',
        },
      });
      return;
    }

    final msg = decoded.cast<String, Object?>();
    final id = msg['id'];
    final method = msg['method'] as String?;

    if (id == null) {
      request.response.statusCode = HttpStatus.accepted;
      await request.response.close();
      return;
    }

    final params = msg['params'] is Map<Object?, Object?>
        ? (msg['params']! as Map<Object?, Object?>).cast<String, Object?>()
        : const <String, Object?>{};

    final response = await _dispatchMcpRpc(
      id: id,
      method: method,
      params: params,
      callerSessionId: callerSessionId,
      callerBranchId: callerBranchId,
    );
    await _writeJson(request.response, response);
  }

  Future<Map<String, Object?>> _dispatchMcpRpc({
    required Object id,
    required String? method,
    required Map<String, Object?> params,
    String? callerSessionId,
    String? callerBranchId,
  }) async {
    switch (method) {
      case 'initialize':
        final requestedVersion = params['protocolVersion'];
        return <String, Object?>{
          'jsonrpc': '2.0',
          'id': id,
          'result': <String, Object?>{
            'protocolVersion': requestedVersion is String
                ? requestedVersion
                : '2025-06-18',
            'capabilities': const <String, Object?>{
              'tools': <String, Object?>{'listChanged': false},
            },
            'serverInfo': <String, Object?>{
              'name': mcpServerName,
              'version': delegate.appVersion,
            },
          },
        };

      case 'ping':
        return <String, Object?>{
          'jsonrpc': '2.0',
          'id': id,
          'result': const <String, Object?>{},
        };

      case 'tools/list':
        return <String, Object?>{
          'jsonrpc': '2.0',
          'id': id,
          'result': <String, Object?>{'tools': _buildMcpToolDefinitions()},
        };

      case 'tools/call':
        final toolName = params['name'] as String?;
        final rawArgs = params['arguments'];
        final args = rawArgs is Map<Object?, Object?>
            ? rawArgs.cast<String, Object?>()
            : const <String, Object?>{};
        return _handleMcpToolCall(
          id: id,
          toolName: toolName,
          args: args,
          callerSessionId: callerSessionId,
          callerBranchId: callerBranchId,
        );

      default:
        return <String, Object?>{
          'jsonrpc': '2.0',
          'id': id,
          'error': <String, Object?>{
            'code': -32601,
            'message': 'Method not found: $method',
          },
        };
    }
  }

  Future<Map<String, Object?>> _handleMcpToolCall({
    required Object id,
    required String? toolName,
    required Map<String, Object?> args,
    String? callerSessionId,
    String? callerBranchId,
  }) async {
    if (toolName == null || toolName.trim().isEmpty) {
      return <String, Object?>{
        'jsonrpc': '2.0',
        'id': id,
        'error': <String, Object?>{
          'code': -32602,
          'message': 'Unknown tool: $toolName',
        },
      };
    }

    final LocalApiResponse? resp;
    if (toolName == 'polyglot_list_nodes') {
      final summary =
          _remoteNodesProvider?.call() ??
          const <String, Object?>{
            'ok': true,
            'connected': false,
            'nodes': <Object?>[],
          };
      resp = LocalApiResponse.ok(summary);
    } else {
      final rawTargetNodeId = args['nodeId'] is String
          ? (args['nodeId']! as String).trim()
          : '';
      final localId = _localNodeIdProvider?.call().trim() ?? '';
      if (rawTargetNodeId.isNotEmpty && rawTargetNodeId != localId) {
        final forwarder = _remoteMcpForwarder;
        if (forwarder == null) {
          resp = LocalApiResponse.error(
            HttpStatus.serviceUnavailable,
            'Remote Relay Hub bridge is not configured on this Polyglot instance.',
          );
        } else {
          final forwardedArgs = Map<String, Object?>.of(args)..remove('nodeId');
          final rawChain = args['delegationChain'];
          final chain = rawChain is List
              ? rawChain.whereType<String>().toList(growable: false)
              : const <String>[];
          final rawResp = await forwarder(
            nodeId: rawTargetNodeId,
            toolName: toolName,
            args: forwardedArgs,
            callerSessionId: callerSessionId,
            delegationChain: chain,
          );
          resp = enrichSessionToolNodeIdentity(
            toolName: toolName,
            response: rawResp,
            nodeId: rawTargetNodeId,
            nodeName: _resolveNodeNameFromBridge(rawTargetNodeId),
          );
        }
      } else {
        final rawResp = await executeLocalMcpTool(
          delegate: delegate,
          toolName: toolName,
          args: args,
          callerSessionId: callerSessionId,
          callerBranchId: callerBranchId,
        );
        resp = rawResp == null
            ? null
            : enrichSessionToolNodeIdentity(
                toolName: toolName,
                response: rawResp,
                nodeId: localId,
                nodeName: _resolveLocalNodeNameFromBridge(),
              );
      }
    }

    if (resp == null) {
      return <String, Object?>{
        'jsonrpc': '2.0',
        'id': id,
        'error': <String, Object?>{
          'code': -32602,
          'message': 'Unknown tool: $toolName',
        },
      };
    }

    return <String, Object?>{
      'jsonrpc': '2.0',
      'id': id,
      'result': <String, Object?>{
        'isError': !resp.isSuccess,
        'content': <Map<String, Object?>>[
          <String, Object?>{
            'type': 'text',
            'text': jsonEncode(resp.body),
          },
        ],
      },
    };
  }

  static const Set<String> _kSessionNodeEchoTools = <String>{
    'polyglot_create_session',
    'polyglot_send_to_session',
    'polyglot_read_session',
    'polyglot_read_session_diffs',
  };

  /// Stamps canonical `nodeId` (and `nodeName` when known) onto successful
  /// session-portal MCP responses so mobile/desktop clients always resolve
  /// clickable portals even for brand-new uncached remote sessions.
  static LocalApiResponse enrichSessionToolNodeIdentity({
    required String toolName,
    required LocalApiResponse response,
    String? nodeId,
    String? nodeName,
  }) {
    if (!response.isSuccess || !_kSessionNodeEchoTools.contains(toolName)) {
      return response;
    }
    final cleanNodeId = nodeId?.trim() ?? '';
    final cleanNodeName = nodeName?.trim() ?? '';
    if (cleanNodeId.isEmpty && cleanNodeName.isEmpty) return response;

    final body = Map<String, Object?>.of(response.body);
    if (cleanNodeId.isNotEmpty) {
      final existing = body['nodeId'];
      if (existing is! String || existing.trim().isEmpty) {
        body['nodeId'] = cleanNodeId;
      }
      final rawSession = body['session'];
      if (rawSession is Map<Object?, Object?>) {
        final sessionMap = rawSession.map((k, v) => MapEntry(k.toString(), v));
        final sessionNodeId = sessionMap['nodeId'];
        if (sessionNodeId is! String || sessionNodeId.trim().isEmpty) {
          sessionMap['nodeId'] = cleanNodeId;
          body['session'] = sessionMap;
        }
      }
    }
    if (cleanNodeName.isNotEmpty) {
      final existingName = body['nodeName'];
      if (existingName is! String || existingName.trim().isEmpty) {
        body['nodeName'] = cleanNodeName;
      }
    }
    return LocalApiResponse(statusCode: response.statusCode, body: body);
  }

  String? _resolveLocalNodeNameFromBridge() {
    final summary = _remoteNodesProvider?.call();
    final name = summary?['localDeviceName'];
    return name is String && name.trim().isNotEmpty ? name.trim() : null;
  }

  String? _resolveNodeNameFromBridge(String targetNodeId) {
    final summary = _remoteNodesProvider?.call();
    final rawNodes = summary?['nodes'];
    if (rawNodes is! List) return null;
    for (final item in rawNodes) {
      if (item is Map<Object?, Object?> && item['nodeId'] == targetNodeId) {
        final name = item['name'];
        if (name is String && name.trim().isNotEmpty) return name.trim();
      }
    }
    return null;
  }

  /// Dispatches a local `polyglot_*` MCP tool invocation directly against
  /// [delegate]. Shared between the local Streamable HTTP MCP server and
  /// inbound cross-device `node.mcp.call` relay requests.
  ///
  /// Returns `null` when [toolName] is unknown.
  static Future<LocalApiResponse?> executeLocalMcpTool({
    required PolyglotLocalApiDelegate delegate,
    required String toolName,
    required Map<String, Object?> args,
    String? callerSessionId,
    String? callerBranchId,
  }) async {
    late final LocalApiResponse resp;
    switch (toolName) {
      case 'polyglot_list_projects':
      case 'polyglot_list_folders':
        resp = await delegate.listProjects(
          refreshWorktrees: args['refresh'] == true,
        );
      case 'polyglot_add_project':
      case 'polyglot_add_folder':
        final path = args['rootPath'] ?? args['path'];
        if (path is! String || path.trim().isEmpty) {
          resp = LocalApiResponse.error(
            HttpStatus.badRequest,
            'Missing required string argument "path".',
          );
        } else {
          resp = await delegate.addProject(
            path: path,
            name: args['name'] is String ? args['name']! as String : null,
            createIfMissing: args['createIfMissing'] == true,
            selectActive: args['selectActive'] == true,
            pinned: args['pinned'] == true,
          );
        }
      case 'polyglot_update_project':
      case 'polyglot_update_folder':
        final idOrPath = args['id'] ?? args['projectId'] ?? args['path'];
        if (idOrPath is! String || idOrPath.trim().isEmpty) {
          resp = LocalApiResponse.error(
            HttpStatus.badRequest,
            'Missing required string argument "id" (or "path").',
          );
        } else {
          final hasName = args.containsKey('name');
          final rawName = args['name'];
          resp = await delegate.updateProject(
            idOrPath: idOrPath,
            name: rawName is String ? rawName : null,
            clearName:
                hasName &&
                (rawName == null ||
                    (rawName is String && rawName.trim().isEmpty)),
            pinned: args['pinned'] is bool ? args['pinned']! as bool : null,
          );
        }
      case 'polyglot_remove_project':
      case 'polyglot_remove_folder':
        final idOrPath = args['id'] ?? args['projectId'] ?? args['path'];
        if (idOrPath is! String || idOrPath.trim().isEmpty) {
          resp = LocalApiResponse.error(
            HttpStatus.badRequest,
            'Missing required string argument "id" (or "path").',
          );
        } else {
          resp = await delegate.removeProject(idOrPath: idOrPath);
        }
      case 'polyglot_list_worktrees':
        final projectIdOrPath = args['projectId'] ?? args['id'] ?? args['path'];
        if (projectIdOrPath is! String || projectIdOrPath.trim().isEmpty) {
          resp = LocalApiResponse.error(
            HttpStatus.badRequest,
            'Missing required string argument "projectId" (or "path").',
          );
        } else {
          resp = await delegate.listWorktrees(
            projectIdOrPath: projectIdOrPath,
            refresh: args['refresh'] is bool ? args['refresh']! as bool : true,
          );
        }
      case 'polyglot_create_worktree':
        final projectIdOrPath = args['projectId'] ?? args['id'];
        if (projectIdOrPath is! String || projectIdOrPath.trim().isEmpty) {
          resp = LocalApiResponse.error(
            HttpStatus.badRequest,
            'Missing required string argument "projectId".',
          );
        } else {
          resp = await delegate.createWorktree(
            projectIdOrPath: projectIdOrPath,
            branch: args['branch'] is String ? args['branch']! as String : null,
            worktreePath: args['path'] is String ? args['path']! as String : null,
            baseRef: args['baseRef'] is String ? args['baseRef']! as String : null,
            createBranch: args['createBranch'] is bool
                ? args['createBranch']! as bool
                : true,
            selectActive: args['selectActive'] == true,
            kind: args['kind'] is String ? args['kind']! as String : null,
            createIfMissing: args['createIfMissing'] == true,
          );
        }
      case 'polyglot_list_sessions':
        final rawLimit = args['limit'];
        final rawWs = args['workspacePath'] ?? args['folderPath'];
        resp = await delegate.listSessions(
          projectId: args['projectId'] is String
              ? args['projectId']! as String
              : null,
          workspacePath: rawWs is String ? rawWs : null,
          pinned: args['pinned'] is bool ? args['pinned']! as bool : null,
          limit: rawLimit is num ? rawLimit.toInt() : null,
        );
      case 'polyglot_create_session':
        final rawWs = args['workspacePath'] ?? args['folderPath'];
        resp = await delegate.createSession(
          projectId: args['projectId'] is String
              ? args['projectId']! as String
              : null,
          workspacePath: rawWs is String ? rawWs : null,
          agentId: args['agentId'] is String ? args['agentId']! as String : null,
          title: args['title'] is String ? args['title']! as String : null,
          select: args['select'] is bool ? args['select']! as bool : true,
          createFolderIfMissing: args['createFolderIfMissing'] == true,
        );
      case 'polyglot_update_session':
        final sessionId = args['id'];
        if (sessionId is! String || sessionId.trim().isEmpty) {
          resp = LocalApiResponse.error(
            HttpStatus.badRequest,
            'Missing required string argument "id".',
          );
        } else {
          final rawWs = args['workspacePath'] ?? args['folderPath'];
          resp = await delegate.updateSession(
            sessionId: sessionId,
            title: args['title'] is String ? args['title']! as String : null,
            pinned: args['pinned'] is bool ? args['pinned']! as bool : null,
            workspacePath: rawWs is String ? rawWs : null,
            select: args['select'] is bool ? args['select']! as bool : null,
          );
        }
      case 'polyglot_delete_session':
        final sessionId = args['id'];
        if (sessionId is! String || sessionId.trim().isEmpty) {
          resp = LocalApiResponse.error(
            HttpStatus.badRequest,
            'Missing required string argument "id".',
          );
        } else {
          resp = await delegate.deleteSession(sessionId: sessionId);
        }
      case 'polyglot_read_session':
        final sessionId = args['id'] ?? args['sessionId'];
        if (sessionId is! String || sessionId.trim().isEmpty) {
          resp = LocalApiResponse.error(
            HttpStatus.badRequest,
            'Missing required string argument "id" (or "sessionId").',
          );
        } else {
          final rawTail = args['tailTurns'];
          final rawFrom = args['fromEntry'];
          final rawMax = args['maxEntries'];
          final rawMaxChars = args['maxCharsPerEntry'];
          resp = await delegate.readSession(
            sessionId: sessionId,
            tailTurns: rawTail is num ? rawTail.toInt() : null,
            fromEntry: rawFrom is num ? rawFrom.toInt() : null,
            maxEntries: rawMax is num ? rawMax.toInt() : null,
            includeThoughts: args['includeThoughts'] == true,
            includeToolOutput: args['includeToolOutput'] == true,
            includePlan: args['includePlan'] is bool
                ? args['includePlan']! as bool
                : true,
            includeDiffs: args['includeDiffs'] == true,
            maxCharsPerEntry: rawMaxChars is num ? rawMaxChars.toInt() : null,
            scope: args['scope'] is String
                ? args['scope']! as String
                : 'mainline',
            branchId: args['branchId'] is String
                ? args['branchId']! as String
                : null,
          );
        }
      case 'polyglot_search_sessions':
        final query = args['query'] ?? args['q'];
        if (query is! String || query.trim().isEmpty) {
          resp = LocalApiResponse.error(
            HttpStatus.badRequest,
            'Missing required string argument "query".',
          );
        } else {
          final rawLimit = args['limit'];
          resp = await delegate.searchSessions(
            query: query,
            projectId: args['projectId'] is String
                ? args['projectId']! as String
                : null,
            limit: rawLimit is num ? rawLimit.toInt() : null,
            scope: args['scope'] is String
                ? args['scope']! as String
                : 'mainline',
            branchId: args['branchId'] is String
                ? args['branchId']! as String
                : null,
          );
        }
      case 'polyglot_read_session_diffs':
        final sessionId = args['id'] ?? args['sessionId'];
        if (sessionId is! String || sessionId.trim().isEmpty) {
          resp = LocalApiResponse.error(
            HttpStatus.badRequest,
            'Missing required string argument "id" (or "sessionId").',
          );
        } else {
          final rawMaxChars = args['maxCharsPerDiff'];
          resp = await delegate.readSessionDiffs(
            sessionId: sessionId,
            includeContent: args['includeContent'] == true,
            maxCharsPerDiff: rawMaxChars is num ? rawMaxChars.toInt() : null,
          );
        }
      case 'polyglot_send_to_session':
        final prompt = args['prompt'] ?? args['message'] ?? args['text'];
        if (prompt is! String || prompt.trim().isEmpty) {
          resp = LocalApiResponse.error(
            HttpStatus.badRequest,
            'Missing required non-empty string argument "prompt".',
          );
        } else {
          final rawSessionId = args['sessionId'] ?? args['id'];
          final rawWs = args['workspacePath'] ?? args['folderPath'];
          final rawTimeout = args['timeoutSec'];
          // Prefer server-verified MCP session ID; only fall back to explicit
          // argument when invoked via the unscoped /mcp endpoint.
          final effectiveCaller =
              callerSessionId ??
              (args['fromSessionId'] is String &&
                      (args['fromSessionId']! as String).trim().isNotEmpty
                  ? (args['fromSessionId']! as String).trim()
                  : null);
          resp = await delegate.sendToSession(
            sessionId: rawSessionId is String && rawSessionId.trim().isNotEmpty
                ? rawSessionId.trim()
                : null,
            projectId: args['projectId'] is String
                ? args['projectId']! as String
                : null,
            workspacePath: rawWs is String ? rawWs : null,
            agentId: args['agentId'] is String
                ? args['agentId']! as String
                : null,
            title: args['title'] is String ? args['title']! as String : null,
            prompt: prompt,
            callerSessionId: effectiveCaller,
            waitForTurn: args['waitForTurn'] == true,
            timeoutSec: rawTimeout is num ? rawTimeout.toInt() : null,
            queueIfBusy: args['queueIfBusy'] is bool
                ? args['queueIfBusy']! as bool
                : true,
            select: args['select'] == true,
          );
        }
      case 'polyglot_branch_fanout':
        if (callerBranchId != null && callerBranchId.trim().isNotEmpty) {
          resp = LocalApiResponse.error(
            HttpStatus.conflict,
            'max_fanout_depth_exceeded: side branches cannot invoke polyglot_branch_fanout (max_fanout_depth = 1).',
          );
          break;
        }
        final rawSid = args['sessionId'] ?? args['id'] ?? callerSessionId;
        final prompt = args['prompt'] ?? args['message'];
        final rawTargets = args['targets'];
        if (rawSid is! String || rawSid.trim().isEmpty) {
          resp = LocalApiResponse.error(
            HttpStatus.badRequest,
            'Missing required string argument "sessionId".',
          );
        } else if (prompt is! String || prompt.trim().isEmpty) {
          resp = LocalApiResponse.error(
            HttpStatus.badRequest,
            'Missing required non-empty string argument "prompt".',
          );
        } else if (rawTargets is! List || rawTargets.isEmpty) {
          resp = LocalApiResponse.error(
            HttpStatus.badRequest,
            'Missing required non-empty array argument "targets".',
          );
        } else {
          final parsedTargets = <Map<String, Object?>>[];
          for (final item in rawTargets) {
            if (item is String && item.trim().isNotEmpty) {
              parsedTargets.add(<String, Object?>{
                'agentProfileId': item.trim(),
              });
            } else if (item is Map<Object?, Object?>) {
              parsedTargets.add(
                item.map((k, v) => MapEntry(k.toString(), v)),
              );
            }
          }
          final rawDepth = args['fanoutDepth'];
          final rawTimeout = args['timeoutSec'];
          resp = await delegate.branchFanout(
            sessionId: rawSid.trim(),
            prompt: prompt,
            targets: parsedTargets,
            anchorEntryId: args['anchorEntryId'] is String
                ? args['anchorEntryId']! as String
                : null,
            autoLand: args['autoLand'] is bool
                ? args['autoLand']! as bool
                : null,
            returnPolicy: args['returnPolicy'] is String
                ? args['returnPolicy']! as String
                : null,
            fanoutDepth: rawDepth is num ? rawDepth.toInt() : 0,
            waitForCompletion: args['waitForCompletion'] == true,
            timeoutSec: rawTimeout is num ? rawTimeout.toInt() : null,
          );
        }
      case 'polyglot_branch_return':
        final rawSid = args['sessionId'] ?? args['id'] ?? callerSessionId;
        final explicitBid = args['branchId'] is String
            ? (args['branchId']! as String).trim()
            : '';
        final resolvedBid = explicitBid.isNotEmpty
            ? explicitBid
            : (callerBranchId?.trim() ?? '');
        if (rawSid is! String || rawSid.trim().isEmpty) {
          resp = LocalApiResponse.error(
            HttpStatus.badRequest,
            'Missing required string argument "sessionId".',
          );
        } else if (resolvedBid.isEmpty) {
          resp = LocalApiResponse.error(
            HttpStatus.badRequest,
            'Missing required string argument "branchId" (omit only when calling from a branch-scoped MCP URL).',
          );
        } else {
          resp = await delegate.branchReturn(
            sessionId: rawSid.trim(),
            branchId: resolvedBid,
            summary: args['summary'] is String
                ? args['summary']! as String
                : (args['message'] is String
                      ? args['message']! as String
                      : null),
            disposeUpstream: args['disposeUpstream'] is bool
                ? args['disposeUpstream']! as bool
                : true,
            switchAdopted: args['switchAdopted'] == true,
            landedBy: 'agent',
          );
        }
      case 'polyglot_branch_peek':
        final rawSid = args['sessionId'] ?? args['id'] ?? callerSessionId;
        final explicitPeekBid = args['branchId'] is String
            ? (args['branchId']! as String).trim()
            : '';
        final resolvedPeekBid = explicitPeekBid.isNotEmpty
            ? explicitPeekBid
            : (callerBranchId?.trim().isNotEmpty == true
                  ? callerBranchId!.trim()
                  : null);
        if (rawSid is! String || rawSid.trim().isEmpty) {
          resp = LocalApiResponse.error(
            HttpStatus.badRequest,
            'Missing required string argument "sessionId".',
          );
        } else {
          resp = await delegate.branchPeek(
            sessionId: rawSid.trim(),
            branchId: resolvedPeekBid,
            sinceEntryId: args['sinceEntryId'] is String
                ? args['sinceEntryId']! as String
                : null,
            includeSiblingSummaries: args['includeSiblingSummaries'] is bool
                ? args['includeSiblingSummaries']! as bool
                : true,
            readBranchId: args['readBranchId'] is String
                ? args['readBranchId']! as String
                : null,
          );
        }
      case 'polyglot_set_cot_visibility':
        final rawVisible = args['visible'];
        if (rawVisible != null && rawVisible is! bool) {
          resp = LocalApiResponse.error(
            HttpStatus.badRequest,
            'Argument "visible" must be a boolean when provided.',
          );
        } else {
          resp = await delegate.setChainOfThoughtVisibility(
            visible: rawVisible as bool?,
          );
        }
      default:
        return null;
    }
    return resp;
  }

  static List<Map<String, Object?>> _buildMcpToolDefinitions() {
    const nodeIdSchema = <String, Object?>{
      'type': 'string',
      'description':
          'Optional remote Polyglot node ID (from polyglot_list_nodes). Omit to run locally on this desktop; set to execute on the specified remote desktop over the Relay Hub.',
    };
    final out = <Map<String, Object?>>[
      const <String, Object?>{
        'name': 'polyglot_list_nodes',
        'description':
            'List all online remote Polyglot desktop nodes connected to the Relay Hub along with their platform, projects, and sessions. Use the returned nodeId with any other polyglot_* tool to inspect sessions, read diffs, create projects/worktrees, or dispatch tasks across devices.',
        'annotations': <String, Object?>{
          'readOnlyHint': true,
          'destructiveHint': false,
          'idempotentHint': true,
          'openWorldHint': false,
        },
        'inputSchema': <String, Object?>{
          'type': 'object',
          'properties': <String, Object?>{},
        },
      },
    ];
    for (final raw in _mcpToolDefinitions) {
      final copy = Map<String, Object?>.of(raw);
      final schema = Map<String, Object?>.of(
        raw['inputSchema']! as Map<String, Object?>,
      );
      final props = Map<String, Object?>.of(
        (schema['properties'] as Map<String, Object?>?) ??
            const <String, Object?>{},
      );
      props['nodeId'] = nodeIdSchema;
      schema['properties'] = props;
      copy['inputSchema'] = schema;
      out.add(copy);
    }
    return out;
  }

  static const List<Map<String, Object?>> _mcpToolDefinitions =
      <Map<String, Object?>>[
        <String, Object?>{
          'name': 'polyglot_list_projects',
          'description':
              'List all logical projects registered in Polyglot\'s sidebar Projects list along with their discovered Git worktrees, linked workspaces, active workspace path, and session counts.',
          'annotations': <String, Object?>{
            'readOnlyHint': true,
            'destructiveHint': false,
            'idempotentHint': true,
            'openWorldHint': false,
          },
          'inputSchema': <String, Object?>{
            'type': 'object',
            'properties': <String, Object?>{
              'refresh': <String, Object?>{
                'type': 'boolean',
                'description':
                    'When true, re-run git worktree discovery for all Git projects before returning.',
              },
            },
          },
        },
        <String, Object?>{
          'name': 'polyglot_add_project',
          'description':
              'Register a directory as a logical Project in Polyglot (automatically linking to an existing Project if the path is a Git worktree of an already-registered repo), or create the directory on disk when createIfMissing is true.',
          'annotations': <String, Object?>{
            'readOnlyHint': false,
            'destructiveHint': false,
            'idempotentHint': true,
            'openWorldHint': false,
          },
          'inputSchema': <String, Object?>{
            'type': 'object',
            'required': <String>['path'],
            'properties': <String, Object?>{
              'path': <String, Object?>{
                'type': 'string',
                'description':
                    'Absolute directory path (leading ~ is expanded to the user home directory).',
              },
              'name': <String, Object?>{
                'type': 'string',
                'description': 'Optional display name alias shown in the sidebar.',
              },
              'createIfMissing': <String, Object?>{
                'type': 'boolean',
                'description':
                    'When true, create the directory on disk if it does not already exist.',
              },
              'selectActive': <String, Object?>{
                'type': 'boolean',
                'description': 'When true, also set this directory as the active workspace.',
              },
              'pinned': <String, Object?>{
                'type': 'boolean',
                'description': 'When true, pin this project to the top of Projects.',
              },
            },
          },
        },
        <String, Object?>{
          'name': 'polyglot_update_project',
          'description':
              'Rename a registered project\'s display alias or toggle its pinned state.',
          'annotations': <String, Object?>{
            'readOnlyHint': false,
            'destructiveHint': false,
            'idempotentHint': true,
            'openWorldHint': false,
          },
          'inputSchema': <String, Object?>{
            'type': 'object',
            'required': <String>['id'],
            'properties': <String, Object?>{
              'id': <String, Object?>{
                'type': 'string',
                'description': 'Project id (or normalized root/worktree path).',
              },
              'name': <String, Object?>{
                'type': 'string',
                'description': 'New display name (pass empty string to reset to folder basename).',
              },
              'pinned': <String, Object?>{
                'type': 'boolean',
                'description': 'Pin or unpin the project.',
              },
            },
          },
        },
        <String, Object?>{
          'name': 'polyglot_remove_project',
          'description':
              'Remove a project from Polyglot\'s sidebar Projects list without deleting any files or worktrees on disk.',
          'annotations': <String, Object?>{
            'readOnlyHint': false,
            'destructiveHint': false,
            'idempotentHint': true,
            'openWorldHint': false,
          },
          'inputSchema': <String, Object?>{
            'type': 'object',
            'required': <String>['id'],
            'properties': <String, Object?>{
              'id': <String, Object?>{
                'type': 'string',
                'description': 'Project id (or normalized path).',
              },
            },
          },
        },
        <String, Object?>{
          'name': 'polyglot_list_worktrees',
          'description':
              'List all concrete workspaces (main checkout, Git worktrees, and linked folders) belonging to a Project.',
          'annotations': <String, Object?>{
            'readOnlyHint': true,
            'destructiveHint': false,
            'idempotentHint': true,
            'openWorldHint': false,
          },
          'inputSchema': <String, Object?>{
            'type': 'object',
            'required': <String>['projectId'],
            'properties': <String, Object?>{
              'projectId': <String, Object?>{
                'type': 'string',
                'description': 'Project id or directory path.',
              },
              'refresh': <String, Object?>{
                'type': 'boolean',
                'description': 'Re-query git worktree list --porcelain (default true).',
              },
            },
          },
        },
        <String, Object?>{
          'name': 'polyglot_create_worktree',
          'description':
              'Create a new Git worktree (or attach a linked workspace folder when kind="linked_folder") under a registered Project.',
          'annotations': <String, Object?>{
            'readOnlyHint': false,
            'destructiveHint': false,
            'idempotentHint': false,
            'openWorldHint': false,
          },
          'inputSchema': <String, Object?>{
            'type': 'object',
            'required': <String>['projectId'],
            'properties': <String, Object?>{
              'projectId': <String, Object?>{
                'type': 'string',
                'description': 'Owning project id or root path.',
              },
              'branch': <String, Object?>{
                'type': 'string',
                'description': 'Git branch name for the new worktree.',
              },
              'path': <String, Object?>{
                'type': 'string',
                'description':
                    'Optional target directory path (defaults to sibling <repo>-<branch> for Git worktrees; required when kind="linked_folder").',
              },
              'baseRef': <String, Object?>{
                'type': 'string',
                'description': 'Optional base Git ref/commit when createBranch is true.',
              },
              'createBranch': <String, Object?>{
                'type': 'boolean',
                'description': 'Whether to pass -b <branch> to git worktree add (default true).',
              },
              'selectActive': <String, Object?>{
                'type': 'boolean',
                'description': 'Set the newly created worktree as the active workspace.',
              },
              'kind': <String, Object?>{
                'type': 'string',
                'description': 'Set to "linked_folder" to attach a non-Git workspace directory instead of creating a Git worktree.',
              },
              'createIfMissing': <String, Object?>{
                'type': 'boolean',
                'description': 'When kind="linked_folder", create the directory on disk if missing.',
              },
            },
          },
        },
        <String, Object?>{
          'name': 'polyglot_list_sessions',
          'description':
              'List Polyglot sessions with optional projectId, workspacePath, pinned, and limit filters.',
          'annotations': <String, Object?>{
            'readOnlyHint': true,
            'destructiveHint': false,
            'idempotentHint': true,
            'openWorldHint': false,
          },
          'inputSchema': <String, Object?>{
            'type': 'object',
            'properties': <String, Object?>{
              'projectId': <String, Object?>{
                'type': 'string',
                'description':
                    'Optional project id filter (matches sessions across all worktrees of that project).',
              },
              'workspacePath': <String, Object?>{
                'type': 'string',
                'description': 'Optional exact workspace/worktree directory filter.',
              },
              'pinned': <String, Object?>{
                'type': 'boolean',
                'description': 'Optional pinned status filter.',
              },
              'limit': <String, Object?>{
                'type': 'integer',
                'description': 'Maximum number of sessions to return.',
              },
            },
          },
        },
        <String, Object?>{
          'name': 'polyglot_create_session',
          'description':
              'Create and optionally select a new Polyglot session attached to a Project root or specific worktree/workspace directory.',
          'annotations': <String, Object?>{
            'readOnlyHint': false,
            'destructiveHint': false,
            'idempotentHint': false,
            'openWorldHint': false,
          },
          'inputSchema': <String, Object?>{
            'type': 'object',
            'properties': <String, Object?>{
              'projectId': <String, Object?>{
                'type': 'string',
                'description': 'Optional project id (defaults workspacePath to the project rootPath).',
              },
              'workspacePath': <String, Object?>{
                'type': 'string',
                'description': 'Optional concrete workspace/worktree directory path for the new session.',
              },
              'agentId': <String, Object?>{
                'type': 'string',
                'description': 'Optional ACP agent profile id (defaults to Polyglot default agent).',
              },
              'title': <String, Object?>{
                'type': 'string',
                'description': 'Optional initial session title.',
              },
              'select': <String, Object?>{
                'type': 'boolean',
                'description': 'Whether to make the created session active in the UI (default true).',
              },
              'createFolderIfMissing': <String, Object?>{
                'type': 'boolean',
                'description':
                    'When true and workspacePath is provided, create and register the directory if missing.',
              },
            },
          },
        },
        <String, Object?>{
          'name': 'polyglot_update_session',
          'description':
              'Update a Polyglot session\'s title, pinned status, workspace directory, or active selection.',
          'annotations': <String, Object?>{
            'readOnlyHint': false,
            'destructiveHint': false,
            'idempotentHint': true,
            'openWorldHint': false,
          },
          'inputSchema': <String, Object?>{
            'type': 'object',
            'required': <String>['id'],
            'properties': <String, Object?>{
              'id': <String, Object?>{
                'type': 'string',
                'description': 'Session ID to update.',
              },
              'title': <String, Object?>{
                'type': 'string',
                'description': 'New display title.',
              },
              'pinned': <String, Object?>{
                'type': 'boolean',
                'description': 'Pin or unpin the session.',
              },
              'workspacePath': <String, Object?>{
                'type': 'string',
                'description': 'Workspace/worktree path to associate with the session (empty string clears folder).',
              },
              'select': <String, Object?>{
                'type': 'boolean',
                'description': 'When true, switch the active UI view to this session.',
              },
            },
          },
        },
        <String, Object?>{
          'name': 'polyglot_delete_session',
          'description': 'Close and delete a Polyglot session by ID.',
          'annotations': <String, Object?>{
            'readOnlyHint': false,
            'destructiveHint': true,
            'idempotentHint': true,
            'openWorldHint': false,
          },
          'inputSchema': <String, Object?>{
            'type': 'object',
            'required': <String>['id'],
            'properties': <String, Object?>{
              'id': <String, Object?>{
                'type': 'string',
                'description': 'Session ID to delete.',
              },
            },
          },
        },
        <String, Object?>{
          'name': 'polyglot_read_session',
          'description':
              'Read bounded transcript entries, active plan, and optional diff summaries from another Polyglot session by ID.',
          'annotations': <String, Object?>{
            'readOnlyHint': true,
            'destructiveHint': false,
            'idempotentHint': true,
            'openWorldHint': false,
          },
          'inputSchema': <String, Object?>{
            'type': 'object',
            'required': <String>['id'],
            'properties': <String, Object?>{
              'id': <String, Object?>{
                'type': 'string',
                'description': 'Target Polyglot session ID.',
              },
              'tailTurns': <String, Object?>{
                'type': 'integer',
                'description':
                    'Return the last N user/assistant turns (default 12, max 100; ignored when fromEntry is set).',
              },
              'fromEntry': <String, Object?>{
                'type': 'integer',
                'description':
                    'Optional 0-based transcript entry offset for forward pagination.',
              },
              'maxEntries': <String, Object?>{
                'type': 'integer',
                'description': 'Maximum transcript entries to return (default 80, max 200).',
              },
              'includeThoughts': <String, Object?>{
                'type': 'boolean',
                'description': 'Include collapsed agent reasoning blocks (default false).',
              },
              'includeToolOutput': <String, Object?>{
                'type': 'boolean',
                'description': 'Include truncated tool call outputs (default false).',
              },
              'includePlan': <String, Object?>{
                'type': 'boolean',
                'description': 'Include the session\'s current task plan (default true).',
              },
              'includeDiffs': <String, Object?>{
                'type': 'boolean',
                'description': 'Include modified file diff summaries (default false).',
              },
              'maxCharsPerEntry': <String, Object?>{
                'type': 'integer',
                'description': 'Character cap per returned entry (default 8000, max 32000).',
              },
              'scope': <String, Object?>{
                'type': 'string',
                'enum': <String>['mainline', 'branch', 'all_active'],
                'description':
                    'Transcript visibility scope: "mainline" (default, canonical active mainline only), "branch" (specific side branch via branchId), or "all_active". Detached tombstones are always hidden.',
              },
              'branchId': <String, Object?>{
                'type': 'string',
                'description': 'Target side branch ID when scope is "branch".',
              },
            },
          },
        },
        <String, Object?>{
          'name': 'polyglot_search_sessions',
          'description':
              'Full-text search across Polyglot sessions (titles and transcripts) using Polyglot\'s SQLite FTS5 index, optionally scoped to a projectId.',
          'annotations': <String, Object?>{
            'readOnlyHint': true,
            'destructiveHint': false,
            'idempotentHint': true,
            'openWorldHint': false,
          },
          'inputSchema': <String, Object?>{
            'type': 'object',
            'required': <String>['query'],
            'properties': <String, Object?>{
              'query': <String, Object?>{
                'type': 'string',
                'description': 'Search keywords or phrase.',
              },
              'projectId': <String, Object?>{
                'type': 'string',
                'description':
                    'Optional project id to restrict matches to sessions belonging to that project (across all worktrees).',
              },
              'limit': <String, Object?>{
                'type': 'integer',
                'description': 'Maximum matching sessions to return (default 20, max 100).',
              },
              'scope': <String, Object?>{
                'type': 'string',
                'enum': <String>['mainline', 'branch', 'all_active'],
                'description':
                    'Search scope: "mainline" (default), "branch", or "all_active".',
              },
              'branchId': <String, Object?>{
                'type': 'string',
                'description': 'Optional side branch ID when scope is "branch".',
              },
            },
          },
        },
        <String, Object?>{
          'name': 'polyglot_read_session_diffs',
          'description':
              'Read the structured list of file edits/diffs (and optionally bounded old/new text) produced in a Polyglot session.',
          'annotations': <String, Object?>{
            'readOnlyHint': true,
            'destructiveHint': false,
            'idempotentHint': true,
            'openWorldHint': false,
          },
          'inputSchema': <String, Object?>{
            'type': 'object',
            'required': <String>['id'],
            'properties': <String, Object?>{
              'id': <String, Object?>{
                'type': 'string',
                'description': 'Target Polyglot session ID.',
              },
              'includeContent': <String, Object?>{
                'type': 'boolean',
                'description':
                    'Include bounded oldText/newText bodies in addition to file path and line deltas (default false).',
              },
              'maxCharsPerDiff': <String, Object?>{
                'type': 'integer',
                'description':
                    'Character cap per oldText/newText field when includeContent is true (default 6000, max 24000).',
              },
            },
          },
        },
        <String, Object?>{
          'name': 'polyglot_send_to_session',
          'description':
              'Send a prompt to another Polyglot session (or create a new sibling session in a target project/workspace and dispatch to it). Governed by user approval policy, cycle detection, and recursion depth limits.',
          'annotations': <String, Object?>{
            'readOnlyHint': false,
            'destructiveHint': false,
            'idempotentHint': false,
            'openWorldHint': false,
          },
          'inputSchema': <String, Object?>{
            'type': 'object',
            'required': <String>['prompt'],
            'properties': <String, Object?>{
              'sessionId': <String, Object?>{
                'type': 'string',
                'description':
                    'Existing target Polyglot session ID. Omit to create a new sibling session using projectId or workspacePath.',
              },
              'projectId': <String, Object?>{
                'type': 'string',
                'description':
                    'Target project ID when creating a new sibling session (ignored if sessionId is supplied).',
              },
              'workspacePath': <String, Object?>{
                'type': 'string',
                'description':
                    'Target concrete workspace/worktree directory when creating a new sibling session.',
              },
              'agentId': <String, Object?>{
                'type': 'string',
                'description':
                    'Optional ACP agent profile id for a newly created sibling session.',
              },
              'title': <String, Object?>{
                'type': 'string',
                'description':
                    'Optional title for a newly created sibling session.',
              },
              'prompt': <String, Object?>{
                'type': 'string',
                'description': 'Prompt text to dispatch to the target session.',
              },
              'waitForTurn': <String, Object?>{
                'type': 'boolean',
                'description':
                    'When true, await the target turn completion (up to timeoutSec) and return the bounded assistant reply (default false).',
              },
              'timeoutSec': <String, Object?>{
                'type': 'integer',
                'description':
                    'Maximum seconds to wait when waitForTurn is true (default 120, range 5..600).',
              },
              'queueIfBusy': <String, Object?>{
                'type': 'boolean',
                'description':
                    'When true (default), enqueue the prompt if the target session is currently busy instead of returning 409.',
              },
              'select': <String, Object?>{
                'type': 'boolean',
                'description':
                    'When true, switch Polyglot\'s active UI view to the target session (default false).',
              },
            },
          },
        },
        <String, Object?>{
          'name': 'polyglot_branch_fanout',
          'description':
              'Fan out a prompt in parallel to one or more models as isolated attached side branches on the current session (max_fanout_depth = 1). Read-only by default unless a target binds an isolated Git worktree with bypassPermissions=true.',
          'annotations': <String, Object?>{
            'readOnlyHint': false,
            'destructiveHint': false,
            'idempotentHint': false,
            'openWorldHint': true,
          },
          'inputSchema': <String, Object?>{
            'type': 'object',
            'required': <String>['prompt', 'targets'],
            'properties': <String, Object?>{
              'sessionId': <String, Object?>{
                'type': 'string',
                'description':
                    'Target Polyglot session ID (defaults to the calling session when invoked via session-scoped MCP).',
              },
              'prompt': <String, Object?>{
                'type': 'string',
                'description': 'Prompt dispatched in parallel to each target model.',
              },
              'targets': <String, Object?>{
                'type': 'array',
                'description':
                    'List of 1–10 target provider IDs (strings) or target objects {agentProfileId, title?, worktreePath?, bypassPermissions?, configOverrides?}.',
                'items': <String, Object?>{},
              },
              'anchorEntryId': <String, Object?>{
                'type': 'string',
                'description':
                    'Optional mainline entry ID to anchor spawned branches to.',
              },
              'autoLand': <String, Object?>{
                'type': 'boolean',
                'description':
                    'When true, auto-land short single-turn replies onto mainline upon completion. Defaults from user settings when both autoLand and returnPolicy are omitted.',
              },
              'returnPolicy': <String, Object?>{
                'type': 'string',
                'enum': <String>['direct', 'manual', 'agent_decided'],
                'description':
                    'Return policy for spawned side branches: "direct" (1-round auto-land onto main) or "manual" (isolated side branches where users can compare/adopt and branch agents can call polyglot_branch_return; legacy "agent_decided" is accepted identically to "manual").',
              },
              'waitForCompletion': <String, Object?>{
                'type': 'boolean',
                'description':
                    'When true, wait until spawned branches finish their initial turn (bounded by timeoutSec) before returning branch previews.',
              },
              'timeoutSec': <String, Object?>{
                'type': 'integer',
                'description':
                    'Maximum seconds to wait when waitForCompletion is true (default 120, max 300).',
              },
            },
          },
        },
        <String, Object?>{
          'name': 'polyglot_branch_return',
          'description':
              'Explicitly land a side branch back onto canonical mainline with a concise natural return message and a transcript index pointer back to the full branch history.',
          'annotations': <String, Object?>{
            'readOnlyHint': false,
            'destructiveHint': false,
            'idempotentHint': false,
            'openWorldHint': false,
          },
          'inputSchema': <String, Object?>{
            'type': 'object',
            'properties': <String, Object?>{
              'sessionId': <String, Object?>{
                'type': 'string',
                'description': 'Owning session ID (defaults to calling session).',
              },
              'branchId': <String, Object?>{
                'type': 'string',
                'description':
                    'Side branch ID to land onto mainline (optional when invoked from a branch-scoped MCP URL; defaults to the calling branch).',
              },
              'summary': <String, Object?>{
                'type': 'string',
                'description':
                    'Concise natural message to post onto mainline; omit to use the branch reply directly when within threshold.',
              },
              'disposeUpstream': <String, Object?>{
                'type': 'boolean',
                'description':
                    'When true (default), close and delete the upstream provider session if supported.',
              },
              'switchAdopted': <String, Object?>{
                'type': 'boolean',
                'description':
                    'When true, replace an already-adopted sibling reply at the same anchor in place.',
              },
            },
          },
        },
        <String, Object?>{
          'name': 'polyglot_branch_peek',
          'description':
              'Pull active mainline delta entries, sibling landed summary indices, and optional full sibling peer transcript entries strictly on demand.',
          'annotations': <String, Object?>{
            'readOnlyHint': true,
            'destructiveHint': false,
            'idempotentHint': true,
            'openWorldHint': false,
          },
          'inputSchema': <String, Object?>{
            'type': 'object',
            'properties': <String, Object?>{
              'sessionId': <String, Object?>{
                'type': 'string',
                'description': 'Owning session ID (defaults to calling session).',
              },
              'branchId': <String, Object?>{
                'type': 'string',
                'description': 'Optional side branch ID to compute mainline delta from.',
              },
              'sinceEntryId': <String, Object?>{
                'type': 'string',
                'description': 'Optional mainline entry ID cursor.',
              },
              'includeSiblingSummaries': <String, Object?>{
                'type': 'boolean',
                'description': 'Whether to include sibling branch summary indices (default true).',
              },
              'readBranchId': <String, Object?>{
                'type': 'string',
                'description': 'Optional sibling branchId to read full peer transcript entries on demand.',
              },
            },
          },
        },
        <String, Object?>{
          'name': 'polyglot_set_cot_visibility',
          'description':
              'Show or hide agent chain-of-thought (CoT) reasoning cards in the Polyglot UI (global display toggle; stored transcript history is never mutated). Omit "visible" to query the current state.',
          'annotations': <String, Object?>{
            'readOnlyHint': false,
            'destructiveHint': false,
            'idempotentHint': true,
            'openWorldHint': false,
          },
          'inputSchema': <String, Object?>{
            'type': 'object',
            'properties': <String, Object?>{
              'visible': <String, Object?>{
                'type': 'boolean',
                'description':
                    'When true, show agent thought cards; when false, hide them across transcripts, landed traces, and side branches. Omit to query the current setting.',
              },
            },
          },
        },
      ];

  Future<void> _writeJson(
    HttpResponse response,
    Map<String, Object?> payload, {
    int statusCode = HttpStatus.ok,
  }) async {
    final encoded = utf8.encode(jsonEncode(payload));
    response
      ..statusCode = statusCode
      ..headers.contentType = ContentType.json
      ..headers.contentLength = encoded.length
      ..add(encoded);
    await response.close();
  }

  /// Shuts down the loopback server and removes `api.json`.
  Future<void> close() async {
    _closed = true;
    final server = _server;
    _server = null;
    if (server != null) {
      await server.close(force: true);
    }
    await _removeDiscoveryFile();
  }
}
