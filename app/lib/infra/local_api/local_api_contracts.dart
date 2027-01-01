import 'dart:async';
import 'dart:io';

import 'package:acp/models.dart';
import 'package:polyglot_core/polyglot_core.dart';

import '../acpd_ffi_service.dart';

/// Unified structured response returned by [PolyglotLocalApiDelegate] methods
/// and shared across `/v1/*` REST responses and `polyglot_core` MCP tools
/// (`PLG-75`).
typedef LocalApiResponse = McpToolResult;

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

/// Service-layer bridge extending `polyglot_core`'s [McpHostDelegate] with
/// Desktop's local `/v1/*` REST and UI-mode hooks (`ADR 0003` / `PLG-75`).
///
/// Passed directly to `PolyglotMcpRouter` with zero intermediate forwarding
/// wrapper.
abstract class PolyglotLocalApiDelegate extends McpHostDelegate {
  String _localEngineNodeId = kDesktopLocalEngineNodeId;
  RemoteMcpToolForwarder? _remoteMcpForwarder;
  RemoteNodesSummaryProvider? _remoteNodesProvider;
  String Function()? _localNodeIdProvider;
  LocalNodeIdentity Function()? _localNodeIdentityProvider;

  /// Configures the embedded local engine node ID used when no paired Hub
  /// identity provider is attached.
  void configureLocalEngineNodeId(String localEngineNodeId) {
    _localEngineNodeId = localEngineNodeId;
  }

  /// Attaches cross-device Relay Hub callbacks for `polyglot_list_nodes` and
  /// remote `nodeId` forwarding.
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

  @override
  LocalNodeIdentity get localNodeIdentity {
    final explicit = _localNodeIdentityProvider?.call();
    if (explicit != null) return explicit;
    return LocalNodeIdentity(
      localEngineNodeId: _localEngineNodeId,
      pairedDeviceId: _localNodeIdProvider?.call() ?? '',
    );
  }

  @override
  Map<String, Object?> describeNodes() =>
      _remoteNodesProvider?.call() ??
      const <String, Object?>{
        'ok': true,
        'connected': false,
        'nodes': <Object?>[],
      };

  @override
  Future<McpToolResult> forwardRemoteTool({
    required String nodeId,
    required String toolName,
    required Map<String, Object?> args,
    required McpCallContext context,
  }) async {
    final forwarder = _remoteMcpForwarder;
    if (forwarder == null) {
      return McpToolResult.codedError(
        HttpStatus.serviceUnavailable,
        'relay_bridge_unavailable',
        'Remote Relay Hub bridge is not configured on this Polyglot instance.',
      );
    }
    final rawChain = args['delegationChain'];
    final chain = rawChain is List
        ? rawChain.whereType<String>().toList(growable: false)
        : context.delegationChain;
    return forwarder(
      nodeId: nodeId,
      toolName: toolName,
      args: args,
      callerSessionId: context.callerSessionId,
      delegationChain: chain,
    );
  }

  @override
  FutureOr<void> updatePlan({
    required String sessionId,
    required List<PlanEntry> entries,
  }) {}

  Future<LocalApiResponse> getSession({required String sessionId});

  /// Queries or toggles the global UI chain-of-thought (`ThoughtEntry`) display
  /// preference backing `polyglot_set_ui_mode` without mutating stored history.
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
