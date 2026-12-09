import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../session/agent_state_event.dart';
import '../session/session_controller.dart';
import '../session/transcript_models.dart';
import 'app_settings.dart';
import 'pet_state_aggregator.dart';

/// Outbound user action emitted by the Godot pet runtime over localhost NDJSON
/// (e.g. clicking the built-in or custom `.gd` Status HUD to open Quick-Prompt).
@immutable
final class PetActionEvent {
  const PetActionEvent({
    required this.action,
    required this.payload,
    this.windowRect,
  });

  factory PetActionEvent.fromJson(Map<String, Object?> json) {
    final rawPayload = json['payload'];
    final payloadMap = rawPayload is Map
        ? rawPayload.map((k, v) => MapEntry(k.toString(), v))
        : const <String, Object?>{};
    List<int>? rect;
    final rawRect = json['windowRect'];
    if (rawRect is List && rawRect.length >= 4) {
      final parsed = rawRect.take(4).map((v) => (v is num) ? v.round() : null);
      if (parsed.every((v) => v != null)) {
        rect = List<int>.unmodifiable(parsed.cast<int>());
      }
    }
    return PetActionEvent(
      action: (json['action'] as String?)?.trim() ?? '',
      payload: Map<String, Object?>.unmodifiable(payloadMap),
      windowRect: rect,
    );
  }

  final String action;
  final Map<String, Object?> payload;

  /// Logical desktop window bounds `[x, y, width, height]` reported by Godot.
  final List<int>? windowRect;

  String? get sessionId {
    final raw = payload['sessionId'];
    if (raw is String && raw.trim().isNotEmpty) return raw.trim();
    return null;
  }
}

/// Manages the optional Godot 3D pet child process and bidirectional localhost
/// NDJSON TCP bridge fed by [AgentStateEventBus] + [SessionManager].
///
/// Strictly event-driven (zero periodic polling loops): connects on Godot's
/// `[PolyglotPet] IPC listening` stdout signal and pushes updates only on real
/// session/bus transitions or single one-shot transient `done` expiry.
final class PetRuntimeService extends ChangeNotifier {
  PetRuntimeService({
    required this.settingsService,
    required this.eventBus,
    this.getSessionManager,
    this.getThemeMode,
    PetStateAggregator? aggregator,
  }) : _aggregator = aggregator ?? PetStateAggregator();

  final SettingsService settingsService;
  final AgentStateEventBus eventBus;
  final SessionManager? Function()? getSessionManager;
  final String Function()? getThemeMode;
  final PetStateAggregator _aggregator;

  final StreamController<PetActionEvent> _actionController =
      StreamController<PetActionEvent>.broadcast();

  Process? _process;
  Socket? _socket;
  StreamSubscription<String>? _socketSub;
  StreamSubscription<String>? _stdoutSub;
  StreamSubscription<AgentStateEvent>? _eventBusSub;
  SessionManager? _attachedManager;
  Timer? _doneExpiryTimer;

  int? _ipcPort;
  bool _starting = false;
  bool _disposed = false;
  String? _lastError;
  PetStatusPayload? _lastSentPayload;
  final Map<String, AgentStateEvent> _latestEventBySession =
      <String, AgentStateEvent>{};

  Stream<PetActionEvent> get actions => _actionController.stream;
  bool get isRunning => _process != null || _socket != null;
  bool get isConnected => _socket != null;
  bool get isStarting => _starting;
  int? get ipcPort => _ipcPort;
  String? get lastError => _lastError;
  PetStatusPayload? get latestPayload => _lastSentPayload;

  /// Auto-discovers the local Godot 4.7+ executable.
  static String? discoverGodotExecutable([String configuredPath = '']) {
    final trimmed = configuredPath.trim();
    if (trimmed.isNotEmpty && File(trimmed).existsSync()) {
      return trimmed;
    }
    final candidates = <String>[
      if (Platform.isMacOS) ...[
        '/Applications/Godot.app/Contents/MacOS/Godot',
        '${Platform.environment['HOME'] ?? ''}/Applications/Godot.app/Contents/MacOS/Godot',
        '/opt/homebrew/bin/godot',
        '/usr/local/bin/godot',
      ] else if (Platform.isWindows) ...[
        r'C:\Program Files\Godot\Godot.exe',
        r'C:\Program Files\Godot\Godot_v4.7.2-stable_win64.exe',
      ] else ...[
        '/usr/bin/godot',
        '/usr/local/bin/godot',
      ],
    ];
    for (final c in candidates) {
      if (c.isNotEmpty && File(c).existsSync()) {
        return c;
      }
    }
    final pathEnv = Platform.environment['PATH'] ?? '';
    final sep = Platform.isWindows ? ';' : ':';
    final exeNames = Platform.isWindows
        ? const ['godot.exe', 'godot4.exe']
        : const ['godot', 'godot4'];
    for (final dir in pathEnv.split(sep)) {
      if (dir.trim().isEmpty) continue;
      for (final name in exeNames) {
        final full = p.join(dir, name);
        if (File(full).existsSync()) return full;
      }
    }
    return null;
  }

  /// Auto-discovers the `pet_runtime/` Godot project directory.
  static String? discoverPetRuntimeDir([String configuredPath = '']) {
    final trimmed = configuredPath.trim();
    if (trimmed.isNotEmpty &&
        File(p.join(trimmed, 'project.godot')).existsSync()) {
      return trimmed;
    }
    final roots = <String>[
      Directory.current.path,
      p.dirname(Directory.current.path),
      p.dirname(Platform.resolvedExecutable),
    ];
    for (final root in roots) {
      final cand = p.normalize(p.join(root, 'pet_runtime'));
      if (File(p.join(cand, 'project.godot')).existsSync()) {
        return cand;
      }
    }
    return null;
  }

  /// Attaches [SessionManager] + [AgentStateEventBus] listeners so live updates
  /// stream automatically whenever the pet is connected.
  void attachStreams() {
    _eventBusSub ??= eventBus.events.listen(_onBusEvent);
    final mgr = getSessionManager?.call();
    if (mgr != null && !identical(mgr, _attachedManager)) {
      _attachedManager?.removeListener(_onSessionManagerChanged);
      _attachedManager = mgr;
      mgr.addListener(_onSessionManagerChanged);
    }
  }

  /// Launches the Godot pet runtime process using current [AppSettings] and
  /// establishes the bidirectional loopback TCP bridge.
  Future<bool> start() async {
    if (_disposed || _starting) return isRunning;
    if (isRunning) return true;
    _starting = true;
    _lastError = null;
    notifyListeners();

    try {
      attachStreams();
      final settings = settingsService.settings;
      final godotExe = discoverGodotExecutable(settings.petGodotPath);
      if (godotExe == null) {
        _lastError = 'Godot 4.7+ executable not found.';
        return false;
      }
      final runtimeDir = discoverPetRuntimeDir(settings.petRuntimePath);
      if (runtimeDir == null) {
        _lastError = 'pet_runtime/ project directory not found.';
        return false;
      }

      final port = await _reserveFreeLoopbackPort();
      _ipcPort = port;

      final args = <String>[
        '--path',
        runtimeDir,
        '--',
        '--pet-ipc-port',
        '$port',
        '--pet-preset',
        settings.petPreset.isNotEmpty ? settings.petPreset : 'balanced',
        if (settings.petPackPath.trim().isNotEmpty) ...[
          '--pet-pack',
          settings.petPackPath.trim(),
        ],
        if (settings.petHudAnchor.trim().isNotEmpty) ...[
          '--pet-hud-anchor',
          settings.petHudAnchor.trim(),
        ],
        if (settings.petHudScriptPath.trim().isNotEmpty) ...[
          '--pet-hud-script',
          settings.petHudScriptPath.trim(),
        ],
      ];

      final proc = await Process.start(godotExe, args);
      _process = proc;

      final readyCompleter = Completer<bool>();
      _stdoutSub = proc.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen((line) {
            if (!readyCompleter.isCompleted &&
                (line.contains('IPC listening on 127.0.0.1:') ||
                    line.contains('[PolyglotPet] Loaded'))) {
              readyCompleter.complete(true);
            }
          });
      // Drain stderr so the child never blocks on pipe buffers.
      unawaited(proc.stderr.drain<void>().catchError((_) {}));

      unawaited(
        proc.exitCode.then((_) {
          if (!readyCompleter.isCompleted) {
            readyCompleter.complete(false);
          }
          if (identical(_process, proc)) {
            _process = null;
            _disconnectSocket();
            notifyListeners();
          }
        }),
      );

      final ready = await readyCompleter.future.timeout(
        const Duration(seconds: 12),
        onTimeout: () => false,
      );
      if (!ready || _disposed || _process == null) {
        _lastError = 'Timed out waiting for Godot pet IPC to start.';
        await stop();
        return false;
      }

      final connected = await attachToPort(port);
      if (!connected) {
        await stop();
        return false;
      }
      return true;
    } catch (error) {
      _lastError = 'Failed to launch pet runtime: $error';
      await stop();
      return false;
    } finally {
      _starting = false;
      if (!_disposed) {
        notifyListeners();
      }
    }
  }

  /// Connects directly to an already-listening Godot pet IPC TCP server on
  /// `127.0.0.1:<port>` (also used by unit/integration tests).
  Future<bool> attachToPort(int port) async {
    if (_disposed || port <= 0) return false;
    attachStreams();
    _disconnectSocket();
    try {
      final sock = await Socket.connect(
        InternetAddress.loopbackIPv4,
        port,
        timeout: const Duration(seconds: 3),
      );
      sock.setOption(SocketOption.tcpNoDelay, true);
      _socket = sock;
      _ipcPort = port;
      _lastError = null;
      _lastSentPayload = null;
      _socketSub = utf8.decoder
          .bind(sock)
          .transform(const LineSplitter())
          .listen(
            _handleInboundLine,
            onError: (_) => _disconnectSocket(),
            onDone: _disconnectSocket,
            cancelOnError: true,
          );
      pushCurrentStatus(force: true);
      notifyListeners();
      return true;
    } catch (error) {
      _lastError = 'Failed to connect pet IPC on 127.0.0.1:$port ($error)';
      notifyListeners();
      return false;
    }
  }

  /// Stops the managed Godot process and closes the IPC connection cleanly.
  Future<void> stop() async {
    _doneExpiryTimer?.cancel();
    _doneExpiryTimer = null;
    _disconnectSocket();
    final sub = _stdoutSub;
    _stdoutSub = null;
    if (sub != null) {
      unawaited(sub.cancel());
    }
    final proc = _process;
    _process = null;
    if (proc != null) {
      try {
        proc.kill(ProcessSignal.sigterm);
      } catch (_) {}
    }
    _ipcPort = null;
    _lastSentPayload = null;
    if (!_disposed) {
      notifyListeners();
    }
  }

  Future<bool> toggle() async {
    if (isRunning) {
      await stop();
      return false;
    }
    return start();
  }

  /// Sends a runtime configuration patch to Godot (`preset`, `physics`,
  /// `interaction`, `bubbles`, `status_hud: {anchor, offset_px, script, ...}`).
  bool sendConfigPatch(Map<String, Object?> patch) {
    final msg = <String, Object?>{'type': 'config', ...patch};
    return _sendJsonLine(msg);
  }

  /// Live-updates the Godot Status HUD anchor (`head_left`, `head_right`,
  /// `shoulder_left`, `bottom_center`, `hidden`) and optional `offset_px`.
  bool setHudAnchor(String anchor, {List<double>? offsetPx}) {
    final hudPatch = <String, Object?>{'anchor': anchor};
    if (offsetPx != null && offsetPx.length >= 2) {
      hudPatch['offset_px'] = <double>[offsetPx[0], offsetPx[1]];
    }
    return sendConfigPatch(<String, Object?>{'status_hud': hudPatch});
  }

  /// Live-loads or hot-reloads a custom `.gd` Status HUD script in Godot.
  bool setHudScript(String scriptPath, {bool reload = true}) {
    return sendConfigPatch(<String, Object?>{
      'status_hud': <String, Object?>{
        'script': scriptPath.trim(),
        'reload_script': reload,
      },
    });
  }

  /// Recomputes multi-session status and pushes `{"type":"status_hud",...}` if
  /// changed (or if [force] is `true`).
  void pushCurrentStatus({bool force = false, DateTime? now}) {
    if (_disposed || _socket == null) return;
    final currentNow = now ?? DateTime.now();
    final inputs = _collectSessionInputs(currentNow);
    final mgr = getSessionManager?.call();
    final theme = getThemeMode?.call() ?? 'dark';

    final payload = _aggregator.compute(
      sessions: inputs,
      focusedSessionId: mgr?.activeSessionId,
      now: currentNow,
      theme: theme,
    );

    _doneExpiryTimer?.cancel();
    _doneExpiryTimer = null;
    if (payload.nextExpiry != null) {
      final delay = payload.nextExpiry!.difference(currentNow);
      _doneExpiryTimer = Timer(
        delay.isNegative ? Duration.zero : delay + const Duration(milliseconds: 50),
        () => pushCurrentStatus(),
      );
    }

    if (!force && payload == _lastSentPayload) {
      return;
    }
    _lastSentPayload = payload;
    _sendJsonLine(payload.toWireJson());
  }

  List<PetSessionInput> _collectSessionInputs(DateTime now) {
    final mgr = getSessionManager?.call();
    if (mgr != null) {
      final out = <PetSessionInput>[];
      for (final controller in mgr.sessions) {
        final snap = controller.state;
        final busEvt = _latestEventBySession[snap.id] ??
            eventBus.latestForSession(snap.id);
        final state = _resolveControllerState(snap, busEvt);
        final updatedAt = busEvt?.timestamp ?? snap.updatedAt ?? now;
        final rawTitle = (snap.title ?? '').trim();
        out.add(
          PetSessionInput(
            sessionId: snap.id,
            title: rawTitle.isNotEmpty ? rawTitle : 'Session',
            agentId: snap.agentProfileId,
            state: state,
            updatedAt: updatedAt,
            summary: PetStateAggregator.extractSummary(
              snap,
              state,
              eventDetail: busEvt?.detail,
            ),
            needsApproval:
                snap.pendingPermission != null || snap.pendingQuestion != null,
            workspacePath: snap.workspacePath,
          ),
        );
      }
      return out;
    }

    // Fallback when no SessionManager is attached (e.g. unit tests using only EventBus)
    return _latestEventBySession.values
        .map(
          (evt) => PetSessionInput(
            sessionId: evt.sessionId,
            title: evt.sessionId,
            agentId: evt.agentId,
            state: evt.state,
            updatedAt: evt.timestamp,
            summary: evt.detail ?? evt.state.wireName,
            needsApproval: evt.state == AgentActivityState.needsPermission,
          ),
        )
        .toList(growable: false);
  }

  static AgentActivityState _resolveControllerState(
    SessionSnapshot snap,
    AgentStateEvent? busEvt,
  ) {
    if (snap.pendingPermission != null || snap.pendingQuestion != null) {
      return AgentActivityState.needsPermission;
    }
    if (busEvt != null) {
      // If the snapshot is no longer busy and bus still says running, trust idle.
      if (!snap.isBusy &&
          (busEvt.state == AgentActivityState.working ||
              busEvt.state == AgentActivityState.thinking ||
              busEvt.state == AgentActivityState.talking)) {
        return AgentActivityState.idle;
      }
      return busEvt.state;
    }
    if (snap.error != null) return AgentActivityState.error;
    if (snap.isBusy) return AgentActivityState.working;
    return AgentActivityState.idle;
  }

  void _onBusEvent(AgentStateEvent event) {
    _latestEventBySession[event.sessionId] = event;
    pushCurrentStatus();
  }

  void _onSessionManagerChanged() {
    pushCurrentStatus();
  }

  void _handleInboundLine(String line) {
    final trimmed = line.trim();
    if (trimmed.isEmpty) return;
    try {
      final decoded = jsonDecode(trimmed);
      if (decoded is! Map) return;
      final map = decoded.map((k, v) => MapEntry(k.toString(), v));
      if (map['type'] == 'action') {
        final evt = PetActionEvent.fromJson(map);
        if (evt.action.isNotEmpty && !_actionController.isClosed) {
          _actionController.add(evt);
        }
      }
    } catch (_) {
      // Ignore malformed lines on local IPC fail-open.
    }
  }

  bool _sendJsonLine(Map<String, Object?> payload) {
    final sock = _socket;
    if (sock == null) return false;
    try {
      sock.write('${jsonEncode(payload)}\n');
      return true;
    } catch (_) {
      _disconnectSocket();
      return false;
    }
  }

  void _disconnectSocket() {
    final sub = _socketSub;
    _socketSub = null;
    if (sub != null) {
      unawaited(sub.cancel());
    }
    final sock = _socket;
    _socket = null;
    if (sock != null) {
      try {
        sock.destroy();
      } catch (_) {}
    }
  }

  static Future<int> _reserveFreeLoopbackPort() async {
    final probe = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final port = probe.port;
    await probe.close();
    return port;
  }

  @override
  void dispose() {
    _disposed = true;
    _doneExpiryTimer?.cancel();
    _eventBusSub?.cancel();
    _attachedManager?.removeListener(_onSessionManagerChanged);
    unawaited(stop());
    unawaited(_actionController.close());
    super.dispose();
  }
}
