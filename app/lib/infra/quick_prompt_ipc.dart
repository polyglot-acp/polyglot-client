import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import 'quick_prompt_bridge.dart';

/// Parses `--qp-port=<int>` and `--qp-token=<hex>` from child-process CLI args.
final class QuickPromptChildArgs {
  const QuickPromptChildArgs({required this.port, required this.token});

  final int port;
  final String token;

  static QuickPromptChildArgs? parse(List<String> args) {
    int? port;
    String? token;
    for (final raw in args) {
      if (raw.startsWith('--qp-port=')) {
        port = int.tryParse(raw.substring('--qp-port='.length).trim());
      } else if (raw.startsWith('--qp-token=')) {
        token = raw.substring('--qp-token='.length).trim();
      }
    }
    if (port == null || port <= 0 || token == null || token.isEmpty) {
      return null;
    }
    return QuickPromptChildArgs(port: port, token: token);
  }
}

bool _constantTimeEquals(String a, String b) {
  final aBytes = utf8.encode(a);
  final bBytes = utf8.encode(b);
  if (aBytes.length != bBytes.length) return false;
  var diff = 0;
  for (var i = 0; i < aBytes.length; i++) {
    diff |= aBytes[i] ^ bBytes[i];
  }
  return diff == 0;
}

String _generateAuthToken() {
  final rng = Random.secure();
  final buf = StringBuffer();
  for (var i = 0; i < 32; i++) {
    buf.write(rng.nextInt(256).toRadixString(16).padLeft(2, '0'));
  }
  return buf.toString();
}

/// Authenticated loopback TCP server owned by the main Polyglot process to
/// communicate with an isolated Windows child Quick-Prompt process
/// (`polyglot.exe --quick-prompt-panel`).
final class QuickPromptIpcServer {
  QuickPromptIpcServer({
    this.onSubmit,
    this.onExpandToMain,
    this.onDismissed,
    this.onDraftStateChanged,
    this.onSelectTarget,
    this.onSelectAgent,
    this.onRespondPermission,
    this.onClientDisconnected,
  }) : authToken = _generateAuthToken();

  final String authToken;
  final void Function(QuickPromptSubmitRequest request)? onSubmit;
  final void Function(String? sessionId)? onExpandToMain;
  final VoidCallback? onDismissed;
  final void Function(bool hasDraft)? onDraftStateChanged;
  final void Function(String? sessionId)? onSelectTarget;
  final void Function(String agentId)? onSelectAgent;
  final void Function(QuickPromptPermissionDecision decision)?
  onRespondPermission;
  final VoidCallback? onClientDisconnected;

  ServerSocket? _server;
  Socket? _client;
  StreamSubscription<String>? _clientSub;
  Completer<bool>? _readyCompleter;
  bool _isReady = false;
  bool _closed = false;

  int? get port => _server?.port;
  bool get isRunning => _server != null && !_closed;
  bool get isClientReady => _isReady && _client != null;

  Future<int> start() async {
    if (_server != null) return _server!.port;
    _closed = false;
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    _server = server;
    server.listen(_handleConnection, onError: (_) {});
    return server.port;
  }

  /// Waits for the child process to authenticate and report `ready`.
  Future<bool> waitUntilReady({
    Duration timeout = const Duration(seconds: 6),
  }) async {
    if (isClientReady) return true;
    final completer = _readyCompleter ??= Completer<bool>();
    try {
      return await completer.future.timeout(timeout, onTimeout: () => false);
    } catch (_) {
      return false;
    }
  }

  void _handleConnection(Socket socket) {
    if (_closed) {
      socket.destroy();
      return;
    }
    var authenticated = false;
    StreamSubscription<String>? sub;
    sub = utf8.decoder
        .bind(socket)
        .transform(const LineSplitter())
        .listen(
          (line) {
            if (line.trim().isEmpty) return;
            Map<Object?, Object?> decoded;
            try {
              final raw = jsonDecode(line);
              if (raw is! Map<Object?, Object?>) {
                socket.destroy();
                return;
              }
              decoded = raw;
            } catch (_) {
              socket.destroy();
              return;
            }

            final type = decoded['type'] as String?;
            if (!authenticated) {
              final token = decoded['token'] as String?;
              if (type != 'auth' ||
                  token == null ||
                  !_constantTimeEquals(token, authToken)) {
                socket.destroy();
                return;
              }
              authenticated = true;
              // Replace any stale previous client cleanly.
              if (_client != null && !identical(_client, socket)) {
                unawaited(_clientSub?.cancel());
                _client?.destroy();
              }
              _client = socket;
              _clientSub = sub;
              return;
            }

            _handleAuthenticatedMessage(type, decoded);
          },
          onError: (_) => _onSocketClosed(socket),
          onDone: () => _onSocketClosed(socket),
          cancelOnError: true,
        );
  }

  void _handleAuthenticatedMessage(
    String? type,
    Map<Object?, Object?> message,
  ) {
    switch (type) {
      case 'ready':
        _isReady = true;
        if (_readyCompleter != null && !_readyCompleter!.isCompleted) {
          _readyCompleter!.complete(true);
        }
      case 'submit':
        final payload = message['payload'];
        if (payload is Map<Object?, Object?>) {
          onSubmit?.call(QuickPromptSubmitRequest.fromJson(payload));
        }
      case 'expandToMain':
        final raw = message['sessionId'] as String?;
        onExpandToMain?.call((raw != null && raw.isNotEmpty) ? raw : null);
      case 'dismissed':
        if (message['hasDraft'] is bool) {
          onDraftStateChanged?.call(message['hasDraft']! as bool);
        }
        onDismissed?.call();
      case 'draftState':
        if (message['hasDraft'] is bool) {
          onDraftStateChanged?.call(message['hasDraft']! as bool);
        }
      case 'selectTarget':
        final raw = message['sessionId'] as String?;
        onSelectTarget?.call((raw != null && raw.isNotEmpty) ? raw : null);
      case 'selectAgent':
        final agentId = message['agentId'] as String?;
        if (agentId != null && agentId.isNotEmpty) {
          onSelectAgent?.call(agentId);
        }
      case 'respondPermission':
        final payload = message['payload'];
        if (payload is Map<Object?, Object?>) {
          final decision = QuickPromptPermissionDecision.fromJson(payload);
          if (decision.sessionId.isNotEmpty) {
            onRespondPermission?.call(decision);
          }
        }
    }
  }

  void _onSocketClosed(Socket socket) {
    if (!identical(_client, socket)) return;
    _client = null;
    _clientSub = null;
    _isReady = false;
    if (_readyCompleter != null && !_readyCompleter!.isCompleted) {
      _readyCompleter!.complete(false);
    }
    _readyCompleter = null;
    onClientDisconnected?.call();
  }

  bool _send(Map<String, Object?> frame) {
    final client = _client;
    if (client == null || _closed) return false;
    try {
      client.writeln(jsonEncode(frame));
      return true;
    } catch (_) {
      return false;
    }
  }

  bool sendShow({
    required QuickPromptStatePayload state,
    double width = QuickPromptStatePayload.defaultWidth,
    double? height,
    List<int>? anchorRect,
    List<String>? initialPaths,
  }) => _send(<String, Object?>{
    'type': 'show',
    'width': width,
    'height': height ?? state.preferredHeight,
    'state': state.toJson(),
    if (anchorRect != null && anchorRect.length >= 4)
      'anchorRect': anchorRect.take(4).toList(growable: false),
    if (initialPaths != null && initialPaths.isNotEmpty)
      'initialPaths': initialPaths,
  });

  bool sendHide() => _send(const <String, Object?>{'type': 'hide'});

  bool sendState(QuickPromptStatePayload state) =>
      _send(<String, Object?>{'type': 'state', 'state': state.toJson()});

  bool sendShutdown() => _send(const <String, Object?>{'type': 'shutdown'});

  Future<void> close() async {
    if (_closed) return;
    sendShutdown();
    _closed = true;
    _isReady = false;
    if (_readyCompleter != null && !_readyCompleter!.isCompleted) {
      _readyCompleter!.complete(false);
    }
    _readyCompleter = null;
    final client = _client;
    _client = null;
    if (client != null) {
      try {
        await client.flush().timeout(const Duration(milliseconds: 150));
      } catch (_) {}
      await _clientSub?.cancel();
      _clientSub = null;
      try {
        await client.close();
      } catch (_) {
        client.destroy();
      }
    } else {
      await _clientSub?.cancel();
      _clientSub = null;
    }
    final server = _server;
    _server = null;
    await server?.close();
  }
}

/// Client side of the authenticated loopback IPC channel run inside the
/// isolated child Quick-Prompt process (`polyglot.exe --quick-prompt-panel`).
final class QuickPromptIpcClient {
  QuickPromptIpcClient({
    required this.port,
    required this.token,
    this.onShow,
    this.onHide,
    this.onState,
    this.onShutdown,
    this.onDisconnected,
  });

  final int port;
  final String token;
  final void Function({
    required double width,
    required double height,
    required QuickPromptStatePayload state,
    List<int>? anchorRect,
    List<String>? initialPaths,
  })?
  onShow;
  final VoidCallback? onHide;
  final void Function(QuickPromptStatePayload state)? onState;
  final VoidCallback? onShutdown;
  final VoidCallback? onDisconnected;

  Socket? _socket;
  StreamSubscription<String>? _sub;
  bool _closed = false;

  Future<bool> connect({
    Duration timeout = const Duration(seconds: 5),
  }) async {
    if (_closed) return false;
    try {
      final socket = await Socket.connect(
        InternetAddress.loopbackIPv4,
        port,
        timeout: timeout,
      );
      _socket = socket;
      _sub = utf8.decoder
          .bind(socket)
          .transform(const LineSplitter())
          .listen(
            _handleLine,
            onError: (_) => _handleDisconnect(),
            onDone: _handleDisconnect,
            cancelOnError: true,
          );
      _send(<String, Object?>{'type': 'auth', 'token': token});
      _send(const <String, Object?>{'type': 'ready'});
      return true;
    } catch (_) {
      return false;
    }
  }

  void _handleLine(String line) {
    if (line.trim().isEmpty) return;
    Map<Object?, Object?> decoded;
    try {
      final raw = jsonDecode(line);
      if (raw is! Map<Object?, Object?>) return;
      decoded = raw;
    } catch (_) {
      return;
    }
    switch (decoded['type'] as String?) {
      case 'show':
        final rawState = decoded['state'];
        if (rawState is Map<Object?, Object?>) {
          final state = QuickPromptStatePayload.fromJson(rawState);
          final w = (decoded['width'] is num)
              ? (decoded['width']! as num).toDouble()
              : QuickPromptStatePayload.defaultWidth;
          final h = (decoded['height'] is num)
              ? (decoded['height']! as num).toDouble()
              : state.preferredHeight;
          List<int>? anchorRect;
          final rawAnchor = decoded['anchorRect'];
          if (rawAnchor is List && rawAnchor.length >= 4) {
            final parsed = rawAnchor
                .take(4)
                .map((v) => v is num ? v.round() : null);
            if (parsed.every((v) => v != null)) {
              anchorRect = parsed.cast<int>().toList(growable: false);
            }
          }
          List<String>? initialPaths;
          final rawPaths = decoded['initialPaths'];
          if (rawPaths is List) {
            final cleaned = rawPaths
                .whereType<String>()
                .map((s) => s.trim())
                .where((s) => s.isNotEmpty)
                .toList(growable: false);
            if (cleaned.isNotEmpty) {
              initialPaths = cleaned;
            }
          }
          onShow?.call(
            width: w,
            height: h,
            state: state,
            anchorRect: anchorRect,
            initialPaths: initialPaths,
          );
        }
      case 'hide':
        onHide?.call();
      case 'state':
        final rawState = decoded['state'];
        if (rawState is Map<Object?, Object?>) {
          onState?.call(QuickPromptStatePayload.fromJson(rawState));
        }
      case 'shutdown':
        onShutdown?.call();
    }
  }

  void _handleDisconnect() {
    if (_closed) return;
    _closed = true;
    _socket = null;
    _sub = null;
    onDisconnected?.call();
  }

  void _send(Map<String, Object?> frame) {
    final socket = _socket;
    if (socket == null || _closed) return;
    try {
      socket.writeln(jsonEncode(frame));
    } catch (_) {}
  }

  void sendSubmit(QuickPromptSubmitRequest request) =>
      _send(<String, Object?>{'type': 'submit', 'payload': request.toJson()});

  void sendExpandToMain(String? sessionId) =>
      _send(<String, Object?>{'type': 'expandToMain', 'sessionId': sessionId});

  void sendDismissed({bool? hasDraft}) =>
      _send(<String, Object?>{'type': 'dismissed', 'hasDraft': ?hasDraft});

  void sendDraftState({required bool hasDraft}) =>
      _send(<String, Object?>{'type': 'draftState', 'hasDraft': hasDraft});

  void sendSelectTarget(String? sessionId) =>
      _send(<String, Object?>{'type': 'selectTarget', 'sessionId': sessionId});

  void sendSelectAgent(String agentId) =>
      _send(<String, Object?>{'type': 'selectAgent', 'agentId': agentId});

  void sendRespondPermission(QuickPromptPermissionDecision decision) => _send(
    <String, Object?>{'type': 'respondPermission', 'payload': decision.toJson()},
  );

  Future<void> dispose() async {
    _closed = true;
    await _sub?.cancel();
    _sub = null;
    _socket?.destroy();
    _socket = null;
  }
}

/// Manages a lazily spawned isolated child `polyglot.exe --quick-prompt-panel`
/// process on Windows so the main process never initializes a second
/// `FlutterDesktopEngine` / Impeller OpenGL ES context.
///
/// To keep background memory near zero when Quick-Prompt is not in active use,
/// the child process is gracefully reaped after [idleReapTimeout] hidden
/// (default 5 minutes), unless the user has an unsent draft or attachment in
/// the composer.
final class QuickPromptProcessHost {
  QuickPromptProcessHost({
    this.getMainWindowHandle,
    this.onSubmit,
    this.onExpandToMain,
    this.onDismissed,
    this.onSelectTarget,
    this.onSelectAgent,
    this.onRespondPermission,
    this.executablePath,
    this.idleReapTimeout = defaultIdleReapTimeout,
    @visibleForTesting this.isSupportedOverride,
    @visibleForTesting this.processStarter,
    @visibleForTesting
    this.shutdownGraceTimeout = const Duration(milliseconds: 500),
  });

  static const Duration defaultIdleReapTimeout = Duration(minutes: 5);

  final Future<int?> Function()? getMainWindowHandle;
  final void Function(QuickPromptSubmitRequest request)? onSubmit;
  final void Function(String? sessionId)? onExpandToMain;
  final VoidCallback? onDismissed;
  final void Function(String? sessionId)? onSelectTarget;
  final void Function(String agentId)? onSelectAgent;
  final void Function(QuickPromptPermissionDecision decision)?
  onRespondPermission;
  final String? executablePath;
  final Duration idleReapTimeout;
  final Duration shutdownGraceTimeout;
  @visibleForTesting
  final bool? isSupportedOverride;
  @visibleForTesting
  final Future<Process> Function(
    String executable,
    List<String> arguments,
    String workingDirectory,
  )?
  processStarter;

  QuickPromptIpcServer? _server;
  Process? _child;
  Future<bool>? _spawningFuture;
  Timer? _idleReapTimer;
  bool _visible = false;
  bool _childHasUnsentDraft = false;
  bool _disposed = false;

  bool get isSupported =>
      isSupportedOverride ??
      (!kIsWeb &&
          Platform.isWindows &&
          !Platform.environment.containsKey('FLUTTER_TEST'));

  bool get hasRunningChild => _child != null;
  bool get isVisible => _visible;
  bool get childHasUnsentDraft => _childHasUnsentDraft;
  bool get hasPendingIdleReap => _idleReapTimer?.isActive ?? false;

  Future<bool> _ensureChildReady() async {
    if (_disposed || !isSupported) return false;
    if (_server != null && _server!.isClientReady && _child != null) {
      return true;
    }
    if (_spawningFuture != null) {
      return _spawningFuture!;
    }
    final future = _spawnAndConnect();
    _spawningFuture = future;
    try {
      return await future;
    } finally {
      if (identical(_spawningFuture, future)) {
        _spawningFuture = null;
      }
    }
  }

  Future<bool> _spawnAndConnect() async {
    try {
      final exe = executablePath ?? Platform.resolvedExecutable;
      if (exe.isEmpty ||
          (processStarter == null && !File(exe).existsSync())) {
        return false;
      }

      var server = _server;
      if (server == null || !server.isRunning) {
        server = QuickPromptIpcServer(
          onSubmit: onSubmit,
          onExpandToMain: onExpandToMain,
          onDismissed: _handleChildDismissed,
          onDraftStateChanged: _handleChildDraftStateChanged,
          onSelectTarget: onSelectTarget,
          onSelectAgent: onSelectAgent,
          onRespondPermission: onRespondPermission,
          onClientDisconnected: _handleClientDisconnected,
        );
        await server.start();
        _server = server;
      }

      final port = server.port;
      if (port == null || port <= 0) return false;

      final mainHwnd = await getMainWindowHandle?.call();
      final args = <String>[
        '--quick-prompt-panel',
        '--qp-port=$port',
        '--qp-token=${server.authToken}',
        if (mainHwnd != null && mainHwnd != 0) '--qp-parent-hwnd=$mainHwnd',
      ];

      final workingDir = p.dirname(exe);
      final child = processStarter != null
          ? await processStarter!(exe, args, workingDir)
          : await Process.start(exe, args, workingDirectory: workingDir);
      _child = child;
      // Drain child pipes so stdout/stderr buffers never stall the child.
      unawaited(child.stdout.drain<void>().catchError((_) {}));
      unawaited(child.stderr.drain<void>().catchError((_) {}));
      unawaited(
        child.exitCode.then((_) {
          if (identical(_child, child)) {
            _child = null;
            _childHasUnsentDraft = false;
            _cancelIdleReap();
          }
        }),
      );

      final ready = await server.waitUntilReady(
        timeout: const Duration(seconds: 6),
      );
      if (!ready && identical(_child, child)) {
        child.kill();
        _child = null;
      }
      return ready;
    } catch (error) {
      debugPrint('QuickPromptProcessHost spawn failed: $error');
      return false;
    }
  }

  void _handleChildDismissed() {
    _visible = false;
    _scheduleIdleReapIfEligible();
    onDismissed?.call();
  }

  void _handleChildDraftStateChanged(bool hasDraft) {
    _childHasUnsentDraft = hasDraft;
    if (!_visible) {
      if (hasDraft) {
        _cancelIdleReap();
      } else {
        _scheduleIdleReapIfEligible();
      }
    }
  }

  void _handleClientDisconnected() {
    final wasVisible = _visible;
    _visible = false;
    _childHasUnsentDraft = false;
    _cancelIdleReap();
    if (wasVisible) {
      onDismissed?.call();
    }
  }

  void _cancelIdleReap() {
    _idleReapTimer?.cancel();
    _idleReapTimer = null;
  }

  void _scheduleIdleReapIfEligible() {
    _cancelIdleReap();
    if (_disposed ||
        _visible ||
        _childHasUnsentDraft ||
        _child == null ||
        idleReapTimeout <= Duration.zero) {
      return;
    }
    _idleReapTimer = Timer(idleReapTimeout, _reapIdleChild);
  }

  void _reapIdleChild() {
    _idleReapTimer = null;
    if (_disposed || _visible || _childHasUnsentDraft || _child == null) {
      return;
    }
    final child = _child;
    _child = null;
    final server = _server;
    _server = null;
    _childHasUnsentDraft = false;

    if (server != null) {
      unawaited(server.close());
    }
    if (child != null) {
      var exited = false;
      final forceKillTimer = Timer(shutdownGraceTimeout, () {
        if (!exited) {
          try {
            child.kill();
          } catch (_) {}
        }
      });
      unawaited(
        child.exitCode.then((_) {
          exited = true;
          forceKillTimer.cancel();
        }),
      );
    }
  }

  Future<bool> show({
    required QuickPromptStatePayload state,
    double width = QuickPromptStatePayload.defaultWidth,
    double? height,
    List<int>? anchorRect,
    List<String>? initialPaths,
  }) async {
    _cancelIdleReap();
    _visible = true;
    if (initialPaths != null && initialPaths.isNotEmpty) {
      _childHasUnsentDraft = true;
    }
    final ready = await _ensureChildReady();
    if (!ready || _disposed) {
      _visible = false;
      _scheduleIdleReapIfEligible();
      return false;
    }
    final sent =
        _server?.sendShow(
          state: state,
          width: width,
          height: height ?? state.preferredHeight,
          anchorRect: anchorRect,
          initialPaths: initialPaths,
        ) ??
        false;
    if (!sent) {
      _visible = false;
      _scheduleIdleReapIfEligible();
    }
    return sent;
  }

  Future<void> hide() async {
    _visible = false;
    _server?.sendHide();
    _scheduleIdleReapIfEligible();
  }

  Future<void> pushState(QuickPromptStatePayload state) async {
    if (_server?.isClientReady == true) {
      _server!.sendState(state);
    }
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _visible = false;
    _childHasUnsentDraft = false;
    _cancelIdleReap();
    final server = _server;
    _server = null;
    if (server != null) {
      unawaited(server.close());
    }
    final child = _child;
    _child = null;
    if (child != null) {
      try {
        child.kill();
      } catch (_) {}
    }
  }
}
