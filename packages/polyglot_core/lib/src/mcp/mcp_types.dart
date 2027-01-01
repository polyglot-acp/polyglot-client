import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:acp/models.dart';
import 'package:meta/meta.dart';

import '../hub/hub_protocol_types.dart';
import '../hub/local_node_identity.dart';
import '../keyring/keyring_external_mcp_handler.dart';
import '../keyring/keyring_protocol_types.dart';

/// Canonical MCP server name for the unified cross-platform Polyglot
/// application server (`ADR 0005` / `PLG-73`).
const String kPolyglotAppMcpServerName = 'polyglot_app';

/// Canonical MCP server name for the built-in execution plan server
/// (`polyglot_plan`, `PLG-73`).
const String kPolyglotPlanMcpServerName = 'polyglot_plan';

/// Canonical MCP tool name exposed by [kPolyglotPlanMcpServerName].
const String kPolyglotPlanToolName = 'update_plan';

/// Default MCP protocol version advertised when a client omits
/// `protocolVersion` during `initialize` (`MCP 2025-06-18`).
const String kDefaultMcpProtocolVersion = '2025-06-18';

/// JSON-RPC 2.0 standard error code: invalid JSON payload.
const int kJsonRpcParseError = -32700;

/// JSON-RPC 2.0 standard error code: invalid request object.
const int kJsonRpcInvalidRequest = -32600;

/// JSON-RPC 2.0 standard error code: unknown or unsupported method.
const int kJsonRpcMethodNotFound = -32601;

/// JSON-RPC 2.0 standard error code: invalid method parameters or unknown tool.
const int kJsonRpcInvalidParams = -32602;

/// JSON-RPC 2.0 standard error code: unexpected internal server error.
const int kJsonRpcInternalError = -32603;

/// Default maximum side-branch fan-out nesting depth (`ADR 0007`: side branches
/// cannot spawn nested side branches).
const int kDefaultMaxFanoutDepth = 1;

/// Default maximum parallel targets accepted by `polyglot_branch_fanout`
/// (`ADR 0007`, aligned with `acpd-core` `McpProtocolConfig`).
const int kDefaultMaxFanoutTargets = 6;

/// Default maximum cross-session delegation hop count for
/// `polyglot_send_to_session` (aligned with `acpd-core` `McpProtocolConfig`).
const int kDefaultMaxDelegationDepth = 4;

/// Unified pure-Dart result returned by [McpHostDelegate],
/// [McpHostExtension], [McpEndpointExtension], and [PolyglotMcpRouter]
/// (`PLG-73`).
///
/// Origin: Consolidates Desktop `LocalApiResponse` and Mobile
/// `PdaMcpToolResult` at the shared `polyglot_core` MCP boundary.
/// Invariant: Separates semantic tool success/failure (`isSuccess`) from
/// JSON-RPC protocol errors while preserving HTTP-equivalent [statusCode] for
/// Relay Hub `node.mcp.call` diagnostics and REST bridges.
@immutable
final class McpToolResult {
  const McpToolResult({
    required this.statusCode,
    required this.body,
    this.extraContentBlocks = const <Map<String, Object?>>[],
  });

  const McpToolResult.ok(
    Map<String, Object?> payload, {
    this.extraContentBlocks = const <Map<String, Object?>>[],
  }) : statusCode = HttpStatus.ok,
       body = payload;

  const McpToolResult.created(Map<String, Object?> payload)
    : statusCode = HttpStatus.created,
      body = payload,
      extraContentBlocks = const <Map<String, Object?>>[];

  const McpToolResult.accepted(Map<String, Object?> payload)
    : statusCode = HttpStatus.accepted,
      body = payload,
      extraContentBlocks = const <Map<String, Object?>>[];

  factory McpToolResult.error(
    int statusCode,
    String message, {
    String? code,
    Map<String, Object?>? extra,
  }) => McpToolResult(
    statusCode: statusCode,
    body: <String, Object?>{
      'ok': false,
      if (code != null && code.trim().isNotEmpty) 'code': code.trim(),
      'error': message,
      ...?extra,
    },
  );

  factory McpToolResult.codedError(
    int statusCode,
    String code,
    String message, {
    Map<String, Object?>? extra,
  }) => McpToolResult.error(statusCode, message, code: code, extra: extra);

  /// HTTP-equivalent status code (`2xx` on success, `4xx`/`5xx` on failure).
  final int statusCode;

  /// Structured JSON payload serialized as the primary MCP text content block.
  final Map<String, Object?> body;

  /// Optional additional MCP content blocks (such as inline base64 images).
  final List<Map<String, Object?>> extraContentBlocks;

  /// `true` when [statusCode] is in the `2xx` range.
  bool get isSuccess => statusCode >= 200 && statusCode < 300;

  /// Converts this tool result into the wire `result` object for a JSON-RPC
  /// 2.0 `tools/call` response.
  Map<String, Object?> toRpcToolCallResult() => <String, Object?>{
    'isError': !isSuccess,
    'content': <Map<String, Object?>>[
      <String, Object?>{'type': 'text', 'text': jsonEncode(body)},
      ...extraContentBlocks,
    ],
  };
}

/// Host-verified session permission & provenance snapshot returned by
/// [McpHostDelegate.resolveCallerSessionState] (`PLG-73`).
///
/// Origin: Security invariant ensuring `bypassPermissions`, `readOnly`, and
/// `providerId` are authored strictly from server-side session state, never
/// from untrusted tool arguments.
@immutable
final class McpCallerSessionState {
  const McpCallerSessionState({
    this.providerId,
    this.bypassPermissions,
    this.readOnly = false,
    this.delegationChain = const <String>[],
  });

  /// Owning ACP provider identifier for the calling session (if known).
  final String? providerId;

  /// Authoritative `bypassPermissions` setting of the calling session.
  final bool? bypassPermissions;

  /// `true` when the calling session or branch is restricted to read-only tools.
  final bool readOnly;

  /// Active cross-session delegation chain recorded on the calling session.
  final List<String> delegationChain;
}

/// Verified caller provenance and execution context passed into
/// `PolyglotMcpRouter` (`ADR 0005` / `PLG-73`).
///
/// Origin: Scoped loopback MCP routes (`/mcp/<sessionId>`,
/// `/mcp/<sessionId>/branch/<branchId>`, `/mcp/<sessionId>/branches/<branchId>`)
/// and inbound Relay Hub `node.mcp.call` dispatches.
/// Invariant: Never populated from untrusted agent tool arguments.
@immutable
final class McpCallContext {
  const McpCallContext({
    this.localNodeId,
    this.callerNodeId,
    this.callerSessionId,
    this.callerBranchId,
    this.callerReadOnly = false,
    this.callerBypassPermissions,
    this.callerProviderId,
    this.delegationChain = const <String>[],
    this.allowRemoteRouting = true,
  });

  /// Effective local node ID of the host executing this router.
  final String? localNodeId;

  /// Originating node ID of the caller (remote peer node ID on inbound
  /// `node.mcp.call`, or local node ID for local loopback requests).
  final String? callerNodeId;

  /// Server-verified calling session ID from URL path, header, or relay frame.
  final String? callerSessionId;

  /// Server-verified calling side-branch ID (`ADR 0007`).
  final String? callerBranchId;

  /// Whether the caller is constrained to read-only tools (enforcing
  /// `403 read_only_branch_write_denied` except `polyglot_branch_return`).
  final bool callerReadOnly;

  /// Authoritative `bypassPermissions` setting of the calling session used as
  /// the inheritance source and no-escalation ceiling.
  final bool? callerBypassPermissions;

  /// Host-verified ACP provider identifier for external MCP keyring auditing.
  final String? callerProviderId;

  /// Upstream cross-session delegation chain for depth and cycle enforcement.
  final List<String> delegationChain;

  /// Whether outbound `nodeId` / session-inferred forwarding over the Relay Hub
  /// is permitted (`false` for inbound `node.mcp.call` dispatches).
  final bool allowRemoteRouting;

  /// `true` when [callerSessionId] is present and non-blank.
  bool get isSessionScoped =>
      callerSessionId != null && callerSessionId!.trim().isNotEmpty;

  /// `true` when [callerBranchId] is present and non-blank.
  bool get isBranchScoped =>
      callerBranchId != null && callerBranchId!.trim().isNotEmpty;

  /// Returns `true` when this invocation originated from a remote peer node
  /// (either via an inbound `node.mcp.call` with `allowRemoteRouting == false`
  /// or an explicit remote [callerNodeId]).
  bool isRemoteCallerFor(LocalNodeIdentity identity) {
    if (!allowRemoteRouting) return true;
    final cleanCallerNode = callerNodeId?.trim() ?? '';
    return cleanCallerNode.isNotEmpty && identity.isRemote(cleanCallerNode);
  }

  McpCallContext copyWith({
    String? localNodeId,
    String? callerNodeId,
    String? callerSessionId,
    String? callerBranchId,
    bool? callerReadOnly,
    bool? callerBypassPermissions,
    String? callerProviderId,
    List<String>? delegationChain,
    bool? allowRemoteRouting,
  }) => McpCallContext(
    localNodeId: localNodeId ?? this.localNodeId,
    callerNodeId: callerNodeId ?? this.callerNodeId,
    callerSessionId: callerSessionId ?? this.callerSessionId,
    callerBranchId: callerBranchId ?? this.callerBranchId,
    callerReadOnly: callerReadOnly ?? this.callerReadOnly,
    callerBypassPermissions:
        callerBypassPermissions ?? this.callerBypassPermissions,
    callerProviderId: callerProviderId ?? this.callerProviderId,
    delegationChain: delegationChain ?? this.delegationChain,
    allowRemoteRouting: allowRemoteRouting ?? this.allowRemoteRouting,
  );
}

/// Pre-classified target node route derived for a tool call (`ADR 0005`).
@immutable
sealed class McpTargetRoute {
  const McpTargetRoute();
}

/// Execute against the local host node.
final class McpLocalRoute extends McpTargetRoute {
  const McpLocalRoute();
}

/// Forward to a specific remote peer node over the Relay Hub (`node.mcp.call`).
final class McpRemoteNodeRoute extends McpTargetRoute {
  const McpRemoteNodeRoute(this.nodeId, {this.inferredFromSession = false});

  /// Target remote peer node identifier.
  final String nodeId;

  /// `true` when [nodeId] was inferred from a non-local `sessionId` argument
  /// rather than passed explicitly via `nodeId`.
  final bool inferredFromSession;
}

/// Aggregate results across local and online remote nodes (`nodeId == "all"`).
final class McpAllNodesRoute extends McpTargetRoute {
  const McpAllNodesRoute();
}

/// Outcome of dispatching a Streamable HTTP JSON-RPC 2.0 frame (`ADR 0005`).
@immutable
sealed class McpJsonRpcOutcome {
  const McpJsonRpcOutcome();
}

/// Empty keepalive payload or valid JSON-RPC notification (no `id`): HTTP 202.
final class McpNotificationAccepted extends McpJsonRpcOutcome {
  const McpNotificationAccepted();
}

/// JSON-RPC 2.0 response object to serialize back to the client.
final class McpJsonRpcResponse extends McpJsonRpcOutcome {
  const McpJsonRpcResponse(this.payload);

  /// Wire JSON-RPC 2.0 response map (`jsonrpc`, `id`, `result` or `error`).
  final Map<String, Object?> payload;
}

/// Callback requesting interactive user approval for a challenged external MCP
/// tool invocation (`PLG-9`).
typedef McpExternalApprovalHandler =
    Future<bool> Function({
      required KeyringApprovalChallenge challenge,
      String? callerSessionId,
    });

/// Callback requesting interactive user approval for a challenged
/// `polyglot_external_mcp_configure` write (`PLG-9`).
typedef McpExternalConfigureApprovalHandler =
    Future<bool> Function({
      required KeyringConfigureApprovalChallenge challenge,
      String? callerSessionId,
    });

/// Pure-Dart binding wiring [ExternalMcpGatewayDispatcher] into
/// `PolyglotMcpRouter` (`PLG-9` / `PLG-73`).
@immutable
final class McpExternalKeyringBinding {
  const McpExternalKeyringBinding({
    required this.getDispatcher,
    this.onApprovalRequired,
    this.onConfigureApprovalRequired,
    this.getUnavailableMessage,
  });

  /// Returns the active [ExternalMcpGatewayDispatcher], or `null` when the
  /// local `polyglot-keyring` sidecar is unavailable.
  final ExternalMcpGatewayDispatcher? Function() getDispatcher;

  /// Optional interactive approval callback triggered on `approval_required`.
  final McpExternalApprovalHandler? onApprovalRequired;

  /// Optional interactive approval callback triggered on challenged
  /// `polyglot_external_mcp_configure` updates.
  final McpExternalConfigureApprovalHandler? onConfigureApprovalRequired;

  /// Optional secret-free diagnostic message when [getDispatcher] is `null`.
  final String? Function()? getUnavailableMessage;
}

/// Pluggable host extension mounted onto the unified `/mcp` (`polyglot_app`)
/// tool catalog (`ADR 0005` / `PLG-73`).
///
/// Used by Desktop and Mobile hosts to mount optional tool families such as
/// `polyglot_set_ui_mode`, `polyglot_taxonomy_*`, and `polyglot_kb_*` without
/// coupling platform-specific services into `polyglot_core`.
abstract interface class McpHostExtension {
  /// Stable identifier for diagnostics and collision error messages.
  String get id;

  /// JSON-Schema MCP tool definitions exposed in `tools/list`.
  List<Map<String, Object?>> get toolDefinitions;

  /// Optional concise addendum appended to `initialize.instructions`.
  String? get additionalInstructions => null;

  /// When `true` (default), `PolyglotMcpRouter` injects the canonical optional
  /// `nodeId` parameter into each schema if absent and allows remote forwarding
  /// when a remote `nodeId` is passed.
  bool get injectNodeIdProperty => true;

  /// Returns `true` when [toolName] is owned by this extension.
  bool handlesTool(String toolName);

  /// Executes [toolName] locally and returns an [McpToolResult], or `null`
  /// when [toolName] is not handled by this extension.
  Future<McpToolResult?> handleToolCall({
    required String toolName,
    required Map<String, Object?> args,
    required McpCallContext context,
  });
}

/// Standalone Streamable HTTP MCP endpoint mounted alongside `/mcp` and `/plan`
/// on the same loopback `PolyglotMcpHttpServer` port (`PLG-73`).
///
/// Supports platform-specific separate MCP servers such as Mobile's
/// `polyglot_phone_use` (`/pu`) and Desktop's `polyglot_browser` (`/browser`)
/// or `polyglot_computer_use` (`/cu`).
abstract interface class McpEndpointExtension {
  /// MCP server name advertised in `initialize.serverInfo.name` and ACP
  /// `mcpServers` entries (e.g. `'polyglot_phone_use'`, `'polyglot_browser'`).
  String get serverName;

  /// Single root URL path segment (e.g. `'pu'`, `'browser'`, `'cu'`).
  String get pathSegment;

  /// Whether this endpoint is currently enabled and advertised by
  /// `mcpServersForSession`.
  bool get isEnabled;

  /// When `true`, omitted from all side-branch `mcpServersForSession` configs.
  bool get stripInBranch => false;

  /// When `false` (default), omitted from read-only side-branch configs.
  bool get allowInReadOnlyBranch => false;

  /// JSON-Schema MCP tool definitions exposed by this standalone endpoint.
  List<Map<String, Object?>> get toolDefinitions;

  /// Optional `initialize.instructions` string for this endpoint.
  String? get instructions => null;

  /// Executes [toolName] and returns an [McpToolResult], or `null` if unknown.
  Future<McpToolResult?> handleToolCall({
    required String toolName,
    required Map<String, Object?> args,
    required McpCallContext context,
  });
}

/// Thin platform-agnostic host delegate implemented by Desktop (`app/`) and
/// Mobile (`polyglot-mobile`) to back `PolyglotMcpRouter` (`PLG-73`).
///
/// Origin: Extracts shared MCP protocol framing, guardrails, and argument
/// parsing into `polyglot_core` while keeping host state (sessions, projects,
/// SQLite, acpd FFI, Relay Hub) single-writer owned by the host.
abstract class McpHostDelegate {
  /// Host application version advertised in `initialize.serverInfo.version`.
  String get appVersion;

  /// Authoritative local node identity (embedded engine ID + paired Hub ID).
  LocalNodeIdentity get localNodeIdentity;

  /// Returns the `polyglot_list_nodes` payload (`localNodeId`,
  /// `localDeviceName`, `connected`, `nodes`).
  Map<String, Object?> describeNodes();

  /// Resolves trusted server-side session/branch metadata for [sessionId] (and
  /// optional [branchId]). Returns `null` when unknown.
  McpCallerSessionState? resolveCallerSessionState({
    required String sessionId,
    String? branchId,
  }) => null;

  /// Returns `true` when [sessionId] exists locally on this host.
  ///
  /// Used by smart cross-node routing (only infer a remote node when the
  /// session is not present locally) and local `polyglot_set_reasoning_effort`
  /// validation.
  bool hasLocalSession(String sessionId) => true;

  /// Infers an online remote peer node ID owning [sessionId] when the caller
  /// omitted `nodeId` on a session-scoped tool and [hasLocalSession] is `false`.
  String? inferRemoteNodeForSession({
    required String sessionId,
    required String toolName,
  }) => null;

  /// Forwards a `polyglot_*` tool call to a connected remote peer node over
  /// the Relay Hub (`node.mcp.call`).
  Future<McpToolResult> forwardRemoteTool({
    required String nodeId,
    required String toolName,
    required Map<String, Object?> args,
    required McpCallContext context,
  }) async => McpToolResult.codedError(
    HttpStatus.serviceUnavailable,
    'relay_bridge_unavailable',
    'Remote Relay Hub bridge is not configured on this Polyglot node.',
  );

  Future<McpToolResult> listProjects({bool refreshWorktrees = false});

  Future<McpToolResult> addProject({
    required String path,
    String? name,
    bool createIfMissing = false,
    bool selectActive = false,
    bool pinned = false,
  });

  Future<McpToolResult> updateProject({
    required String idOrPath,
    String? name,
    bool clearName = false,
    bool? pinned,
  }) async => McpToolResult.codedError(
    HttpStatus.notImplemented,
    'unsupported_operation',
    '"polyglot_update_project" is not supported on this Polyglot node.',
  );

  Future<McpToolResult> removeProject({required String idOrPath}) async =>
      McpToolResult.codedError(
        HttpStatus.notImplemented,
        'unsupported_operation',
        '"polyglot_remove_project" is not supported on this Polyglot node.',
      );

  Future<McpToolResult> listWorktrees({
    required String projectIdOrPath,
    bool refresh = true,
  }) async => McpToolResult.codedError(
    HttpStatus.notImplemented,
    'unsupported_operation',
    '"polyglot_list_worktrees" is not supported on this Polyglot node.',
  );

  Future<McpToolResult> createWorktree({
    required String projectIdOrPath,
    String? branch,
    String? worktreePath,
    String? baseRef,
    bool createBranch = true,
    bool selectActive = false,
    String? kind,
    bool createIfMissing = false,
  }) async => McpToolResult.codedError(
    HttpStatus.notImplemented,
    'unsupported_operation',
    '"polyglot_create_worktree" is not supported on this Polyglot node.',
  );

  Future<McpToolResult> listSessions({
    String? projectId,
    String? workspacePath,
    bool? pinned,
    int? limit,
    bool allNodes = false,
  });

  Future<McpToolResult> createSession({
    String? projectId,
    String? workspacePath,
    String? agentId,
    String? title,
    String? modelId,
    String? thoughtLevel,
    String? modeId,
    String? initialPrompt,
    String? reasoningEffort,
    required bool bypassPermissions,
    String? callerNodeId,
    String? callerSessionId,
    bool? notifyParentOnComplete,
    bool select = true,
    bool createFolderIfMissing = false,
  });

  Future<McpToolResult> updateSession({
    required String sessionId,
    String? title,
    bool? pinned,
    String? workspacePath,
    bool? select,
  });

  Future<McpToolResult> deleteSession({required String sessionId});

  Future<McpToolResult> readSession({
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
  });

  Future<McpToolResult> searchSessions({
    required String query,
    String? projectId,
    int? limit,
    String scope = 'mainline',
    String? branchId,
    bool allNodes = false,
    String? callerSessionId,
  });

  Future<McpToolResult> readSessionDiffs({
    required String sessionId,
    bool includeContent = false,
    int? maxCharsPerDiff,
  });

  Future<McpToolResult> sendToSession({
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
  });

  Future<McpToolResult> branchFanout({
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

  Future<McpToolResult> branchReturn({
    required String sessionId,
    required String branchId,
    String? summary,
    bool disposeUpstream = true,
    bool switchAdopted = false,
    String? landedBy,
  });

  Future<McpToolResult> branchPeek({
    required String sessionId,
    String? branchId,
    String? sinceEntryId,
    bool includeSiblingSummaries = true,
    String? readBranchId,
  });

  /// Returns live ACP session config options for local [sessionId], used by
  /// `McpReasoningEffortResolver` to execute `polyglot_set_reasoning_effort`.
  List<HubRemoteConfigOption> sessionConfigOptionsFor(String sessionId) =>
      const <HubRemoteConfigOption>[];

  /// Applies an idempotent ACP `session.config.set` update on local
  /// [sessionId] (Last-Write-Wins).
  Future<void> setSessionConfigOption({
    required String sessionId,
    required String configId,
    required String value,
  }) async {
    throw UnsupportedError(
      'setSessionConfigOption is not implemented on this Polyglot node.',
    );
  }

  /// Optional override allowing a host to handle
  /// `polyglot_set_reasoning_effort` directly; when this returns `null`,
  /// `PolyglotMcpRouter` executes the shared `McpReasoningEffortResolver`.
  Future<McpToolResult>? handleCustomReasoningEffort({
    required String sessionId,
    String? effort,
    required McpCallContext context,
  }) => null;

  /// Persists and publishes live execution plan updates received from
  /// `polyglot_plan:update_plan`.
  FutureOr<void> updatePlan({
    required String sessionId,
    required List<PlanEntry> entries,
  });
}
