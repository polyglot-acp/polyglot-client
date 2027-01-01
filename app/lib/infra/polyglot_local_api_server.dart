import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:acp/acp.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot_core/polyglot_core.dart';

import 'acpd_ffi_service.dart';
import 'local_api/desktop_ui_mode_mcp_extension.dart';
import 'local_api/local_api_contracts.dart';
import 'local_api/local_api_rest_router.dart';

export 'local_api/desktop_ui_mode_mcp_extension.dart';
export 'local_api/local_api_contracts.dart';

/// Unified Desktop loopback server (`127.0.0.1:0`) composing `polyglot_core`'s
/// [PolyglotMcpHttpServer] + [PolyglotMcpRouter] with Desktop's local `/v1/*`
/// control REST API and `api.json` discovery file (`ADR 0005` / `PLG-75`).
final class PolyglotLocalApiServer {
  PolyglotLocalApiServer({
    required this.delegate,
    this.discoveryFilePath,
    this.shouldWriteDiscoveryFile,
    String localEngineNodeId = kDesktopLocalEngineNodeId,
    AcpdMcpProtocolSpec? Function()? mcpProtocolSpecProvider,
  }) : _acpdSpecProvider =
           mcpProtocolSpecProvider ??
           AcpdFfiService.tryLoadSharedMcpProtocolSpec {
    delegate.configureLocalEngineNodeId(localEngineNodeId);
    _restRouter = LocalApiRestRouter(delegate: delegate);
    _mcpRouter = PolyglotMcpRouter(
      delegate: delegate,
      protocolSpecProvider: _resolveProtocolSpec,
      extensions: <McpHostExtension>[
        DesktopUiModeMcpExtension(
          delegate: delegate,
          protocolSpecProvider: _resolveProtocolSpec,
        ),
      ],
      getExternalMcpBridge: () => _externalMcpBridge,
      maxDelegationDepth: _kDesktopHardMaxDelegationDepth,
    );
    _mcpHttpServer = PolyglotMcpHttpServer(
      router: _mcpRouter,
      onUnhandledRoute: _handleUnhandledRoute,
      onLog: debugPrint,
    );
  }

  /// Upper ceiling aligned with `AppSettings.maxCrossSessionMaxDepth` (`1..5`).
  static const int _kDesktopHardMaxDelegationDepth = 5;

  static const String mcpServerName = kPolyglotAppMcpServerName;
  static const String planServerName = kPolyglotPlanMcpServerName;

  final PolyglotLocalApiDelegate delegate;
  final String? discoveryFilePath;
  final bool Function()? shouldWriteDiscoveryFile;
  final AcpdMcpProtocolSpec? Function() _acpdSpecProvider;

  late final LocalApiRestRouter _restRouter;
  late final PolyglotMcpRouter _mcpRouter;
  late final PolyglotMcpHttpServer _mcpHttpServer;

  AcpdMcpProtocolSpec? _cachedAcpdSpec;
  PolyglotMcpProtocolSpec? _cachedCoreSpec;

  bool _closed = false;
  bool _wroteDiscoveryFile = false;
  Future<void>? _starting;
  McpExternalKeyringBinding? _externalMcpBridge;

  /// Shared transport-agnostic [PolyglotMcpRouter] used by both HTTP `/mcp*`
  /// requests and zero-HTTP inbound Relay Hub `node.mcp.call` dispatches.
  PolyglotMcpRouter get mcpRouter => _mcpRouter;

  /// Underlying shared `polyglot_core` Streamable HTTP MCP server.
  PolyglotMcpHttpServer get mcpHttpServer => _mcpHttpServer;

  void registerMcpExtension(McpHostExtension extension) =>
      _mcpRouter.registerExtension(extension);

  void attachExternalMcpBridge(McpExternalKeyringBinding bridge) {
    _externalMcpBridge = bridge;
  }

  void attachRemoteMcpBridge({
    required RemoteMcpToolForwarder onForwardRemoteMcpTool,
    required RemoteNodesSummaryProvider onListRemoteNodes,
    required String Function() getLocalNodeId,
    LocalNodeIdentity Function()? getLocalNodeIdentity,
  }) => delegate.attachRemoteMcpBridge(
    onForwardRemoteMcpTool: onForwardRemoteMcpTool,
    onListRemoteNodes: onListRemoteNodes,
    getLocalNodeId: getLocalNodeId,
    getLocalNodeIdentity: getLocalNodeIdentity,
  );

  PolyglotMcpProtocolSpec? _resolveProtocolSpec() {
    final acpdSpec = _acpdSpecProvider();
    if (acpdSpec == null) return null;
    if (identical(acpdSpec, _cachedAcpdSpec) && _cachedCoreSpec != null) {
      return _cachedCoreSpec;
    }
    _cachedAcpdSpec = acpdSpec;
    _cachedCoreSpec = PolyglotMcpProtocolSpec.fromJson(<String, Object?>{
      'serverName': acpdSpec.serverName,
      'defaultProtocolVersion': acpdSpec.defaultProtocolVersion,
      'instructions': acpdSpec.instructions,
      'coreTools': acpdSpec.coreTools,
      'standardExtensionTools': acpdSpec.standardExtensionTools,
    });
    return _cachedCoreSpec;
  }

  bool get isRunning => _mcpHttpServer.isRunning && !_closed;
  int? get port => _mcpHttpServer.port;
  String? get authToken => _mcpHttpServer.authToken;
  String? get baseUrl => _mcpHttpServer.baseUrl;

  Map<String, Object?>? mcpServerConfig() => _mcpHttpServer.appServerConfig();

  Map<String, Object?>? mcpServerConfigForSession(
    String sessionId, {
    String? branchId,
  }) => _mcpHttpServer.appServerConfig(
    sessionId: sessionId,
    branchId: branchId,
  );

  Map<String, Object?>? planServerConfig({String? sessionId}) =>
      _mcpHttpServer.planServerConfig(sessionId: sessionId);

  List<Map<String, Object?>> mcpServersForSession({
    String? sessionId,
    String? branchId,
    bool includePlan = true,
    bool readOnlyBranch = true,
  }) => _mcpHttpServer.mcpServersForSession(
    sessionId: sessionId,
    branchId: branchId,
    includePlan: includePlan,
    readOnlyBranch: readOnlyBranch,
  );

  Future<void> ensureStarted() {
    if (_closed) return Future<void>.value();
    if (_mcpHttpServer.isRunning) return Future<void>.value();
    return _starting ??= _start();
  }

  Future<void> _start() async {
    try {
      await _mcpHttpServer.ensureStarted();
      if (_closed) return;
      final boundPort = _mcpHttpServer.port;
      final token = _mcpHttpServer.authToken;
      if (boundPort != null &&
          token != null &&
          (shouldWriteDiscoveryFile?.call() ?? true)) {
        await _writeDiscoveryFile(boundPort, token);
      }
    } catch (error) {
      debugPrint('PolyglotLocalApiServer failed to start: $error');
    } finally {
      _starting = null;
    }
  }

  Future<bool> _handleUnhandledRoute(HttpRequest request) async {
    final segments = request.uri.pathSegments;
    if (segments.length >= 2 && segments.first == 'v1') {
      await _restRouter.handleRequest(request, segments.sublist(1));
      return true;
    }
    return false;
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

  Future<void> close() async {
    _closed = true;
    await _mcpHttpServer.close();
    await _removeDiscoveryFile();
  }
}
