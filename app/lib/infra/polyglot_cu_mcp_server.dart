import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';

/// Delegate implemented by `ComputerUseService` so the Infra-layer MCP server
/// stays cleanly decoupled from Services and UI (ADR 0003).
abstract interface class ComputerUseMcpDelegate {
  Future<Map<String, Object?>> mcpStatus();
  Future<Map<String, Object?>> mcpListWindows({int limit = 25});
  Future<Map<String, Object?>> mcpInspectUiTree({String? windowTitle});
  Future<Map<String, Object?>> mcpScreenshot();
  Future<Map<String, Object?>> mcpClick({
    required int x,
    required int y,
    String button = 'left',
    bool doubleClick = false,
  });
  Future<Map<String, Object?>> mcpDrag({
    required int fromX,
    required int fromY,
    required int toX,
    required int toY,
  });
  Future<Map<String, Object?>> mcpTypeText(String text);
}

/// Loopback Streamable HTTP MCP server (`127.0.0.1:0` + per-launch random
/// Bearer token) exposing Polyglot's Cross-Platform Computer Use tools (`M4-K`)
/// to any HTTP-MCP ACP agent strictly when opted in by the user.
final class PolyglotComputerUseMcpServer {
  PolyglotComputerUseMcpServer({required this.delegate});

  static const String serverName = 'polyglot_computer_use';

  final ComputerUseMcpDelegate delegate;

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
          debugPrint('PolyglotComputerUseMcpServer error: $error');
        },
      );
    } catch (error) {
      debugPrint('PolyglotComputerUseMcpServer failed to start: $error');
      _starting = null;
    }
  }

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
      if (request.headers.value(HttpHeaders.authorizationHeader) !=
          'Bearer $_authToken') {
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
      final raw = await utf8.decoder.bind(request).join();
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, Object?>) {
        await _sendJson(
          request.response,
          _rpcError(null, -32600, 'Invalid JSON-RPC request'),
        );
        return;
      }
      final reply = await _dispatch(decoded);
      if (reply == null) {
        request.response.statusCode = HttpStatus.accepted;
        await request.response.close();
        return;
      }
      await _sendJson(request.response, reply);
    } catch (error) {
      try {
        await _sendJson(
          request.response,
          _rpcError(null, -32603, 'Internal error: $error'),
        );
      } catch (_) {}
    }
  }

  Future<Map<String, Object?>?> _dispatch(Map<String, Object?> msg) async {
    final id = msg['id'];
    final method = msg['method'] as String?;
    final params = msg['params'] is Map<String, Object?>
        ? msg['params']! as Map<String, Object?>
        : const <String, Object?>{};
    if (method == null || method.isEmpty) {
      return _rpcError(id, -32600, 'Missing method');
    }
    if (method.startsWith('notifications/')) return null;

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
        return _rpcResult(id, <String, Object?>{'tools': _toolDefs()});
      case 'tools/call':
        return _handleToolCall(id, params);
      default:
        return _rpcError(id, -32601, 'Method not found: $method');
    }
  }

  List<Map<String, Object?>> _toolDefs() => <Map<String, Object?>>[
    <String, Object?>{
      'name': 'cu_status',
      'description':
          'Inspect Computer Use readiness, active tier, kill-switch state, and OS permissions.',
      'inputSchema': <String, Object?>{'type': 'object', 'properties': const {}},
      'annotations': <String, Object?>{'readOnlyHint': true},
    },
    <String, Object?>{
      'name': 'cu_list_windows',
      'description':
          'List open visible desktop windows (filters sensitive blocked apps automatically).',
      'inputSchema': <String, Object?>{
        'type': 'object',
        'properties': <String, Object?>{
          'limit': <String, Object?>{'type': 'integer', 'default': 25},
        },
      },
      'annotations': <String, Object?>{'readOnlyHint': true},
    },
    <String, Object?>{
      'name': 'cu_ui_tree',
      'description':
          'Inspect structured UI Automation / macOS AX accessibility tree for a desktop window.',
      'inputSchema': <String, Object?>{
        'type': 'object',
        'properties': <String, Object?>{
          'windowTitle': <String, Object?>{'type': 'string'},
        },
      },
      'annotations': <String, Object?>{'readOnlyHint': true},
    },
    <String, Object?>{
      'name': 'cu_screenshot',
      'description': 'Capture a desktop screenshot PNG for visual inspection.',
      'inputSchema': <String, Object?>{'type': 'object', 'properties': const {}},
      'annotations': <String, Object?>{'readOnlyHint': true},
    },
    <String, Object?>{
      'name': 'cu_click',
      'description': 'Send a mouse click at absolute desktop coordinates (x, y).',
      'inputSchema': <String, Object?>{
        'type': 'object',
        'required': <String>['x', 'y'],
        'properties': <String, Object?>{
          'x': <String, Object?>{'type': 'integer'},
          'y': <String, Object?>{'type': 'integer'},
          'button': <String, Object?>{'type': 'string', 'default': 'left'},
          'doubleClick': <String, Object?>{'type': 'boolean', 'default': false},
        },
      },
    },
    <String, Object?>{
      'name': 'cu_drag',
      'description': 'Drag with the left mouse button from (fromX, fromY) to (toX, toY).',
      'inputSchema': <String, Object?>{
        'type': 'object',
        'required': <String>['fromX', 'fromY', 'toX', 'toY'],
        'properties': <String, Object?>{
          'fromX': <String, Object?>{'type': 'integer'},
          'fromY': <String, Object?>{'type': 'integer'},
          'toX': <String, Object?>{'type': 'integer'},
          'toY': <String, Object?>{'type': 'integer'},
        },
      },
    },
    <String, Object?>{
      'name': 'cu_type',
      'description': 'Type Unicode text into the currently focused desktop control.',
      'inputSchema': <String, Object?>{
        'type': 'object',
        'required': <String>['text'],
        'properties': <String, Object?>{
          'text': <String, Object?>{'type': 'string'},
        },
      },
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
        case 'cu_status':
          payload = await delegate.mcpStatus();
        case 'cu_list_windows':
          final limit = (args['limit'] as num?)?.toInt().clamp(1, 50) ?? 25;
          payload = await delegate.mcpListWindows(limit: limit);
        case 'cu_ui_tree':
          payload = await delegate.mcpInspectUiTree(
            windowTitle: (args['windowTitle'] as String?)?.trim(),
          );
        case 'cu_screenshot':
          payload = await delegate.mcpScreenshot();
        case 'cu_click':
          final x = (args['x'] as num?)?.toInt();
          final y = (args['y'] as num?)?.toInt();
          if (x == null || y == null) {
            return _toolError(id, 'Missing required integer arguments: x, y');
          }
          payload = await delegate.mcpClick(
            x: x,
            y: y,
            button: (args['button'] as String?) ?? 'left',
            doubleClick: args['doubleClick'] == true,
          );
        case 'cu_drag':
          final fromX = (args['fromX'] as num?)?.toInt();
          final fromY = (args['fromY'] as num?)?.toInt();
          final toX = (args['toX'] as num?)?.toInt();
          final toY = (args['toY'] as num?)?.toInt();
          if (fromX == null || fromY == null || toX == null || toY == null) {
            return _toolError(
              id,
              'Missing required integer arguments: fromX, fromY, toX, toY',
            );
          }
          payload = await delegate.mcpDrag(
            fromX: fromX,
            fromY: fromY,
            toX: toX,
            toY: toY,
          );
        case 'cu_type':
          final text = args['text'] as String?;
          if (text == null) {
            return _toolError(id, 'Missing required argument: text');
          }
          payload = await delegate.mcpTypeText(text);
        default:
          return _rpcError(id, -32601, 'Unknown Computer Use tool: $name');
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
      return _toolError(id, 'Computer Use tool failed: $error');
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
