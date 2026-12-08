import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';

import 'cu_stdio_mcp_proxy.dart';

/// Delegate implemented by `ComputerUseService` so the Infra-layer MCP server
/// stays cleanly decoupled from Services and UI (ADR 0003).
abstract interface class ComputerUseMcpDelegate {
  Future<Map<String, Object?>> mcpStatus();
  Future<Map<String, Object?>> mcpListWindows({int limit = 25, String? app});
  Future<Map<String, Object?>> mcpInspectUiTree({
    String? windowTitle,
    int? windowId,
  });
  Future<Map<String, Object?>> mcpScreenshot({
    String? windowTitle,
    int? windowId,
  });
  Future<Map<String, Object?>> mcpClick({
    int? x,
    int? y,
    String? elementId,
    String button = 'left',
    bool doubleClick = false,
  });
  Future<Map<String, Object?>> mcpDrag({
    required int fromX,
    required int fromY,
    required int toX,
    required int toY,
  });
  Future<Map<String, Object?>> mcpTypeText(String text, {String? elementId});
  Future<Map<String, Object?>> mcpHotkey(String keys);
  Future<Map<String, Object?>> mcpScroll({
    required int deltaY,
    int deltaX = 0,
    int? x,
    int? y,
  });
  Future<Map<String, Object?>> mcpFocusWindow({
    String? windowTitle,
    String? processName,
    int? pid,
  });
  Future<Map<String, Object?>> mcpBackendCall({
    required String toolName,
    Map<String, Object?> arguments = const <String, Object?>{},
  });
  Future<
    ({String backendId, String backendLabel, List<McpToolDescriptor> tools})?
  >
  mcpDiscoverNativeBackendTools();
}

/// Loopback Streamable HTTP MCP server (`127.0.0.1:0` + per-launch random
/// Bearer token) exposing Polyglot's Cross-Platform Computer Use tools (`M4-K`)
/// to any HTTP-MCP ACP agent strictly when opted in by the user.
///
/// Acts as Polyglot's mandatory Safety, Policy & Elevation Gateway in front of
/// lazily spawned third-party `stdio` backends (`Terminator`, `Peekaboo`, `CUA`,
/// or `Custom`) and Polyglot's built-in fallback engine.
final class PolyglotComputerUseMcpServer {
  PolyglotComputerUseMcpServer({required this.delegate});

  static const String serverName = 'polyglot_computer_use';

  /// Internal payload keys extracted into native MCP `image` content blocks
  /// rather than dumped raw into JSON text content.
  static const String imageBase64Key = '_mcpImageBase64';
  static const String imageMimeTypeKey = '_mcpImageMimeType';

  final ComputerUseMcpDelegate delegate;

  HttpServer? _server;
  String? _authToken;
  Future<void>? _starting;
  bool _closed = false;
  final Map<String, String> _exposedNativeToolMap = <String, String>{};

  static final RegExp _toolNameUnsafeRe = RegExp(r'[^a-zA-Z0-9_-]+');
  static const Set<String> _excludedNativeTools = <String>{
    // Filter out non-GUI shell/file/workflow tools bundled by Terminator so
    // the Computer Use MCP server stays focused on desktop automation.
    'run_command',
    'write_file',
    'read_file',
    'edit_file',
    'grep_files',
    'glob_files',
    'copy_content',
    'ask_user',
    'typecheck_workflow',
    'execute_sequence',
    'stop_execution',
  };

  static const Set<String> _alwaysReadOnlyNativeTools = <String>{
    'permissions',
    'see',
    'inspect_ui',
    'image',
    'capture',
    'screen',
    'list',
    'verify_state',
    'get_applications_and_windows_list',
    'get_window_tree',
    'get_focused_window_tree',
    'capture_screenshot',
    'computer_screenshot',
    'computer_get_accessibility_tree',
    'computer_window_list',
    'connect_status',
    'sandbox_list',
    'list_windows',
  };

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
      if (request.method == 'DELETE') {
        request.response.statusCode = HttpStatus.noContent;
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
            'version': '1.1.0',
          },
        });
      case 'ping':
        return _rpcResult(id, const <String, Object?>{});
      case 'tools/list':
        return _rpcResult(id, <String, Object?>{
          'tools': await _buildToolDefs(),
        });
      case 'tools/call':
        return _handleToolCall(id, params);
      default:
        return _rpcError(id, -32601, 'Method not found: $method');
    }
  }

  static String _sanitizeToolSegment(String raw) => raw
      .trim()
      .toLowerCase()
      .replaceAll(_toolNameUnsafeRe, '_')
      .replaceAll(RegExp(r'_+'), '_')
      .replaceAll(RegExp(r'^_+|_+$'), '');

  Future<List<Map<String, Object?>>> _buildToolDefs() async {
    final baseTools = _toolDefs();
    final registeredNames = <String>{
      for (final t in baseTools)
        if (t['name'] is String) t['name']! as String,
    };
    _exposedNativeToolMap.clear();

    final discovered = await delegate.mcpDiscoverNativeBackendTools();
    if (discovered == null || discovered.tools.isEmpty) {
      return baseTools;
    }

    final backendSeg = _sanitizeToolSegment(discovered.backendId);
    final prefix = backendSeg.isEmpty ? 'cu_native_' : 'cu_${backendSeg}_';
    final combined = <Map<String, Object?>>[...baseTools];

    for (final tool in discovered.tools) {
      if (_excludedNativeTools.contains(tool.name.trim().toLowerCase())) {
        continue;
      }
      final toolSeg = _sanitizeToolSegment(tool.name);
      if (toolSeg.isEmpty) continue;
      final exposedName = '$prefix$toolSeg';
      if (!registeredNames.add(exposedName)) continue;

      _exposedNativeToolMap[exposedName] = tool.name;
      final schema = tool.inputSchema.isNotEmpty
          ? <String, Object?>{
              'type': 'object',
              ...tool.inputSchema,
              if (!tool.inputSchema.containsKey('properties'))
                'properties': const <String, Object?>{},
            }
          : const <String, Object?>{
              'type': 'object',
              'properties': <String, Object?>{},
            };
      final desc = tool.description.trim();
      final fullDescription = desc.isEmpty
          ? '[${discovered.backendLabel} native via Polyglot safety gateway] Invoke upstream "${tool.name}".'
          : '[${discovered.backendLabel} native via Polyglot safety gateway] $desc';
      final isReadOnly = _alwaysReadOnlyNativeTools.contains(
        tool.name.toLowerCase(),
      );
      combined.add(<String, Object?>{
        'name': exposedName,
        'description': fullDescription,
        'inputSchema': schema,
        if (isReadOnly)
          'annotations': const <String, Object?>{'readOnlyHint': true},
      });
    }
    return combined;
  }

  List<Map<String, Object?>> _toolDefs() => <Map<String, Object?>>[
    <String, Object?>{
      'name': 'cu_status',
      'description':
          'Inspect Computer Use readiness, active backend (Terminator, Peekaboo, CUA, Built-in, Custom), tier, kill-switch state, and OS permissions.',
      'inputSchema': <String, Object?>{'type': 'object', 'properties': const {}},
      'annotations': <String, Object?>{'readOnlyHint': true},
    },
    <String, Object?>{
      'name': 'cu_list_windows',
      'description':
          'List open visible desktop windows (filters sensitive blocked apps automatically). Pass optional app to query detailed window metadata (IDs, bounds, off-screen state) via the active backend.',
      'inputSchema': <String, Object?>{
        'type': 'object',
        'properties': <String, Object?>{
          'limit': <String, Object?>{'type': 'integer', 'default': 25},
          'app': <String, Object?>{
            'type': 'string',
            'description':
                'Optional application name, bundle ID, or PID filter.',
          },
        },
      },
      'annotations': <String, Object?>{'readOnlyHint': true},
    },
    <String, Object?>{
      'name': 'cu_ui_tree',
      'description':
          'Inspect structured UI Automation / macOS AX accessibility tree for a desktop window (wrapped in XPIA untrusted-data framing).',
      'inputSchema': <String, Object?>{
        'type': 'object',
        'properties': <String, Object?>{
          'windowTitle': <String, Object?>{
            'type': 'string',
            'description': 'Optional application name or window title filter.',
          },
          'windowId': <String, Object?>{
            'type': 'integer',
            'description':
                'Optional exact OS window ID (e.g. from Peekaboo window list).',
          },
        },
      },
      'annotations': <String, Object?>{'readOnlyHint': true},
    },
    <String, Object?>{
      'name': 'cu_screenshot',
      'description':
          'Capture a desktop or window screenshot (JPEG/PNG) and return it as an inline MCP image block alongside desktopBounds and scaleX/scaleY coordinate metadata.',
      'inputSchema': <String, Object?>{
        'type': 'object',
        'properties': <String, Object?>{
          'windowTitle': <String, Object?>{
            'type': 'string',
            'description':
                'Optional application name or window target (e.g. "frontmost", "Safari").',
          },
          'windowId': <String, Object?>{
            'type': 'integer',
            'description':
                'Optional exact OS window ID to capture a specific window.',
          },
        },
      },
      'annotations': <String, Object?>{'readOnlyHint': true},
    },
    <String, Object?>{
      'name': 'cu_click',
      'description':
          'Send a mouse click at absolute physical desktop coordinates (x, y) — map downscaled cu_screenshot image pixels via desktopBounds.left + x*scaleX and desktopBounds.top + y*scaleY — or target a semantic elementId/selector via the active backend.',
      'inputSchema': <String, Object?>{
        'type': 'object',
        'properties': <String, Object?>{
          'x': <String, Object?>{'type': 'integer'},
          'y': <String, Object?>{'type': 'integer'},
          'elementId': <String, Object?>{
            'type': 'string',
            'description':
                'Optional accessibility element ID or selector (e.g. Peekaboo B1 or Terminator selector).',
          },
          'button': <String, Object?>{'type': 'string', 'default': 'left'},
          'doubleClick': <String, Object?>{'type': 'boolean', 'default': false},
        },
      },
    },
    <String, Object?>{
      'name': 'cu_drag',
      'description':
          'Drag with the left mouse button from (fromX, fromY) to (toX, toY).',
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
      'description':
          'Type Unicode text into the currently focused desktop control or optional semantic elementId/selector.',
      'inputSchema': <String, Object?>{
        'type': 'object',
        'required': <String>['text'],
        'properties': <String, Object?>{
          'text': <String, Object?>{'type': 'string'},
          'elementId': <String, Object?>{'type': 'string'},
        },
      },
    },
    <String, Object?>{
      'name': 'cu_hotkey',
      'description':
          'Press a keyboard shortcut or key chord (e.g. "Ctrl+S", "Alt+Tab", "Cmd+C", "Enter").',
      'inputSchema': <String, Object?>{
        'type': 'object',
        'required': <String>['keys'],
        'properties': <String, Object?>{
          'keys': <String, Object?>{'type': 'string'},
        },
      },
    },
    <String, Object?>{
      'name': 'cu_scroll',
      'description':
          'Scroll vertically (deltaY > 0 down, < 0 up) and/or horizontally (deltaX), optionally at (x, y).',
      'inputSchema': <String, Object?>{
        'type': 'object',
        'required': <String>['deltaY'],
        'properties': <String, Object?>{
          'deltaY': <String, Object?>{'type': 'integer'},
          'deltaX': <String, Object?>{'type': 'integer', 'default': 0},
          'x': <String, Object?>{'type': 'integer'},
          'y': <String, Object?>{'type': 'integer'},
        },
      },
    },
    <String, Object?>{
      'name': 'cu_focus_window',
      'description':
          'Bring a non-blocked desktop window to the foreground by windowTitle, processName, or pid.',
      'inputSchema': <String, Object?>{
        'type': 'object',
        'properties': <String, Object?>{
          'windowTitle': <String, Object?>{'type': 'string'},
          'processName': <String, Object?>{'type': 'string'},
          'pid': <String, Object?>{'type': 'integer'},
        },
      },
    },
    <String, Object?>{
      'name': 'cu_backend_call',
      'description':
          'Invoke a native tool on the active external Computer Use backend (Terminator, Peekaboo, CUA, or Custom) through Polyglot\'s safety gateway. Pass toolName "__list__" to discover upstream tools lazily.',
      'inputSchema': <String, Object?>{
        'type': 'object',
        'required': <String>['toolName'],
        'properties': <String, Object?>{
          'toolName': <String, Object?>{'type': 'string'},
          'arguments': <String, Object?>{'type': 'object'},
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
          payload = await delegate.mcpListWindows(
            limit: limit,
            app: (args['app'] as String?)?.trim(),
          );
        case 'cu_ui_tree':
          payload = await delegate.mcpInspectUiTree(
            windowTitle: (args['windowTitle'] as String?)?.trim(),
            windowId: (args['windowId'] as num?)?.toInt(),
          );
        case 'cu_screenshot':
          payload = await delegate.mcpScreenshot(
            windowTitle: (args['windowTitle'] as String?)?.trim(),
            windowId: (args['windowId'] as num?)?.toInt(),
          );
        case 'cu_click':
          final x = (args['x'] as num?)?.toInt();
          final y = (args['y'] as num?)?.toInt();
          final elementId = (args['elementId'] as String?)?.trim();
          if ((x == null || y == null) &&
              (elementId == null || elementId.isEmpty)) {
            return _toolError(
              id,
              'Provide either integer (x, y) coordinates or a semantic elementId.',
            );
          }
          payload = await delegate.mcpClick(
            x: x,
            y: y,
            elementId: elementId,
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
          payload = await delegate.mcpTypeText(
            text,
            elementId: (args['elementId'] as String?)?.trim(),
          );
        case 'cu_hotkey':
          final keys = (args['keys'] as String?)?.trim();
          if (keys == null || keys.isEmpty) {
            return _toolError(id, 'Missing required argument: keys');
          }
          payload = await delegate.mcpHotkey(keys);
        case 'cu_scroll':
          final deltaY = (args['deltaY'] as num?)?.toInt();
          if (deltaY == null) {
            return _toolError(id, 'Missing required integer argument: deltaY');
          }
          payload = await delegate.mcpScroll(
            deltaY: deltaY,
            deltaX: (args['deltaX'] as num?)?.toInt() ?? 0,
            x: (args['x'] as num?)?.toInt(),
            y: (args['y'] as num?)?.toInt(),
          );
        case 'cu_focus_window':
          payload = await delegate.mcpFocusWindow(
            windowTitle: (args['windowTitle'] as String?)?.trim(),
            processName: (args['processName'] as String?)?.trim(),
            pid: (args['pid'] as num?)?.toInt(),
          );
        case 'cu_backend_call':
          final toolName = (args['toolName'] as String?)?.trim();
          if (toolName == null || toolName.isEmpty) {
            return _toolError(id, 'Missing required argument: toolName');
          }
          final rawToolArgs = args['arguments'];
          final toolArgs = rawToolArgs is Map<Object?, Object?>
              ? <String, Object?>{
                  for (final e in rawToolArgs.entries)
                    if (e.key is String) e.key! as String: e.value,
                }
              : const <String, Object?>{};
          payload = await delegate.mcpBackendCall(
            toolName: toolName,
            arguments: toolArgs,
          );
        default:
          var upstreamName = name != null ? _exposedNativeToolMap[name] : null;
          if (upstreamName == null && name != null && name.startsWith('cu_')) {
            await _buildToolDefs();
            upstreamName = _exposedNativeToolMap[name];
          }
          if (upstreamName != null) {
            payload = await delegate.mcpBackendCall(
              toolName: upstreamName,
              arguments: args,
            );
          } else {
            return _rpcError(id, -32601, 'Unknown Computer Use tool: $name');
          }
      }

      final imageBase64 = payload[imageBase64Key] as String?;
      final imageMime = (payload[imageMimeTypeKey] as String?) ?? 'image/png';
      final sanitized = <String, Object?>{
        for (final entry in payload.entries)
          if (entry.key != imageBase64Key && entry.key != imageMimeTypeKey)
            entry.key: entry.value,
      };

      final contentBlocks = <Map<String, Object?>>[
        if (imageBase64 != null && imageBase64.isNotEmpty)
          <String, Object?>{
            'type': 'image',
            'data': imageBase64,
            'mimeType': imageMime,
          },
        <String, Object?>{
          'type': 'text',
          'text': const JsonEncoder.withIndent('  ').convert(sanitized),
        },
      ];

      return _rpcResult(id, <String, Object?>{
        'content': contentBlocks,
        'isError': sanitized['ok'] == false,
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
