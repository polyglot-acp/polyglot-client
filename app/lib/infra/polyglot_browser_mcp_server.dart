import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';

/// Delegate interface implemented by `BuiltInBrowserService` so the Infra-layer
/// loopback MCP server never imports Services or UI layers (ADR 0003).
abstract interface class BrowserMcpDelegate {
  /// Returns high-level browser status (authenticated domain names only,
  /// never raw cookie values!).
  Future<Map<String, Object?>> getBrowserStatus();

  /// Opens or navigates Polyglot's built-in browser to [url].
  Future<Map<String, Object?>> mcpOpenUrl(String url);

  /// Reads the current page's or target [url]'s title, URL, and text excerpt
  /// using the built-in browser session.
  Future<Map<String, Object?>> readPage({String? url});

  /// Searches consented imported Edge/Chrome history & bookmarks matching [query].
  Future<Map<String, Object?>> searchHistory(String query, {int limit = 15});
}

/// Built-in loopback Streamable HTTP MCP server (`127.0.0.1:0`) exposing
/// Polyglot's built-in browser & consented history search to any HTTP-MCP ACP
/// agent (Codex, Grok, Custom ACP, Antigravity).
///
/// Security:
/// - Listens strictly on `127.0.0.1` with a per-launch random Bearer token.
/// - Never exposes raw cookie values or credentials to agents.
/// - Enforces user-configured domain blocklists inside the delegate.
final class PolyglotBrowserMcpServer {
  PolyglotBrowserMcpServer({required this.delegate});

  static const String serverName = 'polyglot_browser';

  final BrowserMcpDelegate delegate;

  HttpServer? _server;
  String? _authToken;
  Future<void>? _starting;
  bool _closed = false;

  bool get isRunning => _server != null && !_closed;
  int? get port => _server?.port;
  String? get authToken => _authToken;

  Future<void> ensureStarted() {
    if (_closed) return Future<void>.value();
    if (_server != null) return Future<void>.value();
    return _starting ??= _start();
  }

  Future<void> _start() async {
    try {
      final rng = Random.secure();
      final bytes = List<int>.generate(24, (_) => rng.nextInt(256));
      _authToken = base64UrlEncode(bytes);
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      if (_closed) {
        await server.close(force: true);
        return;
      }
      _server = server;
      server.listen(
        _handleHttpRequest,
        onError: (Object error) {
          debugPrint('PolyglotBrowserMcpServer error: $error');
        },
      );
    } catch (error) {
      debugPrint('PolyglotBrowserMcpServer failed to start: $error');
      _starting = null;
    }
  }

  /// ACP `mcpServers` entry for `session/new` / `session/resume`.
  Map<String, Object?>? mcpServerConfig() {
    final p = _server?.port;
    final token = _authToken;
    if (p == null || token == null || _closed) return null;
    return <String, Object?>{
      'type': 'http',
      'name': serverName,
      'url': 'http://127.0.0.1:$p/mcp',
      'headers': <Map<String, Object?>>[
        <String, Object?>{'name': 'Authorization', 'value': 'Bearer $token'},
      ],
    };
  }

  Future<void> close() async {
    _closed = true;
    final server = _server;
    _server = null;
    if (server != null) {
      await server.close(force: true);
    }
  }

  Future<void> _handleHttpRequest(HttpRequest request) async {
    try {
      if (request.uri.path != '/mcp') {
        request.response
          ..statusCode = HttpStatus.notFound
          ..write('Not found');
        await request.response.close();
        return;
      }

      final expectedAuth = 'Bearer $_authToken';
      final providedAuth = request.headers.value(HttpHeaders.authorizationHeader);
      if (providedAuth != expectedAuth) {
        request.response
          ..statusCode = HttpStatus.unauthorized
          ..write('Unauthorized');
        await request.response.close();
        return;
      }

      if (request.method != 'POST') {
        request.response
          ..statusCode = HttpStatus.methodNotAllowed
          ..write('Method not allowed');
        await request.response.close();
        return;
      }

      final rawBody = await utf8.decoder.bind(request).join();
      final decoded = jsonDecode(rawBody);
      if (decoded is! Map<String, Object?>) {
        await _sendJson(
          request.response,
          _rpcError(null, -32600, 'Invalid JSON-RPC request'),
        );
        return;
      }

      final responsePayload = await _dispatchJsonRpc(decoded);
      if (responsePayload == null) {
        request.response.statusCode = HttpStatus.accepted;
        await request.response.close();
        return;
      }
      await _sendJson(request.response, responsePayload);
    } catch (error) {
      try {
        await _sendJson(
          request.response,
          _rpcError(null, -32603, 'Internal error: $error'),
        );
      } catch (_) {}
    }
  }

  Future<Map<String, Object?>?> _dispatchJsonRpc(
    Map<String, Object?> msg,
  ) async {
    final id = msg['id'];
    final method = msg['method'] as String?;
    final params = msg['params'] is Map<String, Object?>
        ? msg['params']! as Map<String, Object?>
        : const <String, Object?>{};

    if (method == null || method.isEmpty) {
      return _rpcError(id, -32600, 'Missing method');
    }

    if (method == 'notifications/initialized' || method.startsWith('notifications/')) {
      return null;
    }

    switch (method) {
      case 'initialize':
        return _rpcResult(id, <String, Object?>{
          'protocolVersion': '2025-03-26',
          'capabilities': <String, Object?>{
            'tools': <String, Object?>{'listChanged': false},
          },
          'serverInfo': <String, Object?>{
            'name': serverName,
            'version': '1.0.0',
          },
        });
      case 'ping':
        return _rpcResult(id, const <String, Object?>{});
      case 'tools/list':
        return _rpcResult(id, <String, Object?>{
          'tools': _toolDefinitions(),
        });
      case 'tools/call':
        return _handleToolCall(id, params);
      default:
        return _rpcError(id, -32601, 'Method not found: $method');
    }
  }

  List<Map<String, Object?>> _toolDefinitions() => <Map<String, Object?>>[
    <String, Object?>{
      'name': 'browser_status',
      'description':
          'Check Polyglot built-in browser availability, authenticated domain names, '
          'CDP attachment state, and consented Edge/Chrome import counts.',
      'inputSchema': <String, Object?>{
        'type': 'object',
        'properties': const <String, Object?>{},
      },
      'annotations': <String, Object?>{'readOnlyHint': true},
    },
    <String, Object?>{
      'name': 'browser_open',
      'description':
          'Open or navigate an http/https URL inside Polyglot built-in browser.',
      'inputSchema': <String, Object?>{
        'type': 'object',
        'required': <String>['url'],
        'properties': <String, Object?>{
          'url': <String, Object?>{
            'type': 'string',
            'description': 'Target http or https URL to open.',
          },
        },
      },
      'annotations': <String, Object?>{'openWorldHint': true},
    },
    <String, Object?>{
      'name': 'browser_read_page',
      'description':
          'Read title, metadata, and excerpt from the active built-in browser page '
          'or a specified URL using the user signed-in browser session.',
      'inputSchema': <String, Object?>{
        'type': 'object',
        'properties': <String, Object?>{
          'url': <String, Object?>{
            'type': 'string',
            'description':
                'Optional target URL; omit to read the currently open browser tab.',
          },
        },
      },
      'annotations': <String, Object?>{'readOnlyHint': true, 'openWorldHint': true},
    },
    <String, Object?>{
      'name': 'browser_search_history',
      'description':
          'Search consented Edge/Chrome imported bookmarks and browsing history.',
      'inputSchema': <String, Object?>{
        'type': 'object',
        'required': <String>['query'],
        'properties': <String, Object?>{
          'query': <String, Object?>{'type': 'string'},
          'limit': <String, Object?>{'type': 'integer', 'default': 15},
        },
      },
      'annotations': <String, Object?>{'readOnlyHint': true},
    },
  ];

  Future<Map<String, Object?>> _handleToolCall(
    Object? id,
    Map<String, Object?> params,
  ) async {
    final name = params['name'] as String?;
    final args = params['arguments'] is Map<String, Object?>
        ? params['arguments']! as Map<String, Object?>
        : const <String, Object?>{};

    try {
      final Map<String, Object?> payload;
      switch (name) {
        case 'browser_status':
          payload = await delegate.getBrowserStatus();
        case 'browser_open':
          final url = (args['url'] as String?)?.trim() ?? '';
          if (url.isEmpty) {
            return _toolError(id, 'Missing required argument: url');
          }
          payload = await delegate.mcpOpenUrl(url);
        case 'browser_read_page':
          final url = (args['url'] as String?)?.trim();
          payload = await delegate.readPage(
            url: url != null && url.isNotEmpty ? url : null,
          );
        case 'browser_search_history':
          final query = (args['query'] as String?)?.trim() ?? '';
          final limit = (args['limit'] as num?)?.toInt().clamp(1, 50) ?? 15;
          payload = await delegate.searchHistory(query, limit: limit);
        default:
          return _rpcError(id, -32601, 'Unknown browser tool: $name');
      }

      return _rpcResult(id, <String, Object?>{
        'content': <Map<String, Object?>>[
          <String, Object?>{
            'type': 'text',
            'text': const JsonEncoder.withIndent('  ').convert(payload),
          },
        ],
        'isError': payload['ok'] == false,
      });
    } catch (error) {
      return _toolError(id, 'Browser tool failed: $error');
    }
  }

  Map<String, Object?> _rpcResult(Object? id, Map<String, Object?> result) =>
      <String, Object?>{'jsonrpc': '2.0', 'id': id, 'result': result};

  Map<String, Object?> _rpcError(Object? id, int code, String message) =>
      <String, Object?>{
        'jsonrpc': '2.0',
        'id': id,
        'error': <String, Object?>{'code': code, 'message': message},
      };

  Map<String, Object?> _toolError(Object? id, String message) =>
      _rpcResult(id, <String, Object?>{
        'content': <Map<String, Object?>>[
          <String, Object?>{'type': 'text', 'text': message},
        ],
        'isError': true,
      });

  Future<void> _sendJson(
    HttpResponse response,
    Map<String, Object?> body,
  ) async {
    response
      ..statusCode = HttpStatus.ok
      ..headers.contentType = ContentType.json
      ..write(jsonEncode(body));
    await response.close();
  }
}
