import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../infra/windows_window_style.dart';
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

  /// Local filesystem paths dropped onto the pet window (`action == 'drop_files'`).
  List<String> get droppedPaths {
    final raw = payload['paths'];
    if (raw is! List) return const <String>[];
    final out = <String>[];
    for (final item in raw) {
      if (item is String) {
        final clean = item.trim();
        if (clean.isNotEmpty) out.add(clean);
      }
    }
    return List<String>.unmodifiable(out);
  }

  String? get permissionOptionId {
    final raw = payload['optionId'];
    if (raw is String && raw.trim().isNotEmpty) return raw.trim();
    return null;
  }

  String? get permissionDecision {
    final raw = payload['decision'];
    if (raw is String && raw.trim().isNotEmpty) return raw.trim().toLowerCase();
    return null;
  }
}

/// Emote descriptor advertised by the running pet pack over `{"type":"meta"}`.
@immutable
final class PetEmoteInfo {
  const PetEmoteInfo({required this.id, required this.label});

  factory PetEmoteInfo.fromJson(Map<Object?, Object?> json) => PetEmoteInfo(
    id: (json['id'] as String?)?.trim() ?? '',
    label: (json['label'] as String?)?.trim() ?? '',
  );

  final String id;
  final String label;
}

/// Runtime capability metadata pushed by Godot on connect and after pack hot-swap.
@immutable
final class PetRuntimeMeta {
  const PetRuntimeMeta({
    required this.displayName,
    this.packPath = '',
    this.isSampleFox = false,
    this.isVrm = false,
    this.hasAudio = false,
    this.emotes = const <PetEmoteInfo>[],
    this.windowHandle,
    this.hideTaskbar = true,
    this.mousePassthrough = false,
  });

  factory PetRuntimeMeta.fromJson(Map<String, Object?> json) {
    final rawEmotes = json['emotes'];
    final emotes = <PetEmoteInfo>[];
    if (rawEmotes is List) {
      for (final item in rawEmotes) {
        if (item is Map) {
          final info = PetEmoteInfo.fromJson(item);
          if (info.id.isNotEmpty) emotes.add(info);
        }
      }
    }
    final rawHandle = json['windowHandle'] ?? json['window_handle'];
    int? parsedHandle;
    if (rawHandle is num && rawHandle.toInt() > 0) {
      parsedHandle = rawHandle.toInt();
    }
    return PetRuntimeMeta(
      displayName: (json['displayName'] as String?)?.trim() ?? 'Desktop Pet',
      packPath: (json['packPath'] as String?)?.trim() ?? '',
      isSampleFox: json['isSampleFox'] == true,
      isVrm: json['isVrm'] == true,
      hasAudio: json['hasAudio'] == true,
      emotes: List<PetEmoteInfo>.unmodifiable(emotes),
      windowHandle: parsedHandle,
      hideTaskbar: json['hideTaskbar'] != false,
      mousePassthrough: json['mousePassthrough'] == true,
    );
  }

  final String displayName;
  final String packPath;
  final bool isSampleFox;
  final bool isVrm;
  final bool hasAudio;
  final List<PetEmoteInfo> emotes;

  /// Native Win32 `HWND` reported by Godot on Windows for taskbar hiding and
  /// OS-level mouse click-through management.
  final int? windowHandle;

  /// Whether the Windows pet window should be hidden from the taskbar and
  /// `Alt+Tab` switcher (disabled when `--pet-show-dock` is passed).
  final bool hideTaskbar;

  /// Current click-through state reported by Godot's `PetWindowController`.
  final bool mousePassthrough;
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
    bool Function(int hwnd)? hideWindowsTaskbarIcon,
    bool Function(int hwnd, {required bool enabled})?
    setWindowsMousePassthrough,
    @visibleForTesting bool? isWindowsOverride,
  }) : _aggregator = aggregator ?? PetStateAggregator(),
       _hideWindowsTaskbarIcon =
           hideWindowsTaskbarIcon ?? WindowsWindowStyle.hideFromTaskbar,
       _setWindowsMousePassthrough =
           setWindowsMousePassthrough ?? WindowsWindowStyle.setMousePassthrough,
       _isWindows = isWindowsOverride ?? Platform.isWindows;

  final SettingsService settingsService;
  final AgentStateEventBus eventBus;
  final SessionManager? Function()? getSessionManager;
  final String Function()? getThemeMode;
  final PetStateAggregator _aggregator;
  final bool Function(int hwnd) _hideWindowsTaskbarIcon;
  final bool Function(int hwnd, {required bool enabled})
  _setWindowsMousePassthrough;
  final bool _isWindows;

  final StreamController<PetActionEvent> _actionController =
      StreamController<PetActionEvent>.broadcast();

  Process? _process;
  ServerSocket? _hostServer;
  Socket? _socket;
  StreamSubscription<String>? _socketSub;
  StreamSubscription<String>? _stdoutSub;
  StreamSubscription<AgentStateEvent>? _eventBusSub;
  SessionManager? _attachedManager;
  Timer? _doneExpiryTimer;

  int? _ipcPort;
  bool _starting = false;
  bool _disposed = false;
  bool _mainWindowFocused = true;
  String? _lastError;
  PetStatusPayload? _lastSentPayload;
  PetRuntimeMeta? _runtimeMeta;
  int? _lastWindowHandle;
  final Map<String, AgentStateEvent> _latestEventBySession =
      <String, AgentStateEvent>{};

  Stream<PetActionEvent> get actions => _actionController.stream;
  bool get isRunning => _process != null || _socket != null;
  bool get isConnected => _socket != null;
  bool get isStarting => _starting;
  int? get ipcPort => _ipcPort;
  String? get lastError => _lastError;
  PetStatusPayload? get latestPayload => _lastSentPayload;
  PetRuntimeMeta? get runtimeMeta => _runtimeMeta;

  void setMainWindowFocused(bool focused) {
    if (_mainWindowFocused == focused) return;
    _mainWindowFocused = focused;
    pushCurrentStatus();
  }

  String? get resolvedGodotPath =>
      discoverGodotExecutable(settingsService.settings.petGodotPath);

  String? get resolvedRuntimeDir =>
      discoverPetRuntimeDir(settingsService.settings.petRuntimePath);

  /// Auto-discovers the local Godot 4.7+ executable across standard install
  /// locations including Windows WinGet packages (preferring the silent GUI
  /// binary over `_console.exe`), Scoop, Program Files, macOS `/Applications`,
  /// Homebrew, and `PATH`.
  static String? discoverGodotExecutable([
    String configuredPath = '',
    @visibleForTesting String? localAppDataOverride,
    @visibleForTesting String? userHomeOverride,
    @visibleForTesting bool? isWindowsOverride,
    @visibleForTesting bool? isMacOSOverride,
    @visibleForTesting String? pathEnvOverride,
  ]) {
    final trimmed = configuredPath.trim();
    final configuredResolved = _resolveConfiguredGodotPath(trimmed);
    if (configuredResolved != null) {
      return configuredResolved;
    }

    final isWin = isWindowsOverride ?? Platform.isWindows;
    final isMac = isMacOSOverride ?? (!isWin && Platform.isMacOS);
    final home =
        userHomeOverride ??
        Platform.environment['HOME'] ??
        Platform.environment['USERPROFILE'] ??
        '';
    final localAppData =
        localAppDataOverride ?? Platform.environment['LOCALAPPDATA'] ?? '';

    if (isWin) {
      // 1. WinGet Packages (%LOCALAPPDATA%\Microsoft\WinGet\Packages\GodotEngine*)
      if (localAppData.isNotEmpty) {
        final wingetPackages = Directory(
          p.join(localAppData, 'Microsoft', 'WinGet', 'Packages'),
        );
        final foundWinGet = _scanWindowsGodotDirs(
          wingetPackages,
          prefixFilter: 'godotengine',
        );
        if (foundWinGet != null) return foundWinGet;

        final wingetLinks = Directory(
          p.join(localAppData, 'Microsoft', 'WinGet', 'Links'),
        );
        final foundLink = _pickBestWindowsGodotExe(wingetLinks);
        if (foundLink != null) return foundLink;
      }

      // 2. Scoop shims / apps
      if (home.isNotEmpty) {
        for (final scoopCand in <String>[
          p.join(home, 'scoop', 'apps', 'godot', 'current'),
          p.join(home, 'scoop', 'shims'),
        ]) {
          final found = _pickBestWindowsGodotExe(Directory(scoopCand));
          if (found != null) return found;
        }
      }

      // 3. Program Files installs
      for (final pfDir in const <String>[
        r'C:\Program Files\Godot',
        r'C:\Program Files (x86)\Godot',
      ]) {
        final found = _pickBestWindowsGodotExe(Directory(pfDir));
        if (found != null) return found;
      }
    } else if (isMac) {
      final macCandidates = <String>[
        '/Applications/Godot.app/Contents/MacOS/Godot',
        if (home.isNotEmpty)
          p.join(home, 'Applications', 'Godot.app', 'Contents', 'MacOS', 'Godot'),
        '/Applications/Godot_mono.app/Contents/MacOS/Godot',
        '/opt/homebrew/bin/godot',
        '/usr/local/bin/godot',
      ];
      for (final c in macCandidates) {
        if (c.isNotEmpty && File(c).existsSync()) return c;
      }
    } else {
      final linuxCandidates = <String>[
        '/usr/bin/godot',
        '/usr/local/bin/godot',
        if (home.isNotEmpty) p.join(home, '.local', 'bin', 'godot'),
      ];
      for (final c in linuxCandidates) {
        if (c.isNotEmpty && File(c).existsSync()) return c;
      }
    }

    final pathEnv = pathEnvOverride ?? (Platform.environment['PATH'] ?? '');
    final sep = isWin ? ';' : ':';
    final exeNames = isWin
        ? const ['godot.exe', 'godot4.exe']
        : const ['godot', 'godot4'];
    for (final dir in pathEnv.split(sep)) {
      if (dir.trim().isEmpty) continue;
      for (final name in exeNames) {
        final full = p.join(dir.trim(), name);
        if (File(full).existsSync()) return full;
      }
    }
    return null;
  }

  static String? _resolveConfiguredGodotPath(String trimmed) {
    if (trimmed.isEmpty) return null;
    if (File(trimmed).existsSync()) return trimmed;
    // On macOS, NSOpenPanel returns `.app` bundle directories (e.g.
    // `/Applications/Godot.app`); resolve the Mach-O binary inside Contents/MacOS.
    if (Directory(trimmed).existsSync()) {
      final macOsDir = Directory(p.join(trimmed, 'Contents', 'MacOS'));
      if (macOsDir.existsSync()) {
        final primary = File(p.join(macOsDir.path, 'Godot'));
        if (primary.existsSync()) return primary.path;
        try {
          final files = macOsDir
              .listSync(followLinks: false)
              .whereType<File>()
              .toList();
          files.sort((a, b) => p.basename(a.path).compareTo(p.basename(b.path)));
          for (final f in files) {
            if (p.basename(f.path).toLowerCase().contains('godot')) {
              return f.path;
            }
          }
          if (files.isNotEmpty) return files.first.path;
        } catch (_) {}
      }
    }
    return null;
  }

  static String? _scanWindowsGodotDirs(
    Directory parent, {
    String? prefixFilter,
  }) {
    if (!parent.existsSync()) return null;
    try {
      final dirs = parent.listSync(followLinks: false).whereType<Directory>();
      final matches = <File>[];
      for (final d in dirs) {
        final base = p.basename(d.path).toLowerCase();
        if (prefixFilter != null && !base.startsWith(prefixFilter)) continue;
        matches.addAll(_listWindowsGodotExes(d));
      }
      return _selectPreferredWindowsGodotExe(matches);
    } catch (_) {
      return null;
    }
  }

  static String? _pickBestWindowsGodotExe(Directory dir) {
    if (!dir.existsSync()) return null;
    return _selectPreferredWindowsGodotExe(_listWindowsGodotExes(dir));
  }

  static List<File> _listWindowsGodotExes(Directory dir) {
    final out = <File>[];
    try {
      for (final entity in dir.listSync(followLinks: false)) {
        if (entity is! File) continue;
        final name = p.basename(entity.path).toLowerCase();
        if (name.startsWith('godot') && name.endsWith('.exe')) {
          out.add(entity);
        }
      }
    } catch (_) {}
    return out;
  }

  /// Prefers silent Win32 GUI binaries (`Godot_v4.x_win64.exe`, `godot.exe`)
  /// over `_console.exe` so launching the pet never flashes a console window,
  /// breaking ties by descending versioned filename.
  static String? _selectPreferredWindowsGodotExe(List<File> files) {
    if (files.isEmpty) return null;
    files.sort((a, b) {
      final na = p.basename(a.path).toLowerCase();
      final nb = p.basename(b.path).toLowerCase();
      final aConsole = na.contains('console');
      final bConsole = nb.contains('console');
      if (aConsole != bConsole) return aConsole ? 1 : -1;
      return nb.compareTo(na);
    });
    return files.first.path;
  }

  /// Auto-discovers the `pet_runtime/` Godot project directory across repo
  /// checkouts, `flutter run` build folders, and packaged app bundles.
  static String? discoverPetRuntimeDir([String configuredPath = '']) {
    final trimmed = configuredPath.trim();
    if (trimmed.isNotEmpty &&
        File(p.join(trimmed, 'project.godot')).existsSync()) {
      return trimmed;
    }
    final checked = <String>{};
    final seeds = <String>[
      Directory.current.path,
      p.dirname(Platform.resolvedExecutable),
    ];
    for (final seed in seeds) {
      var dir = p.normalize(seed);
      for (var depth = 0; depth < 8; depth++) {
        final candidates = <String>[
          p.join(dir, 'pet_runtime'),
          p.join(dir, 'data', 'pet_runtime'),
          p.join(dir, 'Resources', 'pet_runtime'),
        ];
        for (final cand in candidates) {
          final norm = p.normalize(cand);
          if (!checked.add(norm)) continue;
          if (File(p.join(norm, 'project.godot')).existsSync()) {
            return norm;
          }
        }
        final parent = p.dirname(dir);
        if (parent == dir) break;
        dir = parent;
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

      final hostServer = await ServerSocket.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      _hostServer = hostServer;
      final port = hostServer.port;
      _ipcPort = port;

      final connectedCompleter = Completer<Socket?>();
      hostServer.listen(
        (incoming) {
          if (!connectedCompleter.isCompleted) {
            connectedCompleter.complete(incoming);
          } else {
            incoming.destroy();
          }
        },
        onError: (_) {
          if (!connectedCompleter.isCompleted) {
            connectedCompleter.complete(null);
          }
        },
      );

      final args = <String>[
        '--path',
        runtimeDir,
        '--',
        '--pet-host-port',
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
        if (settings.petWindowX != null && settings.petWindowY != null) ...[
          '--pet-pos',
          '${settings.petWindowX},${settings.petWindowY}',
        ],
        if ((settings.petScale - 1.0).abs() > 0.005) ...[
          '--pet-scale',
          settings.petScale.toStringAsFixed(2),
        ],
        if (!settings.petAlwaysOnTop) '--pet-no-topmost',
        if (settings.petAudioEnabled) '--pet-audio',
        '--pet-audio-volume',
        settings.petAudioVolume.toStringAsFixed(2),
        if (!settings.petAudioMuteWhenFocused) '--pet-audio-when-focused',
      ];

      final proc = await Process.start(godotExe, args);
      _process = proc;

      // Drain stdout/stderr so pipes never block on console-subsystem binaries.
      _stdoutSub = proc.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen((_) {});
      unawaited(proc.stderr.drain<void>().catchError((_) {}));

      unawaited(
        proc.exitCode.then((_) {
          if (!connectedCompleter.isCompleted) {
            connectedCompleter.complete(null);
          }
          if (identical(_process, proc)) {
            _process = null;
            _disconnectSocket();
            notifyListeners();
          }
        }),
      );

      final incomingSocket = await connectedCompleter.future.timeout(
        const Duration(seconds: 15),
        onTimeout: () => null,
      );
      await _closeHostServer();

      if (incomingSocket == null || _disposed || _process == null) {
        _lastError = 'Timed out waiting for Godot pet runtime to connect.';
        await stop();
        return false;
      }

      _bindConnectedSocket(incomingSocket, port);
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
      _bindConnectedSocket(sock, port);
      return true;
    } catch (error) {
      _lastError = 'Failed to connect pet IPC on 127.0.0.1:$port ($error)';
      notifyListeners();
      return false;
    }
  }

  void _bindConnectedSocket(Socket sock, int port) {
    sock.setOption(SocketOption.tcpNoDelay, true);
    _socket = sock;
    _ipcPort = port;
    _lastError = null;
    _lastSentPayload = null;
    _aggregator.markActivity(DateTime.now());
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
  }

  Future<void> _closeHostServer() async {
    final server = _hostServer;
    _hostServer = null;
    if (server != null) {
      try {
        await server.close();
      } catch (_) {}
    }
  }

  /// Stops the managed Godot process and closes the IPC connection cleanly.
  Future<void> stop() async {
    _doneExpiryTimer?.cancel();
    _doneExpiryTimer = null;
    await _closeHostServer();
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
    _runtimeMeta = null;
    _lastWindowHandle = null;
    if (!_disposed) {
      notifyListeners();
    }
  }

  Future<bool> restart() async {
    await stop();
    return start();
  }

  Future<bool> toggle() async {
    if (isRunning) {
      await stop();
      return false;
    }
    return start();
  }

  /// Clears saved desktop coordinates and asks the live pet (if connected)
  /// to snap back to its default bottom-right anchor.
  Future<void> resetWindowPosition() async {
    await settingsService.clearPetWindowPosition();
    if (isConnected) {
      sendConfigPatch(const <String, Object?>{'reset_position': true});
    }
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

  /// Hot-swaps the active `.pet.zip` / folder / `.glb` / `.vrm` pack in-place
  /// without restarting the Godot process.
  bool hotSwapPack(String packPath) =>
      sendConfigPatch(<String, Object?>{'pack': packPath.trim()});

  /// Live-updates the floating companion scale factor (`0.10` – `5.00`).
  bool setScale(double scale) => sendConfigPatch(<String, Object?>{
    'scale': scale.clamp(AppSettings.minPetScale, AppSettings.maxPetScale),
  });

  /// Live-toggles whether the pet window floats always on top.
  bool setAlwaysOnTop(bool alwaysOnTop) =>
      sendConfigPatch(<String, Object?>{'always_on_top': alwaysOnTop});

  /// Live-updates opt-in audio / chime settings or plays a preview chime.
  bool setAudioConfig({
    bool? enabled,
    double? volume,
    bool? muteWhenFocused,
    bool testChime = false,
  }) {
    final audioPatch = <String, Object?>{};
    if (enabled != null) audioPatch['enabled'] = enabled;
    if (volume != null) audioPatch['volume'] = volume.clamp(0.0, 1.0);
    if (muteWhenFocused != null) {
      audioPatch['mute_when_focused'] = muteWhenFocused;
    }
    if (testChime) audioPatch['test_chime'] = true;
    return sendConfigPatch(<String, Object?>{'audio': audioPatch});
  }

  /// Previews one of the active pack's advertised emotes on the live pet.
  bool previewEmote(String emoteId) =>
      sendConfigPatch(<String, Object?>{'preview_emote': emoteId.trim()});

  /// Recomputes multi-session status and pushes `{"type":"status_hud",...}` if
  /// changed (or if [force] is `true`).
  void pushCurrentStatus({bool force = false, DateTime? now}) {
    if (_disposed || _socket == null) return;
    final currentNow = now ?? DateTime.now();
    final inputs = _collectSessionInputs(currentNow);
    final mgr = getSessionManager?.call();
    final theme = getThemeMode?.call() ?? 'dark';

    final sleepMinutes = settingsService.settings.petSleepMinutes;
    final payload = _aggregator.compute(
      sessions: inputs,
      focusedSessionId: mgr?.activeSessionId,
      now: currentNow,
      theme: theme,
      sleepAfter: sleepMinutes > 0
          ? Duration(minutes: sleepMinutes)
          : Duration.zero,
      mainWindowFocused: _mainWindowFocused,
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
        PetPermissionPreview? permPreview;
        final pendingPerm = snap.pendingPermission;
        if (pendingPerm != null) {
          final req = pendingPerm.request;
          final allow = req.primaryAllowOption;
          final allowAlways = req.primaryAllowAlwaysOption;
          final reject = req.primaryRejectOption;
          permPreview = PetPermissionPreview(
            title: (req.title ?? req.toolName ?? 'Permission required').trim(),
            commandPreview: req.commandPreview,
            allowOptionId: allow?.optionId,
            allowLabel: allow?.name,
            allowAlwaysOptionId: allowAlways?.optionId,
            allowAlwaysLabel: allowAlways?.name,
            rejectOptionId: reject?.optionId,
            rejectLabel: reject?.name,
          );
        }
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
            permission: permPreview,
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
      if (map['type'] == 'meta') {
        final meta = PetRuntimeMeta.fromJson(map);
        _runtimeMeta = meta;
        _syncWindowsOverlay(
          windowHandle: meta.windowHandle,
          hideTaskbar: meta.hideTaskbar,
          mousePassthrough: meta.mousePassthrough,
        );
        if (!_disposed) {
          notifyListeners();
        }
        return;
      }
      if (map['type'] == 'window_passthrough') {
        final hwnd = _parsePositiveHandle(map) ?? _lastWindowHandle;
        if (_isWindows && hwnd != null && hwnd > 0) {
          _lastWindowHandle = hwnd;
          _setWindowsMousePassthrough(hwnd, enabled: map['enabled'] == true);
        }
        return;
      }
      if (map['type'] == 'window_overlay') {
        _syncWindowsOverlay(
          windowHandle: _parsePositiveHandle(map) ?? _lastWindowHandle,
          hideTaskbar: map['hideTaskbar'] != false,
          mousePassthrough: map['mousePassthrough'] == true,
        );
        return;
      }
      if (map['type'] == 'action') {
        final evt = PetActionEvent.fromJson(map);
        if (evt.action.isNotEmpty) {
          _handleBuiltInActionEffects(evt);
          if (!_actionController.isClosed) {
            _actionController.add(evt);
          }
        }
      }
    } catch (_) {
      // Ignore malformed lines on local IPC fail-open.
    }
  }

  void _handleBuiltInActionEffects(PetActionEvent evt) {
    if (evt.action == 'window_moved' &&
        evt.windowRect != null &&
        evt.windowRect!.length >= 2) {
      final x = evt.windowRect![0];
      final y = evt.windowRect![1];
      final cur = settingsService.settings;
      if (cur.petWindowX != x || cur.petWindowY != y) {
        unawaited(settingsService.setPetWindowPosition(x, y));
      }
    }
    if (evt.action == 'wake' ||
        evt.action == 'open_chat' ||
        evt.action == 'open_main' ||
        evt.action == 'drop_files' ||
        evt.action == 'window_moved') {
      _aggregator.markActivity(DateTime.now());
      pushCurrentStatus();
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

  static int? _parsePositiveHandle(Map<String, Object?> map) {
    final raw = map['windowHandle'] ?? map['window_handle'];
    if (raw is num && raw.toInt() > 0) return raw.toInt();
    return null;
  }

  void _syncWindowsOverlay({
    required int? windowHandle,
    required bool hideTaskbar,
    required bool mousePassthrough,
  }) {
    if (!_isWindows || windowHandle == null || windowHandle <= 0) return;
    _lastWindowHandle = windowHandle;
    if (hideTaskbar) {
      _hideWindowsTaskbarIcon(windowHandle);
    }
    _setWindowsMousePassthrough(windowHandle, enabled: mousePassthrough);
  }

  void _disconnectSocket() {
    _lastWindowHandle = null;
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
