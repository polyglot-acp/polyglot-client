import 'dart:io';

import 'package:meta/meta.dart';

import 'keyring_client.dart';
import 'keyring_protocol_types.dart';

/// Canonical MCP tool name for bounded on-demand external MCP tool search (`PLG-8`).
const String kToolExternalMcpSearch = 'polyglot_external_mcp_search';

/// Canonical MCP tool name for last-hop external MCP tool execution (`PLG-8`).
const String kToolExternalMcpCall = 'polyglot_external_mcp_call';

/// Concise `initialize.instructions` addendum matching `polyglot-acpd` `PLG-8`.
const String kExternalMcpAdditionalInstructions =
    'External MCP Connectors (Two-Step On-Demand Flow):\n'
    '- External connector catalogs are NOT preloaded into context.\n'
    '- Step 1: Call `$kToolExternalMcpSearch` with a concise `query` or '
    '`connectorId` to discover matching tools and inspect their `inputSchema`.\n'
    '- Step 2: Call `$kToolExternalMcpCall` with `connectorId`, `toolName`, and '
    'schema-compliant `arguments`. Credentials stay inside the local keyring; '
    'non-read-only tools follow host approval and connector policy.';

/// Fallback non-empty `CallerContext.sessionId` permitted strictly for
/// read-only discovery (`external_mcp.search`) outside a session-scoped route.
const String _kUnscopedSearchSessionId = 'unscoped';

/// Builds the 2 canonical `PLG-8` external MCP tool definitions matching
/// `polyglot-acpd/crates/acpd-core/src/mcp/extensions.rs` verbatim.
///
/// Both schemas enforce `additionalProperties: false` and omit caller identity
/// or privilege fields (`nodeId`, `sessionId`, `bypassPermissions`,
/// `approvalToken`, `plane`) so untrusted agent inputs cannot spoof host state.
List<Map<String, Object?>> buildExternalMcpToolDefinitions({
  int defaultSearchLimit = kKeyringDefaultSearchLimit,
  int maxSearchLimit = kKeyringMaxSearchLimit,
}) {
  final effectiveMax = maxSearchLimit < 1 ? 1 : maxSearchLimit;
  final effectiveDefault = defaultSearchLimit.clamp(1, effectiveMax);
  return <Map<String, Object?>>[
    <String, Object?>{
      'name': kToolExternalMcpSearch,
      'description':
          'Search locally cached external MCP tools managed by the local '
          'keyring gateway on demand (step 1 of 2 before calling '
          'polyglot_external_mcp_call). Returns compact tool descriptors with '
          'connectorId, tool name, inputSchema, and permission annotations '
          'without dumping every external catalog into context.',
      'annotations': const <String, Object?>{
        'readOnlyHint': true,
        'destructiveHint': false,
        'idempotentHint': true,
        'openWorldHint': false,
      },
      'inputSchema': <String, Object?>{
        'type': 'object',
        'additionalProperties': false,
        'properties': <String, Object?>{
          'query': const <String, Object?>{
            'type': 'string',
            'minLength': 1,
            'description':
                'Optional free-text keywords matched against external tool '
                'names, descriptions, and connector names.',
          },
          'connectorId': const <String, Object?>{
            'type': 'string',
            'minLength': 1,
            'description':
                'Optional connector identifier restricting tool search to a '
                'single configured external MCP connector.',
          },
          'readOnlyOnly': const <String, Object?>{
            'type': 'boolean',
            'description':
                'When true, restrict results to external tools explicitly '
                'annotated as read-only (automatically forced true inside '
                'read-only side branches).',
          },
          'limit': <String, Object?>{
            'type': 'integer',
            'minimum': 1,
            'maximum': effectiveMax,
            'description':
                'Maximum number of matching external tool descriptors to '
                'return (1..=$effectiveMax, default $effectiveDefault).',
          },
        },
      },
    },
    <String, Object?>{
      'name': kToolExternalMcpCall,
      'description':
          'Invoke a specific external MCP tool discovered via '
          'polyglot_external_mcp_search through the local keyring Data Plane '
          'gateway (step 2 of 2). Credentials remain isolated inside the local '
          'keyring; write tools may trigger host user approval or fail with '
          'auth_required/policy_denied according to connector policy.',
      'annotations': const <String, Object?>{
        'readOnlyHint': false,
        'destructiveHint': true,
        'idempotentHint': false,
        'openWorldHint': true,
      },
      'inputSchema': const <String, Object?>{
        'type': 'object',
        'required': <String>['connectorId', 'toolName'],
        'additionalProperties': false,
        'properties': <String, Object?>{
          'connectorId': <String, Object?>{
            'type': 'string',
            'minLength': 1,
            'description':
                'Target external MCP connector identifier returned by '
                'polyglot_external_mcp_search.',
          },
          'toolName': <String, Object?>{
            'type': 'string',
            'minLength': 1,
            'description':
                'Exact upstream MCP tool name returned by '
                'polyglot_external_mcp_search.',
          },
          'arguments': <String, Object?>{
            'type': 'object',
            'description':
                'Optional JSON object of tool arguments matching the tool\'s '
                'inputSchema (defaults to {}).',
          },
        },
      },
    },
  ];
}

/// Structured HTTP/MCP result returned by [ExternalMcpGatewayDispatcher].
///
/// Origin: `PLG-9` shared pure-Dart dispatcher consumed by Desktop `app/` and
/// future Mobile runtimes.
@immutable
final class ExternalMcpDispatchResult {
  const ExternalMcpDispatchResult({
    required this.statusCode,
    required this.body,
  });

  factory ExternalMcpDispatchResult.ok(Map<String, Object?> body) =>
      ExternalMcpDispatchResult(statusCode: HttpStatus.ok, body: body);

  factory ExternalMcpDispatchResult.codedError(
    int statusCode,
    String code,
    String message, {
    Map<String, Object?>? extra,
  }) => ExternalMcpDispatchResult(
    statusCode: statusCode,
    body: <String, Object?>{
      'ok': false,
      'code': code,
      'error': message,
      ...?extra,
    },
  );

  /// Canonical HTTP status code (`200` on success, `4xx`/`5xx` on error).
  final int statusCode;

  /// Secret-safe JSON response payload.
  final Map<String, Object?> body;

  bool get isSuccess => statusCode >= 200 && statusCode < 300;
}

/// Stateless pure-Dart gateway dispatcher for `polyglot_external_mcp_search`
/// and `polyglot_external_mcp_call` (`PLG-9`).
///
/// Security invariants:
/// 1. Enforces `additionalProperties: false` directly against the declared
///    schema keys of each tool, rejecting any spoofed `bypassPermissions`,
///    `approvalToken`, `sessionId`, `nodeId`, or `plane` argument.
/// 2. Populates [KeyringCallerContext] exclusively from trusted host parameters.
/// 3. Executes at most one host-approved retry when `external_mcp.call` returns
///    `approval_required` (Control Plane `approval.issue` -> Data Plane replay).
final class ExternalMcpGatewayDispatcher {
  const ExternalMcpGatewayDispatcher({
    required this.dataClient,
    this.controlClient,
    this.defaultSearchLimit = kKeyringDefaultSearchLimit,
    this.maxSearchLimit = kKeyringMaxSearchLimit,
  });

  /// Strictly Data-Plane client used for `external_mcp.search` and `external_mcp.call`.
  final KeyringDataPlaneClient dataClient;

  /// Optional Control-Plane client used solely to mint a one-time approval token
  /// via `approval.issue` after the host user explicitly approves a challenge.
  final KeyringControlPlaneClient? controlClient;

  /// Default search result cap when caller omits `limit`.
  final int defaultSearchLimit;

  /// Hard upper bound for `limit` (aligned with `keyring-protocol-v1.schema.json`).
  final int maxSearchLimit;

  static Set<String> _declaredKeysFor(String toolName) {
    for (final tool in buildExternalMcpToolDefinitions()) {
      if (tool['name'] == toolName) {
        final schema = tool['inputSchema']! as Map<String, Object?>;
        final props = schema['properties']! as Map<String, Object?>;
        return props.keys.toSet();
      }
    }
    return const <String>{};
  }

  static final Set<String> _searchAllowedKeys = _declaredKeysFor(
    kToolExternalMcpSearch,
  );
  static final Set<String> _callAllowedKeys = _declaredKeysFor(
    kToolExternalMcpCall,
  );

  /// Dispatches `polyglot_external_mcp_search` over the Keyring Data Plane.
  Future<ExternalMcpDispatchResult> handleSearch({
    required String callerNodeId,
    String? callerSessionId,
    String? callerProviderId,
    bool callerBypassPermissions = false,
    bool callerReadOnly = false,
    required Map<String, Object?> args,
  }) async {
    final unknownErr = _rejectUndeclaredArguments(
      args,
      _searchAllowedKeys,
      kToolExternalMcpSearch,
    );
    if (unknownErr != null) return unknownErr;

    final queryResult = _optionalNonEmptyString(args, 'query');
    if (queryResult.error != null) return queryResult.error!;

    final connectorResult = _optionalNonEmptyString(args, 'connectorId');
    if (connectorResult.error != null) return connectorResult.error!;

    final readOnlyArg = args['readOnlyOnly'];
    if (readOnlyArg != null && readOnlyArg is! bool) {
      return ExternalMcpDispatchResult.codedError(
        HttpStatus.badRequest,
        'invalid_request',
        'Argument "readOnlyOnly" must be a boolean when provided.',
      );
    }

    final effectiveMax = maxSearchLimit < 1 ? 1 : maxSearchLimit;
    final effectiveDefault = defaultSearchLimit.clamp(1, effectiveMax);
    var limit = effectiveDefault;
    if (args.containsKey('limit') && args['limit'] != null) {
      final rawLimit = args['limit'];
      if (rawLimit is! int || rawLimit < 1 || rawLimit > effectiveMax) {
        return ExternalMcpDispatchResult.codedError(
          HttpStatus.badRequest,
          'invalid_request',
          'Argument "limit" must be an integer between 1 and $effectiveMax.',
        );
      }
      limit = rawLimit;
    }

    final caller = _buildCallerContext(
      callerNodeId: callerNodeId,
      callerSessionId: callerSessionId,
      callerProviderId: callerProviderId,
      callerBypassPermissions: callerBypassPermissions,
      callerReadOnly: callerReadOnly,
      requireVerifiedSession: false,
    );
    if (caller.error != null) return caller.error!;

    try {
      final searchRes = await dataClient.searchExternalTools(
        KeyringSearchToolsRequest(
          caller: caller.context!,
          query: queryResult.value,
          connectorId: connectorResult.value,
          readOnlyOnly: callerReadOnly || readOnlyArg == true,
          limit: limit,
        ),
      );
      return ExternalMcpDispatchResult.ok(<String, Object?>{
        'ok': true,
        ...searchRes.toJson(),
      });
    } on KeyringGatewayException catch (err) {
      return _mapGatewayException(err);
    }
  }

  /// Dispatches `polyglot_external_mcp_call` over the Keyring Data Plane with
  /// host-verified [KeyringCallerContext] and single-replay approval handling.
  Future<ExternalMcpDispatchResult> handleCall({
    required String callerNodeId,
    String? callerSessionId,
    String? callerProviderId,
    bool callerBypassPermissions = false,
    bool callerReadOnly = false,
    required Map<String, Object?> args,
    Future<bool> Function(KeyringApprovalChallenge challenge)? requestApproval,
  }) async {
    final unknownErr = _rejectUndeclaredArguments(
      args,
      _callAllowedKeys,
      kToolExternalMcpCall,
    );
    if (unknownErr != null) return unknownErr;

    if (callerReadOnly) {
      return ExternalMcpDispatchResult.codedError(
        HttpStatus.forbidden,
        'read_only_branch_write_denied',
        'Read-only side branches cannot invoke $kToolExternalMcpCall.',
      );
    }

    final connectorId = _requireNonEmptyString(args, 'connectorId');
    if (connectorId.error != null) return connectorId.error!;

    final toolName = _requireNonEmptyString(args, 'toolName');
    if (toolName.error != null) return toolName.error!;

    final rawToolArgs = args['arguments'];
    final Map<String, Object?> toolArgs;
    if (rawToolArgs == null) {
      toolArgs = const <String, Object?>{};
    } else if (rawToolArgs is Map<Object?, Object?>) {
      toolArgs = rawToolArgs.map((k, v) => MapEntry(k.toString(), v));
    } else {
      return ExternalMcpDispatchResult.codedError(
        HttpStatus.badRequest,
        'invalid_request',
        'Argument "arguments" must be a JSON object when provided.',
      );
    }

    final initialCaller = _buildCallerContext(
      callerNodeId: callerNodeId,
      callerSessionId: callerSessionId,
      callerProviderId: callerProviderId,
      callerBypassPermissions: callerBypassPermissions,
      callerReadOnly: callerReadOnly,
      requireVerifiedSession: true,
    );
    if (initialCaller.error != null) return initialCaller.error!;

    final KeyringCallToolOutcome firstOutcome;
    try {
      firstOutcome = await dataClient.callExternalTool(
        caller: initialCaller.context!,
        connectorId: connectorId.value!,
        toolName: toolName.value!,
        arguments: toolArgs,
      );
    } on KeyringGatewayException catch (err) {
      return _mapGatewayException(err);
    }

    switch (firstOutcome) {
      case final KeyringCallToolCompleted completed:
        return _buildCompletedResult(completed);
      case final KeyringCallToolApprovalRequired pending:
        return _handleApprovalChallenge(
          challenge: pending.challenge,
          callerNodeId: callerNodeId,
          callerSessionId: callerSessionId!,
          callerProviderId: callerProviderId,
          callerBypassPermissions: callerBypassPermissions,
          connectorId: connectorId.value!,
          toolName: toolName.value!,
          toolArgs: toolArgs,
          requestApproval: requestApproval,
        );
    }
  }

  Future<ExternalMcpDispatchResult> _handleApprovalChallenge({
    required KeyringApprovalChallenge challenge,
    required String callerNodeId,
    required String callerSessionId,
    String? callerProviderId,
    required bool callerBypassPermissions,
    required String connectorId,
    required String toolName,
    required Map<String, Object?> toolArgs,
    Future<bool> Function(KeyringApprovalChallenge challenge)? requestApproval,
  }) async {
    if (requestApproval == null || controlClient == null) {
      return _buildApprovalRequiredResult(
        challenge,
        reason: 'no interactive host approval handler is configured',
      );
    }

    final approved = await requestApproval(challenge);
    if (!approved) {
      return _buildApprovalRequiredResult(
        challenge,
        reason: 'approval denied by user',
      );
    }

    final String approvalToken;
    try {
      approvalToken = await controlClient!.issueApprovalToken(
        challenge.bindingDigest,
      );
    } on KeyringGatewayException catch (err) {
      return _mapGatewayException(err);
    }

    if (approvalToken.trim().isEmpty) {
      return _buildApprovalRequiredResult(
        challenge,
        reason: 'host Control Plane returned an empty approval token',
      );
    }

    final retryCaller = _buildCallerContext(
      callerNodeId: callerNodeId,
      callerSessionId: callerSessionId,
      callerProviderId: callerProviderId,
      callerBypassPermissions: callerBypassPermissions,
      callerReadOnly: false,
      requireVerifiedSession: true,
      approvalToken: approvalToken.trim(),
    );
    if (retryCaller.error != null) return retryCaller.error!;

    final KeyringCallToolOutcome retryOutcome;
    try {
      retryOutcome = await dataClient.callExternalTool(
        caller: retryCaller.context!,
        connectorId: connectorId,
        toolName: toolName,
        arguments: toolArgs,
      );
    } on KeyringGatewayException catch (err) {
      return _mapGatewayException(err);
    }

    return switch (retryOutcome) {
      final KeyringCallToolCompleted completed => _buildCompletedResult(
        completed,
      ),
      final KeyringCallToolApprovalRequired second =>
        _buildApprovalRequiredResult(
          second.challenge,
          reason: 'approval token was not accepted by the keyring gateway',
        ),
    };
  }

  static ExternalMcpDispatchResult? _rejectUndeclaredArguments(
    Map<String, Object?> args,
    Set<String> allowedKeys,
    String toolName,
  ) {
    final unexpected = args.keys
        .where((key) => !allowedKeys.contains(key))
        .toList()
      ..sort();
    if (unexpected.isEmpty) return null;
    return ExternalMcpDispatchResult.codedError(
      HttpStatus.badRequest,
      'invalid_request',
      'Unexpected argument(s) for $toolName: ${unexpected.join(', ')} '
          '(additionalProperties: false).',
    );
  }

  static ({KeyringCallerContext? context, ExternalMcpDispatchResult? error})
  _buildCallerContext({
    required String callerNodeId,
    String? callerSessionId,
    String? callerProviderId,
    required bool callerBypassPermissions,
    required bool callerReadOnly,
    required bool requireVerifiedSession,
    String? approvalToken,
  }) {
    final trimmedSession = callerSessionId?.trim();
    final hasSession = trimmedSession != null && trimmedSession.isNotEmpty;
    if (!hasSession && requireVerifiedSession) {
      return (
        context: null,
        error: ExternalMcpDispatchResult.codedError(
          HttpStatus.forbidden,
          'missing_caller_session',
          '$kToolExternalMcpCall requires a verified caller sessionId.',
        ),
      );
    }

    final effectiveNodeId = callerNodeId.trim().isEmpty
        ? 'local'
        : callerNodeId.trim();
    final effectiveProvider = callerProviderId?.trim();
    final effectiveBypass = (callerReadOnly || !hasSession)
        ? false
        : callerBypassPermissions;

    return (
      context: KeyringCallerContext(
        nodeId: effectiveNodeId,
        sessionId: hasSession ? trimmedSession : _kUnscopedSearchSessionId,
        providerId: effectiveProvider != null && effectiveProvider.isNotEmpty
            ? effectiveProvider
            : null,
        bypassPermissions: effectiveBypass,
        approvalToken: approvalToken,
      ),
      error: null,
    );
  }

  static ({String? value, ExternalMcpDispatchResult? error})
  _requireNonEmptyString(Map<String, Object?> args, String key) {
    final raw = args[key];
    if (raw is! String || raw.trim().isEmpty) {
      return (
        value: null,
        error: ExternalMcpDispatchResult.codedError(
          HttpStatus.badRequest,
          'invalid_request',
          'Argument "$key" must be a non-empty string.',
        ),
      );
    }
    return (value: raw.trim(), error: null);
  }

  static ({String? value, ExternalMcpDispatchResult? error})
  _optionalNonEmptyString(Map<String, Object?> args, String key) {
    if (!args.containsKey(key) || args[key] == null) {
      return (value: null, error: null);
    }
    final raw = args[key];
    if (raw is! String || raw.trim().isEmpty) {
      return (
        value: null,
        error: ExternalMcpDispatchResult.codedError(
          HttpStatus.badRequest,
          'invalid_request',
          'Argument "$key" must be a non-empty string when provided.',
        ),
      );
    }
    return (value: raw.trim(), error: null);
  }

  static ExternalMcpDispatchResult _buildCompletedResult(
    KeyringCallToolCompleted completed,
  ) => ExternalMcpDispatchResult(
    statusCode: completed.isError ? HttpStatus.badGateway : HttpStatus.ok,
    body: <String, Object?>{
      'ok': !completed.isError,
      'status': 'completed',
      'content': completed.content,
      if (completed.structuredContent != null)
        'structured_content': completed.structuredContent,
      'is_error': completed.isError,
    },
  );

  static ExternalMcpDispatchResult _buildApprovalRequiredResult(
    KeyringApprovalChallenge challenge, {
    String? reason,
  }) {
    final detail = reason?.trim();
    final message = (detail != null && detail.isNotEmpty)
        ? 'approval required before invoking '
              '${challenge.connectorId}/${challenge.toolName}: $detail'
        : 'approval required before invoking '
              '${challenge.connectorId}/${challenge.toolName}: '
              '${challenge.summary}';
    return ExternalMcpDispatchResult.codedError(
      HttpStatus.forbidden,
      'approval_required',
      message,
      extra: <String, Object?>{'challenge': challenge.toJson()},
    );
  }

  static ExternalMcpDispatchResult _mapGatewayException(
    KeyringGatewayException err,
  ) {
    final code = err.code.trim().isEmpty ? 'upstream_error' : err.code.trim();
    final statusCode = switch (code) {
      'auth_required' => HttpStatus.unauthorized,
      'policy_denied' ||
      'approval_required' ||
      'plane_forbidden' => HttpStatus.forbidden,
      'connector_not_found' || 'tool_not_found' => HttpStatus.notFound,
      'invalid_request' || 'unsafe_endpoint' => HttpStatus.badRequest,
      'vault_unavailable' ||
      'vault_crypto_error' ||
      'vault_storage_error' => HttpStatus.serviceUnavailable,
      'not_implemented' => HttpStatus.notImplemented,
      'oauth_error' || 'upstream_error' => HttpStatus.badGateway,
      _ => HttpStatus.badGateway,
    };
    final sanitized = err.message.replaceAll(RegExp(r'[\r\n]+'), ' ').trim();
    return ExternalMcpDispatchResult.codedError(
      statusCode,
      code,
      sanitized.isEmpty ? 'keyring data plane error ($code)' : sanitized,
    );
  }
}
