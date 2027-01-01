import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:meta/meta.dart';

import 'keyring_protocol_types.dart';

/// Default end-to-end RPC timeout covering local IPC plus remote MCP upstream
/// execution and OAuth token refresh (aligned with `polyglot-acpd`
/// `ExternalMcpBridgeConfig::request_timeout` and `KeyringConfig::http_timeout`).
const Duration kDefaultKeyringRequestTimeout = Duration(seconds: 30);

/// Transport bounds shared by [LoopbackHttpKeyringClient] and [UdsKeyringClient].
///
/// Origin: `PLG-9` / `ADR 0001` bounded-frame and timeout invariants.
@immutable
final class KeyringClientConfig {
  const KeyringClientConfig({
    this.requestTimeout = kDefaultKeyringRequestTimeout,
    this.maxResponseBytes = kKeyringMaxFrameBytes,
  });

  /// Maximum duration allowed for a single Control or Data Plane RPC round-trip.
  final Duration requestTimeout;

  /// Hard byte ceiling on any incoming wire response payload (defaults to 1 MiB).
  final int maxResponseBytes;
}

/// Host Control Plane client contract (`plane: "control"`).
///
/// Origin: `ADR 0001` Section 4 two-plane isolation.
/// Invariant: Accessible ONLY to trusted host UI and host approval flows; never
/// passed directly to untrusted agent tool inputs.
abstract interface class KeyringControlPlaneClient {
  Future<KeyringVaultStatus> vaultStatus();

  Future<List<KeyringConnectorSummary>> listConnectors();

  Future<KeyringUpsertConnectorResult> upsertConnector(
    KeyringUpsertConnectorRequest request,
  );

  Future<KeyringDeleteConnectorResult> deleteConnector(String connectorId);

  Future<KeyringConnectorSummary> setPolicy({
    required String connectorId,
    required KeyringPermissionPolicy policy,
  });

  Future<KeyringConnectorSummary> setApiKey({
    required String connectorId,
    required String apiKey,
  });

  Future<KeyringOAuthStartResult> startOAuth(String connectorId);

  Future<KeyringOAuthStatusResult> oauthStatus(String state);

  Future<KeyringConnectorSummary> completeOAuthCallback({
    required String state,
    required String code,
    String? iss,
  });

  Future<KeyringRevokeOutcome> revokeConnector(String connectorId);

  Future<KeyringSyncCatalogResult> syncCatalog(String connectorId);

  Future<String> issueApprovalToken(String bindingDigest);
}

/// Agent Data Plane client contract (`plane: "data"`).
///
/// Origin: `ADR 0001` Section 4 two-plane isolation (`PLG-8`).
/// Invariant: Exposes solely external MCP tool search and last-hop tool call.
abstract interface class KeyringDataPlaneClient {
  Future<KeyringSearchToolsResult> searchExternalTools(
    KeyringSearchToolsRequest request,
  );

  Future<KeyringCallToolOutcome> callExternalTool({
    required KeyringCallerContext caller,
    required String connectorId,
    required String toolName,
    Map<String, Object?> arguments = const <String, Object?>{},
  });
}

/// Full two-plane Keyring gateway client combining strictly separated
/// [KeyringControlPlaneClient] and [KeyringDataPlaneClient] contracts.
abstract interface class KeyringGatewayClient
    implements KeyringControlPlaneClient, KeyringDataPlaneClient {
  /// Releases underlying sockets or HTTP connection pools.
  Future<void> close();
}

/// Shared RPC serialization and response decoding skeleton enforcing strict
/// plane-bound dispatch (`control` vs `data`).
abstract base class _BaseKeyringGatewayClient implements KeyringGatewayClient {
  _BaseKeyringGatewayClient({
    required this.config,
    required this.controlEnabled,
    required this.dataEnabled,
  });

  final KeyringClientConfig config;
  final bool controlEnabled;
  final bool dataEnabled;
  int _nextReqSeq = 0;

  String _nextCorrelationId(KeyringRpcPlane plane) {
    _nextReqSeq++;
    return 'kr-${plane.wireValue}-$_nextReqSeq';
  }

  /// Transport-specific plane-isolated round-trip returning raw UTF-8 JSON.
  @protected
  Future<String> sendRawWireRequest({
    required KeyringRpcPlane plane,
    required String wireRequestJson,
  });

  Future<Object?> _invoke({
    required KeyringRpcPlane plane,
    required String op,
    required Map<String, Object?> payload,
  }) async {
    if (plane == KeyringRpcPlane.control && !controlEnabled) {
      throw KeyringGatewayException.coded(
        'plane_forbidden',
        'Control Plane operation "$op" is forbidden on a Data-only Keyring client.',
      );
    }
    if (plane == KeyringRpcPlane.data && !dataEnabled) {
      throw KeyringGatewayException.coded(
        'plane_forbidden',
        'Data Plane operation "$op" is forbidden on a Control-only Keyring client.',
      );
    }

    final reqId = _nextCorrelationId(plane);
    final wireReq = KeyringWireRequest(
      version: kKeyringProtocolVersion,
      id: reqId,
      plane: plane,
      op: op,
      payload: payload,
    );
    final encoded = jsonEncode(wireReq.toJson());
    final rawResp = await sendRawWireRequest(
      plane: plane,
      wireRequestJson: encoded,
    );

    final Object? decoded;
    try {
      decoded = jsonDecode(rawResp);
    } on FormatException {
      throw KeyringGatewayException.coded(
        'invalid_gateway_response',
        'Received malformed JSON response from keyring gateway.',
      );
    }
    if (decoded is! Map<Object?, Object?>) {
      throw KeyringGatewayException.coded(
        'invalid_gateway_response',
        'Expected JSON object response from keyring gateway.',
      );
    }

    final KeyringWireResponse response;
    try {
      response = KeyringWireResponse.fromJson(decoded);
    } on FormatException catch (err) {
      throw KeyringGatewayException.coded(
        'invalid_gateway_response',
        'Keyring response envelope validation failed: ${err.message}',
      );
    }

    if (response.id != null && response.id != reqId) {
      throw KeyringGatewayException.coded(
        'invalid_gateway_response',
        'Keyring response correlation id mismatch.',
      );
    }

    if (!response.ok) {
      final wireErr = response.error;
      if (wireErr != null) {
        throw KeyringGatewayException(wireErr);
      }
      throw KeyringGatewayException.coded(
        'upstream_error',
        'Keyring gateway returned ok=false without an error payload.',
      );
    }

    return response.result;
  }

  Map<Object?, Object?> _expectObjectResult(Object? result, String op) {
    if (result is Map<Object?, Object?>) return result;
    throw KeyringGatewayException.coded(
      'invalid_gateway_response',
      'Operation "$op" returned unexpected non-object result payload.',
    );
  }

  T _parseResult<T>(
    Object? result,
    String op,
    T Function(Map<Object?, Object?>) parser,
  ) {
    final map = _expectObjectResult(result, op);
    try {
      return parser(map);
    } on FormatException catch (err) {
      throw KeyringGatewayException.coded(
        'invalid_gateway_response',
        'Failed to parse "$op" result: ${err.message}',
      );
    }
  }

  // ---------------------------------------------------------------------------
  // Host Control Plane (`plane: "control"`)
  // ---------------------------------------------------------------------------

  @override
  Future<KeyringVaultStatus> vaultStatus() async {
    final res = await _invoke(
      plane: KeyringRpcPlane.control,
      op: 'vault.status',
      payload: const <String, Object?>{},
    );
    return _parseResult(res, 'vault.status', KeyringVaultStatus.fromJson);
  }

  @override
  Future<List<KeyringConnectorSummary>> listConnectors() async {
    final res = await _invoke(
      plane: KeyringRpcPlane.control,
      op: 'connector.list',
      payload: const <String, Object?>{},
    );
    final map = _expectObjectResult(res, 'connector.list');
    final rawList = map['connectors'];
    if (rawList is! List<Object?>) {
      throw KeyringGatewayException.coded(
        'invalid_gateway_response',
        'connector.list result missing "connectors" array.',
      );
    }
    try {
      return rawList
          .map(
            (item) => item is Map<Object?, Object?>
                ? KeyringConnectorSummary.fromJson(item)
                : throw FormatException('Expected object in connectors[]'),
          )
          .toList(growable: false);
    } on FormatException catch (err) {
      throw KeyringGatewayException.coded(
        'invalid_gateway_response',
        'Failed to parse connector.list: ${err.message}',
      );
    }
  }

  @override
  Future<KeyringUpsertConnectorResult> upsertConnector(
    KeyringUpsertConnectorRequest request,
  ) async {
    final res = await _invoke(
      plane: KeyringRpcPlane.control,
      op: 'connector.upsert',
      payload: request.toJson(),
    );
    return _parseResult(
      res,
      'connector.upsert',
      KeyringUpsertConnectorResult.fromJson,
    );
  }

  @override
  Future<KeyringDeleteConnectorResult> deleteConnector(
    String connectorId,
  ) async {
    final res = await _invoke(
      plane: KeyringRpcPlane.control,
      op: 'connector.delete',
      payload: <String, Object?>{'connectorId': connectorId},
    );
    return _parseResult(
      res,
      'connector.delete',
      KeyringDeleteConnectorResult.fromJson,
    );
  }

  @override
  Future<KeyringConnectorSummary> setPolicy({
    required String connectorId,
    required KeyringPermissionPolicy policy,
  }) async {
    final res = await _invoke(
      plane: KeyringRpcPlane.control,
      op: 'connector.set_policy',
      payload: <String, Object?>{
        'connectorId': connectorId,
        'policy': policy.wireValue,
      },
    );
    return _parseResult(
      res,
      'connector.set_policy',
      KeyringConnectorSummary.fromJson,
    );
  }

  @override
  Future<KeyringConnectorSummary> setApiKey({
    required String connectorId,
    required String apiKey,
  }) async {
    final res = await _invoke(
      plane: KeyringRpcPlane.control,
      op: 'connector.set_api_key',
      payload: <String, Object?>{
        'connectorId': connectorId,
        'apiKey': apiKey,
      },
    );
    return _parseResult(
      res,
      'connector.set_api_key',
      KeyringConnectorSummary.fromJson,
    );
  }

  @override
  Future<KeyringOAuthStartResult> startOAuth(String connectorId) async {
    final res = await _invoke(
      plane: KeyringRpcPlane.control,
      op: 'connector.start_oauth',
      payload: <String, Object?>{'connectorId': connectorId},
    );
    return _parseResult(
      res,
      'connector.start_oauth',
      KeyringOAuthStartResult.fromJson,
    );
  }

  @override
  Future<KeyringOAuthStatusResult> oauthStatus(String state) async {
    final res = await _invoke(
      plane: KeyringRpcPlane.control,
      op: 'connector.oauth_status',
      payload: <String, Object?>{'state': state},
    );
    return _parseResult(
      res,
      'connector.oauth_status',
      KeyringOAuthStatusResult.fromJson,
    );
  }

  @override
  Future<KeyringConnectorSummary> completeOAuthCallback({
    required String state,
    required String code,
    String? iss,
  }) async {
    final res = await _invoke(
      plane: KeyringRpcPlane.control,
      op: 'connector.complete_oauth_callback',
      payload: <String, Object?>{
        'state': state,
        'code': code,
        if (iss != null && iss.isNotEmpty) 'iss': iss,
      },
    );
    return _parseResult(
      res,
      'connector.complete_oauth_callback',
      KeyringConnectorSummary.fromJson,
    );
  }

  @override
  Future<KeyringRevokeOutcome> revokeConnector(String connectorId) async {
    final res = await _invoke(
      plane: KeyringRpcPlane.control,
      op: 'connector.revoke',
      payload: <String, Object?>{'connectorId': connectorId},
    );
    return _parseResult(
      res,
      'connector.revoke',
      KeyringRevokeOutcome.fromJson,
    );
  }

  @override
  Future<KeyringSyncCatalogResult> syncCatalog(String connectorId) async {
    final res = await _invoke(
      plane: KeyringRpcPlane.control,
      op: 'connector.sync_catalog',
      payload: <String, Object?>{'connectorId': connectorId},
    );
    return _parseResult(
      res,
      'connector.sync_catalog',
      KeyringSyncCatalogResult.fromJson,
    );
  }

  @override
  Future<String> issueApprovalToken(String bindingDigest) async {
    final res = await _invoke(
      plane: KeyringRpcPlane.control,
      op: 'approval.issue',
      payload: <String, Object?>{'bindingDigest': bindingDigest},
    );
    final map = _expectObjectResult(res, 'approval.issue');
    final token = map['approvalToken'];
    if (token is! String || token.trim().isEmpty) {
      throw KeyringGatewayException.coded(
        'invalid_gateway_response',
        'approval.issue result missing non-empty "approvalToken".',
      );
    }
    return token;
  }

  // ---------------------------------------------------------------------------
  // Agent Data Plane (`plane: "data"`)
  // ---------------------------------------------------------------------------

  @override
  Future<KeyringSearchToolsResult> searchExternalTools(
    KeyringSearchToolsRequest request,
  ) async {
    final res = await _invoke(
      plane: KeyringRpcPlane.data,
      op: 'external_mcp.search',
      payload: request.toJson(),
    );
    return _parseResult(
      res,
      'external_mcp.search',
      KeyringSearchToolsResult.fromJson,
    );
  }

  @override
  Future<KeyringCallToolOutcome> callExternalTool({
    required KeyringCallerContext caller,
    required String connectorId,
    required String toolName,
    Map<String, Object?> arguments = const <String, Object?>{},
  }) async {
    final res = await _invoke(
      plane: KeyringRpcPlane.data,
      op: 'external_mcp.call',
      payload: <String, Object?>{
        'caller': caller.toJson(),
        'connectorId': connectorId,
        'toolName': toolName,
        'arguments': arguments,
      },
    );
    return _parseResult(
      res,
      'external_mcp.call',
      KeyringCallToolOutcome.fromJson,
    );
  }
}

/// Pure-Dart loopback HTTP client for `polyglot-keyring serve --listen-loopback`.
///
/// Origin: `PLG-9` / `keyring-daemon/src/http.rs`.
/// Security invariants:
/// - Rejects non-loopback hosts before issuing any socket connection.
/// - Bypasses OS/SOCKS5 proxies (`DIRECT`) so local bearer tokens never leave loopback.
/// - Sends `Authorization: Bearer <token>` with explicit `Content-Length` and NO
///   `Origin` header (satisfying daemon CSRF/DNS-rebinding protection).
/// - Strictly routes Control Plane calls to `POST /v1/control` and Data Plane
///   calls to `POST /v1/data`.
final class LoopbackHttpKeyringClient extends _BaseKeyringGatewayClient {
  LoopbackHttpKeyringClient({
    required Uri baseUri,
    required String bearerToken,
    super.config = const KeyringClientConfig(),
    HttpClient? httpClient,
    super.controlEnabled = true,
    super.dataEnabled = true,
  }) : _baseUri = _validateLoopbackUri(baseUri),
       _bearerToken = _validateBearerToken(bearerToken),
       _ownsHttpClient = httpClient == null,
       _httpClient = httpClient ?? _buildLoopbackHttpClient(config);

  /// Creates a Control-Plane-only loopback HTTP client (`POST /v1/control`).
  factory LoopbackHttpKeyringClient.controlOnly({
    required Uri baseUri,
    required String bearerToken,
    KeyringClientConfig config = const KeyringClientConfig(),
    HttpClient? httpClient,
  }) => LoopbackHttpKeyringClient(
    baseUri: baseUri,
    bearerToken: bearerToken,
    config: config,
    httpClient: httpClient,
    controlEnabled: true,
    dataEnabled: false,
  );

  /// Creates a Data-Plane-only loopback HTTP client (`POST /v1/data`).
  factory LoopbackHttpKeyringClient.dataOnly({
    required Uri baseUri,
    required String bearerToken,
    KeyringClientConfig config = const KeyringClientConfig(),
    HttpClient? httpClient,
  }) => LoopbackHttpKeyringClient(
    baseUri: baseUri,
    bearerToken: bearerToken,
    config: config,
    httpClient: httpClient,
    controlEnabled: false,
    dataEnabled: true,
  );

  final Uri _baseUri;
  final String _bearerToken;
  final bool _ownsHttpClient;
  final HttpClient _httpClient;
  bool _closed = false;

  /// Bound loopback base URI (e.g. `http://127.0.0.1:54321`).
  Uri get baseUri => _baseUri;

  static Uri _validateLoopbackUri(Uri uri) {
    if (uri.scheme != 'http') {
      throw ArgumentError.value(
        uri,
        'baseUri',
        'LoopbackHttpKeyringClient requires http:// scheme',
      );
    }
    final host = uri.host.toLowerCase();
    if (host != '127.0.0.1' && host != '::1' && host != 'localhost') {
      throw ArgumentError.value(
        uri,
        'baseUri',
        'LoopbackHttpKeyringClient refuses non-loopback host "$host"',
      );
    }
    return uri;
  }

  static String _validateBearerToken(String token) {
    final trimmed = token.trim();
    if (trimmed.isEmpty) {
      throw ArgumentError('bearerToken must not be empty');
    }
    return trimmed;
  }

  static HttpClient _buildLoopbackHttpClient(KeyringClientConfig config) {
    final client = HttpClient();
    client.connectionTimeout = config.requestTimeout;
    client.findProxy = (_) => 'DIRECT';
    return client;
  }

  @override
  Future<String> sendRawWireRequest({
    required KeyringRpcPlane plane,
    required String wireRequestJson,
  }) async {
    if (_closed) {
      throw KeyringGatewayException.coded(
        'vault_unavailable',
        'Keyring HTTP client has been closed.',
      );
    }
    final path = plane == KeyringRpcPlane.control ? '/v1/control' : '/v1/data';
    final uri = _baseUri.resolve(path);
    final bodyBytes = utf8.encode(wireRequestJson);

    try {
      return await _executeHttpPost(uri, bodyBytes).timeout(
        config.requestTimeout,
        onTimeout: () => throw KeyringGatewayException.coded(
          'upstream_error',
          'Keyring loopback HTTP request timed out after '
              '${config.requestTimeout.inMilliseconds}ms.',
        ),
      );
    } on KeyringGatewayException {
      rethrow;
    } on SocketException catch (err) {
      throw KeyringGatewayException.coded(
        'vault_unavailable',
        'Failed to connect to local polyglot-keyring daemon: ${err.message}',
      );
    } on HttpException catch (err) {
      throw KeyringGatewayException.coded(
        'vault_unavailable',
        'Keyring loopback HTTP transport error: ${err.message}',
      );
    }
  }

  Future<String> _executeHttpPost(Uri uri, List<int> bodyBytes) async {
    final request = await _httpClient.postUrl(uri);
    request.headers.set(
      HttpHeaders.authorizationHeader,
      'Bearer $_bearerToken',
    );
    request.headers.set(
      HttpHeaders.contentTypeHeader,
      'application/json; charset=utf-8',
    );
    // Explicitly remove any Origin header and send Content-Length (daemon
    // rejects chunked transfer encoding and any Origin header).
    request.headers.removeAll('origin');
    request.headers.removeAll('Origin');
    request.contentLength = bodyBytes.length;
    request.add(bodyBytes);

    final response = await request.close();
    final bytes = await _readBoundedStream(response, config.maxResponseBytes);
    final text = utf8.decode(bytes);
    if (response.statusCode == HttpStatus.unauthorized) {
      throw KeyringGatewayException.coded(
        'auth_required',
        'Local keyring daemon rejected loopback bearer authentication (401).',
      );
    }
    if (response.statusCode == HttpStatus.forbidden) {
      throw KeyringGatewayException.coded(
        'plane_forbidden',
        'Local keyring daemon rejected loopback HTTP request (403).',
      );
    }
    return text;
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    if (_ownsHttpClient) {
      _httpClient.close(force: true);
    }
  }

  @override
  String toString() =>
      'LoopbackHttpKeyringClient(baseUri: $_baseUri, '
      'controlEnabled: $controlEnabled, dataEnabled: $dataEnabled)';
}

/// Cross-platform `AF_UNIX` UDS NDJSON client for `polyglot-keyring serve`.
///
/// Origin: `PLG-9` / `keyring-daemon/src/uds.rs`.
/// Invariant: Strictly binds Control ops to [controlSocketPath] and Data ops to
/// [dataSocketPath]. On Unix platforms where Dart's `InternetAddressType.unix`
/// is supported, exchanges newline-delimited JSON frames bounded by
/// [KeyringClientConfig.maxResponseBytes]; on unsupported platforms (such as
/// Windows Dart VM where `dart:io` does not support `AF_UNIX` client sockets),
/// fails cleanly with `vault_unavailable` so callers fall back to loopback HTTP.
final class UdsKeyringClient extends _BaseKeyringGatewayClient {
  UdsKeyringClient({
    this.controlSocketPath,
    this.dataSocketPath,
    super.config = const KeyringClientConfig(),
  }) : super(
         controlEnabled:
             controlSocketPath != null && controlSocketPath.trim().isNotEmpty,
         dataEnabled: dataSocketPath != null && dataSocketPath.trim().isNotEmpty,
       );

  /// Creates a Control-Plane-only UDS client bound to `keyring-control.sock`.
  factory UdsKeyringClient.controlOnly({
    required String controlSocketPath,
    KeyringClientConfig config = const KeyringClientConfig(),
  }) => UdsKeyringClient(
    controlSocketPath: controlSocketPath,
    config: config,
  );

  /// Creates a Data-Plane-only UDS client bound to `keyring-data.sock`.
  factory UdsKeyringClient.dataOnly({
    required String dataSocketPath,
    KeyringClientConfig config = const KeyringClientConfig(),
  }) => UdsKeyringClient(
    dataSocketPath: dataSocketPath,
    config: config,
  );

  /// Whether the current Dart runtime platform supports `AF_UNIX` client sockets.
  static bool get isSupportedOnCurrentPlatform =>
      Platform.isLinux || Platform.isMacOS || Platform.isAndroid;

  final String? controlSocketPath;
  final String? dataSocketPath;
  bool _closed = false;

  @override
  Future<String> sendRawWireRequest({
    required KeyringRpcPlane plane,
    required String wireRequestJson,
  }) async {
    if (_closed) {
      throw KeyringGatewayException.coded(
        'vault_unavailable',
        'Keyring UDS client has been closed.',
      );
    }
    if (!isSupportedOnCurrentPlatform) {
      throw KeyringGatewayException.coded(
        'vault_unavailable',
        'Unix domain sockets are not supported by Dart on ${Platform.operatingSystem}; '
            'use LoopbackHttpKeyringClient instead.',
      );
    }
    final socketPath = plane == KeyringRpcPlane.control
        ? controlSocketPath
        : dataSocketPath;
    if (socketPath == null || socketPath.trim().isEmpty) {
      throw KeyringGatewayException.coded(
        'plane_forbidden',
        'No UDS socket path configured for ${plane.wireValue} plane.',
      );
    }
    if (wireRequestJson.contains('\n') || wireRequestJson.contains('\r')) {
      throw KeyringGatewayException.coded(
        'invalid_request',
        'Outbound NDJSON request frame must be a single line.',
      );
    }

    try {
      return await _roundtripUds(socketPath.trim(), wireRequestJson).timeout(
        config.requestTimeout,
        onTimeout: () => throw KeyringGatewayException.coded(
          'upstream_error',
          'Keyring UDS request timed out after '
              '${config.requestTimeout.inMilliseconds}ms.',
        ),
      );
    } on KeyringGatewayException {
      rethrow;
    } on UnsupportedError catch (err) {
      throw KeyringGatewayException.coded(
        'vault_unavailable',
        'Unix domain sockets are unsupported on this runtime: ${err.message}',
      );
    } on SocketException catch (err) {
      throw KeyringGatewayException.coded(
        'vault_unavailable',
        'Failed to communicate with keyring UDS socket: ${err.message}',
      );
    }
  }

  Future<String> _roundtripUds(String socketPath, String line) async {
    final address = InternetAddress(socketPath, type: InternetAddressType.unix);
    final socket = await Socket.connect(
      address,
      0,
      timeout: config.requestTimeout,
    );
    try {
      socket.add(utf8.encode('$line\n'));
      await socket.flush();
      final bytes = await _readFirstNdjsonLine(socket, config.maxResponseBytes);
      return utf8.decode(bytes);
    } finally {
      socket.destroy();
    }
  }

  @override
  Future<void> close() async {
    _closed = true;
  }
}

Future<List<int>> _readBoundedStream(
  Stream<List<int>> stream,
  int maxBytes,
) async {
  final buffer = BytesBuilder(copy: false);
  await for (final chunk in stream) {
    if (buffer.length + chunk.length > maxBytes) {
      throw KeyringGatewayException.coded(
        'invalid_gateway_response',
        'Keyring response exceeded maximum size of $maxBytes bytes.',
      );
    }
    buffer.add(chunk);
  }
  return buffer.takeBytes();
}

Future<List<int>> _readFirstNdjsonLine(
  Stream<List<int>> stream,
  int maxBytes,
) async {
  final buffer = BytesBuilder(copy: false);
  await for (final chunk in stream) {
    final newlineIndex = chunk.indexOf(0x0A);
    if (newlineIndex >= 0) {
      if (buffer.length + newlineIndex > maxBytes) {
        throw KeyringGatewayException.coded(
          'invalid_gateway_response',
          'Keyring NDJSON frame exceeded maximum size of $maxBytes bytes.',
        );
      }
      buffer.add(chunk.sublist(0, newlineIndex));
      var bytes = buffer.takeBytes();
      if (bytes.isNotEmpty && bytes.last == 0x0D) {
        bytes = bytes.sublist(0, bytes.length - 1);
      }
      return bytes;
    }
    if (buffer.length + chunk.length > maxBytes) {
      throw KeyringGatewayException.coded(
        'invalid_gateway_response',
        'Keyring NDJSON frame exceeded maximum size of $maxBytes bytes.',
      );
    }
    buffer.add(chunk);
  }
  final bytes = buffer.takeBytes();
  if (bytes.isEmpty) {
    throw KeyringGatewayException.coded(
      'vault_unavailable',
      'Keyring UDS socket closed before sending a response.',
    );
  }
  return bytes;
}
