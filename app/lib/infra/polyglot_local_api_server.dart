import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot_core/polyglot_core.dart';

import 'acpd_ffi_service.dart';
import 'local_api/local_api_contracts.dart';
import 'local_api/local_api_mcp_tool_schemas.dart';
import 'local_mcp_extension.dart';
import 'session_tool_node_identity.dart';

export 'local_api/local_api_contracts.dart';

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
    this.localEngineNodeId = kDesktopLocalEngineNodeId,
  });

  static const String mcpServerName = 'polyglot_app';

  final PolyglotLocalApiDelegate delegate;

  /// Optional path where `{version, pid, host, port, baseUrl, mcpUrl, token}`
  /// is written while the server is running (e.g. `AppPaths.localApiDiscoveryFilePath`).
  final String? discoveryFilePath;

  /// Embedded local `acpd-core` engine node identifier used by
  /// [LocalNodeIdentity] when resolving local vs remote `nodeId` targets.
  final String localEngineNodeId;

  HttpServer? _server;
  String? _authToken;
  Future<void>? _starting;
  bool _closed = false;
  bool _wroteDiscoveryFile = false;
  RemoteMcpToolForwarder? _remoteMcpForwarder;
  RemoteNodesSummaryProvider? _remoteNodesProvider;
  String Function()? _localNodeIdProvider;
  LocalNodeIdentity Function()? _localNodeIdentityProvider;
  final List<LocalMcpExtensionProvider> _mcpExtensions = <LocalMcpExtensionProvider>[];

  /// Registers an opt-in MCP extension tool provider (e.g. ADR 0016 taxonomy tools).
  void registerMcpExtension(LocalMcpExtensionProvider extension) => _mcpExtensions.add(extension);

  /// Attaches optional cross-device Relay Hub callbacks so agents can discover
  /// online peer nodes via `polyglot_list_nodes` and target any remote desktop
  /// by passing `nodeId` to any `polyglot_*` MCP tool.
  void attachRemoteMcpBridge({
    required RemoteMcpToolForwarder onForwardRemoteMcpTool,
    required RemoteNodesSummaryProvider onListRemoteNodes,
    required String Function() getLocalNodeId,
    LocalNodeIdentity Function()? getLocalNodeIdentity,
  }) {
    _remoteMcpForwarder = onForwardRemoteMcpTool;
    _remoteNodesProvider = onListRemoteNodes;
    _localNodeIdProvider = getLocalNodeId;
    _localNodeIdentityProvider = getLocalNodeIdentity;
  }

  LocalNodeIdentity _resolveLocalNodeIdentity() {
    final explicit = _localNodeIdentityProvider?.call();
    if (explicit != null) return explicit;
    return LocalNodeIdentity(
      localEngineNodeId: localEngineNodeId,
      pairedDeviceId: _localNodeIdProvider?.call() ?? '',
    );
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
          final headerSessionId =
              request.headers.value('x-polyglot-session-id')?.trim();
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
            initialPrompt: body['initialPrompt'] is String
                ? body['initialPrompt']! as String
                : null,
            reasoningEffort: body['reasoningEffort'] is String
                ? body['reasoningEffort']! as String
                : null,
            callerSessionId:
                (headerSessionId != null && headerSessionId.isNotEmpty)
                ? headerSessionId
                : null,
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
          'result': <String, Object?>{
            'tools': buildLocalApiMcpToolDefinitions(_mcpExtensions),
          },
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

    LocalApiResponse? resp;
    if (toolName == 'polyglot_list_nodes') {
      resp = LocalApiResponse.ok(
        _remoteNodesProvider?.call() ??
            const <String, Object?>{'ok': true, 'connected': false, 'nodes': <Object?>[]},
      );
    } else {
      final rawTargetNodeId = args['nodeId'] is String ? (args['nodeId']! as String).trim() : '';
      final localIdentity = _resolveLocalNodeIdentity();
      final isRemote = localIdentity.isRemote(rawTargetNodeId);
      if (isRemote) {
        final forwarder = _remoteMcpForwarder;
        if (forwarder == null) {
          resp = LocalApiResponse.error(
            HttpStatus.serviceUnavailable,
            'Remote Relay Hub bridge is not configured on this Polyglot instance.',
          );
        } else {
          final forwardedArgs = Map<String, Object?>.of(args)..remove('nodeId');
          final rawChain = args['delegationChain'];
          final chain = rawChain is List ? rawChain.whereType<String>().toList(growable: false) : const <String>[];
          resp = await forwarder(
            nodeId: rawTargetNodeId, toolName: toolName, args: forwardedArgs,
            callerSessionId: callerSessionId, delegationChain: chain,
          );
        }
      } else {
        resp = await executeLocalMcpTool(
          delegate: delegate, toolName: toolName, args: args,
          callerSessionId: callerSessionId, callerBranchId: callerBranchId,
        );
        for (final ext in _mcpExtensions) {
          if (resp != null) break;
          resp = await ext.handleToolCall(toolName: toolName, args: args, callerSessionId: callerSessionId, callerBranchId: callerBranchId);
        }
      }
      if (resp != null && resp.isSuccess) {
        final enriched = enrichSessionToolNodeIdentityBody(
          toolName: toolName, body: resp.body, nodeId: isRemote ? rawTargetNodeId : localIdentity.pairedDeviceId,
          nodesSummary: _remoteNodesProvider?.call(), isLocal: !isRemote,
        );
        if (enriched != null) resp = LocalApiResponse(statusCode: resp.statusCode, body: enriched);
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

  /// Dispatches a local `polyglot_*` MCP tool invocation directly against
  /// [delegate]. Shared between the local Streamable HTTP MCP server and
  /// inbound cross-device `node.mcp.call` relay requests.
  ///
  /// Returns `null` when [toolName] is unknown.
  static Future<LocalApiResponse?> executeLocalMcpTool({
    required PolyglotLocalApiDelegate delegate,
    required String toolName,
    required Map<String, Object?> args,
    String? callerNodeId,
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
          modelId: args['modelId'] is String ? args['modelId']! as String : null,
          thoughtLevel: args['thoughtLevel'] is String
              ? args['thoughtLevel']! as String
              : null,
          modeId: args['modeId'] is String ? args['modeId']! as String : null,
          initialPrompt: args['initialPrompt'] is String
              ? args['initialPrompt']! as String
              : null,
          reasoningEffort: args['reasoningEffort'] is String
              ? args['reasoningEffort']! as String
              : null,
          callerNodeId: callerNodeId,
          callerSessionId: callerSessionId,
          notifyParentOnComplete: args['notifyParentOnComplete'] is bool
              ? args['notifyParentOnComplete']! as bool
              : null,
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
            callerNodeId: callerNodeId,
            callerSessionId: effectiveCaller,
            notifyParentOnComplete: args['notifyParentOnComplete'] is bool
                ? args['notifyParentOnComplete']! as bool
                : null,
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
      case 'polyglot_set_ui_mode':
        resp = await _handleSetUiModeMcpTool(delegate: delegate, args: args);
      default:
        return null;
    }
    return resp;
  }

  /// Handles `polyglot_set_ui_mode` MCP invocations by mapping `"room"`/`"studio"`
  /// onto Desktop's global chain-of-thought visibility toggle while preserving
  /// Mobile's canonical wire response fields.
  static Future<LocalApiResponse> _handleSetUiModeMcpTool({
    required PolyglotLocalApiDelegate delegate,
    required Map<String, Object?> args,
  }) async {
    final rawMode = args['mode'];
    final rawForce = args['force'];
    if (rawForce != null && rawForce is! bool) {
      return LocalApiResponse.error(
        HttpStatus.badRequest,
        'Argument "force" must be a boolean when provided.',
      );
    }
    bool? targetVisible;
    if (rawMode != null) {
      if (rawMode is! String) {
        return LocalApiResponse.error(
          HttpStatus.badRequest,
          'Argument "mode" must be "room" or "studio" when provided.',
        );
      }
      final normalizedMode = rawMode.trim().toLowerCase();
      if (normalizedMode == 'room') {
        targetVisible = false;
      } else if (normalizedMode == 'studio') {
        targetVisible = true;
      } else {
        return LocalApiResponse.error(
          HttpStatus.badRequest,
          'Argument "mode" must be "room" or "studio" when provided.',
        );
      }
    }
    final force = rawForce == true;
    final rawResp = await delegate.setChainOfThoughtVisibility(
      visible: targetVisible,
    );
    if (!rawResp.isSuccess) return rawResp;

    final currentVisible = rawResp.body['showChainOfThought'] is bool
        ? rawResp.body['showChainOfThought']! as bool
        : (targetVisible ?? true);
    final previousVisible = rawResp.body['previous'] is bool
        ? rawResp.body['previous']! as bool
        : currentVisible;
    final currentMode = currentVisible ? 'studio' : 'room';
    final previousMode = previousVisible ? 'studio' : 'room';
    final changed = rawResp.body['changed'] is bool
        ? rawResp.body['changed']! as bool
        : currentVisible != previousVisible;
    return LocalApiResponse.ok(<String, Object?>{
      'ok': true,
      'mode': currentMode,
      'currentMode': currentMode,
      'previousMode': previousMode,
      'applied': targetVisible != null,
      'changed': changed,
      'visible': currentVisible,
      'showChainOfThought': currentVisible,
      'previousShowChainOfThought': previousVisible,
      if (force) 'forced': true,
    });
  }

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
