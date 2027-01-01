import 'dart:io';

import '../hub/local_node_identity.dart';
import '../keyring/keyring_external_mcp_handler.dart';
import 'mcp_protocol_spec.dart';
import 'mcp_types.dart';

/// Core tools that operate on an explicit or inferred target session ID and
/// therefore qualify for automatic remote-node inference when `nodeId` is
/// omitted (`PLG-73`).
const Set<String> _kSessionScopedCoreTools = <String>{
  'polyglot_read_session',
  'polyglot_read_session_diffs',
  'polyglot_send_to_session',
  'polyglot_update_session',
  'polyglot_delete_session',
  'polyglot_branch_fanout',
  'polyglot_branch_return',
  'polyglot_branch_peek',
  'polyglot_set_reasoning_effort',
};

/// Returns `true` when [toolName] is one of the 3 local-only external MCP
/// keyring tools (`PLG-8` / `PLG-9`).
bool isExternalMcpKeyringTool(String toolName) =>
    toolName == kToolExternalMcpSearch ||
    toolName == kToolExternalMcpCall ||
    toolName == kToolExternalMcpConfigure;

/// Resolves the effective `bypassPermissions` setting for session or branch
/// creation while enforcing the no-escalation ceiling (`ADR 0005` / `PLG-73`).
///
/// Invariant:
/// - If [callerBypassPermissions] is `false`, or if [callerSessionIsScoped] is
///   `true` and [callerBypassPermissions] is not `true`, requesting
///   `explicitBypassPermissions == true` returns `403 permission_escalation_denied`.
/// - Explicit `false` always downgrades to `false`.
/// - When omitted (`null`), inherits `callerBypassPermissions ?? false` if
///   [inheritWhenOmitted] is `true`, otherwise defaults to `false`.
({bool? effective, McpToolResult? error}) resolveSessionBypassPermissions({
  required bool? explicitBypassPermissions,
  required bool? callerBypassPermissions,
  required bool callerSessionIsScoped,
  required bool inheritWhenOmitted,
}) {
  if (explicitBypassPermissions == true) {
    final escalationBlocked =
        callerBypassPermissions == false ||
        (callerSessionIsScoped && callerBypassPermissions != true);
    if (escalationBlocked) {
      return (
        effective: null,
        error: McpToolResult.codedError(
          HttpStatus.forbidden,
          'permission_escalation_denied',
          'Permission escalation denied: a non-bypass calling session cannot '
              'enable bypassPermissions=true.',
        ),
      );
    }
    return (effective: true, error: null);
  }
  if (explicitBypassPermissions != null) {
    return (effective: explicitBypassPermissions, error: null);
  }
  if (inheritWhenOmitted) {
    return (effective: callerBypassPermissions ?? false, error: null);
  }
  return (effective: false, error: null);
}

/// Normalizes backwards-compatible argument aliases into canonical schema
/// property names for [canonicalTool] (`ADR 0005` / `PLG-73`), rejecting
/// conflicting `sessionId` and `id` values on session-scoped tools.
({Map<String, Object?> normalized, McpToolResult? error}) normalizeCoreArguments(
  String canonicalTool,
  Map<String, Object?> rawArgs,
) {
  final args = Map<String, Object?>.of(rawArgs);

  if (_kSessionScopedCoreTools.contains(canonicalTool)) {
    final conflictErr = _checkConflictingSessionIdAliases(args);
    if (conflictErr != null) {
      return (normalized: args, error: conflictErr);
    }
  }

  switch (canonicalTool) {
    case 'polyglot_add_project':
      _moveAlias(args, 'rootPath', 'path');
    case 'polyglot_update_project':
    case 'polyglot_remove_project':
      _moveAlias(args, 'projectId', 'id');
      _moveAlias(args, 'path', 'id');
    case 'polyglot_list_worktrees':
      _moveAlias(args, 'id', 'projectId');
      _moveAlias(args, 'path', 'projectId');
    case 'polyglot_create_worktree':
      _moveAlias(args, 'id', 'projectId');
    case 'polyglot_list_sessions':
    case 'polyglot_create_session':
      _moveAlias(args, 'folderPath', 'workspacePath');
    case 'polyglot_update_session':
      _moveAlias(args, 'sessionId', 'id');
      _moveAlias(args, 'folderPath', 'workspacePath');
    case 'polyglot_delete_session':
    case 'polyglot_read_session':
    case 'polyglot_read_session_diffs':
      _moveAlias(args, 'sessionId', 'id');
    case 'polyglot_search_sessions':
      _moveAlias(args, 'q', 'query');
    case 'polyglot_send_to_session':
      _moveAlias(args, 'id', 'sessionId');
      _moveAlias(args, 'folderPath', 'workspacePath');
      _moveAlias(args, 'message', 'prompt');
      _moveAlias(args, 'text', 'prompt');
    case 'polyglot_branch_fanout':
      _moveAlias(args, 'id', 'sessionId');
      _moveAlias(args, 'message', 'prompt');
    case 'polyglot_branch_return':
      _moveAlias(args, 'id', 'sessionId');
      _moveAlias(args, 'message', 'summary');
    case 'polyglot_branch_peek':
    case 'polyglot_set_reasoning_effort':
      _moveAlias(args, 'id', 'sessionId');
  }

  return (normalized: args, error: null);
}

/// Enforces cross-platform protocol invariants on a core tool invocation
/// (`ADR 0005` / `ADR 0007` / `PLG-73`):
/// 1. Read-only branch write denial (`403 read_only_branch_write_denied`),
///    strictly preserving the `polyglot_branch_return` protocol exception.
/// 2. Side-branch fan-out nesting cap (`409 max_fanout_depth_exceeded`).
/// 3. Permission no-escalation on `polyglot_branch_fanout` targets
///    (`403 permission_escalation_denied`).
/// 4. Cross-session delegation depth (`409 max_depth_exceeded`), cycle
///    (`409 cycle_detected`), and self-dispatch (`409 self_dispatch`) checks.
McpToolResult? enforceCoreProtocolGuards({
  required String canonicalTool,
  required Map<String, Object?>? toolDefinition,
  required Map<String, Object?> args,
  required McpCallContext context,
  required int maxFanoutDepth,
  required int maxDelegationDepth,
}) {
  if (canonicalTool == 'polyglot_branch_fanout') {
    if (maxFanoutDepth == 0) {
      return McpToolResult.codedError(
        HttpStatus.conflict,
        'max_fanout_depth_exceeded',
        'max_fanout_depth_exceeded: polyglot_branch_fanout is disabled '
            '(max_fanout_depth = 0).',
      );
    }
    if (maxFanoutDepth <= 1 && context.isBranchScoped) {
      return McpToolResult.codedError(
        HttpStatus.conflict,
        'max_fanout_depth_exceeded',
        'max_fanout_depth_exceeded: side branches cannot invoke '
            'polyglot_branch_fanout (max_fanout_depth = $maxFanoutDepth).',
      );
    }
  }

  final isReadOnly = PolyglotMcpProtocolSpec.isToolDefinitionReadOnly(
    toolDefinition,
  );
  if (context.callerReadOnly &&
      !isReadOnly &&
      canonicalTool != 'polyglot_branch_return') {
    return McpToolResult.codedError(
      HttpStatus.forbidden,
      'read_only_branch_write_denied',
      'Read-only side branches cannot invoke mutating tool "$canonicalTool".',
    );
  }

  if (canonicalTool == 'polyglot_branch_fanout') {
    final rawTargets = args['targets'];
    if (rawTargets is List<Object?>) {
      final requestsBypass = rawTargets.any(
        (item) =>
            item is Map<Object?, Object?> && item['bypassPermissions'] == true,
      );
      if (requestsBypass) {
        final check = resolveSessionBypassPermissions(
          explicitBypassPermissions: true,
          callerBypassPermissions: context.callerBypassPermissions,
          callerSessionIsScoped: context.isSessionScoped,
          inheritWhenOmitted: false,
        );
        if (check.error != null) {
          return McpToolResult.codedError(
            HttpStatus.forbidden,
            'permission_escalation_denied',
            'Non-bypass calling session cannot spawn side branches with '
                'bypassPermissions=true.',
          );
        }
      }
    }
  }

  if (canonicalTool == 'polyglot_send_to_session') {
    if (context.delegationChain.length >= maxDelegationDepth) {
      return McpToolResult.codedError(
        HttpStatus.conflict,
        'max_depth_exceeded',
        'Maximum delegation depth ($maxDelegationDepth) exceeded.',
      );
    }
    final targetSid = _nonEmptyTrimmed(args['sessionId']);
    if (targetSid != null) {
      if (context.delegationChain.any((hop) => hop.trim() == targetSid)) {
        return McpToolResult.codedError(
          HttpStatus.conflict,
          'cycle_detected',
          'Cross-session cycle detected for "$targetSid".',
        );
      }
      final callerSid = _nonEmptyTrimmed(context.callerSessionId);
      if (callerSid != null && callerSid == targetSid) {
        return McpToolResult.codedError(
          HttpStatus.conflict,
          'self_dispatch',
          'Self-dispatch blocked: cannot send a prompt to the calling session '
              'itself.',
        );
      }
    }
  }

  return null;
}

/// Enforces the read-only side-branch write gate on a host extension or
/// standalone endpoint tool (`403 read_only_branch_write_denied`).
McpToolResult? enforceExtensionProtocolGuards({
  required String toolName,
  required Map<String, Object?>? toolDefinition,
  required McpCallContext context,
}) {
  if (context.callerReadOnly &&
      !PolyglotMcpProtocolSpec.isToolDefinitionReadOnly(toolDefinition)) {
    return McpToolResult.codedError(
      HttpStatus.forbidden,
      'read_only_branch_write_denied',
      'Read-only side branches cannot invoke mutating extension tool '
          '"$toolName".',
    );
  }
  return null;
}

/// Resolves effective `bypassPermissions` for `polyglot_create_session` and
/// implicit-create `polyglot_send_to_session` (when `sessionId` is omitted).
({bool? effective, McpToolResult? error}) resolveEffectiveBypassForCoreTool({
  required String canonicalTool,
  required Map<String, Object?> args,
  required McpCallContext context,
}) {
  if (canonicalTool != 'polyglot_create_session' &&
      canonicalTool != 'polyglot_send_to_session') {
    return (effective: null, error: null);
  }

  final rawBypass = args['bypassPermissions'];
  if (rawBypass != null && rawBypass is! bool) {
    return (
      effective: null,
      error: McpToolResult.codedError(
        HttpStatus.badRequest,
        'invalid_request',
        'Argument "bypassPermissions" must be a boolean when provided.',
      ),
    );
  }
  final explicit = rawBypass as bool?;

  if (canonicalTool == 'polyglot_create_session') {
    return resolveSessionBypassPermissions(
      explicitBypassPermissions: explicit,
      callerBypassPermissions: context.callerBypassPermissions,
      callerSessionIsScoped: context.isSessionScoped,
      inheritWhenOmitted: false,
    );
  }

  // `polyglot_send_to_session`: only resolve permission inheritance when
  // `sessionId` is omitted (implicit sibling session creation).
  final hasExistingSession = _nonEmptyTrimmed(args['sessionId']) != null;
  if (hasExistingSession) {
    return (effective: null, error: null);
  }
  return resolveSessionBypassPermissions(
    explicitBypassPermissions: explicit,
    callerBypassPermissions: context.callerBypassPermissions,
    callerSessionIsScoped: context.isSessionScoped,
    inheritWhenOmitted: true,
  );
}

/// Returns `true` when [toolName] (core or extension) is session-scoped and
/// eligible for automatic remote-node inference from `sessionId`/`id`.
bool isSessionScopedMcpTool(
  String toolName, {
  Map<String, Object?>? toolDefinition,
}) {
  if (_kSessionScopedCoreTools.contains(toolName)) return true;
  final schema = toolDefinition?['inputSchema'];
  if (schema is! Map<Object?, Object?>) return false;
  final props = schema['properties'];
  return props is Map<Object?, Object?> && props.containsKey('sessionId');
}

/// Classifies the target route (`local`, `remote`, or `all_nodes`) for a tool
/// call (`ADR 0005` / `PLG-73`), supporting:
/// - explicit remote `nodeId`
/// - `nodeId: "all"` on `polyglot_list_sessions` / `polyglot_search_sessions`
/// - smart session-scoped remote inference when `nodeId` is omitted and the
///   target `sessionId` is not present locally.
({McpTargetRoute? route, McpToolResult? error}) resolveMcpTargetRoute({
  required String toolName,
  required Map<String, Object?> args,
  required McpCallContext context,
  required LocalNodeIdentity localIdentity,
  required bool Function(String sessionId) hasLocalSession,
  required String? Function({
    required String sessionId,
    required String toolName,
  })
  inferRemoteNodeForSession,
  bool allowRemoteForwarding = true,
  Map<String, Object?>? toolDefinition,
}) {
  if (toolName == 'polyglot_list_nodes' ||
      isExternalMcpKeyringTool(toolName) ||
      !allowRemoteForwarding ||
      !context.allowRemoteRouting) {
    return (route: const McpLocalRoute(), error: null);
  }

  final rawNodeId = args['nodeId'];
  if (rawNodeId != null && rawNodeId is! String) {
    return (
      route: null,
      error: McpToolResult.codedError(
        HttpStatus.badRequest,
        'invalid_request',
        'Argument "nodeId" must be a string when provided.',
      ),
    );
  }

  final explicitNodeId = (rawNodeId as String?)?.trim() ?? '';
  if (explicitNodeId.toLowerCase() == 'all') {
    if (toolName == 'polyglot_list_sessions' ||
        toolName == 'polyglot_search_sessions') {
      return (route: const McpAllNodesRoute(), error: null);
    }
    return (
      route: null,
      error: McpToolResult.codedError(
        HttpStatus.badRequest,
        'invalid_request',
        'Argument nodeId="all" is only supported for polyglot_list_sessions '
            'and polyglot_search_sessions.',
      ),
    );
  }

  if (explicitNodeId.isNotEmpty) {
    if (localIdentity.isRemote(explicitNodeId)) {
      return (route: McpRemoteNodeRoute(explicitNodeId), error: null);
    }
    return (route: const McpLocalRoute(), error: null);
  }

  if (isSessionScopedMcpTool(toolName, toolDefinition: toolDefinition)) {
    final targetSid = _extractSessionIdFromArgs(args);
    if (targetSid != null && !hasLocalSession(targetSid)) {
      final inferred = inferRemoteNodeForSession(
        sessionId: targetSid,
        toolName: toolName,
      );
      final cleanInferred = inferred?.trim() ?? '';
      if (cleanInferred.isNotEmpty && localIdentity.isRemote(cleanInferred)) {
        return (
          route: McpRemoteNodeRoute(cleanInferred, inferredFromSession: true),
          error: null,
        );
      }
    }
  }

  return (route: const McpLocalRoute(), error: null);
}

McpToolResult? _checkConflictingSessionIdAliases(Map<String, Object?> args) {
  final rawSid = args['sessionId'];
  final rawId = args['id'];
  if (rawSid == null || rawId == null) return null;
  final sid = _nonEmptyTrimmed(rawSid);
  final id = _nonEmptyTrimmed(rawId);
  if (sid != null && id != null && sid != id) {
    return McpToolResult.codedError(
      HttpStatus.badRequest,
      'invalid_request',
      'Conflicting "sessionId" and "id" arguments.',
    );
  }
  return null;
}

void _moveAlias(Map<String, Object?> args, String alias, String canonical) {
  final existing = args[canonical];
  if (existing != null) return;
  if (!args.containsKey(alias)) return;
  final val = args.remove(alias);
  if (val != null) {
    args[canonical] = val;
  }
}

String? _extractSessionIdFromArgs(Map<String, Object?> args) =>
    _nonEmptyTrimmed(args['sessionId']) ?? _nonEmptyTrimmed(args['id']);

String? _nonEmptyTrimmed(Object? value) {
  if (value is! String) return null;
  final trimmed = value.trim();
  return trimmed.isEmpty ? null : trimmed;
}
