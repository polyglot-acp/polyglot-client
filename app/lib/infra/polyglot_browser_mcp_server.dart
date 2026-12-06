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

  /// Reads the current page's or target [url]'s title, URL, and rendered text
  /// excerpt using the built-in browser session.
  Future<Map<String, Object?>> readPage({String? url});

  /// Captures a compact structured snapshot of interactive DOM elements
  /// (links, buttons, inputs, headings) with stable `ref` IDs (`e1`, `e2`, …).
  Future<Map<String, Object?>> snapshotPage({int maxElements = 60});

  /// Clicks an interactive element on the active page by snapshot [ref], CSS
  /// [selector], or visible [text].
  Future<Map<String, Object?>> clickElement({
    String? ref,
    String? selector,
    String? text,
  });

  /// Focuses and types [text] into an input/textarea on the active page by
  /// snapshot [ref] or CSS [selector], optionally pressing Enter ([submit]).
  Future<Map<String, Object?>> typeIntoElement({
    required String text,
    String? ref,
    String? selector,
    bool clearFirst = true,
    bool submit = false,
  });

  /// Scrolls the active browser viewport (`up`, `down`, `top`, `bottom`).
  Future<Map<String, Object?>> scrollPage({
    required String direction,
    int pixels = 640,
  });

  /// Performs browser history navigation (`back`, `forward`, `reload`).
  Future<Map<String, Object?>> navigateHistory(String action);

  /// Captures a PNG screenshot of the active docked browser viewport,
  /// returning `{ok: true, imageBase64: ..., mimeType: 'image/png', url: ...}`.
  Future<Map<String, Object?>> captureScreenshot();

  /// Lists, opens, switches, or closes tabs in Polyglot's multi-tab browser
  /// (`action`: `'list'`, `'new'`, `'select'`, `'close'`).
  Future<Map<String, Object?>> manageTabs({
    required String action,
    String? url,
    String? tabId,
    int? index,
  });

  /// Searches consented imported Edge/Chrome history & bookmarks matching [query].
  Future<Map<String, Object?>> searchHistory(String query, {int limit = 15});
}

/// Built-in loopback Streamable HTTP MCP server (`127.0.0.1:0`) exposing
/// Polyglot's docked/popup browser, interactive DOM actions, and consented
/// history search to any HTTP-MCP ACP agent (Codex, Grok, Custom ACP,
/// Antigravity).
///
/// Also provides canonical ACP stdio `mcpServers` config builders for official
/// third-party Browser Use MCP servers (`@playwright/mcp` and
/// `chrome-devtools-mcp`) so Polyglot leverages industry-standard browser
/// automation rather than reimplementing CDP protocols from scratch.
final class PolyglotBrowserMcpServer {
  PolyglotBrowserMcpServer({required this.delegate});

  static const String serverName = 'polyglot_browser';
  static const String playwrightServerName = 'playwright_browser';
  static const String chromeDevToolsServerName = 'chrome_devtools_browser';

  /// Builds an ACP `McpServerStdio` entry for Microsoft's official
  /// `@playwright/mcp` server (`npx -y @playwright/mcp@latest`).
  static Map<String, Object?> buildPlaywrightStdioConfig({
    required String npxCommand,
    String? cdpEndpoint,
    String? browserChannel,
  }) {
    final args = <String>['-y', '@playwright/mcp@latest'];
    final endpoint = cdpEndpoint?.trim();
    if (endpoint != null && endpoint.isNotEmpty) {
      args.add('--cdp-endpoint=$endpoint');
    } else {
      final channel = browserChannel?.trim();
      if (channel != null && channel.isNotEmpty) {
        args.add('--browser=$channel');
      }
    }
    return <String, Object?>{
      'name': playwrightServerName,
      'command': npxCommand,
      'args': args,
      'env': const <Map<String, Object?>>[],
    };
  }

  /// Builds an ACP `McpServerStdio` entry for Google's official
  /// `chrome-devtools-mcp` server (`npx -y chrome-devtools-mcp@latest`).
  static Map<String, Object?> buildChromeDevToolsStdioConfig({
    required String npxCommand,
    bool autoConnect = false,
    String? browserUrl,
  }) {
    final args = <String>['-y', 'chrome-devtools-mcp@latest'];
    if (autoConnect) {
      args.add('--autoConnect');
    } else {
      final url = browserUrl?.trim();
      if (url != null && url.isNotEmpty) {
        args.add('--browserUrl=$url');
      }
    }
    return <String, Object?>{
      'name': chromeDevToolsServerName,
      'command': npxCommand,
      'args': args,
      'env': const <Map<String, Object?>>[],
    };
  }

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

    if (method == 'notifications/initialized' ||
        method.startsWith('notifications/')) {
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
            'version': '1.1.0',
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
          'Check Polyglot built-in browser availability (docked tab & popup), '
          'authenticated domain names, CDP state, and imported history counts.',
      'inputSchema': <String, Object?>{
        'type': 'object',
        'properties': const <String, Object?>{},
      },
      'annotations': <String, Object?>{'readOnlyHint': true},
    },
    <String, Object?>{
      'name': 'browser_open',
      'description':
          'Open or navigate an http/https URL inside Polyglot\'s docked '
          'built-in browser tab.',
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
          'Read rendered DOM title, URL, and text excerpt from the active '
          'built-in browser tab (supports JS SPAs) or a specified URL using '
          'the signed-in session.',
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
      'annotations': <String, Object?>{
        'readOnlyHint': true,
        'openWorldHint': true,
      },
    },
    <String, Object?>{
      'name': 'browser_snapshot',
      'description':
          'Capture a compact structured snapshot of interactive elements '
          '(links, buttons, inputs, headings) on the active page with stable '
          'ref IDs (e1, e2, …) for browser_click and browser_type.',
      'inputSchema': <String, Object?>{
        'type': 'object',
        'properties': <String, Object?>{
          'maxElements': <String, Object?>{
            'type': 'integer',
            'default': 60,
            'description': 'Maximum interactive elements to return (10–150).',
          },
        },
      },
      'annotations': <String, Object?>{'readOnlyHint': true},
    },
    <String, Object?>{
      'name': 'browser_click',
      'description':
          'Click a visible link, button, or control on the active browser page '
          'using a snapshot ref (e.g. "e3"), CSS selector, or visible text.',
      'inputSchema': <String, Object?>{
        'type': 'object',
        'properties': <String, Object?>{
          'ref': <String, Object?>{
            'type': 'string',
            'description': 'Element ref from browser_snapshot (e.g. "e3").',
          },
          'selector': <String, Object?>{
            'type': 'string',
            'description': 'Optional CSS selector fallback.',
          },
          'text': <String, Object?>{
            'type': 'string',
            'description': 'Optional visible button/link text fallback.',
          },
        },
      },
      'annotations': <String, Object?>{'openWorldHint': true},
    },
    <String, Object?>{
      'name': 'browser_type',
      'description':
          'Focus and type text into an input or textarea on the active browser '
          'page by snapshot ref or CSS selector (compatible with React/Vue inputs).',
      'inputSchema': <String, Object?>{
        'type': 'object',
        'required': <String>['text'],
        'properties': <String, Object?>{
          'text': <String, Object?>{'type': 'string'},
          'ref': <String, Object?>{
            'type': 'string',
            'description': 'Element ref from browser_snapshot (e.g. "e5").',
          },
          'selector': <String, Object?>{
            'type': 'string',
            'description': 'Optional CSS selector fallback.',
          },
          'clearFirst': <String, Object?>{
            'type': 'boolean',
            'default': true,
          },
          'submit': <String, Object?>{
            'type': 'boolean',
            'default': false,
            'description': 'Press Enter / submit enclosing form after typing.',
          },
        },
      },
      'annotations': <String, Object?>{'openWorldHint': true},
    },
    <String, Object?>{
      'name': 'browser_scroll',
      'description': 'Scroll the active browser page viewport.',
      'inputSchema': <String, Object?>{
        'type': 'object',
        'required': <String>['direction'],
        'properties': <String, Object?>{
          'direction': <String, Object?>{
            'type': 'string',
            'enum': <String>['down', 'up', 'top', 'bottom'],
          },
          'pixels': <String, Object?>{
            'type': 'integer',
            'default': 640,
          },
        },
      },
    },
    <String, Object?>{
      'name': 'browser_navigate',
      'description':
          'Navigate browser history on the active tab (back, forward, reload).',
      'inputSchema': <String, Object?>{
        'type': 'object',
        'required': <String>['action'],
        'properties': <String, Object?>{
          'action': <String, Object?>{
            'type': 'string',
            'enum': <String>['back', 'forward', 'reload'],
          },
        },
      },
    },
    <String, Object?>{
      'name': 'browser_screenshot',
      'description':
          'Capture a PNG screenshot of the active docked built-in browser viewport.',
      'inputSchema': <String, Object?>{
        'type': 'object',
        'properties': const <String, Object?>{},
      },
      'annotations': <String, Object?>{'readOnlyHint': true},
    },
    <String, Object?>{
      'name': 'browser_tabs',
      'description':
          'Manage multiple tabs in Polyglot\'s side-panel browser: list open tabs, open a new tab, switch to a tab by tab_id or 0-based index, or close a tab.',
      'inputSchema': <String, Object?>{
        'type': 'object',
        'required': <String>['action'],
        'properties': <String, Object?>{
          'action': <String, Object?>{
            'type': 'string',
            'enum': <String>['list', 'new', 'select', 'close'],
          },
          'url': <String, Object?>{
            'type': 'string',
            'description': 'Optional http/https URL when action is "new".',
          },
          'tab_id': <String, Object?>{
            'type': 'string',
            'description': 'Target tab ID when action is "select" or "close".',
          },
          'index': <String, Object?>{
            'type': 'integer',
            'description': '0-based tab index when action is "select" or "close".',
          },
        },
      },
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
        case 'browser_snapshot':
          final maxEl = (args['maxElements'] as num?)?.toInt().clamp(10, 150) ?? 60;
          payload = await delegate.snapshotPage(maxElements: maxEl);
        case 'browser_click':
          payload = await delegate.clickElement(
            ref: (args['ref'] as String?)?.trim(),
            selector: (args['selector'] as String?)?.trim(),
            text: (args['text'] as String?)?.trim(),
          );
        case 'browser_type':
          final text = args['text'] as String?;
          if (text == null) {
            return _toolError(id, 'Missing required argument: text');
          }
          payload = await delegate.typeIntoElement(
            text: text,
            ref: (args['ref'] as String?)?.trim(),
            selector: (args['selector'] as String?)?.trim(),
            clearFirst: args['clearFirst'] is bool ? args['clearFirst']! as bool : true,
            submit: args['submit'] == true,
          );
        case 'browser_scroll':
          final direction = (args['direction'] as String?)?.trim() ?? 'down';
          final pixels = (args['pixels'] as num?)?.toInt().clamp(100, 4000) ?? 640;
          payload = await delegate.scrollPage(direction: direction, pixels: pixels);
        case 'browser_navigate':
          final action = (args['action'] as String?)?.trim() ?? 'reload';
          payload = await delegate.navigateHistory(action);
        case 'browser_screenshot':
          final shot = await delegate.captureScreenshot();
          final b64 = shot['imageBase64'] as String?;
          if (shot['ok'] == true && b64 != null && b64.isNotEmpty) {
            final meta = Map<String, Object?>.of(shot)..remove('imageBase64');
            return _rpcResult(id, <String, Object?>{
              'content': <Map<String, Object?>>[
                <String, Object?>{
                  'type': 'image',
                  'data': b64,
                  'mimeType': (shot['mimeType'] as String?) ?? 'image/png',
                },
                <String, Object?>{
                  'type': 'text',
                  'text': const JsonEncoder.withIndent('  ').convert(meta),
                },
              ],
              'isError': false,
            });
          }
          payload = shot;
        case 'browser_tabs':
          final action = (args['action'] as String?)?.trim() ?? 'list';
          payload = await delegate.manageTabs(
            action: action,
            url: (args['url'] as String?)?.trim(),
            tabId: (args['tab_id'] as String?)?.trim(),
            index: (args['index'] as num?)?.toInt(),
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
