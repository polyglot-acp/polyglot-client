import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:acp/acp.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot_core/polyglot_core.dart';

import 'acpd_ffi_service.dart';
import 'local_api/local_api_contracts.dart';
import 'local_api/local_api_mcp_executor.dart';
import 'local_api/local_api_mcp_protocol.dart';
import 'local_api/local_api_rest_router.dart';
import 'local_mcp_extension.dart';

export 'local_api/local_api_contracts.dart';

/// Unified local loopback control server (`127.0.0.1:0`) exposing:
/// 1. Authenticated HTTP+JSON REST endpoints (`/v1/health`, `/v1/projects`,
///    `/v1/projects/{id}/worktrees`, `/v1/sessions`) discoverable by external
///    scripts and agents via a user-only (`0600`) `api.json` file in
///    Polyglot's app data directory.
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
    AcpdMcpProtocolSpec? Function()? mcpProtocolSpecProvider,
  }) {
    _restRouter = LocalApiRestRouter(delegate: delegate);
    _mcpProtocol = LocalApiMcpProtocol(
      serverName: mcpServerName,
      delegate: delegate,
      extensions: _mcpExtensions,
      resolveLocalNodeIdentity: _resolveLocalNodeIdentity,
      getRemoteMcpForwarder: () => _remoteMcpForwarder,
      getRemoteNodesProvider: () => _remoteNodesProvider,
      getExternalMcpBridge: () => _externalMcpBridge,
      loadMcpProtocolSpec:
          mcpProtocolSpecProvider ??
          AcpdFfiService.tryLoadSharedMcpProtocolSpec,
    );
  }

  static const String mcpServerName = 'polyglot_app';

  final PolyglotLocalApiDelegate delegate;

  /// Optional path where `{version, pid, host, port, baseUrl, mcpUrl, token}`
  /// is written while the server is running (e.g. `AppPaths.localApiDiscoveryFilePath`).
  final String? discoveryFilePath;

  /// Embedded local `acpd-core` engine node identifier used by
  /// [LocalNodeIdentity] when resolving local vs remote `nodeId` targets.
  final String localEngineNodeId;

  late final LocalApiRestRouter _restRouter;
  late final LocalApiMcpProtocol _mcpProtocol;

  HttpServer? _server;
  String? _authToken;
  Future<void>? _starting;
  bool _closed = false;
  bool _wroteDiscoveryFile = false;
  RemoteMcpToolForwarder? _remoteMcpForwarder;
  RemoteNodesSummaryProvider? _remoteNodesProvider;
  ExternalMcpBridgeBinding? _externalMcpBridge;
  String Function()? _localNodeIdProvider;
  LocalNodeIdentity Function()? _localNodeIdentityProvider;
  final List<LocalMcpExtensionProvider> _mcpExtensions =
      <LocalMcpExtensionProvider>[];

  /// Registers an opt-in MCP extension tool provider (e.g. ADR 0016 taxonomy tools).
  void registerMcpExtension(LocalMcpExtensionProvider extension) =>
      _mcpExtensions.add(extension);

  /// Attaches the local `polyglot-keyring` external MCP bridge (`PLG-9`) so
  /// `polyglot_external_mcp_search` and `polyglot_external_mcp_call` are
  /// exposed with exact `PLG-8` schemas and host-verified `CallerContext`.
  void attachExternalMcpBridge(ExternalMcpBridgeBinding bridge) {
    _externalMcpBridge = bridge;
  }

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
  }) => LocalApiMcpExecutor.execute(
    delegate: delegate,
    toolName: toolName,
    args: args,
    callerNodeId: callerNodeId,
    callerSessionId: callerSessionId,
    callerBranchId: callerBranchId,
  );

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
      debugPrint(
        'PolyglotLocalApiServer failed to write discovery file: $error',
      );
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
      final providedAuth =
          request.headers.value(HttpHeaders.authorizationHeader);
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
        final scope = LocalApiMcpProtocol.extractCallerScope(request, segments);
        await _mcpProtocol.handleHttpRequest(
          request,
          callerSessionId: scope.sessionId,
          callerBranchId: scope.branchId,
        );
        return;
      }

      if (segments.length >= 2 && segments.first == 'v1') {
        await _restRouter.handleRequest(request, segments.sublist(1));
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
