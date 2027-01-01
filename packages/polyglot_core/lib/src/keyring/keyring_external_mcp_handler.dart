import 'dart:async';
import 'dart:io';

import 'package:meta/meta.dart';

import 'keyring_client.dart';
import 'keyring_protocol_types.dart';

/// Canonical MCP tool name for bounded on-demand external MCP tool search (`PLG-8`).
const String kToolExternalMcpSearch = 'polyglot_external_mcp_search';

/// Canonical MCP tool name for last-hop external MCP tool execution (`PLG-8`).
const String kToolExternalMcpCall = 'polyglot_external_mcp_call';

/// Canonical MCP tool name for non-secret external MCP connector configuration (`PLG-9`).
const String kToolExternalMcpConfigure = 'polyglot_external_mcp_configure';

/// Concise `initialize.instructions` addendum matching `polyglot-acpd` `PLG-8` / `PLG-9`.
const String kExternalMcpAdditionalInstructions =
    'External MCP Connectors (Two-Step On-Demand Flow):\n'
    '- External connector catalogs are NOT preloaded into context.\n'
    '- Step 1: Call `$kToolExternalMcpSearch` with a concise `query` or '
    '`connectorId` to discover matching tools and inspect their `inputSchema`.\n'
    '- Step 2: Call `$kToolExternalMcpCall` with `connectorId`, `toolName`, and '
    'schema-compliant `arguments`. Credentials stay inside the local keyring; '
    'non-read-only tools follow host approval and connector policy.\n'
    '- Setup: Call `$kToolExternalMcpConfigure` to add or update non-secret '
    'connector settings (never pass API keys or tokens); the user completes '
    'OAuth 2.1 sign-in or enters the API key in External MCP Settings.';

/// Fallback non-empty `CallerContext.sessionId` permitted strictly for
/// read-only discovery (`external_mcp.search`) outside a session-scoped route.
const String _kUnscopedSearchSessionId = 'unscoped';

/// Builds the 3 canonical `PLG-8` / `PLG-9` external MCP tool definitions
/// matching `polyglot-acpd/crates/acpd-core/src/mcp/extensions.rs` verbatim.
///
/// All schemas enforce `additionalProperties: false` and omit secret, caller
/// identity, or privilege fields (`apiKey`, `nodeId`, `sessionId`,
/// `bypassPermissions`, `approvalToken`, `plane`) so untrusted agent inputs
/// cannot handle credentials or spoof host state.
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
    <String, Object?>{
      'name': kToolExternalMcpConfigure,
      'description':
          'Create or update a non-secret external MCP connector configuration '
          'in the local keyring gateway. Never accepts API keys or OAuth '
          'tokens; after configuration, the user clicks Authorize or enters '
          'an API key in External MCP Settings. High-risk updates to an '
          'existing connector (endpointUrl, authMode, or policy) always '
          'require explicit user confirmation.',
      'annotations': const <String, Object?>{
        'readOnlyHint': false,
        'destructiveHint': false,
        'idempotentHint': true,
        'openWorldHint': false,
      },
      'inputSchema': const <String, Object?>{
        'type': 'object',
        'required': <String>['id', 'name', 'endpointUrl', 'authMode'],
        'additionalProperties': false,
        'properties': <String, Object?>{
          'id': <String, Object?>{
            'type': 'string',
            'minLength': 1,
            'description':
                'Stable connector identifier without whitespace (e.g. '
                '"acme-issues").',
          },
          'name': <String, Object?>{
            'type': 'string',
            'minLength': 1,
            'description':
                'Human-readable display name shown in External MCP Settings.',
          },
          'endpointUrl': <String, Object?>{
            'type': 'string',
            'minLength': 1,
            'description':
                'Remote MCP Streamable HTTP endpoint URL (e.g. '
                '"https://mcp.example.com/v1").',
          },
          'authMode': <String, Object?>{
            'type': 'string',
            'enum': <String>['oauth21', 'api_key'],
            'description':
                'Authentication mode ("oauth21" or "api_key"). Secrets are '
                'never accepted by this tool.',
          },
          'policy': <String, Object?>{
            'type': 'string',
            'enum': <String>['standard', 'read_only'],
            'description':
                'Optional permission policy ("standard" or "read_only"). '
                'Defaults to "standard" for new connectors and preserves the '
                'existing policy when omitted on updates.',
          },
          'oauthScopes': <String, Object?>{
            'type': 'array',
            'items': <String, Object?>{'type': 'string', 'minLength': 1},
            'description':
                'Optional explicit OAuth scopes requested during OAuth 2.1 '
                'authorization.',
          },
          'apiKeyHeaderName': <String, Object?>{
            'type': 'string',
            'minLength': 1,
            'description':
                'Optional custom HTTP header name for "api_key" mode '
                '(defaults to "Authorization").',
          },
          'apiKeyPrefix': <String, Object?>{
            'type': 'string',
            'description':
                'Optional header value prefix for "api_key" mode (e.g. '
                '"Bearer " or "Token "); trailing whitespace is preserved.',
          },
          'staticClientId': <String, Object?>{
            'type': 'string',
            'minLength': 1,
            'description':
                'Optional pre-registered static OAuth client_id for servers '
                'without RFC 7591 dynamic client registration.',
          },
        },
      },
    },
  ];
}

/// Secret-free confirmation challenge emitted when
/// `polyglot_external_mcp_configure` requires explicit human approval (`PLG-9`).
///
/// Origin: `PLG-9` Scheme A connector configuration safety gate.
/// Invariant: Never embeds API keys or OAuth tokens; always required when
/// `callerBypassPermissions == false` or when modifying an existing connector's
/// `endpointUrl`, `authMode`, or `policy`.
@immutable
final class KeyringConfigureApprovalChallenge {
  const KeyringConfigureApprovalChallenge({
    required this.isUpdate,
    required this.connectorId,
    required this.name,
    required this.endpointUrl,
    this.previousEndpointUrl,
    required this.authMode,
    this.previousAuthMode,
    required this.policy,
    this.previousPolicy,
    required this.credentialsWillBeInvalidated,
    required this.summary,
  });

  /// `true` when mutating an existing connector; `false` when creating one.
  final bool isUpdate;

  /// Target connector identifier.
  final String connectorId;

  /// Proposed display name.
  final String name;

  /// Proposed remote MCP Streamable HTTP endpoint URL.
  final String endpointUrl;

  /// Previous endpoint URL when [isUpdate] is `true`.
  final String? previousEndpointUrl;

  /// Proposed authentication mode.
  final KeyringAuthMode authMode;

  /// Previous authentication mode when [isUpdate] is `true`.
  final KeyringAuthMode? previousAuthMode;

  /// Effective permission policy that will be written.
  final KeyringPermissionPolicy policy;

  /// Previous permission policy when [isUpdate] is `true`.
  final KeyringPermissionPolicy? previousPolicy;

  /// Whether existing encrypted credentials will be purged by this update.
  final bool credentialsWillBeInvalidated;

  /// Secret-free human-readable summary shown in host confirmation UI.
  final String summary;

  Map<String, Object?> toJson() => <String, Object?>{
    'isUpdate': isUpdate,
    'connectorId': connectorId,
    'name': name,
    'endpointUrl': endpointUrl,
    if (previousEndpointUrl != null) 'previousEndpointUrl': previousEndpointUrl,
    'authMode': authMode.wireValue,
    if (previousAuthMode != null)
      'previousAuthMode': previousAuthMode!.wireValue,
    'policy': policy.wireValue,
    if (previousPolicy != null) 'previousPolicy': previousPolicy!.wireValue,
    'credentialsWillBeInvalidated': credentialsWillBeInvalidated,
    'summary': summary,
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is KeyringConfigureApprovalChallenge &&
          other.isUpdate == isUpdate &&
          other.connectorId == connectorId &&
          other.name == name &&
          other.endpointUrl == endpointUrl &&
          other.previousEndpointUrl == previousEndpointUrl &&
          other.authMode == authMode &&
          other.previousAuthMode == previousAuthMode &&
          other.policy == policy &&
          other.previousPolicy == previousPolicy &&
          other.credentialsWillBeInvalidated == credentialsWillBeInvalidated &&
          other.summary == summary;

  @override
  int get hashCode => Object.hash(
    isUpdate,
    connectorId,
    name,
    endpointUrl,
    previousEndpointUrl,
    authMode,
    previousAuthMode,
    policy,
    previousPolicy,
    credentialsWillBeInvalidated,
    summary,
  );

  @override
  String toString() =>
      'KeyringConfigureApprovalChallenge(isUpdate: $isUpdate, '
      'connectorId: $connectorId, endpointUrl: $endpointUrl, '
      'authMode: ${authMode.wireValue}, policy: ${policy.wireValue}, '
      'credentialsWillBeInvalidated: $credentialsWillBeInvalidated)';
}

/// Callback requesting interactive user confirmation before applying a
/// challenged `polyglot_external_mcp_configure` write (`PLG-9`).
typedef ExternalMcpConfigureApprovalCallback =
    Future<bool> Function(KeyringConfigureApprovalChallenge challenge);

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

/// Stateless pure-Dart gateway dispatcher for `polyglot_external_mcp_search`,
/// `polyglot_external_mcp_call`, and `polyglot_external_mcp_configure` (`PLG-9`).
///
/// Security invariants:
/// 1. Enforces `additionalProperties: false` directly against the declared
///    schema keys of each tool, rejecting any secret (`apiKey`) or spoofed
///    `bypassPermissions`, `approvalToken`, `sessionId`, `nodeId`, or `plane`
///    argument.
/// 2. Populates [KeyringCallerContext] exclusively from trusted host parameters.
/// 3. Executes at most one host-approved retry when `external_mcp.call` returns
///    `approval_required` (Control Plane `approval.issue` -> Data Plane replay).
/// 4. Enforces Scheme A on `configure`: high-risk updates (`endpointUrl`,
///    `authMode`, or `policy`) always require explicit user confirmation even
///    when `callerBypassPermissions == true`, and omitted `policy` on updates
///    preserves the existing connector policy.
final class ExternalMcpGatewayDispatcher {
  const ExternalMcpGatewayDispatcher({
    required this.dataClient,
    this.controlClient,
    this.onConfigured,
    this.defaultSearchLimit = kKeyringDefaultSearchLimit,
    this.maxSearchLimit = kKeyringMaxSearchLimit,
  });

  /// Strictly Data-Plane client used for `external_mcp.search` and `external_mcp.call`.
  final KeyringDataPlaneClient dataClient;

  /// Optional Control-Plane client used to mint one-time approval tokens via
  /// `approval.issue` and persist non-secret connector definitions via
  /// `connector.list` / `connector.upsert`.
  final KeyringControlPlaneClient? controlClient;

  /// Optional host callback fired after `polyglot_external_mcp_configure`
  /// persists a connector so host UIs immediately refresh their connector list.
  final FutureOr<void> Function()? onConfigured;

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
  static final Set<String> _configureAllowedKeys = _declaredKeysFor(
    kToolExternalMcpConfigure,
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

  /// Dispatches `polyglot_external_mcp_configure` using Scheme A safety rules:
  /// - Strictly rejects undeclared arguments (including `apiKey`,
  ///   `bypassPermissions`, `approvalToken`, `nodeId`, `sessionId`, `plane`).
  /// - Denies read-only branches and calls without a verified session (`403`).
  /// - Creates new connectors directly when `callerBypassPermissions == true`,
  ///   or via [requestConfigureApproval] when `false`.
  /// - Preserves existing `policy` when omitted on update, and ALWAYS requires
  ///   [requestConfigureApproval] for high-risk updates (`endpointUrl`,
  ///   `authMode`, or `policy`) even when `callerBypassPermissions == true`.
  /// - Preserves trailing whitespace in non-empty `apiKeyPrefix` values (e.g.
  ///   `"Token "` or `"Bearer "`).
  Future<ExternalMcpDispatchResult> handleConfigure({
    required String callerNodeId,
    String? callerSessionId,
    String? callerProviderId,
    bool callerBypassPermissions = false,
    bool callerReadOnly = false,
    required Map<String, Object?> args,
    ExternalMcpConfigureApprovalCallback? requestConfigureApproval,
  }) async {
    final unknownErr = _rejectUndeclaredArguments(
      args,
      _configureAllowedKeys,
      kToolExternalMcpConfigure,
    );
    if (unknownErr != null) return unknownErr;

    if (callerReadOnly) {
      return ExternalMcpDispatchResult.codedError(
        HttpStatus.forbidden,
        'read_only_branch_write_denied',
        'Read-only side branches cannot invoke $kToolExternalMcpConfigure.',
      );
    }

    final caller = _buildCallerContext(
      callerNodeId: callerNodeId,
      callerSessionId: callerSessionId,
      callerProviderId: callerProviderId,
      callerBypassPermissions: callerBypassPermissions,
      callerReadOnly: callerReadOnly,
      requireVerifiedSession: true,
      toolName: kToolExternalMcpConfigure,
    );
    if (caller.error != null) return caller.error!;

    final rawId = args['id'];
    if (rawId is! String || rawId.isEmpty || RegExp(r'\s').hasMatch(rawId)) {
      return ExternalMcpDispatchResult.codedError(
        HttpStatus.badRequest,
        'invalid_request',
        'Argument "id" must be a non-empty string without whitespace.',
      );
    }
    final id = rawId;

    final nameResult = _requireNonEmptyString(args, 'name');
    if (nameResult.error != null) return nameResult.error!;
    final name = nameResult.value!;

    final endpointResult = _requireNonEmptyString(args, 'endpointUrl');
    if (endpointResult.error != null) return endpointResult.error!;
    final endpointUrl = endpointResult.value!;
    final parsedEndpoint = Uri.tryParse(endpointUrl);
    if (parsedEndpoint == null ||
        (parsedEndpoint.scheme != 'https' && parsedEndpoint.scheme != 'http') ||
        parsedEndpoint.host.isEmpty) {
      return ExternalMcpDispatchResult.codedError(
        HttpStatus.badRequest,
        'invalid_request',
        'Argument "endpointUrl" must be a valid http:// or https:// URL.',
      );
    }

    final KeyringAuthMode authMode;
    try {
      authMode = KeyringAuthMode.fromWire(args['authMode']);
    } on FormatException {
      return ExternalMcpDispatchResult.codedError(
        HttpStatus.badRequest,
        'invalid_request',
        'Argument "authMode" must be "oauth21" or "api_key".',
      );
    }

    KeyringPermissionPolicy? explicitPolicy;
    if (args.containsKey('policy') && args['policy'] != null) {
      try {
        explicitPolicy = KeyringPermissionPolicy.fromWire(args['policy']);
      } on FormatException {
        return ExternalMcpDispatchResult.codedError(
          HttpStatus.badRequest,
          'invalid_request',
          'Argument "policy" must be "standard" or "read_only" when provided.',
        );
      }
    }

    final hasOauthScopes = args.containsKey('oauthScopes');
    final oauthScopesResult = _optionalStringListArg(args, 'oauthScopes');
    if (oauthScopesResult.error != null) return oauthScopesResult.error!;

    final hasApiKeyHeaderName = args.containsKey('apiKeyHeaderName');
    final apiKeyHeaderNameResult = _optionalNonEmptyString(
      args,
      'apiKeyHeaderName',
    );
    if (apiKeyHeaderNameResult.error != null) {
      return apiKeyHeaderNameResult.error!;
    }

    final hasApiKeyPrefix = args.containsKey('apiKeyPrefix');
    final apiKeyPrefixResult = _optionalApiKeyPrefix(args, 'apiKeyPrefix');
    if (apiKeyPrefixResult.error != null) return apiKeyPrefixResult.error!;

    final hasStaticClientId = args.containsKey('staticClientId');
    final staticClientIdResult = _optionalNonEmptyString(
      args,
      'staticClientId',
    );
    if (staticClientIdResult.error != null) {
      return staticClientIdResult.error!;
    }

    final control = controlClient;
    if (control == null) {
      return ExternalMcpDispatchResult.codedError(
        HttpStatus.notImplemented,
        'configure_not_supported',
        '$kToolExternalMcpConfigure requires a host Control Plane keyring client.',
      );
    }

    final List<KeyringConnectorSummary> connectors;
    try {
      connectors = await control.listConnectors();
    } on KeyringGatewayException catch (err) {
      return _mapGatewayException(err);
    }

    KeyringConnectorSummary? existing;
    for (final item in connectors) {
      if (item.config.id == id) {
        existing = item;
        break;
      }
    }

    final isUpdate = existing != null;
    final effectivePolicy =
        explicitPolicy ??
        (existing?.config.policy ?? KeyringPermissionPolicy.standard);

    final bool endpointChanged;
    final bool authModeChanged;
    final bool policyChanged;
    final bool credentialsWillBeInvalidated;
    final bool highRiskUpdate;
    if (existing != null) {
      endpointChanged =
          _normalizeEndpointUrl(existing.config.endpointUrl) !=
          _normalizeEndpointUrl(endpointUrl);
      authModeChanged = existing.config.authMode != authMode;
      policyChanged = existing.config.policy != effectivePolicy;
      credentialsWillBeInvalidated = endpointChanged || authModeChanged;
      highRiskUpdate = endpointChanged || authModeChanged || policyChanged;
    } else {
      endpointChanged = false;
      authModeChanged = false;
      policyChanged = false;
      credentialsWillBeInvalidated = false;
      highRiskUpdate = false;
    }

    final requiresApproval =
        highRiskUpdate || !caller.context!.bypassPermissions;
    if (requiresApproval) {
      final challenge = KeyringConfigureApprovalChallenge(
        isUpdate: isUpdate,
        connectorId: id,
        name: name,
        endpointUrl: endpointUrl,
        previousEndpointUrl: existing?.config.endpointUrl,
        authMode: authMode,
        previousAuthMode: existing?.config.authMode,
        policy: effectivePolicy,
        previousPolicy: existing?.config.policy,
        credentialsWillBeInvalidated: credentialsWillBeInvalidated,
        summary: _buildConfigureApprovalSummary(
          isUpdate: isUpdate,
          connectorId: id,
          name: name,
          endpointUrl: endpointUrl,
          previousEndpointUrl: existing?.config.endpointUrl,
          authMode: authMode,
          previousAuthMode: existing?.config.authMode,
          policy: effectivePolicy,
          previousPolicy: existing?.config.policy,
          endpointChanged: endpointChanged,
          authModeChanged: authModeChanged,
          policyChanged: policyChanged,
          credentialsWillBeInvalidated: credentialsWillBeInvalidated,
        ),
      );
      if (requestConfigureApproval == null) {
        return _buildConfigureApprovalRequiredResult(
          challenge,
          reason: 'no interactive host approval handler is configured',
        );
      }
      final approved = await requestConfigureApproval(challenge);
      if (!approved) {
        return _buildConfigureApprovalRequiredResult(
          challenge,
          reason: 'approval denied by user',
        );
      }
    }

    final preserveExistingAuthSpecific =
        existing != null && existing.config.authMode == authMode;
    final effectiveOauthScopes = hasOauthScopes
        ? (oauthScopesResult.value ?? const <String>[])
        : (preserveExistingAuthSpecific
              ? existing.config.oauthScopes
              : const <String>[]);
    final effectiveStaticClientId = hasStaticClientId
        ? staticClientIdResult.value
        : (preserveExistingAuthSpecific
              ? existing.config.staticClientId
              : null);
    final effectiveApiKeyHeaderName = hasApiKeyHeaderName
        ? apiKeyHeaderNameResult.value
        : (preserveExistingAuthSpecific
              ? existing.config.apiKeyHeaderName
              : null);
    final effectiveApiKeyPrefix = hasApiKeyPrefix
        ? apiKeyPrefixResult.value
        : (preserveExistingAuthSpecific ? existing.config.apiKeyPrefix : null);

    final KeyringUpsertConnectorResult upsertResult;
    try {
      upsertResult = await control.upsertConnector(
        KeyringUpsertConnectorRequest(
          id: id,
          name: name,
          endpointUrl: endpointUrl,
          authMode: authMode,
          policy: effectivePolicy,
          oauthScopes: authMode == KeyringAuthMode.oauth21
              ? effectiveOauthScopes
              : const <String>[],
          staticClientId: authMode == KeyringAuthMode.oauth21
              ? effectiveStaticClientId
              : null,
          apiKeyHeaderName: authMode == KeyringAuthMode.apiKey
              ? effectiveApiKeyHeaderName
              : null,
          apiKeyPrefix: authMode == KeyringAuthMode.apiKey
              ? effectiveApiKeyPrefix
              : null,
        ),
      );
    } on KeyringGatewayException catch (err) {
      return _mapGatewayException(err);
    }

    if (onConfigured != null) {
      try {
        await onConfigured!();
      } catch (_) {
        // Keep a successful keyring write authoritative if host UI refresh fails.
      }
    }

    final configured = upsertResult.connector;
    final nextStep = switch (configured.config.authMode) {
      KeyringAuthMode.oauth21 =>
        configured.authStatus == KeyringAuthStatus.authorized ||
                configured.authStatus == KeyringAuthStatus.refreshable
            ? 'Connector configuration saved. Existing OAuth credentials remain active; manage or sync tools in External MCP Settings.'
            : 'Open External MCP Settings and click "Authorize" for "${configured.config.name}" to complete OAuth 2.1 sign-in.',
      KeyringAuthMode.apiKey =>
        configured.authStatus == KeyringAuthStatus.authorized
            ? 'Connector configuration saved. Existing API key remains active; manage or sync tools in External MCP Settings.'
            : 'Open External MCP Settings and click "Set API Key" for "${configured.config.name}" to store your encrypted API key.',
    };

    return ExternalMcpDispatchResult.ok(<String, Object?>{
      'ok': true,
      'action': isUpdate ? 'updated' : 'created',
      'created': !isUpdate,
      'updated': isUpdate,
      'connector': configured.toJson(),
      'credentialsInvalidated': upsertResult.credentialsInvalidated,
      'nextStep': nextStep,
    });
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
    String toolName = kToolExternalMcpCall,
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
          '$toolName requires a verified caller sessionId.',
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

  static ({List<String>? value, ExternalMcpDispatchResult? error})
  _optionalStringListArg(Map<String, Object?> args, String key) {
    if (!args.containsKey(key) || args[key] == null) {
      return (value: null, error: null);
    }
    final raw = args[key];
    if (raw is! List<Object?>) {
      return (
        value: null,
        error: ExternalMcpDispatchResult.codedError(
          HttpStatus.badRequest,
          'invalid_request',
          'Argument "$key" must be an array of non-empty strings when provided.',
        ),
      );
    }
    final out = <String>[];
    for (final item in raw) {
      if (item is! String || item.trim().isEmpty) {
        return (
          value: null,
          error: ExternalMcpDispatchResult.codedError(
            HttpStatus.badRequest,
            'invalid_request',
            'Each item in "$key" must be a non-empty string.',
          ),
        );
      }
      out.add(item.trim());
    }
    return (value: out, error: null);
  }

  /// Validates optional `apiKeyPrefix` while preserving meaningful trailing
  /// whitespace on non-empty prefixes (e.g. `"Token "` or `"Bearer "`).
  static ({String? value, ExternalMcpDispatchResult? error})
  _optionalApiKeyPrefix(Map<String, Object?> args, String key) {
    if (!args.containsKey(key) || args[key] == null) {
      return (value: null, error: null);
    }
    final raw = args[key];
    if (raw is! String) {
      return (
        value: null,
        error: ExternalMcpDispatchResult.codedError(
          HttpStatus.badRequest,
          'invalid_request',
          'Argument "$key" must be a string when provided.',
        ),
      );
    }
    if (raw.isNotEmpty && raw.trim().isEmpty) {
      return (
        value: null,
        error: ExternalMcpDispatchResult.codedError(
          HttpStatus.badRequest,
          'invalid_request',
          'Argument "$key" must not consist solely of whitespace.',
        ),
      );
    }
    return (value: raw, error: null);
  }

  /// Normalizes an HTTP(S) endpoint URL for high-risk change detection,
  /// matching Rust `url::Url` canonicalization (lowercased scheme/host,
  /// default port stripped, empty path normalized to `/`, path case preserved).
  static String _normalizeEndpointUrl(String raw) {
    final trimmed = raw.trim();
    final uri = Uri.tryParse(trimmed);
    if (uri == null || uri.scheme.isEmpty || uri.host.isEmpty) {
      return trimmed;
    }
    final scheme = uri.scheme.toLowerCase();
    final host = uri.host.toLowerCase();
    final isDefaultPort =
        !uri.hasPort ||
        (scheme == 'https' && uri.port == 443) ||
        (scheme == 'http' && uri.port == 80);
    final portSegment = isDefaultPort ? '' : ':${uri.port}';
    final path = uri.path.isEmpty ? '/' : uri.path;
    final querySegment = uri.hasQuery ? '?${uri.query}' : '';
    final formattedHost = host.contains(':') ? '[$host]' : host;
    return '$scheme://$formattedHost$portSegment$path$querySegment';
  }

  static String _buildConfigureApprovalSummary({
    required bool isUpdate,
    required String connectorId,
    required String name,
    required String endpointUrl,
    required String? previousEndpointUrl,
    required KeyringAuthMode authMode,
    required KeyringAuthMode? previousAuthMode,
    required KeyringPermissionPolicy policy,
    required KeyringPermissionPolicy? previousPolicy,
    required bool endpointChanged,
    required bool authModeChanged,
    required bool policyChanged,
    required bool credentialsWillBeInvalidated,
  }) {
    if (!isUpdate) {
      return 'Add external MCP connector "$name" ($connectorId) at $endpointUrl '
          '(auth: ${authMode.wireValue}, policy: ${policy.wireValue}).';
    }
    final changes = <String>[
      if (endpointChanged) 'endpointUrl: $previousEndpointUrl -> $endpointUrl',
      if (authModeChanged)
        'authMode: ${previousAuthMode?.wireValue} -> ${authMode.wireValue}',
      if (policyChanged)
        'policy: ${previousPolicy?.wireValue} -> ${policy.wireValue}',
    ];
    final detail = changes.isEmpty
        ? 'metadata update for "$name" ($connectorId)'
        : changes.join('; ');
    final invalidationNote = credentialsWillBeInvalidated
        ? ' Stored credentials will be invalidated and require re-authorization.'
        : '';
    return 'Update external MCP connector "$name" ($connectorId): '
        '$detail.$invalidationNote';
  }

  static ExternalMcpDispatchResult _buildConfigureApprovalRequiredResult(
    KeyringConfigureApprovalChallenge challenge, {
    String? reason,
  }) {
    final detail = reason?.trim();
    final message = (detail != null && detail.isNotEmpty)
        ? 'approval required before configuring connector '
              '"${challenge.connectorId}": $detail (${challenge.summary})'
        : 'approval required before configuring connector '
              '"${challenge.connectorId}": ${challenge.summary}';
    return ExternalMcpDispatchResult.codedError(
      HttpStatus.forbidden,
      'approval_required',
      message,
      extra: <String, Object?>{'challenge': challenge.toJson()},
    );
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
