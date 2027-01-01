import 'dart:convert';
import 'dart:io';

import '../keyring/keyring_external_mcp_handler.dart';
import 'mcp_node_identity_enrichment.dart';
import 'mcp_protocol_guards.dart';
import 'mcp_protocol_spec.dart';
import 'mcp_reasoning_effort.dart';
import 'mcp_types.dart';

/// Unified transport-agnostic JSON-RPC 2.0 MCP router and protocol gatekeeper
/// shared by Desktop and Mobile (`ADR 0005` / `PLG-73`).
///
/// Supports two first-class dispatch surfaces:
/// 1. Streamable HTTP JSON-RPC 2.0 (`handleAppJsonString`, `handlePlanJsonString`,
///    `handleEndpointJsonString`) used by `PolyglotMcpHttpServer`.
/// 2. Zero-HTTP direct invocation (`invokeToolDirect`, `invokePlanDirect`) used
///    by inbound Relay Hub `node.mcp.call` handlers (`RelayHostHandler` on
///    Desktop and `PdaRelayHostBridge` on Mobile).
///
/// Invariant: Both surfaces enforce identical protocol guardrails (read-only
/// branch write denial with `polyglot_branch_return` exception, side-branch
/// fan-out depth cap, permission no-escalation, delegation cycle/self-dispatch
/// checks, external MCP local-only enforcement, and session-portal node
/// identity enrichment).
final class PolyglotMcpRouter {
  PolyglotMcpRouter({
    required this.delegate,
    PolyglotMcpProtocolSpec? protocolSpec,
    this.protocolSpecProvider,
    List<McpHostExtension> extensions = const <McpHostExtension>[],
    this.getExternalMcpBridge,
    this.buildExtraInstructions,
    this.maxFanoutDepth = kDefaultMaxFanoutDepth,
    this.maxDelegationDepth = kDefaultMaxDelegationDepth,
  }) : _staticSpec = protocolSpec {
    for (final ext in extensions) {
      registerExtension(ext);
    }
  }

  /// Platform host delegate owning sessions, projects, branches, plans, and
  /// Relay Hub forwarding.
  final McpHostDelegate delegate;

  final PolyglotMcpProtocolSpec? _staticSpec;

  /// Optional lazy provider returning a host-injected [PolyglotMcpProtocolSpec]
  /// (for example, decoded from Rust `acpd_mcp_protocol_spec_json`).
  final PolyglotMcpProtocolSpec? Function()? protocolSpecProvider;

  /// Optional provider returning the local `polyglot-keyring` external MCP
  /// bridge binding (`PLG-9`).
  final McpExternalKeyringBinding? Function()? getExternalMcpBridge;

  /// Optional host callback returning extra `initialize.instructions` guidance
  /// appended for `polyglot_app`.
  final String? Function()? buildExtraInstructions;

  /// Maximum allowed side-branch fan-out depth (`0` disables fan-out; `1`
  /// allows mainline fan-out while blocking nested branch fan-out).
  final int maxFanoutDepth;

  /// Maximum allowed cross-session delegation hop count.
  final int maxDelegationDepth;

  final List<McpHostExtension> _extensions = <McpHostExtension>[];

  /// Read-only view of mounted `/mcp` host extensions.
  List<McpHostExtension> get extensions =>
      List<McpHostExtension>.unmodifiable(_extensions);

  /// Resolves the active [PolyglotMcpProtocolSpec] (provider -> static -> built-in defaults).
  PolyglotMcpProtocolSpec get protocolSpec =>
      protocolSpecProvider?.call() ??
      _staticSpec ??
      PolyglotMcpProtocolSpec.defaults();

  /// Registers a pluggable [McpHostExtension] after verifying zero tool name
  /// collisions with core tools, legacy aliases, external MCP keyring tools,
  /// or previously registered extensions.
  void registerExtension(McpHostExtension extension) {
    final candidate = <McpHostExtension>[..._extensions, extension];
    protocolSpec.validateExtensionToolNames(
      candidate,
      includeExternalMcpTools: getExternalMcpBridge?.call() != null,
    );
    _extensions.add(extension);
  }

  /// Parses and dispatches a raw JSON-RPC 2.0 string for `polyglot_app` (`/mcp*`).
  Future<McpJsonRpcOutcome> handleAppJsonString(
    String rawBody, {
    required McpCallContext context,
  }) async {
    if (rawBody.trim().isEmpty) return const McpNotificationAccepted();
    final Object? decoded;
    try {
      decoded = jsonDecode(rawBody);
    } on FormatException {
      return McpJsonRpcResponse(_jsonRpcError(null, kJsonRpcParseError, 'Parse error'));
    }
    return handleAppJsonRpc(decoded, context: context);
  }

  /// Dispatches an already-decoded JSON-RPC 2.0 payload for `polyglot_app`.
  Future<McpJsonRpcOutcome> handleAppJsonRpc(
    Object? decoded, {
    required McpCallContext context,
  }) async {
    final parsed = _parseJsonRpcEnvelope(decoded);
    if (parsed.earlyOutcome != null) return parsed.earlyOutcome!;

    final id = parsed.id!;
    final method = parsed.method!;
    final params = parsed.params!;

    switch (method) {
      case 'initialize':
        final spec = protocolSpec;
        final requestedVersion = _nonEmptyTrimmed(params['protocolVersion']);
        final instructions = _composeAppInstructions(spec);
        return McpJsonRpcResponse(<String, Object?>{
          'jsonrpc': '2.0',
          'id': id,
          'result': <String, Object?>{
            'protocolVersion': requestedVersion ?? spec.defaultProtocolVersion,
            'capabilities': const <String, Object?>{
              'tools': <String, Object?>{'listChanged': false},
            },
            'serverInfo': <String, Object?>{
              'name': spec.serverName,
              'version': delegate.appVersion,
            },
            if (instructions != null && instructions.isNotEmpty)
              'instructions': instructions,
          },
        });

      case 'ping':
        return McpJsonRpcResponse(<String, Object?>{
          'jsonrpc': '2.0',
          'id': id,
          'result': const <String, Object?>{},
        });

      case 'tools/list':
        return McpJsonRpcResponse(<String, Object?>{
          'jsonrpc': '2.0',
          'id': id,
          'result': <String, Object?>{
            'tools': protocolSpec.buildAppToolsList(
              extensions: _extensions,
              includeExternalMcpTools: getExternalMcpBridge?.call() != null,
            ),
          },
        });

      case 'tools/call':
        final callReq = _parseToolsCallParams(id, params);
        if (callReq.errorResponse != null) {
          return McpJsonRpcResponse(callReq.errorResponse!);
        }
        final result = await invokeToolDirect(
          toolName: callReq.toolName!,
          args: callReq.args!,
          context: context,
        );
        if (result == null) {
          return McpJsonRpcResponse(
            _jsonRpcError(
              id,
              kJsonRpcInvalidParams,
              'Unknown tool: ${callReq.toolName}',
            ),
          );
        }
        return McpJsonRpcResponse(<String, Object?>{
          'jsonrpc': '2.0',
          'id': id,
          'result': result.toRpcToolCallResult(),
        });

      default:
        return McpJsonRpcResponse(
          _jsonRpcError(id, kJsonRpcMethodNotFound, 'Method not found: $method'),
        );
    }
  }

  /// Parses and dispatches a raw JSON-RPC 2.0 string for `polyglot_plan` (`/plan*`).
  Future<McpJsonRpcOutcome> handlePlanJsonString(
    String rawBody, {
    String? sessionId,
  }) async {
    if (rawBody.trim().isEmpty) return const McpNotificationAccepted();
    final Object? decoded;
    try {
      decoded = jsonDecode(rawBody);
    } on FormatException {
      return McpJsonRpcResponse(_jsonRpcError(null, kJsonRpcParseError, 'Parse error'));
    }
    return handlePlanJsonRpc(decoded, sessionId: sessionId);
  }

  /// Dispatches an already-decoded JSON-RPC 2.0 payload for `polyglot_plan`.
  Future<McpJsonRpcOutcome> handlePlanJsonRpc(
    Object? decoded, {
    String? sessionId,
  }) async {
    final parsed = _parseJsonRpcEnvelope(decoded);
    if (parsed.earlyOutcome != null) return parsed.earlyOutcome!;

    final id = parsed.id!;
    final method = parsed.method!;
    final params = parsed.params!;
    final spec = protocolSpec;

    switch (method) {
      case 'initialize':
        final requestedVersion = _nonEmptyTrimmed(params['protocolVersion']);
        return McpJsonRpcResponse(<String, Object?>{
          'jsonrpc': '2.0',
          'id': id,
          'result': <String, Object?>{
            'protocolVersion': requestedVersion ?? spec.defaultProtocolVersion,
            'capabilities': const <String, Object?>{
              'tools': <String, Object?>{'listChanged': false},
            },
            'serverInfo': <String, Object?>{
              'name': spec.planServerName,
              'version': delegate.appVersion,
            },
          },
        });

      case 'ping':
        return McpJsonRpcResponse(<String, Object?>{
          'jsonrpc': '2.0',
          'id': id,
          'result': const <String, Object?>{},
        });

      case 'tools/list':
        return McpJsonRpcResponse(<String, Object?>{
          'jsonrpc': '2.0',
          'id': id,
          'result': <String, Object?>{
            'tools': <Map<String, Object?>>[spec.planTool],
          },
        });

      case 'tools/call':
        final callReq = _parseToolsCallParams(id, params);
        if (callReq.errorResponse != null) {
          return McpJsonRpcResponse(callReq.errorResponse!);
        }
        if (callReq.toolName != kPolyglotPlanToolName) {
          return McpJsonRpcResponse(<String, Object?>{
            'jsonrpc': '2.0',
            'id': id,
            'result': <String, Object?>{
              'isError': true,
              'content': <Map<String, Object?>>[
                <String, Object?>{
                  'type': 'text',
                  'text': 'Unknown tool: ${callReq.toolName}',
                },
              ],
            },
          });
        }
        final result = await invokePlanDirect(
          sessionId: sessionId,
          args: callReq.args!,
        );
        return McpJsonRpcResponse(<String, Object?>{
          'jsonrpc': '2.0',
          'id': id,
          'result': result.toRpcToolCallResult(),
        });

      default:
        return McpJsonRpcResponse(
          _jsonRpcError(id, kJsonRpcMethodNotFound, 'Method not found: $method'),
        );
    }
  }

  /// Parses and dispatches a raw JSON-RPC 2.0 string for a standalone
  /// [McpEndpointExtension] (such as `/pu`, `/browser`, or `/cu`).
  Future<McpJsonRpcOutcome> handleEndpointJsonString(
    McpEndpointExtension endpoint,
    String rawBody, {
    required McpCallContext context,
  }) async {
    if (rawBody.trim().isEmpty) return const McpNotificationAccepted();
    final Object? decoded;
    try {
      decoded = jsonDecode(rawBody);
    } on FormatException {
      return McpJsonRpcResponse(_jsonRpcError(null, kJsonRpcParseError, 'Parse error'));
    }
    return handleEndpointJsonRpc(endpoint, decoded, context: context);
  }

  /// Dispatches an already-decoded JSON-RPC 2.0 payload for a standalone
  /// [McpEndpointExtension].
  Future<McpJsonRpcOutcome> handleEndpointJsonRpc(
    McpEndpointExtension endpoint,
    Object? decoded, {
    required McpCallContext context,
  }) async {
    final parsed = _parseJsonRpcEnvelope(decoded);
    if (parsed.earlyOutcome != null) return parsed.earlyOutcome!;

    final id = parsed.id!;
    final method = parsed.method!;
    final params = parsed.params!;
    final spec = protocolSpec;

    switch (method) {
      case 'initialize':
        final requestedVersion = _nonEmptyTrimmed(params['protocolVersion']);
        final instructions = endpoint.instructions?.trim();
        return McpJsonRpcResponse(<String, Object?>{
          'jsonrpc': '2.0',
          'id': id,
          'result': <String, Object?>{
            'protocolVersion': requestedVersion ?? spec.defaultProtocolVersion,
            'capabilities': const <String, Object?>{
              'tools': <String, Object?>{'listChanged': false},
            },
            'serverInfo': <String, Object?>{
              'name': endpoint.serverName,
              'version': delegate.appVersion,
            },
            if (instructions != null && instructions.isNotEmpty)
              'instructions': instructions,
          },
        });

      case 'ping':
        return McpJsonRpcResponse(<String, Object?>{
          'jsonrpc': '2.0',
          'id': id,
          'result': const <String, Object?>{},
        });

      case 'tools/list':
        return McpJsonRpcResponse(<String, Object?>{
          'jsonrpc': '2.0',
          'id': id,
          'result': <String, Object?>{'tools': endpoint.toolDefinitions},
        });

      case 'tools/call':
        final callReq = _parseToolsCallParams(id, params);
        if (callReq.errorResponse != null) {
          return McpJsonRpcResponse(callReq.errorResponse!);
        }
        final effectiveContext = _enrichCallerContext(context);
        final toolDef = _findToolDefinition(
          endpoint.toolDefinitions,
          callReq.toolName!,
        );
        final guardErr = enforceExtensionProtocolGuards(
          toolName: callReq.toolName!,
          toolDefinition: toolDef,
          context: effectiveContext,
        );
        if (guardErr != null) {
          return McpJsonRpcResponse(<String, Object?>{
            'jsonrpc': '2.0',
            'id': id,
            'result': guardErr.toRpcToolCallResult(),
          });
        }
        final result = await endpoint.handleToolCall(
          toolName: callReq.toolName!,
          args: callReq.args!,
          context: effectiveContext,
        );
        if (result == null) {
          return McpJsonRpcResponse(
            _jsonRpcError(
              id,
              kJsonRpcInvalidParams,
              'Unknown tool: ${callReq.toolName}',
            ),
          );
        }
        return McpJsonRpcResponse(<String, Object?>{
          'jsonrpc': '2.0',
          'id': id,
          'result': result.toRpcToolCallResult(),
        });

      default:
        return McpJsonRpcResponse(
          _jsonRpcError(id, kJsonRpcMethodNotFound, 'Method not found: $method'),
        );
    }
  }

  /// Directly executes `polyglot_plan:update_plan` without HTTP transport.
  Future<McpToolResult> invokePlanDirect({
    String? sessionId,
    required Map<String, Object?> args,
  }) async {
    final entries = parseStrictPlanSteps(args);
    if (entries == null) {
      return McpToolResult.codedError(
        HttpStatus.badRequest,
        'invalid_request',
        'Invalid arguments: expected {"steps": [{"title": "<non-empty>", '
            '"status": "pending"|"in_progress"|"completed"|"skipped"|"failed"}]}.',
      );
    }
    final cleanSid = _nonEmptyTrimmed(sessionId);
    if (cleanSid != null) {
      await delegate.updatePlan(sessionId: cleanSid, entries: entries);
    }
    final completed = entries.where((e) => e.status == 'completed').length;
    return McpToolResult.ok(<String, Object?>{
      'ok': true,
      'sessionId': ?cleanSid,
      'total': entries.length,
      'completed': completed,
      'message': 'Plan updated ($completed/${entries.length} completed).',
    });
  }

  /// Directly invokes any `polyglot_app` core tool, mounted external MCP
  /// keyring tool, or registered [McpHostExtension] tool with zero HTTP
  /// overhead (`PLG-73`).
  ///
  /// Shared between HTTP `/mcp*` requests and inbound Relay Hub `node.mcp.call`
  /// bridges (`RelayHostHandler` / `PdaRelayHostBridge`). Returns `null` when
  /// [toolName] is unknown.
  Future<McpToolResult?> invokeToolDirect({
    required String toolName,
    required Map<String, Object?> args,
    McpCallContext context = const McpCallContext(),
  }) async {
    final cleanToolName = toolName.trim();
    if (cleanToolName.isEmpty) return null;

    final effectiveContext = _enrichCallerContext(context);
    final localIdentity = delegate.localNodeIdentity;

    if (cleanToolName == 'polyglot_list_nodes') {
      return McpToolResult.ok(delegate.describeNodes());
    }

    if (isExternalMcpKeyringTool(cleanToolName)) {
      return _dispatchExternalMcpTool(
        toolName: cleanToolName,
        args: args,
        context: effectiveContext,
      );
    }

    final canonicalCore = resolveCanonicalCoreToolName(cleanToolName);
    if (canonicalCore != null) {
      return _dispatchCoreTool(
        canonicalTool: canonicalCore,
        rawArgs: args,
        context: effectiveContext,
      );
    }

    for (final ext in _extensions) {
      if (!ext.handlesTool(cleanToolName)) continue;
      final toolDef = _findToolDefinition(ext.toolDefinitions, cleanToolName);
      final guardErr = enforceExtensionProtocolGuards(
        toolName: cleanToolName,
        toolDefinition: toolDef,
        context: effectiveContext,
      );
      if (guardErr != null) return guardErr;

      final routeResolution = resolveMcpTargetRoute(
        toolName: cleanToolName,
        args: args,
        context: effectiveContext,
        localIdentity: localIdentity,
        hasLocalSession: delegate.hasLocalSession,
        inferRemoteNodeForSession: delegate.inferRemoteNodeForSession,
        allowRemoteForwarding: ext.injectNodeIdProperty,
        toolDefinition: toolDef,
      );
      if (routeResolution.error != null) return routeResolution.error;

      final route = routeResolution.route!;
      if (route is McpRemoteNodeRoute) {
        final forwardedArgs = Map<String, Object?>.of(args)..remove('nodeId');
        return delegate.forwardRemoteTool(
          nodeId: route.nodeId,
          toolName: cleanToolName,
          args: forwardedArgs,
          context: effectiveContext,
        );
      }
      return ext.handleToolCall(
        toolName: cleanToolName,
        args: args,
        context: effectiveContext,
      );
    }

    return null;
  }

  Future<McpToolResult> _dispatchCoreTool({
    required String canonicalTool,
    required Map<String, Object?> rawArgs,
    required McpCallContext context,
  }) async {
    final normalizedResult = normalizeCoreArguments(canonicalTool, rawArgs);
    if (normalizedResult.error != null) return normalizedResult.error!;
    final args = normalizedResult.normalized;

    final toolDef = protocolSpec.lookupCoreTool(canonicalTool);

    final guardErr = enforceCoreProtocolGuards(
      canonicalTool: canonicalTool,
      toolDefinition: toolDef,
      args: args,
      context: context,
      maxFanoutDepth: maxFanoutDepth,
      maxDelegationDepth: maxDelegationDepth,
    );
    if (guardErr != null) return guardErr;

    final bypassResolution = resolveEffectiveBypassForCoreTool(
      canonicalTool: canonicalTool,
      args: args,
      context: context,
    );
    if (bypassResolution.error != null) return bypassResolution.error!;
    final effectiveBypass = bypassResolution.effective;

    final localIdentity = delegate.localNodeIdentity;
    final routeResolution = resolveMcpTargetRoute(
      toolName: canonicalTool,
      args: args,
      context: context,
      localIdentity: localIdentity,
      hasLocalSession: delegate.hasLocalSession,
      inferRemoteNodeForSession: delegate.inferRemoteNodeForSession,
      toolDefinition: toolDef,
    );
    if (routeResolution.error != null) return routeResolution.error!;
    final route = routeResolution.route!;

    McpToolResult result;
    var isRemote = false;
    String? targetRemoteNodeId;

    switch (route) {
      case final McpRemoteNodeRoute remote:
        isRemote = true;
        targetRemoteNodeId = remote.nodeId;
        final forwardedArgs = Map<String, Object?>.of(args)..remove('nodeId');
        // Materialize inherited `bypassPermissions` across node boundaries so
        // remote peers preserve caller policy (matches `acpd-core::mcp`).
        if (effectiveBypass != null &&
            forwardedArgs['bypassPermissions'] is! bool) {
          forwardedArgs['bypassPermissions'] = effectiveBypass;
        }
        result = await delegate.forwardRemoteTool(
          nodeId: remote.nodeId,
          toolName: canonicalTool,
          args: forwardedArgs,
          context: context,
        );
      case McpAllNodesRoute():
        result = await _executeLocalCoreTool(
          canonicalTool: canonicalTool,
          args: args,
          context: context,
          effectiveBypassPermissions: effectiveBypass,
          allNodes: true,
        );
      case McpLocalRoute():
        result = await _executeLocalCoreTool(
          canonicalTool: canonicalTool,
          args: args,
          context: context,
          effectiveBypassPermissions: effectiveBypass,
          allNodes: false,
        );
    }

    if (result.isSuccess) {
      final enriched = enrichMcpSessionToolNodeIdentityBody(
        toolName: canonicalTool,
        body: result.body,
        nodeId: isRemote ? targetRemoteNodeId : localIdentity.effectiveNodeId,
        nodesSummary: delegate.describeNodes(),
        isLocal: !isRemote,
      );
      if (enriched != null) {
        result = McpToolResult(
          statusCode: result.statusCode,
          body: enriched,
          extraContentBlocks: result.extraContentBlocks,
        );
      }
    }

    return result;
  }

  Future<McpToolResult> _executeLocalCoreTool({
    required String canonicalTool,
    required Map<String, Object?> args,
    required McpCallContext context,
    required bool? effectiveBypassPermissions,
    required bool allNodes,
  }) {
    final localIdentity = delegate.localNodeIdentity;
    final isRemoteCaller = context.isRemoteCallerFor(localIdentity);
    final effectiveCallerNodeId = isRemoteCaller
        ? _nonEmptyTrimmed(context.callerNodeId)
        : localIdentity.effectiveNodeId;

    return switch (canonicalTool) {
      'polyglot_list_projects' => delegate.listProjects(
        refreshWorktrees: args['refresh'] == true,
      ),
      'polyglot_add_project' => _execAddProject(args),
      'polyglot_update_project' => _execUpdateProject(args),
      'polyglot_remove_project' => _execRemoveProject(args),
      'polyglot_list_worktrees' => _execListWorktrees(args),
      'polyglot_create_worktree' => _execCreateWorktree(args),
      'polyglot_list_sessions' => delegate.listSessions(
        projectId: _optionalString(args, 'projectId'),
        workspacePath: _optionalString(args, 'workspacePath'),
        pinned: _optionalBool(args, 'pinned'),
        limit: _optionalInt(args, 'limit'),
        allNodes: allNodes,
      ),
      'polyglot_create_session' => delegate.createSession(
        projectId: _optionalString(args, 'projectId'),
        workspacePath: _optionalString(args, 'workspacePath'),
        agentId: _optionalString(args, 'agentId'),
        title: _optionalString(args, 'title'),
        modelId: _optionalString(args, 'modelId'),
        thoughtLevel: _optionalString(args, 'thoughtLevel'),
        modeId: _optionalString(args, 'modeId'),
        initialPrompt: _optionalString(args, 'initialPrompt'),
        reasoningEffort: _optionalString(args, 'reasoningEffort'),
        bypassPermissions: effectiveBypassPermissions ?? false,
        callerNodeId: effectiveCallerNodeId,
        callerSessionId: _nonEmptyTrimmed(context.callerSessionId),
        notifyParentOnComplete: _optionalBool(args, 'notifyParentOnComplete'),
        select: _optionalBool(args, 'select') ?? true,
        createFolderIfMissing: args['createFolderIfMissing'] == true,
      ),
      'polyglot_update_session' => _execUpdateSession(args),
      'polyglot_delete_session' => _execDeleteSession(args),
      'polyglot_read_session' => _execReadSession(
        args,
        callerNodeId: effectiveCallerNodeId,
        callerSessionId: _nonEmptyTrimmed(context.callerSessionId),
        isRemoteCaller: isRemoteCaller,
      ),
      'polyglot_search_sessions' => _execSearchSessions(
        args,
        allNodes: allNodes,
        callerSessionId: _nonEmptyTrimmed(context.callerSessionId),
      ),
      'polyglot_read_session_diffs' => _execReadSessionDiffs(args),
      'polyglot_send_to_session' => _execSendToSession(
        args,
        effectiveBypassPermissions: effectiveBypassPermissions,
        callerNodeId: effectiveCallerNodeId,
        callerSessionId: _nonEmptyTrimmed(context.callerSessionId),
        isRemoteCaller: isRemoteCaller,
      ),
      'polyglot_branch_fanout' => _execBranchFanout(args, context),
      'polyglot_branch_return' => _execBranchReturn(args, context),
      'polyglot_branch_peek' => _execBranchPeek(args, context),
      'polyglot_set_reasoning_effort' => _execSetReasoningEffort(args, context),
      _ => Future<McpToolResult>.value(
        McpToolResult.codedError(
          HttpStatus.notFound,
          'unknown_tool',
          'Unknown core tool: $canonicalTool',
        ),
      ),
    };
  }

  Future<McpToolResult?> _dispatchExternalMcpTool({
    required String toolName,
    required Map<String, Object?> args,
    required McpCallContext context,
  }) async {
    final localIdentity = delegate.localNodeIdentity;
    if (context.isRemoteCallerFor(localIdentity)) {
      return McpToolResult.codedError(
        HttpStatus.forbidden,
        'remote_external_mcp_forbidden',
        'External MCP keyring tools are local-only and cannot be invoked by '
            'remote callers.',
      );
    }

    final bridge = getExternalMcpBridge?.call();
    if (bridge == null) return null;

    final dispatcher = bridge.getDispatcher();
    if (dispatcher == null) {
      final detail =
          bridge.getUnavailableMessage?.call()?.trim() ??
          'Local polyglot-keyring gateway is unavailable.';
      return McpToolResult.codedError(
        HttpStatus.serviceUnavailable,
        'vault_unavailable',
        detail,
      );
    }

    final effectiveNodeId =
        _nonEmptyTrimmed(context.localNodeId) ??
        (localIdentity.effectiveNodeId.isNotEmpty
            ? localIdentity.effectiveNodeId
            : 'local');
    final sessionId = _nonEmptyTrimmed(context.callerSessionId);
    final bypass = context.callerBypassPermissions == true;
    final readOnly = context.callerReadOnly;

    final ExternalMcpDispatchResult result;
    if (toolName == kToolExternalMcpSearch) {
      result = await dispatcher.handleSearch(
        callerNodeId: effectiveNodeId,
        callerSessionId: sessionId,
        callerProviderId: context.callerProviderId,
        callerBypassPermissions: bypass,
        callerReadOnly: readOnly,
        args: args,
      );
    } else if (toolName == kToolExternalMcpCall) {
      result = await dispatcher.handleCall(
        callerNodeId: effectiveNodeId,
        callerSessionId: sessionId,
        callerProviderId: context.callerProviderId,
        callerBypassPermissions: bypass,
        callerReadOnly: readOnly,
        args: args,
        requestApproval: bridge.onApprovalRequired != null
            ? (challenge) => bridge.onApprovalRequired!(
                challenge: challenge,
                callerSessionId: sessionId,
              )
            : null,
      );
    } else {
      result = await dispatcher.handleConfigure(
        callerNodeId: effectiveNodeId,
        callerSessionId: sessionId,
        callerProviderId: context.callerProviderId,
        callerBypassPermissions: bypass,
        callerReadOnly: readOnly,
        args: args,
        requestConfigureApproval: bridge.onConfigureApprovalRequired != null
            ? (challenge) => bridge.onConfigureApprovalRequired!(
                challenge: challenge,
                callerSessionId: sessionId,
              )
            : null,
      );
    }
    return McpToolResult(statusCode: result.statusCode, body: result.body);
  }

  Future<McpToolResult> _execAddProject(Map<String, Object?> args) async {
    final path = _nonEmptyTrimmed(args['path']);
    if (path == null) {
      return McpToolResult.codedError(
        HttpStatus.badRequest,
        'invalid_request',
        'Missing required string argument "path".',
      );
    }
    return delegate.addProject(
      path: path,
      name: _optionalString(args, 'name'),
      createIfMissing: args['createIfMissing'] == true,
      selectActive: args['selectActive'] == true,
      pinned: args['pinned'] == true,
    );
  }

  Future<McpToolResult> _execUpdateProject(Map<String, Object?> args) async {
    final idOrPath = _nonEmptyTrimmed(args['id']);
    if (idOrPath == null) {
      return McpToolResult.codedError(
        HttpStatus.badRequest,
        'invalid_request',
        'Missing required string argument "id" (or "path").',
      );
    }
    final hasName = args.containsKey('name');
    final rawName = args['name'];
    final isBlankName =
        rawName == null || (rawName is String && rawName.trim().isEmpty);
    return delegate.updateProject(
      idOrPath: idOrPath,
      name: rawName is String ? rawName : null,
      clearName: hasName && isBlankName,
      pinned: _optionalBool(args, 'pinned'),
    );
  }

  Future<McpToolResult> _execRemoveProject(Map<String, Object?> args) async {
    final idOrPath = _nonEmptyTrimmed(args['id']);
    if (idOrPath == null) {
      return McpToolResult.codedError(
        HttpStatus.badRequest,
        'invalid_request',
        'Missing required string argument "id" (or "path").',
      );
    }
    return delegate.removeProject(idOrPath: idOrPath);
  }

  Future<McpToolResult> _execListWorktrees(Map<String, Object?> args) async {
    final projectIdOrPath = _nonEmptyTrimmed(args['projectId']);
    if (projectIdOrPath == null) {
      return McpToolResult.codedError(
        HttpStatus.badRequest,
        'invalid_request',
        'Missing required string argument "projectId" (or "path").',
      );
    }
    return delegate.listWorktrees(
      projectIdOrPath: projectIdOrPath,
      refresh: _optionalBool(args, 'refresh') ?? true,
    );
  }

  Future<McpToolResult> _execCreateWorktree(Map<String, Object?> args) async {
    final projectIdOrPath = _nonEmptyTrimmed(args['projectId']);
    if (projectIdOrPath == null) {
      return McpToolResult.codedError(
        HttpStatus.badRequest,
        'invalid_request',
        'Missing required string argument "projectId".',
      );
    }
    return delegate.createWorktree(
      projectIdOrPath: projectIdOrPath,
      branch: _optionalString(args, 'branch'),
      worktreePath: _optionalString(args, 'path'),
      baseRef: _optionalString(args, 'baseRef'),
      createBranch: _optionalBool(args, 'createBranch') ?? true,
      selectActive: args['selectActive'] == true,
      kind: _optionalString(args, 'kind'),
      createIfMissing: args['createIfMissing'] == true,
    );
  }

  Future<McpToolResult> _execUpdateSession(Map<String, Object?> args) async {
    final sessionId = _nonEmptyTrimmed(args['id']);
    if (sessionId == null) {
      return McpToolResult.codedError(
        HttpStatus.badRequest,
        'invalid_request',
        'Missing required string argument "id".',
      );
    }
    return delegate.updateSession(
      sessionId: sessionId,
      title: _optionalString(args, 'title'),
      pinned: _optionalBool(args, 'pinned'),
      workspacePath: _optionalString(args, 'workspacePath'),
      select: _optionalBool(args, 'select'),
    );
  }

  Future<McpToolResult> _execDeleteSession(Map<String, Object?> args) async {
    final sessionId = _nonEmptyTrimmed(args['id']);
    if (sessionId == null) {
      return McpToolResult.codedError(
        HttpStatus.badRequest,
        'invalid_request',
        'Missing required string argument "id".',
      );
    }
    return delegate.deleteSession(sessionId: sessionId);
  }

  Future<McpToolResult> _execReadSession(
    Map<String, Object?> args, {
    required String? callerNodeId,
    required String? callerSessionId,
    required bool isRemoteCaller,
  }) async {
    final sessionId = _nonEmptyTrimmed(args['id']);
    if (sessionId == null) {
      return McpToolResult.codedError(
        HttpStatus.badRequest,
        'invalid_request',
        'Missing required string argument "id" (or "sessionId").',
      );
    }
    return delegate.readSession(
      sessionId: sessionId,
      tailTurns: _optionalInt(args, 'tailTurns'),
      fromEntry: _optionalInt(args, 'fromEntry'),
      maxEntries: _optionalInt(args, 'maxEntries'),
      includeThoughts: args['includeThoughts'] == true,
      includeToolOutput: args['includeToolOutput'] == true,
      includePlan: _optionalBool(args, 'includePlan') ?? true,
      includeDiffs: args['includeDiffs'] == true,
      maxCharsPerEntry: _optionalInt(args, 'maxCharsPerEntry'),
      scope: _optionalString(args, 'scope') ?? 'mainline',
      branchId: _optionalString(args, 'branchId'),
      callerNodeId: callerNodeId,
      callerSessionId: callerSessionId,
      isRemoteCaller: isRemoteCaller,
    );
  }

  Future<McpToolResult> _execSearchSessions(
    Map<String, Object?> args, {
    required bool allNodes,
    required String? callerSessionId,
  }) async {
    final query = _nonEmptyTrimmed(args['query']);
    if (query == null) {
      return McpToolResult.codedError(
        HttpStatus.badRequest,
        'invalid_request',
        'Missing required string argument "query".',
      );
    }
    return delegate.searchSessions(
      query: query,
      projectId: _optionalString(args, 'projectId'),
      limit: _optionalInt(args, 'limit'),
      scope: _optionalString(args, 'scope') ?? 'mainline',
      branchId: _optionalString(args, 'branchId'),
      allNodes: allNodes,
      callerSessionId: callerSessionId,
    );
  }

  Future<McpToolResult> _execReadSessionDiffs(Map<String, Object?> args) async {
    final sessionId = _nonEmptyTrimmed(args['id']);
    if (sessionId == null) {
      return McpToolResult.codedError(
        HttpStatus.badRequest,
        'invalid_request',
        'Missing required string argument "id" (or "sessionId").',
      );
    }
    return delegate.readSessionDiffs(
      sessionId: sessionId,
      includeContent: args['includeContent'] == true,
      maxCharsPerDiff: _optionalInt(args, 'maxCharsPerDiff'),
    );
  }

  Future<McpToolResult> _execSendToSession(
    Map<String, Object?> args, {
    required bool? effectiveBypassPermissions,
    required String? callerNodeId,
    required String? callerSessionId,
    required bool isRemoteCaller,
  }) async {
    final prompt = _nonEmptyTrimmed(args['prompt']);
    if (prompt == null) {
      return McpToolResult.codedError(
        HttpStatus.badRequest,
        'invalid_request',
        'Missing required non-empty string argument "prompt".',
      );
    }
    return delegate.sendToSession(
      sessionId: _nonEmptyTrimmed(args['sessionId']),
      projectId: _optionalString(args, 'projectId'),
      workspacePath: _optionalString(args, 'workspacePath'),
      agentId: _optionalString(args, 'agentId'),
      title: _optionalString(args, 'title'),
      prompt: args['prompt']! as String,
      effectiveBypassPermissions: effectiveBypassPermissions,
      callerNodeId: callerNodeId,
      callerSessionId: callerSessionId,
      notifyParentOnComplete: _optionalBool(args, 'notifyParentOnComplete'),
      dispatchId: _optionalString(args, 'dispatchId'),
      waitForTurn: args['waitForTurn'] == true,
      timeoutSec: _optionalInt(args, 'timeoutSec'),
      queueIfBusy: _optionalBool(args, 'queueIfBusy') ?? true,
      select: args['select'] == true,
      isRemoteCaller: isRemoteCaller,
    );
  }

  Future<McpToolResult> _execBranchFanout(
    Map<String, Object?> args,
    McpCallContext context,
  ) async {
    final sessionId =
        _nonEmptyTrimmed(args['sessionId']) ??
        _nonEmptyTrimmed(context.callerSessionId);
    if (sessionId == null) {
      return McpToolResult.codedError(
        HttpStatus.badRequest,
        'invalid_request',
        'Missing required string argument "sessionId".',
      );
    }
    final prompt = _nonEmptyTrimmed(args['prompt']);
    if (prompt == null) {
      return McpToolResult.codedError(
        HttpStatus.badRequest,
        'invalid_request',
        'Missing required non-empty string argument "prompt".',
      );
    }
    final rawTargets = args['targets'];
    if (rawTargets is! List<Object?> || rawTargets.isEmpty) {
      return McpToolResult.codedError(
        HttpStatus.badRequest,
        'invalid_request',
        'Missing required non-empty array argument "targets".',
      );
    }
    final targets = _parseFanoutTargets(rawTargets);
    if (targets.isEmpty) {
      return McpToolResult.codedError(
        HttpStatus.badRequest,
        'invalid_request',
        'Argument "targets" must contain at least one valid target profile ID '
            'or target object.',
      );
    }
    return delegate.branchFanout(
      sessionId: sessionId,
      prompt: args['prompt']! as String,
      targets: targets,
      anchorEntryId: _optionalString(args, 'anchorEntryId'),
      autoLand: _optionalBool(args, 'autoLand'),
      returnPolicy: _optionalString(args, 'returnPolicy'),
      fanoutDepth: _optionalInt(args, 'fanoutDepth') ?? 0,
      waitForCompletion: args['waitForCompletion'] == true,
      timeoutSec: _optionalInt(args, 'timeoutSec'),
    );
  }

  Future<McpToolResult> _execBranchReturn(
    Map<String, Object?> args,
    McpCallContext context,
  ) async {
    final sessionId =
        _nonEmptyTrimmed(args['sessionId']) ??
        _nonEmptyTrimmed(context.callerSessionId);
    if (sessionId == null) {
      return McpToolResult.codedError(
        HttpStatus.badRequest,
        'invalid_request',
        'Missing required string argument "sessionId".',
      );
    }
    final branchId =
        _nonEmptyTrimmed(args['branchId']) ??
        _nonEmptyTrimmed(context.callerBranchId);
    if (branchId == null) {
      return McpToolResult.codedError(
        HttpStatus.badRequest,
        'invalid_request',
        'Missing required string argument "branchId" (omit only when calling '
            'from a branch-scoped MCP endpoint).',
      );
    }
    return delegate.branchReturn(
      sessionId: sessionId,
      branchId: branchId,
      summary: _optionalString(args, 'summary'),
      disposeUpstream: _optionalBool(args, 'disposeUpstream') ?? true,
      switchAdopted: args['switchAdopted'] == true,
      landedBy: 'agent',
    );
  }

  Future<McpToolResult> _execBranchPeek(
    Map<String, Object?> args,
    McpCallContext context,
  ) async {
    final sessionId =
        _nonEmptyTrimmed(args['sessionId']) ??
        _nonEmptyTrimmed(context.callerSessionId);
    if (sessionId == null) {
      return McpToolResult.codedError(
        HttpStatus.badRequest,
        'invalid_request',
        'Missing required string argument "sessionId".',
      );
    }
    final branchId =
        _nonEmptyTrimmed(args['branchId']) ??
        _nonEmptyTrimmed(context.callerBranchId);
    return delegate.branchPeek(
      sessionId: sessionId,
      branchId: branchId,
      sinceEntryId: _optionalString(args, 'sinceEntryId'),
      includeSiblingSummaries:
          _optionalBool(args, 'includeSiblingSummaries') ?? true,
      readBranchId: _optionalString(args, 'readBranchId'),
    );
  }

  Future<McpToolResult> _execSetReasoningEffort(
    Map<String, Object?> args,
    McpCallContext context,
  ) async {
    final explicitSessionId = _nonEmptyTrimmed(args['sessionId']);
    final callerSessionId = _nonEmptyTrimmed(context.callerSessionId);
    final targetSessionId = explicitSessionId ?? callerSessionId;
    if (targetSessionId == null) {
      return McpToolResult.codedError(
        HttpStatus.badRequest,
        'invalid_request',
        'Argument "sessionId" is required when invoked without a caller '
            'session context.',
      );
    }
    if (!delegate.hasLocalSession(targetSessionId)) {
      return McpToolResult.codedError(
        explicitSessionId != null ? HttpStatus.notFound : HttpStatus.badRequest,
        'session_not_found',
        'Local session "$targetSessionId" not found.',
      );
    }

    final rawEffort = args['effort'];
    if (rawEffort != null &&
        rawEffort is String &&
        rawEffort.trim().isNotEmpty &&
        !McpReasoningEffortResolver.isDisablingReasoningEffort(
          rawEffort.trim(),
        )) {
      final customFuture = delegate.handleCustomReasoningEffort(
        sessionId: targetSessionId,
        effort: rawEffort.trim(),
        context: context,
      );
      if (customFuture != null) return customFuture;
    } else if (rawEffort == null) {
      final customFuture = delegate.handleCustomReasoningEffort(
        sessionId: targetSessionId,
        effort: null,
        context: context,
      );
      if (customFuture != null) return customFuture;
    }

    return McpReasoningEffortResolver.execute(
      delegate: delegate,
      nodeId: delegate.localNodeIdentity.effectiveNodeId,
      sessionId: targetSessionId,
      rawEffort: rawEffort,
    );
  }

  McpCallContext _enrichCallerContext(McpCallContext raw) {
    final localNodeId =
        _nonEmptyTrimmed(raw.localNodeId) ??
        delegate.localNodeIdentity.effectiveNodeId;
    final cleanSid = _nonEmptyTrimmed(raw.callerSessionId);
    final cleanBid = _nonEmptyTrimmed(raw.callerBranchId);
    if (cleanSid == null) {
      return raw.copyWith(localNodeId: localNodeId);
    }
    final state = delegate.resolveCallerSessionState(
      sessionId: cleanSid,
      branchId: cleanBid,
    );
    if (state == null) {
      return raw.copyWith(localNodeId: localNodeId);
    }
    final mergedChain = raw.delegationChain.isNotEmpty
        ? raw.delegationChain
        : state.delegationChain;
    return raw.copyWith(
      localNodeId: localNodeId,
      callerReadOnly: raw.callerReadOnly || state.readOnly,
      callerBypassPermissions:
          raw.callerBypassPermissions ?? state.bypassPermissions,
      callerProviderId: raw.callerProviderId ?? state.providerId,
      delegationChain: mergedChain,
    );
  }

  String? _composeAppInstructions(PolyglotMcpProtocolSpec spec) {
    final parts = <String>[];
    final base = spec.instructions.trim();
    if (base.isNotEmpty) parts.add(base);

    final hasExternalMcp = getExternalMcpBridge?.call() != null;
    if (hasExternalMcp && !base.contains(kToolExternalMcpSearch)) {
      parts.add(kExternalMcpAdditionalInstructions);
    }

    for (final ext in _extensions) {
      final extra = ext.additionalInstructions?.trim();
      if (extra != null && extra.isNotEmpty) {
        parts.add(extra);
      }
    }

    final hostExtra = buildExtraInstructions?.call()?.trim();
    if (hostExtra != null && hostExtra.isNotEmpty) {
      parts.add(hostExtra);
    }

    return parts.isEmpty ? null : parts.join('\n\n');
  }

  static ({
    Object? id,
    String? method,
    Map<String, Object?>? params,
    McpJsonRpcOutcome? earlyOutcome,
  })
  _parseJsonRpcEnvelope(Object? decoded) {
    if (decoded is! Map<Object?, Object?>) {
      return (
        id: null,
        method: null,
        params: null,
        earlyOutcome: McpJsonRpcResponse(
          _jsonRpcError(null, kJsonRpcInvalidRequest, 'Invalid Request'),
        ),
      );
    }
    final msg = decoded.cast<String, Object?>();
    if (msg.containsKey('jsonrpc') && msg['jsonrpc'] != '2.0') {
      final rawId = msg['id'];
      final safeId = (rawId is String || rawId is num) ? rawId : null;
      return (
        id: null,
        method: null,
        params: null,
        earlyOutcome: McpJsonRpcResponse(
          _jsonRpcError(
            safeId,
            kJsonRpcInvalidRequest,
            'Invalid Request: "jsonrpc" must be "2.0"',
          ),
        ),
      );
    }

    final rawId = msg['id'];
    if (rawId == null) {
      return (
        id: null,
        method: null,
        params: null,
        earlyOutcome: const McpNotificationAccepted(),
      );
    }
    if (rawId is! String && rawId is! num) {
      return (
        id: null,
        method: null,
        params: null,
        earlyOutcome: McpJsonRpcResponse(
          _jsonRpcError(
            null,
            kJsonRpcInvalidRequest,
            'Invalid Request: "id" must be a string or number',
          ),
        ),
      );
    }

    final method = _nonEmptyTrimmed(msg['method']);
    if (method == null) {
      return (
        id: null,
        method: null,
        params: null,
        earlyOutcome: McpJsonRpcResponse(
          _jsonRpcError(
            rawId,
            kJsonRpcInvalidRequest,
            'Invalid Request: missing non-empty string "method"',
          ),
        ),
      );
    }

    final rawParams = msg['params'];
    if (rawParams != null && rawParams is! Map<Object?, Object?>) {
      return (
        id: null,
        method: null,
        params: null,
        earlyOutcome: McpJsonRpcResponse(
          _jsonRpcError(
            rawId,
            kJsonRpcInvalidParams,
            'Invalid params: expected JSON object',
          ),
        ),
      );
    }
    final params = rawParams is Map<Object?, Object?>
        ? rawParams.map((k, v) => MapEntry(k.toString(), v))
        : const <String, Object?>{};

    return (id: rawId, method: method, params: params, earlyOutcome: null);
  }

  static ({
    String? toolName,
    Map<String, Object?>? args,
    Map<String, Object?>? errorResponse,
  })
  _parseToolsCallParams(Object id, Map<String, Object?> params) {
    final toolName = _nonEmptyTrimmed(params['name']);
    if (toolName == null) {
      return (
        toolName: null,
        args: null,
        errorResponse: _jsonRpcError(
          id,
          kJsonRpcInvalidParams,
          'Invalid params: missing non-empty string "name"',
        ),
      );
    }
    final rawArgs = params['arguments'];
    if (rawArgs != null && rawArgs is! Map<Object?, Object?>) {
      return (
        toolName: null,
        args: null,
        errorResponse: _jsonRpcError(
          id,
          kJsonRpcInvalidParams,
          'Invalid arguments for "$toolName": expected JSON object',
        ),
      );
    }
    final args = rawArgs is Map<Object?, Object?>
        ? rawArgs.map((k, v) => MapEntry(k.toString(), v))
        : const <String, Object?>{};
    return (toolName: toolName, args: args, errorResponse: null);
  }

  static Map<String, Object?>? _findToolDefinition(
    List<Map<String, Object?>> definitions,
    String toolName,
  ) {
    for (final def in definitions) {
      if (def['name'] == toolName) return def;
    }
    return null;
  }

  static List<Map<String, Object?>> _parseFanoutTargets(List<Object?> raw) {
    final parsed = <Map<String, Object?>>[];
    for (final item in raw) {
      if (item is String && item.trim().isNotEmpty) {
        parsed.add(<String, Object?>{'agentProfileId': item.trim()});
      } else if (item is Map<Object?, Object?>) {
        parsed.add(item.map((k, v) => MapEntry(k.toString(), v)));
      }
    }
    return parsed;
  }

  static Map<String, Object?> _jsonRpcError(
    Object? id,
    int code,
    String message,
  ) => <String, Object?>{
    'jsonrpc': '2.0',
    'id': id,
    'error': <String, Object?>{'code': code, 'message': message},
  };

  static String? _optionalString(Map<String, Object?> map, String key) {
    final value = map[key];
    return value is String ? value : null;
  }

  static bool? _optionalBool(Map<String, Object?> map, String key) {
    final value = map[key];
    return value is bool ? value : null;
  }

  static int? _optionalInt(Map<String, Object?> map, String key) {
    final value = map[key];
    return value is num ? value.toInt() : null;
  }

  static String? _nonEmptyTrimmed(Object? value) {
    if (value is! String) return null;
    final trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
  }
}
