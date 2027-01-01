import 'dart:async';
import 'dart:io';

import 'mcp_http_security.dart';
import 'mcp_router.dart';
import 'mcp_types.dart';

/// Unified pure-Dart loopback Streamable HTTP MCP server (`127.0.0.1:0`)
/// shared by Polyglot Desktop and Mobile (`ADR 0005` / `PLG-73`).
///
/// Serves all built-in MCP endpoints on a single ephemeral loopback port:
/// - `/mcp`, `/mcp/<sessionId>`, `/mcp/<sessionId>/branch/<branchId>`
///   (plus `/branches/<branchId>` and `/mcp/sessions/<sessionId>/...` shapes)
///   for `polyglot_app`.
/// - `/plan` and `/plan/<sessionId>` for `polyglot_plan` (`update_plan`).
/// - Optional host-registered [McpEndpointExtension] routes (e.g. `/pu` for
///   Mobile Phone Use or `/browser` / `/cu` for Desktop).
/// - Optional [onUnhandledRoute] callback (e.g. Desktop `/v1/*` control REST).
///
/// Security:
/// - Binds strictly to `127.0.0.1:0` (ephemeral loopback, never exposed).
/// - Authenticates every request with a per-launch 24-byte cryptographically
///   random Bearer token checked in constant time.
/// - Validates `Host` (loopback only), `Origin` (absent or loopback only), and
///   `Content-Type` (`application/json` on POST bodies).
/// - Enforces a bounded UTF-8 body cap ([maxBodyBytes], default 2 MiB).
final class PolyglotMcpHttpServer {
  PolyglotMcpHttpServer({
    required this.router,
    List<McpEndpointExtension> endpointExtensions =
        const <McpEndpointExtension>[],
    this.maxBodyBytes = kDefaultMaxMcpBodyBytes,
    this.onUnhandledRoute,
    this.onLog,
  }) {
    for (final endpoint in endpointExtensions) {
      registerEndpointExtension(endpoint);
    }
  }

  /// Underlying transport-agnostic JSON-RPC 2.0 router and protocol gatekeeper.
  final PolyglotMcpRouter router;

  /// Maximum request body size in bytes before rejecting with `413`.
  final int maxBodyBytes;

  /// Optional authenticated HTTP fallback handler for non-MCP routes on the
  /// same loopback port (e.g. Desktop `/v1/*` REST API). Return `true` if the
  /// callback handled and closed `request.response`.
  final Future<bool> Function(HttpRequest request)? onUnhandledRoute;

  /// Optional secret-free diagnostics logger callback.
  final void Function(String message)? onLog;

  final Map<String, McpEndpointExtension> _endpointsBySegment =
      <String, McpEndpointExtension>{};

  HttpServer? _server;
  String? _authToken;
  Future<void>? _starting;
  bool _closed = false;

  /// Whether the loopback HTTP server is currently bound and serving.
  bool get isRunning => _server != null && !_closed;

  /// Ephemeral bound port on `127.0.0.1`, or `null` when stopped.
  int? get port => _closed ? null : _server?.port;

  /// Per-launch random Bearer token, or `null` when not started.
  String? get authToken => _closed ? null : _authToken;

  /// Loopback base URL (`http://127.0.0.1:<port>`), or `null` when stopped.
  String? get baseUrl {
    final p = port;
    return p == null ? null : 'http://127.0.0.1:$p';
  }

  /// Read-only list of registered standalone endpoint extensions.
  List<McpEndpointExtension> get endpointExtensions =>
      List<McpEndpointExtension>.unmodifiable(_endpointsBySegment.values);

  /// Active MCP server names currently mounted by this loopback server.
  List<String> get mountedServerNames => List<String>.unmodifiable(<String>[
    router.protocolSpec.serverName,
    router.protocolSpec.planServerName,
    for (final ext in _endpointsBySegment.values)
      if (ext.isEnabled) ext.serverName,
  ]);

  /// Registers a standalone [McpEndpointExtension] at `/<pathSegment>`,
  /// rejecting empty, multi-segment, reserved (`mcp`, `plan`), or duplicate
  /// path segments.
  void registerEndpointExtension(McpEndpointExtension endpoint) {
    final seg = endpoint.pathSegment.trim();
    if (seg.isEmpty || seg.contains('/')) {
      throw ArgumentError.value(
        endpoint.pathSegment,
        'pathSegment',
        'Endpoint pathSegment must be a single non-empty URL segment.',
      );
    }
    if (seg == 'mcp' || seg == 'plan') {
      throw ArgumentError.value(
        endpoint.pathSegment,
        'pathSegment',
        'Endpoint pathSegment "$seg" collides with a reserved MCP route.',
      );
    }
    if (_endpointsBySegment.containsKey(seg)) {
      throw StateError(
        'Duplicate MCP endpoint extension registered for path "/$seg".',
      );
    }
    _endpointsBySegment[seg] = endpoint;
  }

  /// Lazily binds `127.0.0.1:0`, generates a fresh 24-byte Bearer token, and
  /// begins serving authenticated Streamable HTTP MCP requests.
  ///
  /// Safe to call concurrently: concurrent callers share the in-flight bind
  /// future, and calling [close] mid-startup tears down the bound socket.
  Future<void> ensureStarted() {
    if (_closed) return Future<void>.value();
    if (_server != null) return Future<void>.value();
    return _starting ??= _start();
  }

  Future<void> _start() async {
    try {
      final token = generateMcpBearerToken();
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      if (_closed) {
        await server.close(force: true);
        return;
      }
      _authToken = token;
      _server = server;
      server.listen(
        _handleHttpRequest,
        onError: (Object error) {
          onLog?.call('PolyglotMcpHttpServer socket error: $error');
        },
      );
      onLog?.call(
        'PolyglotMcpHttpServer listening on 127.0.0.1:${server.port} '
        '(${mountedServerNames.join(', ')})',
      );
    } finally {
      _starting = null;
    }
  }

  /// Builds the `polyglot_app` ACP `mcpServers` entry for optional [sessionId]
  /// and [branchId], or `null` if the server is not running.
  Map<String, Object?>? appServerConfig({
    String? sessionId,
    String? branchId,
  }) {
    final boundPort = port;
    final token = authToken;
    if (boundPort == null || token == null) return null;

    final cleanSid = sessionId?.trim() ?? '';
    final cleanBid = branchId?.trim() ?? '';
    final hasSid = cleanSid.isNotEmpty;
    final hasBranch = cleanBid.isNotEmpty;

    final String path;
    if (hasSid && hasBranch) {
      path =
          '/mcp/${Uri.encodeComponent(cleanSid)}/branch/${Uri.encodeComponent(cleanBid)}';
    } else if (hasSid) {
      path = '/mcp/${Uri.encodeComponent(cleanSid)}';
    } else {
      path = '/mcp';
    }

    return <String, Object?>{
      'type': 'http',
      'name': router.protocolSpec.serverName,
      'url': 'http://127.0.0.1:$boundPort$path',
      'headers': <Map<String, Object?>>[
        <String, Object?>{'name': 'Authorization', 'value': 'Bearer $token'},
        if (hasSid)
          <String, Object?>{'name': 'X-Polyglot-Session-Id', 'value': cleanSid},
        if (hasBranch)
          <String, Object?>{'name': 'X-Polyglot-Branch-Id', 'value': cleanBid},
      ],
    };
  }

  /// Builds the `polyglot_plan` ACP `mcpServers` entry for optional
  /// [sessionId], or `null` if the server is not running.
  Map<String, Object?>? planServerConfig({String? sessionId}) {
    final boundPort = port;
    final token = authToken;
    if (boundPort == null || token == null) return null;

    final cleanSid = sessionId?.trim() ?? '';
    final hasSid = cleanSid.isNotEmpty;
    final path = hasSid ? '/plan/${Uri.encodeComponent(cleanSid)}' : '/plan';

    return <String, Object?>{
      'type': 'http',
      'name': router.protocolSpec.planServerName,
      'url': 'http://127.0.0.1:$boundPort$path',
      'headers': <Map<String, Object?>>[
        <String, Object?>{'name': 'Authorization', 'value': 'Bearer $token'},
        if (hasSid)
          <String, Object?>{'name': 'X-Polyglot-Session-Id', 'value': cleanSid},
      ],
    };
  }

  /// Generates the full ACP `mcpServers` list for a session or side branch
  /// (`PLG-73`).
  ///
  /// Side-branch invariants (when [branchId] is non-empty):
  /// - Always emits `polyglot_app` at `/mcp/<sessionId>/branch/<branchId>`
  ///   with `X-Polyglot-Branch-Id` header.
  /// - Automatically strips `polyglot_plan` (even if [includePlan] is `true`).
  /// - Automatically omits standalone [McpEndpointExtension]s that declare
  ///   `stripInBranch == true`, or `allowInReadOnlyBranch == false` when
  ///   [readOnlyBranch] is `true` (default).
  List<Map<String, Object?>> mcpServersForSession({
    String? sessionId,
    String? branchId,
    bool includePlan = true,
    bool readOnlyBranch = true,
  }) {
    final boundPort = port;
    final token = authToken;
    if (boundPort == null || token == null) {
      return const <Map<String, Object?>>[];
    }

    final cleanSid = sessionId?.trim() ?? '';
    final cleanBid = branchId?.trim() ?? '';
    final hasSid = cleanSid.isNotEmpty;
    final hasBranch = cleanBid.isNotEmpty;

    final servers = <Map<String, Object?>>[];
    final appCfg = appServerConfig(sessionId: sessionId, branchId: branchId);
    if (appCfg != null) servers.add(appCfg);

    if (includePlan && !hasBranch) {
      final planCfg = planServerConfig(sessionId: sessionId);
      if (planCfg != null) servers.add(planCfg);
    }

    for (final ext in _endpointsBySegment.values) {
      if (!ext.isEnabled) continue;
      if (hasBranch &&
          (ext.stripInBranch ||
              (readOnlyBranch && !ext.allowInReadOnlyBranch))) {
        continue;
      }
      final seg = ext.pathSegment.trim();
      final String path;
      if (hasSid && hasBranch) {
        path =
            '/$seg/${Uri.encodeComponent(cleanSid)}/branch/${Uri.encodeComponent(cleanBid)}';
      } else if (hasSid) {
        path = '/$seg/${Uri.encodeComponent(cleanSid)}';
      } else {
        path = '/$seg';
      }
      servers.add(<String, Object?>{
        'type': 'http',
        'name': ext.serverName,
        'url': 'http://127.0.0.1:$boundPort$path',
        'headers': <Map<String, Object?>>[
          <String, Object?>{'name': 'Authorization', 'value': 'Bearer $token'},
          if (hasSid)
            <String, Object?>{
              'name': 'X-Polyglot-Session-Id',
              'value': cleanSid,
            },
          if (hasBranch)
            <String, Object?>{
              'name': 'X-Polyglot-Branch-Id',
              'value': cleanBid,
            },
        ],
      });
    }

    return List<Map<String, Object?>>.unmodifiable(servers);
  }

  Future<void> _handleHttpRequest(HttpRequest request) async {
    try {
      final headerErr = validateMcpHttpHeaders(request);
      if (headerErr != null) {
        await writeMcpJsonResponse(
          request.response,
          headerErr.body,
          statusCode: headerErr.statusCode,
        );
        return;
      }

      final token = _authToken;
      final expectedAuth = token != null ? 'Bearer $token' : null;
      final providedAuth = request.headers.value(
        HttpHeaders.authorizationHeader,
      );
      if (expectedAuth == null ||
          providedAuth == null ||
          !constantTimeEquals(providedAuth, expectedAuth)) {
        await writeMcpJsonResponse(
          request.response,
          const <String, Object?>{'ok': false, 'error': 'Unauthorized'},
          statusCode: HttpStatus.unauthorized,
        );
        return;
      }

      final segments = request.uri.pathSegments;
      final root = segments.isEmpty ? '' : segments.first;
      final endpoint = _endpointsBySegment[root];
      final isKnownMcpRoute =
          root == 'mcp' ||
          root == 'plan' ||
          (endpoint != null && endpoint.isEnabled);

      if (!isKnownMcpRoute) {
        if (onUnhandledRoute != null && await onUnhandledRoute!(request)) {
          return;
        }
        await writeMcpJsonResponse(
          request.response,
          <String, Object?>{
            'ok': false,
            'error': 'Unknown route: ${request.uri.path}',
          },
          statusCode: HttpStatus.notFound,
        );
        return;
      }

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

      final bodyRead = await readBoundedMcpBodyOrReject(
        request,
        maxBytes: maxBodyBytes,
      );
      if (bodyRead.rejection != null) {
        final r = bodyRead.rejection!;
        await writeMcpJsonResponse(
          request.response,
          r.body,
          statusCode: r.statusCode,
        );
        return;
      }

      final body = bodyRead.body!;
      final hasBody = body.trim().isNotEmpty;
      final contentTypeErr = validateMcpPostContentType(
        request,
        hasBody: hasBody,
      );
      if (contentTypeErr != null) {
        await writeMcpJsonResponse(
          request.response,
          contentTypeErr.body,
          statusCode: contentTypeErr.statusCode,
        );
        return;
      }

      if (!hasBody) {
        request.response.statusCode = HttpStatus.accepted;
        await request.response.close();
        return;
      }

      final scope = extractMcpCallerScope(request, segments);
      final localNodeId = router.delegate.localNodeIdentity.effectiveNodeId;
      final context = McpCallContext(
        localNodeId: localNodeId,
        callerNodeId: localNodeId,
        callerSessionId: scope.sessionId,
        callerBranchId: scope.branchId,
      );

      final McpJsonRpcOutcome outcome;
      if (root == 'plan') {
        outcome = await router.handlePlanJsonString(
          body,
          sessionId: scope.sessionId,
        );
      } else if (root == 'mcp') {
        outcome = await router.handleAppJsonString(body, context: context);
      } else {
        outcome = await router.handleEndpointJsonString(
          endpoint!,
          body,
          context: context,
        );
      }

      switch (outcome) {
        case McpNotificationAccepted():
          request.response.statusCode = HttpStatus.accepted;
          await request.response.close();
        case final McpJsonRpcResponse rpcResp:
          await writeMcpJsonResponse(request.response, rpcResp.payload);
      }
    } catch (error) {
      onLog?.call('PolyglotMcpHttpServer request failed: $error');
      try {
        await writeMcpJsonResponse(
          request.response,
          <String, Object?>{'ok': false, 'error': error.toString()},
          statusCode: HttpStatus.internalServerError,
        );
      } catch (_) {
        // Ignore broken client socket.
      }
    }
  }

  /// Shuts down the loopback HTTP server cleanly and clears auth state.
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _authToken = null;
    final server = _server;
    _server = null;
    if (server != null) {
      await server.close(force: true);
    }
  }
}
