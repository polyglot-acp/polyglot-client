import 'dart:convert';
import 'dart:io';

import 'package:acp/acp.dart';
import 'package:polyglot_core/polyglot_core.dart';

import '../acpd_ffi_service.dart';
import '../local_mcp_extension.dart';
import '../session_tool_node_identity.dart';
import 'local_api_contracts.dart';
import 'local_api_mcp_executor.dart';
import 'local_api_mcp_tool_schemas.dart';

/// Streamable HTTP MCP (`/mcp*`) transport and JSON-RPC 2.0 protocol handler
/// for `PolyglotLocalApiServer`.
///
/// Owns caller scope extraction (`URL > Header` priority across all 4 scoped
/// `/mcp` URL shapes), JSON-RPC 2.0 request framing, `polyglot_list_nodes`,
/// remote `nodeId` forwarding over the Relay Hub, extension-chain fallback,
/// and session-portal node identity enrichment on successful responses.
final class LocalApiMcpProtocol {
  const LocalApiMcpProtocol({
    required this.serverName,
    required this.delegate,
    required this.extensions,
    required this.resolveLocalNodeIdentity,
    required this.getRemoteMcpForwarder,
    required this.getRemoteNodesProvider,
    this.getExternalMcpBridge = _noExternalMcpBridge,
    this.loadMcpProtocolSpec = AcpdFfiService.tryLoadSharedMcpProtocolSpec,
  });

  static ExternalMcpBridgeBinding? _noExternalMcpBridge() => null;

  final String serverName;
  final PolyglotLocalApiDelegate delegate;
  final List<LocalMcpExtensionProvider> extensions;
  final LocalNodeIdentity Function() resolveLocalNodeIdentity;
  final RemoteMcpToolForwarder? Function() getRemoteMcpForwarder;
  final RemoteNodesSummaryProvider? Function() getRemoteNodesProvider;
  final ExternalMcpBridgeBinding? Function() getExternalMcpBridge;
  final AcpdMcpProtocolSpec? Function() loadMcpProtocolSpec;

  /// Extracts verified caller `(sessionId, branchId)` from an authenticated
  /// `/mcp*` request, prioritizing URL path segments over `X-Polyglot-*`
  /// headers across all 4 canonical path shapes:
  /// - `/mcp/{sessionId}`
  /// - `/mcp/{sessionId}/branches/{branchId}`
  /// - `/mcp/sessions/{sessionId}`
  /// - `/mcp/sessions/{sessionId}/branches/{branchId}`
  static ({String? sessionId, String? branchId}) extractCallerScope(
    HttpRequest request,
    List<String> segments,
  ) {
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
    return (
      sessionId: _firstNonEmpty(rawPathSessionId, headerSessionId),
      branchId: _firstNonEmpty(rawPathBranchId, headerBranchId),
    );
  }

  /// Handles an authenticated Streamable HTTP MCP request.
  ///
  /// Intentionally propagates [FormatException] on malformed JSON payloads so
  /// the server's top-level HTTP handler maps it to HTTP 500.
  Future<void> handleHttpRequest(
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

    final rawParams = msg['params'];
    final params = rawParams is Map<Object?, Object?>
        ? rawParams.cast<String, Object?>()
        : const <String, Object?>{};

    final response = await _dispatchRpc(
      id: id,
      method: method,
      params: params,
      callerSessionId: callerSessionId,
      callerBranchId: callerBranchId,
    );
    await _writeJson(request.response, response);
  }

  Future<Map<String, Object?>> _dispatchRpc({
    required Object id,
    required String? method,
    required Map<String, Object?> params,
    String? callerSessionId,
    String? callerBranchId,
  }) async {
    switch (method) {
      case 'initialize':
        final spec = loadMcpProtocolSpec();
        final requestedVersion = params['protocolVersion'];
        final defaultVersion =
            (spec != null && spec.defaultProtocolVersion.trim().isNotEmpty)
            ? spec.defaultProtocolVersion
            : kFallbackLocalApiMcpProtocolVersion;
        final baseInstructions = spec?.instructions.trim() ?? '';
        final hasExternalMcp = getExternalMcpBridge() != null;
        final combinedInstructions = _composeInstructions(
          baseInstructions,
          includeExternalMcp: hasExternalMcp,
        );
        return <String, Object?>{
          'jsonrpc': '2.0',
          'id': id,
          'result': <String, Object?>{
            'protocolVersion': requestedVersion is String
                ? requestedVersion
                : defaultVersion,
            'capabilities': const <String, Object?>{
              'tools': <String, Object?>{'listChanged': false},
            },
            'serverInfo': <String, Object?>{
              'name': serverName,
              'version': delegate.appVersion,
            },
            if (combinedInstructions != null && combinedInstructions.isNotEmpty)
              'instructions': combinedInstructions,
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
            'tools': buildLocalApiMcpToolDefinitions(
              loadMcpProtocolSpec(),
              extensions: extensions,
              includeExternalMcpTools: getExternalMcpBridge() != null,
            ),
          },
        };

      case 'tools/call':
        final toolName = params['name'] as String?;
        final rawArgs = params['arguments'];
        final args = rawArgs is Map<Object?, Object?>
            ? rawArgs.cast<String, Object?>()
            : const <String, Object?>{};
        return _handleToolCall(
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

  Future<Map<String, Object?>> _handleToolCall({
    required Object id,
    required String? toolName,
    required Map<String, Object?> args,
    String? callerSessionId,
    String? callerBranchId,
  }) async {
    if (toolName == null || toolName.trim().isEmpty) {
      return _unknownToolError(id, toolName);
    }

    final resp = toolName == 'polyglot_list_nodes'
        ? LocalApiResponse.ok(
            getRemoteNodesProvider()?.call() ??
                const <String, Object?>{
                  'ok': true,
                  'connected': false,
                  'nodes': <Object?>[],
                },
          )
        : await _executeAndEnrichTool(
            toolName: toolName,
            args: args,
            callerSessionId: callerSessionId,
            callerBranchId: callerBranchId,
          );

    if (resp == null) {
      return _unknownToolError(id, toolName);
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

  Future<LocalApiResponse?> _executeAndEnrichTool({
    required String toolName,
    required Map<String, Object?> args,
    String? callerSessionId,
    String? callerBranchId,
  }) async {
    final localIdentity = resolveLocalNodeIdentity();
    final isExternalMcpTool =
        toolName == kToolExternalMcpSearch ||
        toolName == kToolExternalMcpCall ||
        toolName == kToolExternalMcpConfigure;
    final rawTargetNodeId = args['nodeId'] is String
        ? (args['nodeId']! as String).trim()
        : '';
    // External MCP tools are strictly local-keyring tools; never forward
    // remotely over `node.mcp.call` (passing `nodeId` is rejected by schema
    // validation).
    final isRemote =
        !isExternalMcpTool && localIdentity.isRemote(rawTargetNodeId);
    final localNodeId = localIdentity.pairedDeviceId.isNotEmpty
        ? localIdentity.pairedDeviceId
        : localIdentity.localEngineNodeId;

    var resp = isRemote
        ? await _forwardRemoteTool(
            nodeId: rawTargetNodeId,
            toolName: toolName,
            args: args,
            callerSessionId: callerSessionId,
          )
        : await _executeLocalOrExtensionTool(
            toolName: toolName,
            args: args,
            callerNodeId: localNodeId,
            callerSessionId: callerSessionId,
            callerBranchId: callerBranchId,
          );

    if (resp != null && resp.isSuccess) {
      final enriched = enrichSessionToolNodeIdentityBody(
        toolName: toolName,
        body: resp.body,
        nodeId: isRemote ? rawTargetNodeId : localIdentity.pairedDeviceId,
        nodesSummary: getRemoteNodesProvider()?.call(),
        isLocal: !isRemote,
      );
      if (enriched != null) {
        resp = LocalApiResponse(statusCode: resp.statusCode, body: enriched);
      }
    }
    return resp;
  }

  Future<LocalApiResponse> _forwardRemoteTool({
    required String nodeId,
    required String toolName,
    required Map<String, Object?> args,
    String? callerSessionId,
  }) async {
    final forwarder = getRemoteMcpForwarder();
    if (forwarder == null) {
      return LocalApiResponse.error(
        HttpStatus.serviceUnavailable,
        'Remote Relay Hub bridge is not configured on this Polyglot instance.',
      );
    }
    final forwardedArgs = Map<String, Object?>.of(args)..remove('nodeId');
    final rawChain = args['delegationChain'];
    final chain = rawChain is List
        ? rawChain.whereType<String>().toList(growable: false)
        : const <String>[];
    return forwarder(
      nodeId: nodeId,
      toolName: toolName,
      args: forwardedArgs,
      callerSessionId: callerSessionId,
      delegationChain: chain,
    );
  }

  Future<LocalApiResponse?> _executeLocalOrExtensionTool({
    required String toolName,
    required Map<String, Object?> args,
    String? callerNodeId,
    String? callerSessionId,
    String? callerBranchId,
  }) async {
    var resp = await LocalApiMcpExecutor.execute(
      delegate: delegate,
      toolName: toolName,
      args: args,
      callerNodeId: callerNodeId,
      callerSessionId: callerSessionId,
      callerBranchId: callerBranchId,
      externalMcpBridge: getExternalMcpBridge(),
    );
    for (final ext in extensions) {
      if (resp != null) break;
      resp = await ext.handleToolCall(
        toolName: toolName,
        args: args,
        callerSessionId: callerSessionId,
        callerBranchId: callerBranchId,
      );
    }
    return resp;
  }

  static String? _composeInstructions(
    String baseInstructions, {
    required bool includeExternalMcp,
  }) {
    if (!includeExternalMcp) {
      return baseInstructions.isEmpty ? null : baseInstructions;
    }
    if (baseInstructions.contains(kToolExternalMcpSearch)) {
      return baseInstructions;
    }
    if (baseInstructions.isEmpty) {
      return kExternalMcpAdditionalInstructions;
    }
    return '$baseInstructions\n\n$kExternalMcpAdditionalInstructions';
  }

  static Map<String, Object?> _unknownToolError(Object id, String? toolName) =>
      <String, Object?>{
        'jsonrpc': '2.0',
        'id': id,
        'error': <String, Object?>{
          'code': -32602,
          'message': 'Unknown tool: $toolName',
        },
      };

  static String? _firstNonEmpty(String? primary, String? fallback) {
    if (primary != null && primary.isNotEmpty) return primary;
    if (fallback != null && fallback.isNotEmpty) return fallback;
    return null;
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
}
