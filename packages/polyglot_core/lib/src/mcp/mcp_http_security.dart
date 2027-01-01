import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

/// Default bounded request body cap (2 MiB) for loopback Streamable HTTP MCP
/// traffic (`PLG-73`).
///
/// Rationale: Large enough for structured diffs and base64 inline images while
/// protecting mobile and desktop memory budgets against unbounded allocations.
const int kDefaultMaxMcpBodyBytes = 2 * 1024 * 1024;

/// Cryptographic random byte length (24 bytes = 192 bits of entropy) for
/// per-launch loopback MCP Bearer authentication tokens (`PLG-73`).
const int kMcpBearerTokenBytes = 24;

/// Thrown when an incoming HTTP request body exceeds [maxBytes].
final class McpPayloadTooLargeException implements Exception {
  const McpPayloadTooLargeException(this.maxBytes);

  final int maxBytes;

  @override
  String toString() => 'McpPayloadTooLargeException(limit: $maxBytes bytes)';
}

/// Generates a per-launch cryptographically random URL-safe Bearer token using
/// [kMcpBearerTokenBytes] (24 bytes / 192 bits) from `Random.secure()`.
String generateMcpBearerToken() {
  final rng = Random.secure();
  final bytes = List<int>.generate(
    kMcpBearerTokenBytes,
    (_) => rng.nextInt(256),
    growable: false,
  );
  return base64UrlEncode(bytes);
}

/// Constant-time UTF-8 string equality check for Bearer token comparison.
bool constantTimeEquals(String a, String b) {
  final aBytes = utf8.encode(a);
  final bBytes = utf8.encode(b);
  if (aBytes.length != bBytes.length) return false;
  var diff = 0;
  for (var i = 0; i < aBytes.length; i++) {
    diff |= aBytes[i] ^ bBytes[i];
  }
  return diff == 0;
}

/// Validates that an HTTP `Host` header strictly targets a loopback address
/// (`127.0.0.1`, `localhost`, `[::1]`, or `::1`, with optional `:port`) to
/// prevent DNS rebinding against the loopback MCP server.
bool isAllowedLoopbackHostHeader(String? rawHost) {
  if (rawHost == null) return false;
  final trimmed = rawHost.trim();
  if (trimmed.isEmpty || trimmed.contains(RegExp(r'[\s/@\\]'))) return false;
  if (trimmed == '::1') return true;
  if (trimmed.startsWith('[')) {
    final closeIdx = trimmed.indexOf(']');
    if (closeIdx < 0) return false;
    if (trimmed.substring(1, closeIdx).toLowerCase() != '::1') return false;
    final rest = trimmed.substring(closeIdx + 1);
    return rest.isEmpty ||
        (rest.startsWith(':') && _isValidPort(rest.substring(1)));
  }
  final colonIdx = trimmed.lastIndexOf(':');
  final String hostOnly;
  if (colonIdx >= 0) {
    if (trimmed.indexOf(':') != colonIdx) return false;
    if (!_isValidPort(trimmed.substring(colonIdx + 1))) return false;
    hostOnly = trimmed.substring(0, colonIdx).toLowerCase();
  } else {
    hostOnly = trimmed.toLowerCase();
  }
  return hostOnly == '127.0.0.1' || hostOnly == 'localhost';
}

/// Validates an optional `Origin` header (`null`/empty allowed for native
/// CLI/agent clients; otherwise strictly `http(s)://` loopback origins).
bool isAllowedLoopbackOriginHeader(String? rawOrigin) {
  if (rawOrigin == null) return true;
  final trimmed = rawOrigin.trim();
  if (trimmed.isEmpty) return true;
  final uri = Uri.tryParse(trimmed);
  if (uri == null || !uri.hasScheme || uri.userInfo.isNotEmpty) return false;
  final scheme = uri.scheme.toLowerCase();
  if (scheme != 'http' && scheme != 'https') return false;
  final host = uri.host.toLowerCase();
  return host == '127.0.0.1' || host == 'localhost' || host == '::1';
}

/// Validates the `Content-Type` header on Streamable HTTP MCP `POST` requests.
///
/// Rejects non-JSON media types (preventing simple-request browser CSRF) and
/// requires `application/json` (with optional charset parameters) whenever
/// [requireForNonEmptyBody] is `true` or a `Content-Type` header is explicitly
/// supplied.
bool isAllowedMcpContentType(
  ContentType? contentType, {
  required bool hasBody,
}) {
  if (contentType == null) {
    return !hasBody;
  }
  return contentType.mimeType.toLowerCase() == 'application/json';
}

/// Validates `Host` and `Origin` security headers on every inbound loopback
/// MCP request. Returns `null` when valid, or an HTTP rejection tuple.
({int statusCode, Map<String, Object?> body})? validateMcpHttpHeaders(
  HttpRequest request,
) {
  if (!isAllowedLoopbackHostHeader(
    request.headers.value(HttpHeaders.hostHeader),
  )) {
    return (
      statusCode: HttpStatus.forbidden,
      body: const <String, Object?>{
        'ok': false,
        'error': 'Forbidden: non-loopback Host header',
      },
    );
  }
  if (!isAllowedLoopbackOriginHeader(request.headers.value('origin'))) {
    return (
      statusCode: HttpStatus.forbidden,
      body: const <String, Object?>{
        'ok': false,
        'error': 'Forbidden: cross-origin Origin header rejected',
      },
    );
  }
  return null;
}

/// Validates `Content-Type` on an MCP `POST` request once body presence is
/// known. Returns `null` when valid, or a `415 Unsupported Media Type` error.
({int statusCode, Map<String, Object?> body})? validateMcpPostContentType(
  HttpRequest request, {
  required bool hasBody,
}) {
  final rawHeader = request.headers.value(HttpHeaders.contentTypeHeader);
  if (rawHeader == null || rawHeader.trim().isEmpty) {
    if (!hasBody) return null;
    return (
      statusCode: HttpStatus.unsupportedMediaType,
      body: const <String, Object?>{
        'ok': false,
        'error': 'Unsupported Media Type: Content-Type must be application/json',
      },
    );
  }
  final ContentType parsed;
  try {
    parsed = ContentType.parse(rawHeader);
  } on FormatException {
    return (
      statusCode: HttpStatus.unsupportedMediaType,
      body: const <String, Object?>{
        'ok': false,
        'error': 'Unsupported Media Type: malformed Content-Type header',
      },
    );
  }
  if (!isAllowedMcpContentType(parsed, hasBody: hasBody)) {
    return (
      statusCode: HttpStatus.unsupportedMediaType,
      body: const <String, Object?>{
        'ok': false,
        'error': 'Unsupported Media Type: Content-Type must be application/json',
      },
    );
  }
  return null;
}

/// Reads a UTF-8 stream while enforcing a strict [maxBytes] cap, aborting as
/// soon as the limit is exceeded without buffering additional bytes.
Future<String> readBoundedUtf8Body(
  Stream<List<int>> stream, {
  required int maxBytes,
  bool cancelOnOverflow = true,
}) {
  final completer = Completer<String>();
  final builder = BytesBuilder(copy: false);
  var totalBytes = 0;
  late StreamSubscription<List<int>> sub;
  sub = stream.listen(
    (chunk) {
      totalBytes += chunk.length;
      if (totalBytes > maxBytes) {
        sub.pause();
        if (cancelOnOverflow) {
          unawaited(sub.cancel());
        }
        if (!completer.isCompleted) {
          completer.completeError(McpPayloadTooLargeException(maxBytes));
        }
        return;
      }
      builder.add(chunk);
    },
    onError: (Object err, StackTrace st) {
      if (!completer.isCompleted) completer.completeError(err, st);
    },
    onDone: () {
      if (!completer.isCompleted) {
        try {
          completer.complete(utf8.decode(builder.takeBytes()));
        } catch (err, st) {
          completer.completeError(err, st);
        }
      }
    },
    cancelOnError: true,
  );
  return completer.future;
}

/// Reads the bounded UTF-8 body for [request] or returns a `413` rejection.
Future<({String? body, ({int statusCode, Map<String, Object?> body})? rejection})>
readBoundedMcpBodyOrReject(HttpRequest request, {required int maxBytes}) async {
  ({int statusCode, Map<String, Object?> body}) tooLarge() => (
    statusCode: HttpStatus.requestEntityTooLarge,
    body: <String, Object?>{
      'ok': false,
      'error': 'Payload too large (limit: $maxBytes bytes)',
    },
  );
  if (request.contentLength > maxBytes) {
    return (body: null, rejection: tooLarge());
  }
  try {
    // Pause (rather than cancelling early) on overflow so dart:io flushes the
    // 413 response before tearing down the non-persistent TCP connection.
    final text = await readBoundedUtf8Body(
      request,
      maxBytes: maxBytes,
      cancelOnOverflow: false,
    );
    return (body: text, rejection: null);
  } on McpPayloadTooLargeException {
    return (body: null, rejection: tooLarge());
  }
}

/// Extracts verified caller `(sessionId, branchId)` from an authenticated
/// loopback MCP request, prioritizing URL path segments over `X-Polyglot-*`
/// headers across all canonical route shapes:
/// - `/<root>/<sessionId>`
/// - `/<root>/<sessionId>/branch/<branchId>`
/// - `/<root>/<sessionId>/branches/<branchId>`
/// - `/<root>/sessions/<sessionId>`
/// - `/<root>/sessions/<sessionId>/branch/<branchId>`
/// - `/<root>/sessions/<sessionId>/branches/<branchId>`
({String? sessionId, String? branchId}) extractMcpCallerScope(
  HttpRequest request,
  List<String> segments,
) {
  String? rawPathSessionId;
  String? rawPathBranchId;
  if (segments.length >= 3 && segments[1] == 'sessions') {
    rawPathSessionId = _safeDecodeSegment(segments[2]);
    if (segments.length >= 5 &&
        (segments[3] == 'branch' || segments[3] == 'branches')) {
      rawPathBranchId = _safeDecodeSegment(segments[4]);
    }
  } else if (segments.length >= 2) {
    rawPathSessionId = _safeDecodeSegment(segments[1]);
    if (segments.length >= 4 &&
        (segments[2] == 'branch' || segments[2] == 'branches')) {
      rawPathBranchId = _safeDecodeSegment(segments[3]);
    }
  }
  final headerSessionId = request.headers.value('x-polyglot-session-id')?.trim();
  final headerBranchId = request.headers.value('x-polyglot-branch-id')?.trim();
  return (
    sessionId: _firstNonEmpty(rawPathSessionId, headerSessionId),
    branchId: _firstNonEmpty(rawPathBranchId, headerBranchId),
  );
}

/// Writes a UTF-8 JSON object response with explicit `Content-Length`.
Future<void> writeMcpJsonResponse(
  HttpResponse response,
  Map<String, Object?> payload, {
  int statusCode = HttpStatus.ok,
}) async {
  final encoded = utf8.encode(jsonEncode(payload));
  if (statusCode == HttpStatus.requestEntityTooLarge ||
      statusCode == HttpStatus.forbidden ||
      statusCode == HttpStatus.unsupportedMediaType) {
    response.persistentConnection = false;
  }
  response
    ..statusCode = statusCode
    ..headers.contentType = ContentType.json
    ..headers.contentLength = encoded.length
    ..add(encoded);
  await response.flush();
  await response.close();
}

String? _safeDecodeSegment(String raw) {
  try {
    return Uri.decodeComponent(raw).trim();
  } on ArgumentError {
    return raw.trim();
  }
}

String? _firstNonEmpty(String? primary, String? fallback) {
  if (primary != null && primary.isNotEmpty) return primary;
  if (fallback != null && fallback.isNotEmpty) return fallback;
  return null;
}

bool _isValidPort(String rawPort) {
  if (rawPort.isEmpty || rawPort.length > 5) return false;
  final port = int.tryParse(rawPort);
  return port != null && port >= 1 && port <= 65535;
}
