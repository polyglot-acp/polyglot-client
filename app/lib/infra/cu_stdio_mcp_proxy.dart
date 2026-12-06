import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'process_runner.dart';

/// Descriptor for a single tool discovered from an upstream MCP server via
/// `tools/list`.
@immutable
final class McpToolDescriptor {
  const McpToolDescriptor({
    required this.name,
    this.description = '',
    this.inputSchema = const <String, Object?>{},
  });

  final String name;
  final String description;
  final Map<String, Object?> inputSchema;

  Map<String, Object?> toJson() => <String, Object?>{
    'name': name,
    if (description.isNotEmpty) 'description': description,
    if (inputSchema.isNotEmpty) 'inputSchema': inputSchema,
  };
}

/// Normalized result returned by an upstream MCP `tools/call` invocation.
@immutable
final class McpToolCallResponse {
  const McpToolCallResponse({
    required this.ok,
    this.text = '',
    this.imageBase64,
    this.imageMimeType,
    this.rawContent = const <Map<String, Object?>>[],
    this.error,
  });

  final bool ok;
  final String text;
  final String? imageBase64;
  final String? imageMimeType;
  final List<Map<String, Object?>> rawContent;
  final String? error;
}

/// Lazy-spawning MCP JSON-RPC 2.0 over `stdio` proxy client (`M4-K` Follow-Up
/// PR C).
///
/// Guarantees `~0%` idle CPU:
/// - Does not start any child process on construction.
/// - Spawns lazily on the first [ensureConnected] or [callTool] invocation,
///   performs `initialize` → `notifications/initialized` → `tools/list`, and
///   reuses the warm process at `< 15 ms` steady-state latency.
/// - Automatically shuts down after [idleTimeout] with no activity.
/// - Immediately terminates the child process tree on [hardKill] (wired to
///   `ComputerUseService.emergencyStop()`).
final class StdioMcpProxyClient {
  StdioMcpProxyClient({
    required this.executable,
    required this.arguments,
    ProcessRunner? processRunner,
    this.workingDirectory,
    this.environment,
    this.idleTimeout = const Duration(minutes: 5),
    this.startupTimeout = const Duration(seconds: 15),
  }) : _runner = processRunner ?? const IoProcessRunner();

  final String executable;
  final List<String> arguments;
  final ProcessRunner _runner;
  final String? workingDirectory;
  final Map<String, String>? environment;
  final Duration idleTimeout;
  final Duration startupTimeout;

  ManagedProcess? _process;
  StreamSubscription<String>? _stdoutSub;
  StreamSubscription<String>? _stderrSub;
  Future<void>? _connecting;
  Timer? _idleTimer;
  int _nextId = 1;
  bool _disposed = false;

  final Map<int, Completer<Map<String, Object?>>> _pending =
      <int, Completer<Map<String, Object?>>>{};
  final List<String> _recentStderr = <String>[];
  List<McpToolDescriptor> _discoveredTools = const <McpToolDescriptor>[];
  String _serverName = '';

  bool get isConnected => _process != null && !_disposed;
  int? get pid => _process?.pid;
  String get serverName => _serverName;
  List<McpToolDescriptor> get discoveredTools => _discoveredTools;
  List<String> get recentStderr => List<String>.unmodifiable(_recentStderr);

  /// Lazily spawns the child MCP server and completes the MCP handshake.
  Future<void> ensureConnected() {
    if (_disposed) {
      return Future<void>.error(
        StateError('StdioMcpProxyClient has been disposed.'),
      );
    }
    if (_process != null && _connecting == null) {
      _resetIdleTimer();
      return Future<void>.value();
    }
    return _connecting ??= _connect();
  }

  Future<void> _connect() async {
    try {
      final proc = await _runner.start(
        executable,
        arguments,
        workingDirectory: workingDirectory,
        environment: environment,
      );
      if (_disposed) {
        proc.kill(ProcessSignal.sigkill);
        return;
      }
      _process = proc;
      _recentStderr.clear();

      _stdoutSub = proc.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen(
            _handleStdoutLine,
            onError: (Object err) {
              _recordStderr('stdout error: $err');
            },
          );

      _stderrSub = proc.stderr
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen(
            _recordStderr,
            onError: (_) {},
          );

      unawaited(
        proc.exitCode.then((code) {
          if (_process == proc) {
            _handleProcessExit(code);
          }
        }),
      );

      final initResp = await _sendRequest(
        'initialize',
        <String, Object?>{
          'protocolVersion': '2025-03-26',
          'capabilities': const <String, Object?>{},
          'clientInfo': const <String, Object?>{
            'name': 'polyglot-cu-gateway',
            'version': '1.0.0',
          },
        },
        timeout: startupTimeout,
      );
      final result = initResp['result'];
      if (result is Map<String, Object?>) {
        final info = result['serverInfo'];
        if (info is Map<String, Object?> && info['name'] is String) {
          _serverName = info['name']! as String;
        }
      }

      _sendNotification('notifications/initialized', const <String, Object?>{});

      final toolsResp = await _sendRequest(
        'tools/list',
        const <String, Object?>{},
        timeout: startupTimeout,
      );
      _discoveredTools = _parseToolsList(toolsResp['result']);
      _resetIdleTimer();
    } catch (error) {
      await _tearDown(killSignal: ProcessSignal.sigkill, reason: '$error');
      rethrow;
    } finally {
      _connecting = null;
    }
  }

  /// Invokes an upstream MCP tool by [toolName] with [arguments].
  Future<McpToolCallResponse> callTool(
    String toolName,
    Map<String, Object?> arguments, {
    Duration timeout = const Duration(seconds: 20),
  }) async {
    await ensureConnected();
    _resetIdleTimer();
    try {
      final resp = await _sendRequest(
        'tools/call',
        <String, Object?>{
          'name': toolName,
          'arguments': arguments,
        },
        timeout: timeout,
      );
      final rpcError = resp['error'];
      if (rpcError is Map<String, Object?>) {
        final msg = (rpcError['message'] as String?) ?? 'MCP RPC error';
        return McpToolCallResponse(ok: false, error: msg);
      }
      final result = resp['result'];
      if (result is! Map<String, Object?>) {
        return const McpToolCallResponse(
          ok: false,
          error: 'Invalid MCP tools/call response payload.',
        );
      }
      final isError = result['isError'] == true;
      final contentRaw = result['content'];
      final blocks = <Map<String, Object?>>[];
      final textParts = <String>[];
      String? imageB64;
      String? imageMime;

      if (contentRaw is List<Object?>) {
        for (final item in contentRaw) {
          if (item is! Map<Object?, Object?>) continue;
          final map = <String, Object?>{
            for (final entry in item.entries)
              if (entry.key is String) entry.key! as String: entry.value,
          };
          blocks.add(map);
          final type = map['type'] as String?;
          if (type == 'text' && map['text'] is String) {
            textParts.add(map['text']! as String);
          } else if (type == 'image' && map['data'] is String) {
            imageB64 ??= map['data']! as String;
            imageMime ??= (map['mimeType'] as String?) ?? 'image/png';
          }
        }
      }

      final combinedText = textParts.join('\n').trim();
      return McpToolCallResponse(
        ok: !isError,
        text: combinedText,
        imageBase64: imageB64,
        imageMimeType: imageMime,
        rawContent: List<Map<String, Object?>>.unmodifiable(blocks),
        error: isError
            ? (combinedText.isNotEmpty
                  ? combinedText
                  : 'Upstream MCP tool "$toolName" reported an error.')
            : null,
      );
    } catch (error) {
      return McpToolCallResponse(
        ok: false,
        error: 'Backend tool "$toolName" failed: $error',
      );
    }
  }

  /// Gracefully disconnects and terminates the child backend process.
  Future<void> disconnect() =>
      _tearDown(killSignal: ProcessSignal.sigterm, reason: 'Disconnected');

  /// Immediately force-kills the child backend process and fails all in-flight
  /// calls. Called by `ComputerUseService.emergencyStop()`.
  Future<void> hardKill({String reason = 'Terminated by emergency stop'}) =>
      _tearDown(killSignal: ProcessSignal.sigkill, reason: reason);

  Future<void> dispose() async {
    _disposed = true;
    await _tearDown(killSignal: ProcessSignal.sigkill, reason: 'Disposed');
  }

  Future<Map<String, Object?>> _sendRequest(
    String method,
    Map<String, Object?> params, {
    required Duration timeout,
  }) async {
    final proc = _process;
    if (proc == null) {
      throw StateError('MCP backend process is not running.');
    }
    final id = _nextId++;
    final completer = Completer<Map<String, Object?>>();
    _pending[id] = completer;

    final payload = jsonEncode(<String, Object?>{
      'jsonrpc': '2.0',
      'id': id,
      'method': method,
      'params': params,
    });
    try {
      proc.stdin.add(utf8.encode('$payload\n'));
    } catch (error) {
      _pending.remove(id);
      rethrow;
    }

    return completer.future.timeout(
      timeout,
      onTimeout: () {
        _pending.remove(id);
        throw TimeoutException(
          'MCP request "$method" timed out after ${timeout.inSeconds}s.',
          timeout,
        );
      },
    );
  }

  void _sendNotification(String method, Map<String, Object?> params) {
    final proc = _process;
    if (proc == null) return;
    final payload = jsonEncode(<String, Object?>{
      'jsonrpc': '2.0',
      'method': method,
      'params': params,
    });
    try {
      proc.stdin.add(utf8.encode('$payload\n'));
    } catch (_) {}
  }

  void _handleStdoutLine(String rawLine) {
    final trimmed = rawLine.trim();
    if (trimmed.isEmpty || !trimmed.startsWith('{')) return;
    try {
      final decoded = jsonDecode(trimmed);
      if (decoded is! Map<String, Object?>) return;
      final idRaw = decoded['id'];
      final id = idRaw is num ? idRaw.toInt() : null;
      if (id == null) return;
      final completer = _pending.remove(id);
      if (completer != null && !completer.isCompleted) {
        completer.complete(decoded);
      }
    } catch (_) {
      // Ignore non-JSON diagnostic lines written by noisy child servers.
    }
  }

  void _recordStderr(String line) {
    final trimmed = line.trim();
    if (trimmed.isEmpty) return;
    _recentStderr.add(trimmed);
    if (_recentStderr.length > 25) {
      _recentStderr.removeAt(0);
    }
  }

  void _handleProcessExit(int exitCode) {
    _idleTimer?.cancel();
    _idleTimer = null;
    _process = null;
    final stderrTail = _recentStderr.isEmpty
        ? ''
        : ' (${_recentStderr.last})';
    _failAllPending(
      'MCP backend exited unexpectedly with code $exitCode$stderrTail',
    );
  }

  Future<void> _tearDown({
    required ProcessSignal killSignal,
    required String reason,
  }) async {
    _idleTimer?.cancel();
    _idleTimer = null;
    final proc = _process;
    _process = null;
    final outSub = _stdoutSub;
    _stdoutSub = null;
    final errSub = _stderrSub;
    _stderrSub = null;
    _discoveredTools = const <McpToolDescriptor>[];
    _serverName = '';

    _failAllPending(reason);
    if (outSub != null) {
      unawaited(outSub.cancel());
    }
    if (errSub != null) {
      unawaited(errSub.cancel());
    }
    if (proc != null) {
      try {
        proc.kill(killSignal);
      } catch (_) {}
      try {
        await proc.stdin.close();
      } catch (_) {}
    }
  }

  void _failAllPending(String reason) {
    if (_pending.isEmpty) return;
    final copy = List<Completer<Map<String, Object?>>>.of(_pending.values);
    _pending.clear();
    for (final c in copy) {
      if (!c.isCompleted) {
        c.completeError(StateError(reason));
      }
    }
  }

  void _resetIdleTimer() {
    _idleTimer?.cancel();
    if (_disposed || idleTimeout <= Duration.zero) return;
    _idleTimer = Timer(idleTimeout, () {
      unawaited(disconnect());
    });
  }

  List<McpToolDescriptor> _parseToolsList(Object? result) {
    if (result is! Map<String, Object?>) return const <McpToolDescriptor>[];
    final raw = result['tools'];
    if (raw is! List<Object?>) return const <McpToolDescriptor>[];
    final out = <McpToolDescriptor>[];
    for (final item in raw) {
      if (item is! Map<Object?, Object?>) continue;
      final name = item['name'];
      if (name is! String || name.trim().isEmpty) continue;
      final desc = item['description'] is String
          ? item['description']! as String
          : '';
      final schemaRaw = item['inputSchema'];
      final schema = schemaRaw is Map<Object?, Object?>
          ? <String, Object?>{
              for (final e in schemaRaw.entries)
                if (e.key is String) e.key! as String: e.value,
            }
          : const <String, Object?>{};
      out.add(
        McpToolDescriptor(
          name: name.trim(),
          description: desc,
          inputSchema: schema,
        ),
      );
    }
    return List<McpToolDescriptor>.unmodifiable(out);
  }
}
