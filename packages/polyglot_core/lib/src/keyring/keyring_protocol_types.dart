import 'package:meta/meta.dart';

/// Wire protocol version pinned by `spec/keyring-protocol-v1.schema.json`.
const int kKeyringProtocolVersion = 1;

/// Default number of tool descriptors returned by `external_mcp.search` when
/// the caller omits `limit` (matches `KeyringConfig::default_search_limit`).
const int kKeyringDefaultSearchLimit = 10;

/// Hard upper bound for `external_mcp.search.limit` (matches
/// `spec/keyring-protocol-v1.schema.json` `SearchToolsPayload.limit.maximum`).
const int kKeyringMaxSearchLimit = 100;

/// Maximum wire JSON frame/body size in bytes (1 MiB), matching
/// `keyring-daemon`'s `MAX_HTTP_BODY_BYTES` and `MAX_NDJSON_FRAME_BYTES`.
const int kKeyringMaxFrameBytes = 1024 * 1024;

/// Strict authorization plane selector enforced at every RPC boundary.
///
/// Origin: `polyglot-keyring` `ADR 0001` Section 4 two-plane isolation.
/// Invariant: Host UI/control ops execute strictly on [control]; agent tool
/// discovery and invocation execute strictly on [data].
enum KeyringRpcPlane {
  control('control'),
  data('data');

  const KeyringRpcPlane(this.wireValue);

  /// Exact wire token serialized in `WireRequest.plane`.
  final String wireValue;

  /// Parses an exact wire plane token; throws [FormatException] on mismatch.
  static KeyringRpcPlane fromWire(Object? raw) => switch (raw) {
    'control' => KeyringRpcPlane.control,
    'data' => KeyringRpcPlane.data,
    _ => throw FormatException('Invalid keyring RPC plane: $raw'),
  };
}

/// Authorization mode configured for an external MCP connector.
///
/// Origin: `PLG-7` / `keyring-protocol-v1.schema.json` `$defs/AuthMode`.
/// Invariant: Written only via Host Control Plane `connector.upsert`.
enum KeyringAuthMode {
  oauth21('oauth21'),
  apiKey('api_key');

  const KeyringAuthMode(this.wireValue);

  /// Exact wire value (`"oauth21"` or `"api_key"`).
  final String wireValue;

  /// Parses an exact wire auth mode; throws [FormatException] on mismatch.
  static KeyringAuthMode fromWire(Object? raw) => switch (raw) {
    'oauth21' => KeyringAuthMode.oauth21,
    'api_key' => KeyringAuthMode.apiKey,
    _ => throw FormatException('Invalid keyring authMode: $raw'),
  };
}

/// Derived authorization health of a connector (never carries secret material).
///
/// Origin: `PLG-7` / `PLG-9` Control Plane `ConnectorSummary.authStatus`.
/// Invariant: Authored strictly by `polyglot-keyring` from vault metadata.
enum KeyringAuthStatus {
  unauthenticated('unauthenticated'),
  authorized('authorized'),
  refreshable('refreshable'),
  needsReauth('needs_reauth');

  const KeyringAuthStatus(this.wireValue);

  /// Exact wire value (`snake_case`).
  final String wireValue;

  /// Parses an exact wire auth status; throws [FormatException] on mismatch.
  static KeyringAuthStatus fromWire(Object? raw) => switch (raw) {
    'unauthenticated' => KeyringAuthStatus.unauthenticated,
    'authorized' => KeyringAuthStatus.authorized,
    'refreshable' => KeyringAuthStatus.refreshable,
    'needs_reauth' => KeyringAuthStatus.needsReauth,
    _ => throw FormatException('Invalid keyring authStatus: $raw'),
  };
}

/// Two-tier write-protection policy configured per external MCP connector.
///
/// Origin: `ADR 0001` Section 4 / `keyring-protocol-v1.schema.json`.
/// Invariant: [readOnly] rejects all non-read-only tools even when
/// `CallerContext.bypassPermissions == true`.
enum KeyringPermissionPolicy {
  standard('standard'),
  readOnly('read_only');

  const KeyringPermissionPolicy(this.wireValue);

  /// Exact wire value (`"standard"` or `"read_only"`).
  final String wireValue;

  /// Parses an exact wire policy; throws [FormatException] on mismatch.
  static KeyringPermissionPolicy fromWire(Object? raw) => switch (raw) {
    'standard' => KeyringPermissionPolicy.standard,
    'read_only' => KeyringPermissionPolicy.readOnly,
    _ => throw FormatException('Invalid keyring permission policy: $raw'),
  };
}

/// Hardware or OS root-key security tier reported by `vault.status`.
///
/// Origin: `ADR 0001` Section 2 fail-closed transparency for Host UI.
/// Invariant: Authored strictly by `keyring-platform` / FFI host.
enum KeyringSecurityLevel {
  windowsDpapi('windows_dpapi'),
  macosKeychain('macos_keychain'),
  androidStrongbox('android_strongbox'),
  androidTee('android_tee'),
  linuxSecretService('linux_secret_service'),
  ephemeralTest('ephemeral_test');

  const KeyringSecurityLevel(this.wireValue);

  /// Exact wire value (`snake_case`).
  final String wireValue;

  /// Parses an exact wire security level; throws [FormatException] on mismatch.
  static KeyringSecurityLevel fromWire(Object? raw) => switch (raw) {
    'windows_dpapi' => KeyringSecurityLevel.windowsDpapi,
    'macos_keychain' => KeyringSecurityLevel.macosKeychain,
    'android_strongbox' => KeyringSecurityLevel.androidStrongbox,
    'android_tee' => KeyringSecurityLevel.androidTee,
    'linux_secret_service' => KeyringSecurityLevel.linuxSecretService,
    'ephemeral_test' => KeyringSecurityLevel.ephemeralTest,
    _ => throw FormatException('Invalid keyring securityLevel: $raw'),
  };
}

/// Lifecycle state of an interactive OAuth 2.1 authorization transaction.
///
/// Origin: `PLG-7` `connector.oauth_status`.
enum KeyringOAuthFlowStatus {
  pending('pending'),
  completed('completed'),
  failed('failed');

  const KeyringOAuthFlowStatus(this.wireValue);

  /// Exact wire value (`"pending"`, `"completed"`, or `"failed"`).
  final String wireValue;

  /// Parses an exact wire OAuth status; throws [FormatException] on mismatch.
  static KeyringOAuthFlowStatus fromWire(Object? raw) => switch (raw) {
    'pending' => KeyringOAuthFlowStatus.pending,
    'completed' => KeyringOAuthFlowStatus.completed,
    'failed' => KeyringOAuthFlowStatus.failed,
    _ => throw FormatException('Invalid keyring OAuth status: $raw'),
  };
}

/// Secret-safe structured wire error returned when `WireResponse.ok == false`.
///
/// Origin: `polyglot-keyring` `protocol::WireError`.
/// Invariant: Never embeds plaintext tokens, API keys, or client secrets.
@immutable
final class KeyringWireError {
  const KeyringWireError({required this.code, required this.message});

  factory KeyringWireError.fromJson(Map<Object?, Object?> json) =>
      KeyringWireError(
        code: _requireString(json, 'code'),
        message: _requireString(json, 'message'),
      );

  /// Stable snake_case machine-readable error code (e.g. `auth_required`,
  /// `policy_denied`, `vault_unavailable`, `plane_forbidden`).
  final String code;

  /// Non-secret human-readable diagnostic message.
  final String message;

  Map<String, Object?> toJson() => <String, Object?>{
    'code': code,
    'message': message,
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is KeyringWireError &&
          other.code == code &&
          other.message == message;

  @override
  int get hashCode => Object.hash(code, message);

  @override
  String toString() => 'KeyringWireError($code: $message)';
}

/// Exception raised by [KeyringGatewayClient] transports when the gateway
/// returns a structured error or when transport-level validation fails.
///
/// Origin: `PLG-9` shared Dart Keyring client layer.
/// Invariant: Error payloads never include bearer tokens or API keys.
final class KeyringGatewayException implements Exception {
  const KeyringGatewayException(this.error);

  KeyringGatewayException.coded(String code, String message)
    : error = KeyringWireError(code: code, message: message);

  /// Structured wire or client error details.
  final KeyringWireError error;

  String get code => error.code;
  String get message => error.message;

  @override
  String toString() => 'KeyringGatewayException(${error.code}: ${error.message})';
}

/// Vault readiness and root trust backend report returned by `vault.status`.
///
/// Origin: `polyglot-keyring` `protocol::VaultStatus`.
/// Invariant: Read-only report authored by the active OS `RootKeyProvider`.
@immutable
final class KeyringVaultStatus {
  const KeyringVaultStatus({
    required this.backendId,
    required this.securityLevel,
    required this.keyId,
    required this.connectorCount,
  });

  factory KeyringVaultStatus.fromJson(Map<Object?, Object?> json) =>
      KeyringVaultStatus(
        backendId: _requireString(json, 'backendId'),
        securityLevel: KeyringSecurityLevel.fromWire(json['securityLevel']),
        keyId: _requireString(json, 'keyId'),
        connectorCount: _requireInt(json, 'connectorCount'),
      );

  /// Stable identifier of the active root key provider backend.
  final String backendId;

  /// Hardware or OS security tier backing the local KEK.
  final KeyringSecurityLevel securityLevel;

  /// Active local KEK generation fingerprint identifier.
  final String keyId;

  /// Total configured connectors currently stored in the local vault.
  final int connectorCount;

  Map<String, Object?> toJson() => <String, Object?>{
    'backendId': backendId,
    'securityLevel': securityLevel.wireValue,
    'keyId': keyId,
    'connectorCount': connectorCount,
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is KeyringVaultStatus &&
          other.backendId == backendId &&
          other.securityLevel == securityLevel &&
          other.keyId == keyId &&
          other.connectorCount == connectorCount;

  @override
  int get hashCode =>
      Object.hash(backendId, securityLevel, keyId, connectorCount);
}

/// Non-secret connector configuration visible on the Host Control Plane.
///
/// Origin: `polyglot-keyring` `protocol::ConnectorConfig`.
/// Invariant: Gateway exclusively owns [credentialEpoch], [createdAt], and
/// [updatedAt]; endpoint URL changes advance [credentialEpoch] and invalidate
/// prior credentials.
@immutable
final class KeyringConnectorConfig {
  KeyringConnectorConfig({
    required this.id,
    required this.name,
    required this.endpointUrl,
    required this.authMode,
    required this.policy,
    this.apiKeyHeaderName,
    this.apiKeyPrefix,
    List<String> oauthScopes = const <String>[],
    this.staticClientId,
    required this.credentialEpoch,
    required this.createdAt,
    required this.updatedAt,
  }) : oauthScopes = List<String>.unmodifiable(oauthScopes);

  factory KeyringConnectorConfig.fromJson(Map<Object?, Object?> json) =>
      KeyringConnectorConfig(
        id: _requireString(json, 'id'),
        name: _requireString(json, 'name'),
        endpointUrl: _requireString(json, 'endpointUrl'),
        authMode: KeyringAuthMode.fromWire(json['authMode']),
        policy: json.containsKey('policy')
            ? KeyringPermissionPolicy.fromWire(json['policy'])
            : KeyringPermissionPolicy.standard,
        apiKeyHeaderName: _optionalString(json, 'apiKeyHeaderName'),
        apiKeyPrefix: _optionalString(json, 'apiKeyPrefix'),
        oauthScopes: _optionalStringList(json, 'oauthScopes'),
        staticClientId: _optionalString(json, 'staticClientId'),
        credentialEpoch: _requireInt(json, 'credentialEpoch'),
        createdAt: _requireDateTime(json, 'createdAt'),
        updatedAt: _requireDateTime(json, 'updatedAt'),
      );

  /// Stable connector slug unique within the local vault.
  final String id;

  /// Human-readable display name shown in Desktop and Mobile UIs.
  final String name;

  /// Canonical remote MCP Streamable HTTP endpoint URL bound into GCM AAD.
  final String endpointUrl;

  /// Configured authentication mode (`oauth21` or `api_key`).
  final KeyringAuthMode authMode;

  /// Two-tier permission gate policy (`standard` or `read_only`).
  final KeyringPermissionPolicy policy;

  /// Optional custom HTTP header name for `api_key` mode.
  final String? apiKeyHeaderName;

  /// Optional header value prefix for `api_key` mode.
  final String? apiKeyPrefix;

  /// Optional explicit OAuth scopes requested during authorization.
  final List<String> oauthScopes;

  /// Optional static OAuth `client_id` for servers without RFC 7591 DCR.
  final String? staticClientId;

  /// Monotonic epoch incremented on endpoint changes or revocation.
  final int credentialEpoch;

  /// UTC timestamp when the connector was initially created.
  final DateTime createdAt;

  /// UTC timestamp of the last configuration or policy update.
  final DateTime updatedAt;

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'name': name,
    'endpointUrl': endpointUrl,
    'authMode': authMode.wireValue,
    'policy': policy.wireValue,
    if (apiKeyHeaderName != null) 'apiKeyHeaderName': apiKeyHeaderName,
    if (apiKeyPrefix != null) 'apiKeyPrefix': apiKeyPrefix,
    if (oauthScopes.isNotEmpty) 'oauthScopes': oauthScopes,
    if (staticClientId != null) 'staticClientId': staticClientId,
    'credentialEpoch': credentialEpoch,
    'createdAt': createdAt.toUtc().toIso8601String(),
    'updatedAt': updatedAt.toUtc().toIso8601String(),
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is KeyringConnectorConfig &&
          other.id == id &&
          other.name == name &&
          other.endpointUrl == endpointUrl &&
          other.authMode == authMode &&
          other.policy == policy &&
          other.apiKeyHeaderName == apiKeyHeaderName &&
          other.apiKeyPrefix == apiKeyPrefix &&
          _listEquals(other.oauthScopes, oauthScopes) &&
          other.staticClientId == staticClientId &&
          other.credentialEpoch == credentialEpoch &&
          other.createdAt == createdAt &&
          other.updatedAt == updatedAt;

  @override
  int get hashCode => Object.hash(
    id,
    name,
    endpointUrl,
    authMode,
    policy,
    apiKeyHeaderName,
    apiKeyPrefix,
    Object.hashAll(oauthScopes),
    staticClientId,
    credentialEpoch,
    createdAt,
    updatedAt,
  );
}

/// Public secret-free summary of a connector returned on the Control Plane.
///
/// Origin: `polyglot-keyring` `protocol::ConnectorSummary`.
/// Invariant: Never contains token literals or API keys.
@immutable
final class KeyringConnectorSummary {
  const KeyringConnectorSummary({
    required this.config,
    required this.authStatus,
    this.expiresAt,
    required this.cachedToolCount,
  });

  factory KeyringConnectorSummary.fromJson(Map<Object?, Object?> json) =>
      KeyringConnectorSummary(
        config: KeyringConnectorConfig.fromJson(_requireMap(json, 'config')),
        authStatus: KeyringAuthStatus.fromWire(json['authStatus']),
        expiresAt: _optionalDateTime(json, 'expiresAt'),
        cachedToolCount: _requireInt(json, 'cachedToolCount'),
      );

  /// Non-secret connector configuration.
  final KeyringConnectorConfig config;

  /// Derived authorization state.
  final KeyringAuthStatus authStatus;

  /// Optional UTC access token expiry timestamp (non-secret OAuth metadata).
  final DateTime? expiresAt;

  /// Number of tools currently cached in the local catalog for this connector.
  final int cachedToolCount;

  Map<String, Object?> toJson() => <String, Object?>{
    'config': config.toJson(),
    'authStatus': authStatus.wireValue,
    if (expiresAt != null) 'expiresAt': expiresAt!.toUtc().toIso8601String(),
    'cachedToolCount': cachedToolCount,
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is KeyringConnectorSummary &&
          other.config == config &&
          other.authStatus == authStatus &&
          other.expiresAt == expiresAt &&
          other.cachedToolCount == cachedToolCount;

  @override
  int get hashCode =>
      Object.hash(config, authStatus, expiresAt, cachedToolCount);
}

/// Request payload for Control Plane `connector.upsert`.
///
/// Origin: `spec/keyring-protocol-v1.schema.json` `$defs/UpsertConnectorPayload`.
/// Invariant: Strictly contains non-secret configuration fields; API keys are
/// installed separately via `connector.set_api_key`.
@immutable
final class KeyringUpsertConnectorRequest {
  KeyringUpsertConnectorRequest({
    required this.id,
    required this.name,
    required this.endpointUrl,
    required this.authMode,
    this.policy = KeyringPermissionPolicy.standard,
    this.apiKeyHeaderName,
    this.apiKeyPrefix,
    List<String> oauthScopes = const <String>[],
    this.staticClientId,
  }) : oauthScopes = List<String>.unmodifiable(oauthScopes);

  /// Stable connector slug/identifier.
  final String id;

  /// Human-readable display name.
  final String name;

  /// Remote MCP Streamable HTTP endpoint URL.
  final String endpointUrl;

  /// Configured authentication mode (`oauth21` or `api_key`).
  final KeyringAuthMode authMode;

  /// Two-tier permission gate policy (defaults to `standard`).
  final KeyringPermissionPolicy policy;

  /// Optional custom HTTP header name for `api_key` mode.
  final String? apiKeyHeaderName;

  /// Optional header value prefix for `api_key` mode.
  final String? apiKeyPrefix;

  /// Optional explicit OAuth scopes.
  final List<String> oauthScopes;

  /// Optional pre-registered static OAuth `client_id`.
  final String? staticClientId;

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'name': name,
    'endpointUrl': endpointUrl,
    'authMode': authMode.wireValue,
    'policy': policy.wireValue,
    if (apiKeyHeaderName != null && apiKeyHeaderName!.isNotEmpty)
      'apiKeyHeaderName': apiKeyHeaderName,
    if (apiKeyPrefix != null) 'apiKeyPrefix': apiKeyPrefix,
    if (oauthScopes.isNotEmpty) 'oauthScopes': oauthScopes,
    if (staticClientId != null && staticClientId!.isNotEmpty)
      'staticClientId': staticClientId,
  };
}

/// Outcome of Control Plane `connector.upsert`.
///
/// Origin: `polyglot-keyring` `protocol::UpsertConnectorResult`.
/// Invariant: [credentialsInvalidated] is `true` whenever `endpointUrl` or
/// `authMode` changed and prior encrypted credentials were purged.
@immutable
final class KeyringUpsertConnectorResult {
  const KeyringUpsertConnectorResult({
    required this.connector,
    required this.credentialsInvalidated,
  });

  factory KeyringUpsertConnectorResult.fromJson(Map<Object?, Object?> json) =>
      KeyringUpsertConnectorResult(
        connector: KeyringConnectorSummary.fromJson(
          _requireMap(json, 'connector'),
        ),
        credentialsInvalidated: _requireBool(json, 'credentialsInvalidated'),
      );

  /// Updated connector summary.
  final KeyringConnectorSummary connector;

  /// Whether prior stored credentials were invalidated due to an endpoint or
  /// auth-mode change.
  final bool credentialsInvalidated;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is KeyringUpsertConnectorResult &&
          other.connector == connector &&
          other.credentialsInvalidated == credentialsInvalidated;

  @override
  int get hashCode => Object.hash(connector, credentialsInvalidated);
}

/// Result returned by Control Plane `connector.start_oauth`.
///
/// Origin: `polyglot-keyring` `protocol::OAuthStartResult`.
/// Invariant: Host opens [authorizeUrl] in the system browser / Custom Tab and
/// polls `connector.oauth_status` with [state].
@immutable
final class KeyringOAuthStartResult {
  const KeyringOAuthStartResult({
    required this.connectorId,
    required this.authorizeUrl,
    required this.redirectUri,
    required this.state,
  });

  factory KeyringOAuthStartResult.fromJson(Map<Object?, Object?> json) =>
      KeyringOAuthStartResult(
        connectorId: _requireString(json, 'connectorId'),
        authorizeUrl: _requireString(json, 'authorizeUrl'),
        redirectUri: _requireString(json, 'redirectUri'),
        state: _requireString(json, 'state'),
      );

  /// Target connector identifier.
  final String connectorId;

  /// Authorization URL with PKCE S256 challenge, `state`, and RFC 8707 `resource`.
  final String authorizeUrl;

  /// Ephemeral loopback redirect URI listening for the OAuth callback.
  final String redirectUri;

  /// Opaque CSRF correlation token for polling `connector.oauth_status`.
  final String state;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is KeyringOAuthStartResult &&
          other.connectorId == connectorId &&
          other.authorizeUrl == authorizeUrl &&
          other.redirectUri == redirectUri &&
          other.state == state;

  @override
  int get hashCode => Object.hash(connectorId, authorizeUrl, redirectUri, state);
}

/// Status report returned by Control Plane `connector.oauth_status`.
///
/// Origin: `polyglot-keyring` `gateway::OAuthStatusResult`.
/// Invariant: Contains [connector] when [status] is `completed` and secret-safe
/// [error] when [status] is `failed`.
@immutable
final class KeyringOAuthStatusResult {
  const KeyringOAuthStatusResult({
    required this.state,
    required this.connectorId,
    required this.status,
    this.connector,
    this.error,
  });

  factory KeyringOAuthStatusResult.fromJson(Map<Object?, Object?> json) {
    final rawConnector = json['connector'];
    final rawError = json['error'];
    return KeyringOAuthStatusResult(
      state: _requireString(json, 'state'),
      connectorId: _requireString(json, 'connectorId'),
      status: KeyringOAuthFlowStatus.fromWire(json['status']),
      connector: rawConnector == null
          ? null
          : KeyringConnectorSummary.fromJson(_asMap(rawConnector, 'connector')),
      error: rawError == null
          ? null
          : KeyringWireError.fromJson(_asMap(rawError, 'error')),
    );
  }

  /// Opaque CSRF `state` identifying the OAuth transaction.
  final String state;

  /// Target connector identifier.
  final String connectorId;

  /// Transaction lifecycle state (`pending`, `completed`, or `failed`).
  final KeyringOAuthFlowStatus status;

  /// Updated connector summary when [status] is [KeyringOAuthFlowStatus.completed].
  final KeyringConnectorSummary? connector;

  /// Secret-safe error when [status] is [KeyringOAuthFlowStatus.failed].
  final KeyringWireError? error;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is KeyringOAuthStatusResult &&
          other.state == state &&
          other.connectorId == connectorId &&
          other.status == status &&
          other.connector == connector &&
          other.error == error;

  @override
  int get hashCode => Object.hash(state, connectorId, status, connector, error);
}

/// Honest outcome of Control Plane `connector.revoke` (true RFC 7009 revocation).
///
/// Origin: `polyglot-keyring` `protocol::RevokeOutcome`.
/// Invariant: Distinguishes guaranteed local destruction ([localCleared]) from
/// upstream RFC 7009 revocation ([remoteRevoked]).
@immutable
final class KeyringRevokeOutcome {
  const KeyringRevokeOutcome({
    required this.connectorId,
    required this.localCleared,
    required this.remoteRevoked,
    this.remoteNote,
  });

  factory KeyringRevokeOutcome.fromJson(Map<Object?, Object?> json) =>
      KeyringRevokeOutcome(
        connectorId: _requireString(json, 'connectorId'),
        localCleared: _requireBool(json, 'localCleared'),
        remoteRevoked: _requireBool(json, 'remoteRevoked'),
        remoteNote: _optionalString(json, 'remoteNote'),
      );

  /// Connector identifier whose credentials were revoked.
  final String connectorId;

  /// Always `true` once local ciphertext and tool cache are destroyed.
  final bool localCleared;

  /// `true` if upstream RFC 7009 revocation succeeded.
  final bool remoteRevoked;

  /// Optional non-secret diagnostic explaining why [remoteRevoked] is `false`.
  final String? remoteNote;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is KeyringRevokeOutcome &&
          other.connectorId == connectorId &&
          other.localCleared == localCleared &&
          other.remoteRevoked == remoteRevoked &&
          other.remoteNote == remoteNote;

  @override
  int get hashCode =>
      Object.hash(connectorId, localCleared, remoteRevoked, remoteNote);
}

/// Result returned by Control Plane `connector.delete`.
///
/// Origin: `polyglot-keyring` `gateway::DeleteConnectorResult`.
/// Invariant: Reports both local deletion and prior RFC 7009 remote revocation.
@immutable
final class KeyringDeleteConnectorResult {
  const KeyringDeleteConnectorResult({
    required this.connectorId,
    required this.deleted,
    required this.remoteRevoked,
    this.remoteNote,
  });

  factory KeyringDeleteConnectorResult.fromJson(Map<Object?, Object?> json) =>
      KeyringDeleteConnectorResult(
        connectorId: _requireString(json, 'connectorId'),
        deleted: _requireBool(json, 'deleted'),
        remoteRevoked: _requireBool(json, 'remoteRevoked'),
        remoteNote: _optionalString(json, 'remoteNote'),
      );

  /// Target connector identifier.
  final String connectorId;

  /// `true` if the connector existed and was removed locally.
  final bool deleted;

  /// `true` if upstream RFC 7009 revocation succeeded prior to deletion.
  final bool remoteRevoked;

  /// Optional non-secret diagnostic when [remoteRevoked] is `false`.
  final String? remoteNote;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is KeyringDeleteConnectorResult &&
          other.connectorId == connectorId &&
          other.deleted == deleted &&
          other.remoteRevoked == remoteRevoked &&
          other.remoteNote == remoteNote;

  @override
  int get hashCode =>
      Object.hash(connectorId, deleted, remoteRevoked, remoteNote);
}

/// MCP 2025-06-18 tool annotations subset consumed by the two-tier permission gate.
///
/// Origin: `polyglot-keyring` `protocol::ToolAnnotations`.
@immutable
final class KeyringToolAnnotations {
  const KeyringToolAnnotations({
    this.readOnlyHint,
    this.destructiveHint,
    this.idempotentHint,
    this.openWorldHint,
  });

  factory KeyringToolAnnotations.fromJson(Map<Object?, Object?> json) =>
      KeyringToolAnnotations(
        readOnlyHint: _optionalBool(json, 'readOnlyHint'),
        destructiveHint: _optionalBool(json, 'destructiveHint'),
        idempotentHint: _optionalBool(json, 'idempotentHint'),
        openWorldHint: _optionalBool(json, 'openWorldHint'),
      );

  /// When `true`, the tool does not modify external state and bypasses approval.
  final bool? readOnlyHint;

  /// When `true`, the tool may perform destructive mutations.
  final bool? destructiveHint;

  /// When `true`, repeated invocations with identical arguments are idempotent.
  final bool? idempotentHint;

  /// When `true`, the tool interacts with external open-world entities.
  final bool? openWorldHint;

  Map<String, Object?> toJson() => <String, Object?>{
    if (readOnlyHint != null) 'readOnlyHint': readOnlyHint,
    if (destructiveHint != null) 'destructiveHint': destructiveHint,
    if (idempotentHint != null) 'idempotentHint': idempotentHint,
    if (openWorldHint != null) 'openWorldHint': openWorldHint,
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is KeyringToolAnnotations &&
          other.readOnlyHint == readOnlyHint &&
          other.destructiveHint == destructiveHint &&
          other.idempotentHint == idempotentHint &&
          other.openWorldHint == openWorldHint;

  @override
  int get hashCode => Object.hash(
    readOnlyHint,
    destructiveHint,
    idempotentHint,
    openWorldHint,
  );
}

/// Compact external MCP tool descriptor cached locally by `polyglot-keyring`.
///
/// Origin: `polyglot-keyring` `protocol::ToolDescriptor`.
@immutable
final class KeyringToolDescriptor {
  KeyringToolDescriptor({
    required this.connectorId,
    required this.connectorName,
    required this.name,
    this.description,
    required Map<String, Object?> inputSchema,
    this.annotations = const KeyringToolAnnotations(),
  }) : inputSchema = Map<String, Object?>.unmodifiable(inputSchema);

  factory KeyringToolDescriptor.fromJson(Map<Object?, Object?> json) {
    final rawSchema = json['inputSchema'];
    final schema = rawSchema is Map<Object?, Object?>
        ? rawSchema.cast<String, Object?>()
        : throw FormatException(
            'Expected JSON object for inputSchema in ToolDescriptor',
          );
    final rawAnnotations = json['annotations'];
    return KeyringToolDescriptor(
      connectorId: _requireString(json, 'connectorId'),
      connectorName: _requireString(json, 'connectorName'),
      name: _requireString(json, 'name'),
      description: _optionalString(json, 'description'),
      inputSchema: schema,
      annotations: rawAnnotations == null
          ? const KeyringToolAnnotations()
          : KeyringToolAnnotations.fromJson(
              _asMap(rawAnnotations, 'annotations'),
            ),
    );
  }

  /// Owning connector identifier.
  final String connectorId;

  /// Owning connector display name.
  final String connectorName;

  /// Exact upstream MCP tool name.
  final String name;

  /// Optional concise tool description.
  final String? description;

  /// JSON Schema for tool input arguments.
  final Map<String, Object?> inputSchema;

  /// MCP tool annotations used by the permission gate.
  final KeyringToolAnnotations annotations;

  Map<String, Object?> toJson() => <String, Object?>{
    'connectorId': connectorId,
    'connectorName': connectorName,
    'name': name,
    if (description != null) 'description': description,
    'inputSchema': inputSchema,
    'annotations': annotations.toJson(),
  };
}

/// Result returned by Control Plane `connector.sync_catalog`.
///
/// Origin: `polyglot-keyring` `gateway::dispatch_control_op` (`connector.sync_catalog`).
@immutable
final class KeyringSyncCatalogResult {
  KeyringSyncCatalogResult({
    required this.connectorId,
    required this.toolCount,
    required List<KeyringToolDescriptor> tools,
  }) : tools = List<KeyringToolDescriptor>.unmodifiable(tools);

  factory KeyringSyncCatalogResult.fromJson(Map<Object?, Object?> json) {
    final rawTools = _requireList(json, 'tools');
    return KeyringSyncCatalogResult(
      connectorId: _requireString(json, 'connectorId'),
      toolCount: _requireInt(json, 'toolCount'),
      tools: rawTools
          .map((item) => KeyringToolDescriptor.fromJson(_asMap(item, 'tools[]')))
          .toList(growable: false),
    );
  }

  /// Synchronized connector identifier.
  final String connectorId;

  /// Total tools cached from upstream `tools/list`.
  final int toolCount;

  /// Cached tool descriptors returned from upstream `tools/list`.
  final List<KeyringToolDescriptor> tools;
}

/// Trusted caller audit and permission context forwarded on Data Plane RPCs.
///
/// Origin: `spec/keyring-protocol-v1.schema.json` `$defs/CallerContext`.
/// Invariant: [bypassPermissions] and [approvalToken] MUST be authored solely
/// by trusted host session/approval state — never from untrusted agent args.
@immutable
final class KeyringCallerContext {
  const KeyringCallerContext({
    required this.nodeId,
    required this.sessionId,
    this.providerId,
    this.bypassPermissions = false,
    this.approvalToken,
  });

  /// Originating Polyglot node/device identifier.
  final String nodeId;

  /// Verified originating Polyglot session identifier.
  final String sessionId;

  /// Optional ACP provider identifier.
  final String? providerId;

  /// Host-verified session bypass-permissions flag.
  final bool bypassPermissions;

  /// Optional single-use approval token minted via Control Plane `approval.issue`.
  final String? approvalToken;

  Map<String, Object?> toJson() => <String, Object?>{
    'nodeId': nodeId,
    'sessionId': sessionId,
    if (providerId != null && providerId!.isNotEmpty) 'providerId': providerId,
    'bypassPermissions': bypassPermissions,
    if (approvalToken != null && approvalToken!.isNotEmpty)
      'approvalToken': approvalToken,
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is KeyringCallerContext &&
          other.nodeId == nodeId &&
          other.sessionId == sessionId &&
          other.providerId == providerId &&
          other.bypassPermissions == bypassPermissions &&
          other.approvalToken == approvalToken;

  @override
  int get hashCode =>
      Object.hash(nodeId, sessionId, providerId, bypassPermissions, approvalToken);

  @override
  String toString() =>
      'KeyringCallerContext(nodeId: $nodeId, sessionId: $sessionId, '
      'providerId: $providerId, bypassPermissions: $bypassPermissions, '
      'approvalToken: ${approvalToken == null ? 'null' : '[REDACTED]'})';
}

/// Request payload for Data Plane `external_mcp.search`.
///
/// Origin: `spec/keyring-protocol-v1.schema.json` `$defs/SearchToolsPayload`.
@immutable
final class KeyringSearchToolsRequest {
  const KeyringSearchToolsRequest({
    required this.caller,
    this.query,
    this.connectorId,
    this.readOnlyOnly = false,
    this.limit,
  });

  /// Server-verified caller identity and permission context.
  final KeyringCallerContext caller;

  /// Optional free-text search query.
  final String? query;

  /// Optional single-connector filter.
  final String? connectorId;

  /// When `true`, returns only tools declaring `readOnlyHint == true`.
  final bool readOnlyOnly;

  /// Optional result limit (`1..=100`).
  final int? limit;

  Map<String, Object?> toJson() => <String, Object?>{
    'caller': caller.toJson(),
    if (query != null && query!.isNotEmpty) 'query': query,
    if (connectorId != null && connectorId!.isNotEmpty)
      'connectorId': connectorId,
    'readOnlyOnly': readOnlyOnly,
    if (limit != null) 'limit': limit,
  };
}

/// Response payload for Data Plane `external_mcp.search`.
///
/// Origin: `polyglot-keyring` `protocol::SearchToolsResponse`.
@immutable
final class KeyringSearchToolsResult {
  KeyringSearchToolsResult({
    required List<KeyringToolDescriptor> tools,
    required this.totalMatched,
    List<String> connectorsNeedingAuth = const <String>[],
  }) : tools = List<KeyringToolDescriptor>.unmodifiable(tools),
       connectorsNeedingAuth = List<String>.unmodifiable(connectorsNeedingAuth);

  factory KeyringSearchToolsResult.fromJson(Map<Object?, Object?> json) {
    final rawTools = _requireList(json, 'tools');
    return KeyringSearchToolsResult(
      tools: rawTools
          .map((item) => KeyringToolDescriptor.fromJson(_asMap(item, 'tools[]')))
          .toList(growable: false),
      totalMatched: _requireInt(json, 'totalMatched'),
      connectorsNeedingAuth: _optionalStringList(json, 'connectorsNeedingAuth'),
    );
  }

  /// Ranked matching external tool descriptors.
  final List<KeyringToolDescriptor> tools;

  /// Total match count before [limit] truncation.
  final int totalMatched;

  /// Connector IDs matching the filter that still require user authorization.
  final List<String> connectorsNeedingAuth;

  Map<String, Object?> toJson() => <String, Object?>{
    'tools': tools.map((t) => t.toJson()).toList(growable: false),
    'totalMatched': totalMatched,
    if (connectorsNeedingAuth.isNotEmpty)
      'connectorsNeedingAuth': connectorsNeedingAuth,
  };
}

/// Structured approval challenge returned when a non-read-only tool requires
/// human confirmation under `standard` policy.
///
/// Origin: `polyglot-keyring` `protocol::ApprovalChallenge` (`ADR 0001` Section 4).
/// Invariant: All five fields—including boolean [destructive]—are strictly
/// required on the wire; missing or mistyped fields fail closed.
@immutable
final class KeyringApprovalChallenge {
  const KeyringApprovalChallenge({
    required this.connectorId,
    required this.toolName,
    required this.destructive,
    required this.summary,
    required this.bindingDigest,
  });

  factory KeyringApprovalChallenge.fromJson(Map<Object?, Object?> json) =>
      KeyringApprovalChallenge(
        connectorId: _requireString(json, 'connectorId'),
        toolName: _requireString(json, 'toolName'),
        destructive: _requireBool(json, 'destructive'),
        summary: _requireString(json, 'summary'),
        bindingDigest: _requireString(json, 'bindingDigest'),
      );

  /// Target external connector identifier.
  final String connectorId;

  /// Target upstream MCP tool name.
  final String toolName;

  /// Required indicator of whether the tool advertised `destructiveHint == true`.
  final bool destructive;

  /// Human-readable, secret-free summary shown in the host approval card.
  final String summary;

  /// Deterministic binding digest tying approval to
  /// `(sessionId, connectorId, toolName, arguments)`.
  final String bindingDigest;

  Map<String, Object?> toJson() => <String, Object?>{
    'connectorId': connectorId,
    'toolName': toolName,
    'destructive': destructive,
    'summary': summary,
    'bindingDigest': bindingDigest,
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is KeyringApprovalChallenge &&
          other.connectorId == connectorId &&
          other.toolName == toolName &&
          other.destructive == destructive &&
          other.summary == summary &&
          other.bindingDigest == bindingDigest;

  @override
  int get hashCode =>
      Object.hash(connectorId, toolName, destructive, summary, bindingDigest);
}

/// Discriminated union outcome of Data Plane `external_mcp.call`.
///
/// Origin: `polyglot-keyring` `protocol::CallToolOutcome` (`#[serde(tag = "status", rename_all = "snake_case")]`).
/// Invariant: Variant fields on [KeyringCallToolCompleted] use exact snake_case
/// (`is_error`, `structured_content`) with no speculative camelCase fallback.
@immutable
sealed class KeyringCallToolOutcome {
  const KeyringCallToolOutcome();

  /// Parses an exact wire `CallToolOutcome` JSON object; throws [FormatException]
  /// on unknown status tag or malformed/missing required fields.
  factory KeyringCallToolOutcome.fromJson(Map<Object?, Object?> json) {
    final status = _requireString(json, 'status');
    return switch (status) {
      'completed' => KeyringCallToolCompleted.fromJson(json),
      'approval_required' => KeyringCallToolApprovalRequired.fromJson(json),
      _ => throw FormatException(
        'Unknown CallToolOutcome status "$status" (expected "completed" or "approval_required")',
      ),
    };
  }

  Map<String, Object?> toJson();
}

/// Upstream MCP tool execution completed and returned content blocks.
///
/// Origin: `polyglot-keyring` `CallToolOutcome::Completed`.
/// Invariant: Wire keys are strictly `status: "completed"`, `content`,
/// `structured_content` (optional), and `is_error` (boolean, defaults `false`).
@immutable
final class KeyringCallToolCompleted extends KeyringCallToolOutcome {
  KeyringCallToolCompleted({
    required List<Object?> content,
    this.structuredContent,
    this.isError = false,
  }) : content = List<Object?>.unmodifiable(content);

  factory KeyringCallToolCompleted.fromJson(Map<Object?, Object?> json) {
    final status = _requireString(json, 'status');
    if (status != 'completed') {
      throw FormatException('Expected status "completed", got "$status"');
    }
    final rawContent = _requireList(json, 'content');
    final rawIsError = json['is_error'];
    final isError = switch (rawIsError) {
      null => false,
      final bool value => value,
      _ => throw FormatException(
        'Expected boolean for snake_case field "is_error", got ${rawIsError.runtimeType}',
      ),
    };
    return KeyringCallToolCompleted(
      content: rawContent,
      structuredContent: json['structured_content'],
      isError: isError,
    );
  }

  /// MCP `content` blocks returned by the upstream server.
  final List<Object?> content;

  /// Optional MCP `structured_content` payload (`snake_case` wire field).
  final Object? structuredContent;

  /// Whether the upstream MCP tool marked the result as an error (`is_error`).
  final bool isError;

  @override
  Map<String, Object?> toJson() => <String, Object?>{
    'status': 'completed',
    'content': content,
    if (structuredContent != null) 'structured_content': structuredContent,
    'is_error': isError,
  };
}

/// Tool execution was paused by the permission gate pending human confirmation.
///
/// Origin: `polyglot-keyring` `CallToolOutcome::ApprovalRequired`.
@immutable
final class KeyringCallToolApprovalRequired extends KeyringCallToolOutcome {
  const KeyringCallToolApprovalRequired({required this.challenge});

  factory KeyringCallToolApprovalRequired.fromJson(Map<Object?, Object?> json) {
    final status = _requireString(json, 'status');
    if (status != 'approval_required') {
      throw FormatException(
        'Expected status "approval_required", got "$status"',
      );
    }
    return KeyringCallToolApprovalRequired(
      challenge: KeyringApprovalChallenge.fromJson(
        _requireMap(json, 'challenge'),
      ),
    );
  }

  /// Structured approval challenge rendered in the host UI.
  final KeyringApprovalChallenge challenge;

  @override
  Map<String, Object?> toJson() => <String, Object?>{
    'status': 'approval_required',
    'challenge': challenge.toJson(),
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is KeyringCallToolApprovalRequired && other.challenge == challenge;

  @override
  int get hashCode => challenge.hashCode;
}

/// Top-level `keyring-protocol-v1` wire request envelope.
///
/// Origin: `spec/keyring-protocol-v1.schema.json`.
@immutable
final class KeyringWireRequest {
  const KeyringWireRequest({
    this.version = kKeyringProtocolVersion,
    this.id,
    required this.plane,
    required this.op,
    required this.payload,
  });

  /// Wire protocol version (pinned to `1`).
  final int version;

  /// Optional correlation identifier echoed in [KeyringWireResponse.id].
  final String? id;

  /// Strict target authorization plane (`control` or `data`).
  final KeyringRpcPlane plane;

  /// Canonical operation name within [plane].
  final String op;

  /// Operation-specific JSON object payload.
  final Map<String, Object?> payload;

  Map<String, Object?> toJson() => <String, Object?>{
    'version': version,
    if (id != null && id!.isNotEmpty) 'id': id,
    'plane': plane.wireValue,
    'op': op,
    'payload': payload,
  };
}

/// Top-level `keyring-protocol-v1` wire response envelope.
///
/// Origin: `polyglot-keyring` `protocol::WireResponse`.
@immutable
final class KeyringWireResponse {
  const KeyringWireResponse({
    required this.version,
    this.id,
    required this.ok,
    this.result,
    this.error,
  });

  factory KeyringWireResponse.fromJson(Map<Object?, Object?> json) {
    final version = _requireInt(json, 'version');
    if (version != kKeyringProtocolVersion) {
      throw FormatException(
        'Unsupported keyring wire protocol version: expected $kKeyringProtocolVersion, got $version',
      );
    }
    final rawError = json['error'];
    return KeyringWireResponse(
      version: version,
      id: _optionalString(json, 'id'),
      ok: _requireBool(json, 'ok'),
      result: json['result'],
      error: rawError == null
          ? null
          : KeyringWireError.fromJson(_asMap(rawError, 'error')),
    );
  }

  /// Protocol version (must equal [kKeyringProtocolVersion]).
  final int version;

  /// Echoed request correlation identifier when present.
  final String? id;

  /// `true` on success; `false` on structured [error].
  final bool ok;

  /// Operation result payload when [ok] is `true`.
  final Object? result;

  /// Structured secret-safe error payload when [ok] is `false`.
  final KeyringWireError? error;
}

// -----------------------------------------------------------------------------
// Strict first-party JSON parsing helpers (fail-closed, zero speculative alias)
// -----------------------------------------------------------------------------

String _requireString(Map<Object?, Object?> json, String key) {
  final value = json[key];
  if (value is String) return value;
  throw FormatException(
    'Missing or invalid string field "$key" (got ${value.runtimeType})',
  );
}

String? _optionalString(Map<Object?, Object?> json, String key) {
  final value = json[key];
  if (value == null) return null;
  if (value is String) return value;
  throw FormatException(
    'Invalid optional string field "$key" (got ${value.runtimeType})',
  );
}

bool _requireBool(Map<Object?, Object?> json, String key) {
  final value = json[key];
  if (value is bool) return value;
  throw FormatException(
    'Missing or invalid boolean field "$key" (got ${value.runtimeType})',
  );
}

bool? _optionalBool(Map<Object?, Object?> json, String key) {
  final value = json[key];
  if (value == null) return null;
  if (value is bool) return value;
  throw FormatException(
    'Invalid optional boolean field "$key" (got ${value.runtimeType})',
  );
}

int _requireInt(Map<Object?, Object?> json, String key) {
  final value = json[key];
  if (value is int) return value;
  throw FormatException(
    'Missing or invalid integer field "$key" (got ${value.runtimeType})',
  );
}

DateTime _requireDateTime(Map<Object?, Object?> json, String key) {
  final raw = _requireString(json, key);
  return DateTime.parse(raw).toUtc();
}

DateTime? _optionalDateTime(Map<Object?, Object?> json, String key) {
  final raw = _optionalString(json, key);
  if (raw == null || raw.isEmpty) return null;
  return DateTime.parse(raw).toUtc();
}

List<String> _optionalStringList(Map<Object?, Object?> json, String key) {
  final value = json[key];
  if (value == null) return const <String>[];
  if (value is! List<Object?>) {
    throw FormatException(
      'Invalid string list field "$key" (got ${value.runtimeType})',
    );
  }
  final out = <String>[];
  for (final item in value) {
    if (item is! String) {
      throw FormatException(
        'Expected string element in "$key" (got ${item.runtimeType})',
      );
    }
    out.add(item);
  }
  return out;
}

List<Object?> _requireList(Map<Object?, Object?> json, String key) {
  final value = json[key];
  if (value is List<Object?>) return value;
  throw FormatException(
    'Missing or invalid list field "$key" (got ${value.runtimeType})',
  );
}

Map<Object?, Object?> _requireMap(Map<Object?, Object?> json, String key) =>
    _asMap(json[key], key);

Map<Object?, Object?> _asMap(Object? value, String label) {
  if (value is Map<Object?, Object?>) return value;
  throw FormatException(
    'Missing or invalid object field "$label" (got ${value.runtimeType})',
  );
}

bool _listEquals<T>(List<T> a, List<T> b) {
  if (identical(a, b)) return true;
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
