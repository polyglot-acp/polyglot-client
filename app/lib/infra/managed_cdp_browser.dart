import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import 'cdp_browser_bridge.dart';
import 'chromium_profile_importer.dart';
import 'process_runner.dart';

/// Proxy settings applied when [ManagedCdpBrowserEngine] spawns its managed
/// headless Chromium instance.
@immutable
final class BrowserProxyConfig {
  const BrowserProxyConfig({
    this.enabled = false,
    this.forceDirect = false,
    this.proxyUrl = '',
    this.applyToBuiltInBrowser = true,
    this.bypassDomains = const <String>[],
  });

  final bool enabled;
  final bool forceDirect;
  final String proxyUrl;
  final bool applyToBuiltInBrowser;
  final List<String> bypassDomains;
}

/// Snapshot metadata for a single open tab inside [ManagedCdpBrowserEngine].
@immutable
final class BrowserTabInfo {
  const BrowserTabInfo({
    required this.id,
    required this.title,
    required this.url,
    this.isActive = false,
    this.isLoading = false,
  });

  final String id;
  final String title;
  final String url;
  final bool isActive;
  final bool isLoading;

  BrowserTabInfo copyWith({
    String? title,
    String? url,
    bool? isActive,
    bool? isLoading,
  }) => BrowserTabInfo(
    id: id,
    title: title ?? this.title,
    url: url ?? this.url,
    isActive: isActive ?? this.isActive,
    isLoading: isLoading ?? this.isLoading,
  );

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'title': title,
    'url': url,
    'active': isActive,
    'loading': isLoading,
  };
}

/// Decoded screencast frame rendered by the docked browser viewport.
@immutable
final class BrowserViewportFrame {
  const BrowserViewportFrame({
    required this.bytes,
    required this.deviceWidth,
    required this.deviceHeight,
    required this.revision,
    this.isLossless = false,
    this.screencastSessionId,
  });

  final Uint8List bytes;
  final double deviceWidth;
  final double deviceHeight;
  final int revision;

  /// `true` when this frame came from a lossless PNG snapshot (e.g. opt-in
  /// post-motion settle frame); `false` for live JPEG screencast frames.
  final bool isLossless;

  /// CDP `Page.screencastFrame` session ID awaiting decode-paced
  /// `Page.screencastFrameAck` backpressure, or `null` for one-shot snapshots.
  final int? screencastSessionId;
}

final class _ViewportFrameNotifier
    extends ValueNotifier<BrowserViewportFrame?> {
  _ViewportFrameNotifier() : super(null);

  bool get hasActiveListeners => hasListeners;
}

/// Unified cross-platform (Windows, macOS, Linux) managed Chromium CDP browser
/// engine powering Polyglot's inline multi-tab side-panel browser AND providing
/// a shared loopback CDP endpoint for `@playwright/mcp`, `chrome-devtools-mcp`,
/// and Polyglot's built-in `PolyglotBrowserMcpServer`.
///
/// Key properties:
/// - **Zero app bundle bloat:** Reuses the user's already-installed Chromium
///   browser (Chrome, Edge, Brave, Chromium, Arc) running in `--headless=new`
///   with Polyglot's persistent `<appDataDir>/browser_profile`.
/// - **Zero idle startup cost:** Starts lazily only when the user visits a page
///   or an agent session requires browser automation.
/// - **100% OS parity:** Identical multi-tab management (`Target.createTarget`,
///   `Target.activateTarget`, `Target.closeTarget`), live `Page.startScreencast`
///   viewport streaming, input forwarding, and cookie sync on Windows, macOS,
///   and Linux.
/// - **External CDP attach mode:** Can also attach directly to a user-approved
///   running Edge/Chrome CDP endpoint without spawning a child process.
final class ManagedCdpBrowserEngine extends ChangeNotifier {
  ManagedCdpBrowserEngine({
    required this.userDataDir,
    this.preferredPort = 9223,
    ChromiumProfileImporter? importer,
    this.cdpBridge = const CdpBrowserBridge(),
    this.proxyConfigProvider,
    this.onLiveNavigation,
    this.onPageFinished,
    double? initialDeviceScaleFactor,
    this.settleFrameDelay = Duration.zero,
  }) : _importer = importer ?? ChromiumProfileImporter(),
       _deviceScaleFactor = resolveDefaultDeviceScaleFactor(
         detectedDpr: initialDeviceScaleFactor,
       );

  final String userDataDir;
  final int preferredPort;
  final ChromiumProfileImporter _importer;
  final CdpBrowserBridge cdpBridge;
  final BrowserProxyConfig Function()? proxyConfigProvider;

  /// Idle debounce before capturing one lossless PNG settle frame after live
  /// JPEG screencast motion stops. Set to `Duration.zero` to disable.
  final Duration settleFrameDelay;

  /// Resolves the initial display scale factor before headless Chromium spawns,
  /// reading Flutter's primary view DPR when available so Windows 125%/150%/200%
  /// displays never boot headless Chromium locked at 1×.
  static double resolveDefaultDeviceScaleFactor({
    double? detectedDpr,
    bool? isMacOS,
  }) {
    var dpr = detectedDpr;
    if (dpr == null) {
      try {
        final views = PlatformDispatcher.instance.views;
        if (views.isNotEmpty) {
          dpr = views.first.devicePixelRatio;
        }
      } catch (_) {}
    }
    if (dpr != null && dpr.isFinite && dpr >= 1.0) {
      return dpr.clamp(1.0, 2.5);
    }
    return (isMacOS ?? Platform.isMacOS) ? 2.0 : 1.0;
  }

  /// Formats a Chromium `--force-device-scale-factor` value while preserving
  /// fractional Windows DPI scales (`1.25`, `1.5`, `1.75`, `2`, `2.5`).
  static String formatDeviceScaleFactor(double scaleFactor) {
    final clamped = scaleFactor.clamp(1.0, 2.5);
    final rounded = (clamped * 100).round() / 100.0;
    if ((rounded - rounded.roundToDouble()).abs() < 0.005) {
      return rounded.round().toString();
    }
    return rounded
        .toStringAsFixed(2)
        .replaceFirst(RegExp(r'0+$'), '')
        .replaceFirst(RegExp(r'\.$'), '');
  }

  /// Builds CLI arguments for launching headless Chromium with exact HiDPI
  /// scale and proxy configuration.
  static List<String> buildLaunchArgs({
    required int port,
    required String userDataDir,
    required int viewportWidth,
    required int viewportHeight,
    required double deviceScaleFactor,
    BrowserProxyConfig proxyConfig = const BrowserProxyConfig(),
  }) {
    return <String>[
      '--headless=new',
      '--remote-debugging-port=$port',
      '--user-data-dir=$userDataDir',
      '--window-size=$viewportWidth,$viewportHeight',
      '--force-device-scale-factor=${formatDeviceScaleFactor(deviceScaleFactor)}',
      '--no-first-run',
      '--no-default-browser-check',
      '--disable-sync',
      '--disable-background-timer-throttling',
      '--disable-renderer-backgrounding',
      '--disable-backgrounding-occluded-windows',
      '--mute-audio',
      ...buildProxyArgs(proxyConfig),
      'about:blank',
    ];
  }

  /// Builds canonical `Page.startScreencast` parameters (matching Chrome
  /// DevTools `ScreencastView`: high-quality JPEG stream sized to exact
  /// physical pixels for low latency and sharp HiDPI output).
  static Map<String, Object?> buildScreencastParams({
    required int viewportWidth,
    required int viewportHeight,
    required double deviceScaleFactor,
    int quality = 90,
  }) {
    final dpr = deviceScaleFactor.clamp(1.0, 2.5);
    return <String, Object?>{
      'format': 'jpeg',
      'quality': quality.clamp(50, 100),
      'maxWidth': (viewportWidth * dpr).round().clamp(240, 3840),
      'maxHeight': (viewportHeight * dpr).round().clamp(240, 2160),
      'everyNthFrame': 1,
    };
  }

  /// Normalizes a proxy URL for Chromium's `--proxy-server` flag.
  ///
  /// Chromium performs remote DNS resolution on `socks5://` by default and
  /// rejects the curl-style `socks5h://` / `socks4a://` scheme spellings.
  static String normalizeChromiumProxyServer(String raw) {
    final trimmed = raw.trim();
    final lower = trimmed.toLowerCase();
    if (lower.startsWith('socks5h://')) {
      return 'socks5://${trimmed.substring('socks5h://'.length)}';
    }
    if (lower.startsWith('socks4a://')) {
      return 'socks4://${trimmed.substring('socks4a://'.length)}';
    }
    return trimmed;
  }

  /// Builds Chromium CLI proxy flags for [config].
  static List<String> buildProxyArgs(BrowserProxyConfig config) {
    if (config.forceDirect) {
      return const <String>['--no-proxy-server'];
    }
    final rawUrl = config.proxyUrl.trim();
    if (!config.enabled || rawUrl.isEmpty) {
      return const <String>[];
    }
    if (!config.applyToBuiltInBrowser) {
      return const <String>['--no-proxy-server'];
    }
    final normalized = normalizeChromiumProxyServer(rawUrl);
    final seen = <String>{};
    final bypassEntries = <String>[];
    for (final raw in <String>[
      'localhost',
      '127.0.0.1',
      '[::1]',
      ...config.bypassDomains,
    ]) {
      final entry = raw.trim();
      if (entry.isEmpty || !seen.add(entry.toLowerCase())) continue;
      bypassEntries.add(entry);
    }
    return <String>[
      '--proxy-server=$normalized',
      '--proxy-bypass-list=${bypassEntries.join(';')}',
    ];
  }

  /// Builds the child environment for headless Chromium so opting out of the
  /// proxy (`applyToBuiltInBrowser == false`) also strips inherited proxy env
  /// variables.
  static Map<String, String>? buildLaunchEnvironment(
    BrowserProxyConfig config, {
    Map<String, String>? baseEnvironment,
  }) {
    if (!config.forceDirect) {
      if (!config.enabled || config.proxyUrl.trim().isEmpty) {
        return null;
      }
      if (config.applyToBuiltInBrowser) {
        return null;
      }
    }
    final source =
        baseEnvironment ?? DesktopShellEnvironment.effectiveEnvironment;
    final cleaned = <String, String>{};
    for (final MapEntry(:key, :value) in source.entries) {
      final upper = key.toUpperCase();
      if (upper == 'HTTP_PROXY' ||
          upper == 'HTTPS_PROXY' ||
          upper == 'ALL_PROXY') {
        continue;
      }
      cleaned[key] = value;
    }
    return cleaned;
  }

  /// Fired whenever any tab navigates to a real `http://` or `https://` URL
  /// (including navigations initiated by `@playwright/mcp` or
  /// `chrome-devtools-mcp`), allowing the UI to auto-reveal the Browser pane.
  final void Function(String url)? onLiveNavigation;

  /// Fired when a tab finishes loading or updates history so cookies auto-sync.
  final VoidCallback? onPageFinished;

  /// High-frequency viewport frame notifier (isolated from `ChangeNotifier` so
  /// 30fps screencast frames repaint only the canvas, not the whole shell).
  final _ViewportFrameNotifier _frameNotifier = _ViewportFrameNotifier();
  ValueNotifier<BrowserViewportFrame?> get frameNotifier => _frameNotifier;

  int? _pendingScreencastAckSessionId;
  Timer? _screencastAckFallbackTimer;

  Process? _managedProcess;
  bool _attachedExternal = false;
  String? _endpointUrl;
  int? _cdpPort;
  String? _browserVersion;
  String? _lastError;
  bool _disposed = false;

  Future<String?>? _startingFuture;

  // Browser-level CDP WebSocket (target discovery, new/close/activate tab, cookies)
  WebSocket? _browserWs;
  StreamSubscription<dynamic>? _browserWsSub;
  int _browserRpcId = 0;
  final Map<int, Completer<Map<String, Object?>>> _browserPending =
      <int, Completer<Map<String, Object?>>>{};

  // Active tab page-level CDP WebSocket (screencast, input, navigation, Runtime)
  WebSocket? _pageWs;
  StreamSubscription<dynamic>? _pageWsSub;
  String? _attachedPageTabId;
  int _pageRpcId = 0;
  final Map<int, Completer<Map<String, Object?>>> _pagePending =
      <int, Completer<Map<String, Object?>>>{};

  // Multi-tab state
  final List<BrowserTabInfo> _tabs = <BrowserTabInfo>[];
  String? _activeTabId;
  final Map<String, String> _lastSeenHttpUrlByTab = <String, String>{};
  final Set<String> _reclaimedIgnoredTargetIds = <String>{};
  bool _canGoBack = false;
  bool _canGoForward = false;
  double _loadProgress = 0;

  // Viewport streaming state
  bool _viewportVisible = false;
  bool _screencastRunning = false;
  int _viewportWidth = 960;
  int _viewportHeight = 720;
  double _deviceScaleFactor;
  int _frameRevision = 0;
  int _inputEpoch = 0;
  bool _settleCaptureInFlight = false;
  Timer? _resizeDebounce;
  Timer? _settleFrameTimer;

  /// Current effective device scale factor configured on the virtual viewport.
  double get deviceScaleFactor => _deviceScaleFactor;

  bool get isRunning => _endpointUrl != null && _browserWs != null;
  bool get isExternalAttached => _attachedExternal;
  String? get endpointUrl => _endpointUrl;
  int? get cdpPort => _cdpPort;
  String? get browserVersion => _browserVersion;
  String? get lastError => _lastError;

  List<BrowserTabInfo> get tabs => List<BrowserTabInfo>.unmodifiable(_tabs);
  String? get activeTabId => _activeTabId;
  BrowserTabInfo? get activeTab {
    final id = _activeTabId;
    if (id != null) {
      for (final t in _tabs) {
        if (t.id == id) return t;
      }
    }
    return _tabs.isNotEmpty ? _tabs.first : null;
  }

  String? get currentUrl => activeTab?.url;
  String? get currentTitle => activeTab?.title;
  bool get canGoBack => _canGoBack;
  bool get canGoForward => _canGoForward;
  bool get isLoading => activeTab?.isLoading ?? false;
  double get loadProgress => _loadProgress;

  /// Resolves any installed Chromium-family browser executable across Windows,
  /// macOS, and Linux (Chrome, Edge, Brave, Chromium, Arc).
  String? resolveChromiumExecutable({Map<String, String>? environment}) {
    // Prefer Edge/Chrome via ChromiumProfileImporter first (respects test overrides).
    final edge = _importer.resolveExecutablePath(
      ChromiumBrowserKind.edge,
      environment: environment,
    );
    final chrome = _importer.resolveExecutablePath(
      ChromiumBrowserKind.chrome,
      environment: environment,
    );
    if (Platform.isMacOS) {
      if (chrome != null) return chrome;
      if (edge != null) return edge;
      final home = (environment ?? Platform.environment)['HOME'] ?? '';
      final extraMac = <String>[
        if (home.isNotEmpty)
          p.join(
            home,
            'Applications',
            'Google Chrome.app',
            'Contents',
            'MacOS',
            'Google Chrome',
          ),
        if (home.isNotEmpty)
          p.join(
            home,
            'Applications',
            'Microsoft Edge.app',
            'Contents',
            'MacOS',
            'Microsoft Edge',
          ),
        '/Applications/Brave Browser.app/Contents/MacOS/Brave Browser',
        '/Applications/Chromium.app/Contents/MacOS/Chromium',
        '/Applications/Arc.app/Contents/MacOS/Arc',
        '/Applications/Vivaldi.app/Contents/MacOS/Vivaldi',
      ];
      for (final path in extraMac) {
        if (File(path).existsSync()) return path;
      }
      return null;
    }

    if (Platform.isWindows) {
      if (edge != null) return edge;
      if (chrome != null) return chrome;
      final env = environment ?? Platform.environment;
      final pf = env['PROGRAMFILES'] ?? r'C:\Program Files';
      final pf86 = env['PROGRAMFILES(X86)'] ?? r'C:\Program Files (x86)';
      final local = env['LOCALAPPDATA'] ?? '';
      final extraWin = <String>[
        p.join(pf, 'BraveSoftware', 'Brave-Browser', 'Application', 'brave.exe'),
        p.join(
          pf86,
          'BraveSoftware',
          'Brave-Browser',
          'Application',
          'brave.exe',
        ),
        if (local.isNotEmpty)
          p.join(
            local,
            'BraveSoftware',
            'Brave-Browser',
            'Application',
            'brave.exe',
          ),
        if (local.isNotEmpty)
          p.join(local, 'Chromium', 'Application', 'chrome.exe'),
      ];
      for (final path in extraWin) {
        if (File(path).existsSync()) return path;
      }
      return null;
    }

    // Linux
    if (chrome != null) return chrome;
    if (edge != null) return edge;
    const extraLinux = <String>[
      '/usr/bin/google-chrome',
      '/usr/bin/google-chrome-stable',
      '/usr/bin/microsoft-edge',
      '/usr/bin/chromium',
      '/usr/bin/chromium-browser',
      '/usr/bin/brave-browser',
      '/snap/bin/chromium',
    ];
    for (final path in extraLinux) {
      if (File(path).existsSync()) return path;
    }
    return null;
  }

  /// Ensures a Chromium CDP endpoint is running and connected.
  ///
  /// When [externalEndpointUrl] is provided (user enabled live Edge/Chrome
  /// attachment), connects to that endpoint instead of spawning a headless
  /// browser. Returns the live `http://127.0.0.1:<port>` endpoint URL or `null`
  /// if unavailable.
  Future<String?> ensureRunning({
    String? externalEndpointUrl,
    Duration timeout = const Duration(seconds: 10),
  }) async {
    if (_disposed) return null;

    final wantedExternal = externalEndpointUrl?.trim();
    final wantsExternal =
        wantedExternal != null && wantedExternal.isNotEmpty;

    // If already connected to the matching mode/endpoint, reuse it.
    if (isRunning) {
      if (wantsExternal && _attachedExternal && _endpointUrl == wantedExternal) {
        return _endpointUrl;
      }
      if (!wantsExternal && !_attachedExternal) {
        return _endpointUrl;
      }
      // Mode changed (e.g., user toggled external browser attach) — reconnect.
      await stop();
    }

    final inflight = _startingFuture;
    if (inflight != null) {
      return inflight;
    }

    final future = _startInternal(
      externalEndpointUrl: wantsExternal ? wantedExternal : null,
      timeout: timeout,
    );
    _startingFuture = future;
    try {
      return await future;
    } finally {
      if (identical(_startingFuture, future)) {
        _startingFuture = null;
      }
    }
  }

  Future<String?> _startInternal({
    String? externalEndpointUrl,
    required Duration timeout,
  }) async {
    _lastError = null;

    if (externalEndpointUrl != null) {
      final probe = await cdpBridge.probe(
        externalEndpointUrl,
        timeout: const Duration(seconds: 3),
      );
      if (!probe.connected || probe.webSocketDebuggerUrl == null) {
        _lastError =
            probe.error ??
            'Could not reach browser at $externalEndpointUrl.';
        _safeNotify();
        return null;
      }
      final uri = CdpBrowserBridge.parseLoopbackEndpoint(externalEndpointUrl);
      _attachedExternal = true;
      _endpointUrl = externalEndpointUrl;
      _cdpPort = uri?.port;
      _browserVersion = probe.browserVersion;
      await _connectBrowserSocket(probe);
      _safeNotify();
      return _endpointUrl;
    }

    await Directory(userDataDir).create(recursive: true);

    final reusedEndpoint = await _reclaimOrReuseExistingProfileInstance();
    if (reusedEndpoint != null) {
      return reusedEndpoint;
    }

    final exe = resolveChromiumExecutable();
    if (exe == null) {
      _lastError =
          'No Chromium browser (Chrome, Edge, Brave, or Chromium) was found on this computer.';
      _safeNotify();
      return null;
    }

    final port = await _pickFreeLoopbackPort(preferredPort);
    if (port == null) {
      _lastError = 'Could not reserve a local port for the built-in browser.';
      _safeNotify();
      return null;
    }

    final proxyConfig =
        proxyConfigProvider?.call() ?? const BrowserProxyConfig();
    final launchEnv = buildLaunchEnvironment(proxyConfig);

    try {
      final proc = await Process.start(
        exe,
        buildLaunchArgs(
          port: port,
          userDataDir: userDataDir,
          viewportWidth: _viewportWidth,
          viewportHeight: _viewportHeight,
          deviceScaleFactor: _deviceScaleFactor,
          proxyConfig: proxyConfig,
        ),
        environment: launchEnv,
      );
      _managedProcess = proc;
      // Drain child pipes so verbose Chromium logs never fill OS buffers and
      // stall the browser process on Windows.
      unawaited(proc.stdout.drain<void>());
      unawaited(proc.stderr.drain<void>());
      unawaited(
        proc.exitCode.then((_) {
          if (identical(_managedProcess, proc) && !_disposed) {
            _managedProcess = null;
            unawaited(_disconnectSocketsOnly());
          }
        }),
      );
    } catch (error) {
      _lastError = 'Could not start built-in browser engine: $error';
      _safeNotify();
      return null;
    }

    final endpoint = 'http://127.0.0.1:$port';
    final deadline = DateTime.now().add(timeout);
    CdpProbeResult? readyProbe;
    while (!_disposed && DateTime.now().isBefore(deadline)) {
      if (_managedProcess == null) break;
      final probe = await cdpBridge.probe(
        endpoint,
        timeout: const Duration(milliseconds: 900),
      );
      if (probe.connected &&
          probe.webSocketDebuggerUrl != null &&
          probe.webSocketDebuggerUrl!.isNotEmpty) {
        readyProbe = probe;
        break;
      }
      await Future<void>.delayed(const Duration(milliseconds: 180));
    }

    if (readyProbe == null || _disposed) {
      await stop();
      _lastError = 'Built-in browser did not become ready in time.';
      _safeNotify();
      return null;
    }

    _attachedExternal = false;
    _endpointUrl = endpoint;
    _cdpPort = port;
    _browserVersion = readyProbe.browserVersion;
    await _connectBrowserSocket(readyProbe);
    _safeNotify();
    return _endpointUrl;
  }

  /// Parses the trailing numeric PID from a POSIX Chromium `SingletonLock`
  /// symlink target (e.g. `hostname.local-14814` -> `14814`).
  static int? parseSingletonLockPid(String target) {
    final trimmed = target.trim();
    final dash = trimmed.lastIndexOf('-');
    if (dash < 0 || dash + 1 >= trimmed.length) return null;
    final pid = int.tryParse(trimmed.substring(dash + 1));
    return (pid != null && pid > 1) ? pid : null;
  }

  /// Detects an orphaned headless Chromium process still holding
  /// [userDataDir]'s profile lock (`SingletonLock` on macOS/Linux or `lockfile`
  /// on Windows) via `DevToolsActivePort`, OS orphan inspection, or
  /// [preferredPort].
  ///
  /// Attempts a graceful CDP `Browser.close` (and OS termination for verified
  /// same-profile headless orphans) so the fresh launch inherits the latest
  /// flags (e.g. HiDPI DPR, proxy settings), and removes dangling lock files
  /// left behind by dead processes. If a live orphan still refuses to exit,
  /// attaches to its CDP endpoint directly instead of timing out.
  /// Visible for unit tests verifying Windows `lockfile` / POSIX
  /// `SingletonLock` orphan reclamation without launching a real browser.
  @visibleForTesting
  Future<String?> reclaimProfileInstanceForTesting() =>
      _reclaimOrReuseExistingProfileInstance();

  /// Connects directly to a mock loopback CDP endpoint in managed mode
  /// (`_attachedExternal == false`) so unit tests can verify managed-headless
  /// focus/screencast recovery without launching a real Chromium process.
  @visibleForTesting
  Future<String?> attachManagedEndpointForTesting(String endpointUrl) async {
    if (_disposed) return null;
    final probe = await cdpBridge.probe(
      endpointUrl,
      timeout: const Duration(seconds: 3),
    );
    if (!probe.connected || probe.webSocketDebuggerUrl == null) {
      return null;
    }
    final uri = CdpBrowserBridge.parseLoopbackEndpoint(endpointUrl);
    _attachedExternal = false;
    _endpointUrl = endpointUrl;
    _cdpPort = uri?.port;
    _browserVersion = probe.browserVersion;
    await _connectBrowserSocket(probe);
    _safeNotify();
    return _endpointUrl;
  }

  Future<String?> _reclaimOrReuseExistingProfileInstance() async {
    final hasSingletonLock =
        FileSystemEntity.typeSync(
          p.join(userDataDir, 'SingletonLock'),
          followLinks: false,
        ) !=
        FileSystemEntityType.notFound;
    final hasWindowsLockfile =
        FileSystemEntity.typeSync(
          p.join(userDataDir, 'lockfile'),
          followLinks: false,
        ) !=
        FileSystemEntityType.notFound;
    final hasProfileLock = hasSingletonLock || hasWindowsLockfile;

    int? existingPort;
    final portFile = File(p.join(userDataDir, 'DevToolsActivePort'));
    if (portFile.existsSync()) {
      try {
        final lines = const LineSplitter().convert(
          await portFile.readAsString(),
        );
        if (lines.isNotEmpty) {
          final parsed = int.tryParse(lines.first.trim());
          if (parsed != null && parsed >= 1 && parsed <= 65535) {
            existingPort = parsed;
          }
        }
      } catch (_) {}
    }

    // Chrome/Edge 158+ in `--headless=new --remote-debugging-port=<port>` often
    // omits `DevToolsActivePort` even while holding `SingletonLock` / `lockfile`.
    if (existingPort == null && hasProfileLock) {
      existingPort = preferredPort;
    }

    // 1. Try graceful CDP `Browser.close` when a live CDP endpoint responds.
    if (existingPort != null) {
      final existingEndpoint = 'http://127.0.0.1:$existingPort';
      final probe = await cdpBridge.probe(
        existingEndpoint,
        timeout: const Duration(milliseconds: 900),
      );
      if (probe.connected &&
          probe.webSocketDebuggerUrl != null &&
          probe.webSocketDebuggerUrl!.isNotEmpty) {
        try {
          final ws = await WebSocket.connect(
            probe.webSocketDebuggerUrl!,
          ).timeout(const Duration(seconds: 2));
          try {
            ws.add(
              jsonEncode(const <String, Object?>{
                'id': 1,
                'method': 'Browser.close',
                'params': <String, Object?>{},
              }),
            );
          } finally {
            await ws.close();
          }
        } catch (_) {}

        final closeDeadline = DateTime.now().add(const Duration(seconds: 2));
        while (!_disposed && DateTime.now().isBefore(closeDeadline)) {
          await Future<void>.delayed(const Duration(milliseconds: 150));
          final stillUp = await cdpBridge.probe(
            existingEndpoint,
            timeout: const Duration(milliseconds: 400),
          );
          if (!stillUp.connected) {
            await _reclaimProfileLockOrphans(waitForWindowsRelease: true);
            return null;
          }
        }

        if (_disposed) return null;
        // Try OS orphan termination before falling back to direct reuse.
        final terminated = await _reclaimProfileLockOrphans();
        if (terminated) return null;

        final liveProbe = await cdpBridge.probe(
          existingEndpoint,
          timeout: const Duration(milliseconds: 900),
        );
        if (liveProbe.connected &&
            liveProbe.webSocketDebuggerUrl != null &&
            liveProbe.webSocketDebuggerUrl!.isNotEmpty) {
          _attachedExternal = false;
          _endpointUrl = existingEndpoint;
          _cdpPort = existingPort;
          _browserVersion = liveProbe.browserVersion;
          await _connectBrowserSocket(liveProbe);
          _safeNotify();
          return _endpointUrl;
        }
      }
    }

    // 2. If no CDP endpoint responded, still reclaim any orphaned or dangling
    // profile lock (`SingletonLock` / `lockfile`) left behind by a crashed or
    // abruptly terminated headless Chromium instance.
    if (hasProfileLock) {
      await _reclaimProfileLockOrphans();
    }
    return null;
  }

  Future<bool> _reclaimProfileLockOrphans({
    bool waitForWindowsRelease = false,
  }) {
    if (Platform.isWindows) {
      return _reclaimWindowsProfileOrphans(
        waitBrieflyForGracefulExit: waitForWindowsRelease,
      );
    }
    return _reclaimPosixSingletonLockIfOrphaned();
  }

  /// On Windows, waits briefly for a closing headless Chromium process to
  /// release `lockfile`, and if `lockfile` is still held by an orphaned
  /// headless process whose command line explicitly owns [userDataDir],
  /// terminates ONLY those verified headless orphans (never touching the user's
  /// personal Edge/Chrome browser).
  Future<bool> _reclaimWindowsProfileOrphans({
    bool waitBrieflyForGracefulExit = false,
  }) async {
    if (!Platform.isWindows) return false;
    final lockFile = File(p.join(userDataDir, 'lockfile'));
    if (!lockFile.existsSync()) return false;

    bool tryDeleteLockfile() {
      if (!lockFile.existsSync()) return true;
      try {
        lockFile.deleteSync();
        return true;
      } catch (_) {
        return false;
      }
    }

    if (tryDeleteLockfile()) return true;

    if (waitBrieflyForGracefulExit) {
      final deadline = DateTime.now().add(const Duration(milliseconds: 1500));
      while (!_disposed && DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 120));
        if (tryDeleteLockfile()) return true;
      }
    }

    // Safety guard: terminate ONLY headless Chromium processes whose command
    // line explicitly owns our dedicated `userDataDir`.
    final escapedDir = userDataDir.replaceAll("'", "''");
    final script =
        "\$needle = '$escapedDir'.ToLowerInvariant(); "
        "\$procs = Get-CimInstance Win32_Process -Filter \"Name='msedge.exe' OR Name='chrome.exe' OR Name='brave.exe' OR Name='chromium.exe'\" -ErrorAction SilentlyContinue | "
        'Where-Object { \$_.CommandLine -and \$_.CommandLine.ToLowerInvariant().Contains(\$needle) -and \$_.CommandLine.ToLowerInvariant().Contains(\'--headless\') }; '
        'foreach (\$p in \$procs) { Stop-Process -Id \$p.ProcessId -Force -ErrorAction SilentlyContinue }';
    try {
      await Process.run('powershell', <String>[
        '-NoProfile',
        '-NonInteractive',
        '-Command',
        script,
      ]).timeout(const Duration(seconds: 4));
    } catch (_) {
      return false;
    }

    final postKillDeadline = DateTime.now().add(const Duration(seconds: 2));
    while (!_disposed && DateTime.now().isBefore(postKillDeadline)) {
      if (tryDeleteLockfile()) return true;
      await Future<void>.delayed(const Duration(milliseconds: 120));
    }
    return tryDeleteLockfile();
  }

  /// On macOS/Linux, inspects `SingletonLock` symlink -> `<host>-<pid>`:
  /// - If the PID is alive and its command line references [userDataDir],
  ///   terminates that orphan and removes stale `Singleton*` files.
  /// - If the PID is dead (dangling lock), removes stale `Singleton*` files.
  /// Returns `true` when the lock was reclaimed/cleared.
  Future<bool> _reclaimPosixSingletonLockIfOrphaned() async {
    if (Platform.isWindows) return false;
    final lockPath = p.join(userDataDir, 'SingletonLock');
    if (FileSystemEntity.typeSync(lockPath, followLinks: false) !=
        FileSystemEntityType.link) {
      return false;
    }

    int? pid;
    try {
      pid = parseSingletonLockPid(Link(lockPath).targetSync());
    } catch (_) {
      return false;
    }
    if (pid == null) return false;

    String? cmdline;
    var alive = false;
    try {
      final res = await Process.run('ps', <String>[
        '-p',
        '$pid',
        '-ww',
        '-o',
        'command=',
      ]).timeout(const Duration(seconds: 2));
      final out = res.stdout is String ? (res.stdout as String).trim() : '';
      if (res.exitCode == 0 && out.isNotEmpty) {
        alive = true;
        cmdline = out;
      }
    } catch (_) {
      return false;
    }

    if (alive) {
      // Safety guard: only terminate a process whose argv explicitly owns our
      // dedicated `userDataDir` (never touch the user's personal Chrome).
      if (cmdline == null || !cmdline.contains(userDataDir)) {
        return false;
      }
      Process.killPid(pid, ProcessSignal.sigterm);
      final deadline = DateTime.now().add(const Duration(seconds: 2));
      while (DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 120));
        try {
          final check = await Process.run('ps', <String>['-p', '$pid']);
          if (check.exitCode != 0) {
            alive = false;
            break;
          }
        } catch (_) {
          alive = false;
          break;
        }
      }
      if (alive) {
        Process.killPid(pid, ProcessSignal.sigkill);
        await Future<void>.delayed(const Duration(milliseconds: 200));
      }
    }

    // Clear dangling Singleton* files so fresh Chrome starts cleanly.
    for (final name in const <String>[
      'SingletonLock',
      'SingletonSocket',
      'SingletonCookie',
    ]) {
      final path = p.join(userDataDir, name);
      final type = FileSystemEntity.typeSync(path, followLinks: false);
      try {
        if (type == FileSystemEntityType.link) {
          Link(path).deleteSync();
        } else if (type == FileSystemEntityType.file) {
          File(path).deleteSync();
        }
      } catch (_) {}
    }
    return true;
  }

  Future<void> _connectBrowserSocket(CdpProbeResult probe) async {
    final wsUrl = probe.webSocketDebuggerUrl;
    if (wsUrl == null || wsUrl.isEmpty) return;

    await _disconnectSocketsOnly(clearEndpoint: false);

    final ws = await WebSocket.connect(
      wsUrl,
    ).timeout(const Duration(seconds: 4));
    _browserWs = ws;
    _browserWsSub = ws.listen(
      _onBrowserWsMessage,
      onDone: () {
        if (identical(_browserWs, ws) && !_disposed) {
          unawaited(_disconnectSocketsOnly());
        }
      },
      onError: (_) {
        if (identical(_browserWs, ws) && !_disposed) {
          unawaited(_disconnectSocketsOnly());
        }
      },
    );

    // Seed initial tabs from /json/list (ensures at least 1 page target exists).
    _syncTabsFromProbe(probe.pages);
    if (_tabs.isEmpty) {
      await newTab(url: 'about:blank');
    } else {
      _activeTabId ??= _tabs.first.id;
      _markActiveFlags();
      await _attachToPageTab(_activeTabId!);
    }

    // Subscribe to live target lifecycle events so tabs created/navigated by
    // @playwright/mcp, chrome-devtools-mcp, or target="_blank" appear instantly.
    try {
      await _sendBrowserRpc('Target.setDiscoverTargets', const {
        'discover': true,
      });
    } catch (_) {}
  }

  void _syncTabsFromProbe(List<CdpPageTarget> pages) {
    _tabs.clear();
    for (final p in pages) {
      if (p.id.isEmpty) continue;
      if (_isIgnoredUrl(p.url)) continue;
      _tabs.add(
        BrowserTabInfo(
          id: p.id,
          title: p.title.isEmpty ? _fallbackTitle(p.url) : p.title,
          url: p.url,
          isActive: p.id == _activeTabId,
        ),
      );
      if (_isHttpUrl(p.url)) {
        _lastSeenHttpUrlByTab[p.id] = p.url;
      }
    }
    if (_activeTabId == null || !_tabs.any((t) => t.id == _activeTabId)) {
      _activeTabId = _tabs.isNotEmpty ? _tabs.first.id : null;
    }
    _markActiveFlags();
  }

  void _markActiveFlags() {
    for (var i = 0; i < _tabs.length; i++) {
      final t = _tabs[i];
      final active = t.id == _activeTabId;
      if (t.isActive != active) {
        _tabs[i] = t.copyWith(isActive: active);
      }
    }
  }

  void _onBrowserWsMessage(dynamic raw) {
    if (raw is! String || _disposed) return;
    Map<String, Object?> msg;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, Object?>) return;
      msg = decoded;
    } catch (_) {
      return;
    }

    final id = msg['id'];
    if (id is int) {
      final completer = _browserPending.remove(id);
      if (completer != null && !completer.isCompleted) {
        completer.complete(msg);
      }
      return;
    }

    final method = msg['method'] as String?;
    final params = msg['params'];
    if (method == null || params is! Map<String, Object?>) return;

    switch (method) {
      case 'Target.targetCreated':
        _handleTargetUpsert(params['targetInfo'], isNew: true);
      case 'Target.targetInfoChanged':
        _handleTargetUpsert(params['targetInfo'], isNew: false);
      case 'Target.targetDestroyed':
        final targetId = params['targetId'] as String?;
        if (targetId != null) {
          _handleTargetDestroyed(targetId);
        }
    }
  }

  void _handleTargetUpsert(Object? rawInfo, {required bool isNew}) {
    if (rawInfo is! Map<String, Object?>) return;
    if ((rawInfo['type'] as String?) != 'page') return;
    final targetId = (rawInfo['targetId'] as String?) ?? '';
    if (targetId.isEmpty) return;
    final url = (rawInfo['url'] as String?) ?? '';
    if (_isIgnoredUrl(url)) {
      _handleIgnoredPageTarget(targetId, url: url);
      return;
    }
    final existingIdx = _tabs.indexWhere((t) => t.id == targetId);
    final effectiveUrl =
        (_isErrorPageUrl(url) &&
            existingIdx >= 0 &&
            _isHttpUrl(_tabs[existingIdx].url))
        ? _tabs[existingIdx].url
        : url;
    final rawTitle = (rawInfo['title'] as String?) ?? '';
    final title = rawTitle.isEmpty ? _fallbackTitle(effectiveUrl) : rawTitle;

    if (existingIdx >= 0) {
      _tabs[existingIdx] = _tabs[existingIdx].copyWith(
        title: title,
        url: effectiveUrl,
      );
    } else {
      _tabs.add(
        BrowserTabInfo(
          id: targetId,
          title: title,
          url: effectiveUrl,
          isActive: false,
        ),
      );
    }

    final wasHttp = _lastSeenHttpUrlByTab[targetId];
    final navigatedToLiveHttp = _isHttpUrl(effectiveUrl) && wasHttp != effectiveUrl;
    if (_isHttpUrl(effectiveUrl)) {
      _lastSeenHttpUrlByTab[targetId] = effectiveUrl;
    }

    // Automatically switch to a newly opened tab (e.g., agent `new_page` or
    // `target="_blank"`) or a tab that an external MCP agent just navigated to
    // a live HTTP(S) page so the user watches it live in the side panel!
    if ((isNew && existingIdx < 0) ||
        (navigatedToLiveHttp && _activeTabId != targetId)) {
      _activeTabId = targetId;
      _markActiveFlags();
      unawaited(_attachToPageTab(targetId));
    } else if (_activeTabId == null) {
      _activeTabId = targetId;
      _markActiveFlags();
      unawaited(_attachToPageTab(targetId));
    }

    if (navigatedToLiveHttp) {
      onLiveNavigation?.call(effectiveUrl);
      onPageFinished?.call();
    }

    _safeNotify();
  }

  void _handleIgnoredPageTarget(String targetId, {required String url}) {
    // If the target briefly entered `_tabs` while its initial URL was empty
    // before navigating to an internal `chrome://` / `edge://` page, evict it
    // cleanly so it never lingers as a phantom tab.
    if (_tabs.any((t) => t.id == targetId)) {
      _handleTargetDestroyed(targetId);
    }

    // In managed headless mode (`!_attachedExternal`), Chrome/extensions can
    // auto-open internal pages such as `chrome://settings/help` in the
    // foreground. Because we hide ignored URLs from `_tabs`, leaving that
    // target active pushes `_activeTabId` into `visibilityState: hidden`,
    // which halts `Page.screencastFrame` delivery and freezes the viewport.
    if (_attachedExternal || _disposed) return;
    if (_activeTabId == null || _activeTabId == targetId) return;
    if (!_reclaimedIgnoredTargetIds.add(targetId)) return;

    unawaited(
      _reclaimForegroundAfterIgnoredTarget(
        ignoredTargetId: targetId,
        ignoredUrl: url,
      ),
    );
  }

  Future<void> _reclaimForegroundAfterIgnoredTarget({
    required String ignoredTargetId,
    required String ignoredUrl,
  }) async {
    if (_disposed || _attachedExternal) return;

    // Close stray browser-internal pages (`chrome://`, `edge://`,
    // `chrome-untrusted://`) in our managed headless window when at least one
    // real tab exists, while leaving `devtools://` and `chrome-extension://`
    // targets untouched.
    if (_isManagedAutoCloseInternalUrl(ignoredUrl) && _tabs.isNotEmpty) {
      try {
        await _sendBrowserRpc('Target.closeTarget', <String, Object?>{
          'targetId': ignoredTargetId,
        });
      } catch (_) {}
    }

    final activeId = _activeTabId;
    if (_disposed || _attachedExternal || activeId == null) return;

    try {
      await _sendBrowserRpc('Target.activateTarget', <String, Object?>{
        'targetId': activeId,
      });
    } catch (_) {}

    if (_disposed || _activeTabId != activeId) return;
    if (_pageWs != null && _attachedPageTabId == activeId) {
      if (_viewportVisible) {
        await _startScreencastInternal();
      } else {
        try {
          await _sendPageRpc('Page.bringToFront', const <String, Object?>{});
        } catch (_) {}
      }
    }
  }

  void _handleTargetDestroyed(String targetId) {
    _reclaimedIgnoredTargetIds.remove(targetId);
    final idx = _tabs.indexWhere((t) => t.id == targetId);
    if (idx < 0) return;
    _tabs.removeAt(idx);
    _lastSeenHttpUrlByTab.remove(targetId);

    if (_activeTabId == targetId) {
      if (_tabs.isNotEmpty) {
        final nextIdx = idx < _tabs.length ? idx : _tabs.length - 1;
        _activeTabId = _tabs[nextIdx].id;
        _markActiveFlags();
        unawaited(_attachToPageTab(_activeTabId!));
      } else {
        _activeTabId = null;
        if (!_disposed) frameNotifier.value = null;
        unawaited(_detachPageSocket());
      }
    }
    _safeNotify();
  }

  /// Refreshes the tab list directly from `/json/list`.
  Future<List<BrowserTabInfo>> refreshTabs() async {
    final ep = _endpointUrl;
    if (ep == null) return tabs;
    final probe = await cdpBridge.probe(
      ep,
      timeout: const Duration(seconds: 2),
    );
    if (probe.connected) {
      _syncTabsFromProbe(probe.pages);
      _safeNotify();
    }
    return tabs;
  }

  /// Creates a new tab, activates it, and returns its [BrowserTabInfo].
  Future<BrowserTabInfo?> newTab({String url = 'about:blank'}) async {
    if (!isRunning) {
      final started = await ensureRunning();
      if (started == null) return null;
    }
    try {
      final res = await _sendBrowserRpc('Target.createTarget', <String, Object?>{
        'url': url,
      });
      final result = res['result'];
      final targetId = result is Map<String, Object?>
          ? result['targetId'] as String?
          : null;
      if (targetId == null || targetId.isEmpty) return null;

      if (!_tabs.any((t) => t.id == targetId)) {
        _tabs.add(
          BrowserTabInfo(
            id: targetId,
            title: _fallbackTitle(url),
            url: url,
            isActive: true,
          ),
        );
      }
      await selectTab(targetId);
      return activeTab;
    } catch (_) {
      return null;
    }
  }

  /// Activates [tabId] and binds the live screencast + input stream to it.
  Future<bool> selectTab(String tabId) async {
    if (!isRunning) return false;
    if (!_tabs.any((t) => t.id == tabId)) {
      await refreshTabs();
      if (!_tabs.any((t) => t.id == tabId)) return false;
    }
    _activeTabId = tabId;
    _markActiveFlags();
    try {
      await _sendBrowserRpc('Target.activateTarget', <String, Object?>{
        'targetId': tabId,
      });
    } catch (_) {}
    await _attachToPageTab(tabId, forceRefreshScreencast: true);
    _safeNotify();
    return true;
  }

  /// Closes [tabId] and switches cleanly to a remaining tab.
  Future<bool> closeTab(String tabId) async {
    if (!isRunning) return false;
    try {
      await _sendBrowserRpc('Target.closeTarget', <String, Object?>{
        'targetId': tabId,
      });
      _handleTargetDestroyed(tabId);
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> _attachToPageTab(
    String tabId, {
    bool forceRefreshScreencast = false,
  }) async {
    if (_disposed || _endpointUrl == null) return;
    if (!_attachedExternal) {
      try {
        await _sendBrowserRpc('Target.activateTarget', <String, Object?>{
          'targetId': tabId,
        });
      } catch (_) {}
    }
    if (_attachedPageTabId == tabId && _pageWs != null) {
      if (_viewportVisible && (!_screencastRunning || forceRefreshScreencast)) {
        unawaited(_startScreencastInternal());
      }
      return;
    }

    await _detachPageSocket();

    // Resolve the page target WebSocket URL from /json/list (canonical).
    String? pageWsUrl;
    final probe = await cdpBridge.probe(
      _endpointUrl!,
      timeout: const Duration(seconds: 2),
    );
    if (probe.connected) {
      for (final p in probe.pages) {
        if (p.id == tabId && (p.webSocketDebuggerUrl ?? '').isNotEmpty) {
          pageWsUrl = p.webSocketDebuggerUrl;
          break;
        }
      }
    }
    if (pageWsUrl == null || pageWsUrl.isEmpty) {
      final base = CdpBrowserBridge.parseLoopbackEndpoint(_endpointUrl!);
      if (base != null) {
        pageWsUrl = 'ws://${base.host}:${base.port}/devtools/page/$tabId';
      }
    }
    if (pageWsUrl == null) return;

    try {
      final ws = await WebSocket.connect(
        pageWsUrl,
      ).timeout(const Duration(seconds: 4));
      if (_disposed || _activeTabId != tabId) {
        await ws.close();
        return;
      }
      _pageWs = ws;
      _attachedPageTabId = tabId;
      _pageWsSub = ws.listen(
        _onPageWsMessage,
        onDone: () {
          if (identical(_pageWs, ws)) {
            _pageWs = null;
            _attachedPageTabId = null;
            _screencastRunning = false;
          }
        },
        onError: (_) {
          if (identical(_pageWs, ws)) {
            _pageWs = null;
            _attachedPageTabId = null;
            _screencastRunning = false;
          }
        },
      );

      await _sendPageRpc('Page.enable', const <String, Object?>{});
      await _applyViewportMetrics();
      await _refreshNavigationHistory();
      if (_viewportVisible) {
        await _startScreencastInternal();
      }
    } catch (_) {
      await _detachPageSocket();
    }
  }

  void _onPageWsMessage(dynamic raw) {
    if (raw is! String || _disposed) return;
    Map<String, Object?> msg;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, Object?>) return;
      msg = decoded;
    } catch (_) {
      return;
    }

    final id = msg['id'];
    if (id is int) {
      final completer = _pagePending.remove(id);
      if (completer != null && !completer.isCompleted) {
        completer.complete(msg);
      }
      return;
    }

    final method = msg['method'] as String?;
    final params = msg['params'];
    if (method == null || params is! Map<String, Object?>) return;

    switch (method) {
      case 'Page.screencastFrame':
        _handleScreencastFrame(params);
      case 'Page.frameStartedLoading':
        _updateActiveTabLoading(true, progress: 0.25);
      case 'Page.domContentEventFired':
        _updateActiveTabLoading(true, progress: 0.72);
      case 'Page.loadEventFired':
      case 'Page.frameStoppedLoading':
        _updateActiveTabLoading(false, progress: 1.0);
        unawaited(_refreshNavigationHistory());
        unawaited(_syncActiveTabUrlAndTitle());
        onPageFinished?.call();
      case 'Page.frameNavigated':
        final frame = params['frame'];
        if (frame is Map<String, Object?> && frame['parentId'] == null) {
          final url = (frame['url'] as String?) ?? '';
          if (url.isNotEmpty) {
            _updateActiveTabFields(url: url);
            if (_isHttpUrl(url)) {
              onLiveNavigation?.call(url);
            }
          }
        }
        unawaited(_refreshNavigationHistory());
      case 'Page.navigatedWithinDocument':
        final url = (params['url'] as String?) ?? '';
        if (url.isNotEmpty) {
          _updateActiveTabFields(url: url);
          unawaited(_refreshNavigationHistory());
          onPageFinished?.call();
        }
    }
  }

  /// Acknowledges a `Page.screencastFrame` once the UI viewport finishes
  /// decoding it, giving Chromium true decode-paced backpressure so heavy
  /// pages never build a multi-frame WebSocket lag backlog.
  void ackScreencastFrame(int? sessionId) {
    if (sessionId == null || _disposed || _pageWs == null) return;
    if (_pendingScreencastAckSessionId == sessionId) {
      _pendingScreencastAckSessionId = null;
      _screencastAckFallbackTimer?.cancel();
      _screencastAckFallbackTimer = null;
      _sendPageFireAndForget('Page.screencastFrameAck', <String, Object?>{
        'sessionId': sessionId,
      });
    }
  }

  void _handleScreencastFrame(Map<String, Object?> params) {
    final sessionId = params['sessionId'] is int
        ? params['sessionId']! as int
        : null;
    final data = params['data'] as String?;
    if (data == null || data.isEmpty) {
      if (sessionId != null) {
        _sendPageFireAndForget('Page.screencastFrameAck', <String, Object?>{
          'sessionId': sessionId,
        });
      }
      return;
    }
    try {
      final bytes = base64Decode(data);
      final meta = params['metadata'];
      final metaMap = meta is Map<String, Object?> ? meta : null;
      final w =
          (metaMap?['deviceWidth'] as num?)?.toDouble() ??
          _viewportWidth.toDouble();
      final h =
          (metaMap?['deviceHeight'] as num?)?.toDouble() ??
          _viewportHeight.toDouble();
      final deferAck = sessionId != null && _frameNotifier.hasActiveListeners;
      if (sessionId != null) {
        if (deferAck) {
          final prevSession = _pendingScreencastAckSessionId;
          if (prevSession != null && prevSession != sessionId) {
            _sendPageFireAndForget(
              'Page.screencastFrameAck',
              <String, Object?>{'sessionId': prevSession},
            );
          }
          _pendingScreencastAckSessionId = sessionId;
          _screencastAckFallbackTimer?.cancel();
          _screencastAckFallbackTimer = Timer(
            const Duration(milliseconds: 150),
            () => ackScreencastFrame(sessionId),
          );
        } else {
          _sendPageFireAndForget('Page.screencastFrameAck', <String, Object?>{
            'sessionId': sessionId,
          });
        }
      }
      _frameRevision += 1;
      frameNotifier.value = BrowserViewportFrame(
        bytes: bytes,
        deviceWidth: w > 0 ? w : _viewportWidth.toDouble(),
        deviceHeight: h > 0 ? h : _viewportHeight.toDouble(),
        revision: _frameRevision,
        screencastSessionId: deferAck ? sessionId : null,
      );
      _scheduleCrispSettleFrame();
    } catch (_) {
      if (sessionId != null) {
        _sendPageFireAndForget('Page.screencastFrameAck', <String, Object?>{
          'sessionId': sessionId,
        });
      }
    }
  }

  void _updateActiveTabLoading(bool loading, {required double progress}) {
    _loadProgress = progress;
    final id = _activeTabId;
    if (id == null) return;
    final idx = _tabs.indexWhere((t) => t.id == id);
    if (idx >= 0) {
      _tabs[idx] = _tabs[idx].copyWith(isLoading: loading);
    }
    _safeNotify();
  }

  void _updateActiveTabFields({String? url, String? title}) {
    final id = _activeTabId;
    if (id == null) return;
    final idx = _tabs.indexWhere((t) => t.id == id);
    if (idx < 0) return;
    final sanitizedUrl =
        (url != null && _isErrorPageUrl(url) && _isHttpUrl(_tabs[idx].url))
        ? null
        : url;
    final nextUrl = sanitizedUrl ?? _tabs[idx].url;
    final nextTitle =
        title ??
        (_tabs[idx].title.isEmpty ? _fallbackTitle(nextUrl) : _tabs[idx].title);
    _tabs[idx] = _tabs[idx].copyWith(url: nextUrl, title: nextTitle);
    if (_isHttpUrl(nextUrl)) {
      _lastSeenHttpUrlByTab[id] = nextUrl;
    }
    _safeNotify();
  }

  Future<void> _syncActiveTabUrlAndTitle() async {
    if (_pageWs == null) return;
    try {
      final title = await evaluateJavaScript('document.title');
      final href = await evaluateJavaScript('location.href');
      _updateActiveTabFields(
        url: href is String && href.isNotEmpty ? href : null,
        title: title is String && title.isNotEmpty ? title : null,
      );
    } catch (_) {}
  }

  Future<void> _refreshNavigationHistory() async {
    if (_pageWs == null) return;
    try {
      final res = await _sendPageRpc(
        'Page.getNavigationHistory',
        const <String, Object?>{},
      );
      final result = res['result'];
      if (result is! Map<String, Object?>) return;
      final currentIndex = (result['currentIndex'] as num?)?.toInt() ?? 0;
      final entries = result['entries'];
      final total = entries is List<Object?> ? entries.length : 0;
      final back = currentIndex > 0;
      final forward = total > 0 && currentIndex < total - 1;
      if (back != _canGoBack || forward != _canGoForward) {
        _canGoBack = back;
        _canGoForward = forward;
        _safeNotify();
      }
    } catch (_) {}
  }

  /// Controls whether live `Page.startScreencast` streaming is active.
  ///
  /// Pausing while the Browser tab is hidden keeps background CPU/GPU at 0%.
  void setViewportVisible(bool visible) {
    if (_viewportVisible == visible) return;
    _viewportVisible = visible;
    if (_pageWs == null) return;
    if (visible) {
      unawaited(_startScreencastInternal());
    } else {
      unawaited(_stopScreencastInternal());
    }
  }

  /// Updates the virtual CSS viewport size to match the side-panel container.
  void setViewportSize(int width, int height, {double deviceScaleFactor = 1.0}) {
    final clampedW = width.clamp(240, 2560);
    final clampedH = height.clamp(240, 1800);
    final clampedDpr = deviceScaleFactor.clamp(1.0, 2.5);
    if (clampedW == _viewportWidth &&
        clampedH == _viewportHeight &&
        (clampedDpr - _deviceScaleFactor).abs() < 0.05) {
      return;
    }
    _viewportWidth = clampedW;
    _viewportHeight = clampedH;
    _deviceScaleFactor = clampedDpr;

    if (_pageWs == null) return;
    _resizeDebounce?.cancel();
    _resizeDebounce = Timer(const Duration(milliseconds: 120), () {
      if (_disposed || _pageWs == null) return;
      unawaited(_applyViewportMetrics(restartScreencast: _viewportVisible));
    });
  }

  Future<void> _applyViewportMetrics({bool restartScreencast = false}) async {
    if (_pageWs == null || _attachedExternal) return;
    try {
      await _sendPageRpc('Emulation.setDeviceMetricsOverride', <String, Object?>{
        'width': _viewportWidth,
        'height': _viewportHeight,
        'deviceScaleFactor': _deviceScaleFactor,
        'mobile': false,
      });
      if (restartScreencast && _viewportVisible) {
        await _startScreencastInternal();
      }
    } catch (_) {}
  }

  Future<void> _startScreencastInternal() async {
    if (_pageWs == null || _disposed) return;
    _settleFrameTimer?.cancel();
    try {
      if (!_attachedExternal) {
        try {
          await _sendPageRpc('Page.bringToFront', const <String, Object?>{});
        } catch (_) {}
      }
      if (_screencastRunning) {
        try {
          await _sendPageRpc('Page.stopScreencast', const <String, Object?>{});
        } catch (_) {}
      }
      await _sendPageRpc(
        'Page.startScreencast',
        buildScreencastParams(
          viewportWidth: _viewportWidth,
          viewportHeight: _viewportHeight,
          deviceScaleFactor: _deviceScaleFactor,
        ),
      );
      _screencastRunning = true;
      // Pull one immediate snapshot frame so static pages render right away
      // when switching tabs without waiting for the next compositor repaint.
      unawaited(_captureInitialPreviewFrame());
    } catch (_) {
      _screencastRunning = false;
    }
  }

  void _scheduleCrispSettleFrame() {
    if (_disposed ||
        !_viewportVisible ||
        _pageWs == null ||
        settleFrameDelay <= Duration.zero) {
      return;
    }
    _settleFrameTimer?.cancel();
    _settleFrameTimer = Timer(settleFrameDelay, () {
      unawaited(_captureCrispSettleFrame());
    });
  }

  Future<void> _captureCrispSettleFrame() async {
    if (_disposed ||
        !_viewportVisible ||
        _pageWs == null ||
        _settleCaptureInFlight) {
      return;
    }
    final expectedRev = _frameRevision;
    final expectedTab = _activeTabId;
    final expectedInput = _inputEpoch;
    _settleCaptureInFlight = true;
    try {
      final res = await _sendPageRpc(
        'Page.captureScreenshot',
        const <String, Object?>{'format': 'png'},
        timeout: const Duration(seconds: 3),
      );
      if (_disposed ||
          !_viewportVisible ||
          _frameRevision != expectedRev ||
          _activeTabId != expectedTab ||
          _inputEpoch != expectedInput) {
        return;
      }
      final result = res['result'];
      final data = result is Map<String, Object?>
          ? result['data'] as String?
          : null;
      if (data != null && data.isNotEmpty) {
        final prevFrame = frameNotifier.value;
        _frameRevision += 1;
        frameNotifier.value = BrowserViewportFrame(
          bytes: base64Decode(data),
          deviceWidth: _attachedExternal && prevFrame != null
              ? prevFrame.deviceWidth
              : _viewportWidth.toDouble(),
          deviceHeight: _attachedExternal && prevFrame != null
              ? prevFrame.deviceHeight
              : _viewportHeight.toDouble(),
          revision: _frameRevision,
          isLossless: true,
        );
      }
    } catch (_) {
    } finally {
      _settleCaptureInFlight = false;
    }
  }

  Future<void> _captureInitialPreviewFrame() async {
    if (_pageWs == null || _disposed || !_viewportVisible) return;
    final expectedRev = _frameRevision;
    final expectedTab = _activeTabId;
    try {
      final res = await _sendPageRpc('Page.captureScreenshot', const {
        'format': 'jpeg',
        'quality': 90,
      });
      if (_disposed ||
          !_viewportVisible ||
          _frameRevision != expectedRev ||
          _activeTabId != expectedTab) {
        return;
      }
      final result = res['result'];
      final data = result is Map<String, Object?>
          ? result['data'] as String?
          : null;
      if (data != null && data.isNotEmpty) {
        final prevFrame = frameNotifier.value;
        _frameRevision += 1;
        frameNotifier.value = BrowserViewportFrame(
          bytes: base64Decode(data),
          deviceWidth: _attachedExternal && prevFrame != null
              ? prevFrame.deviceWidth
              : _viewportWidth.toDouble(),
          deviceHeight: _attachedExternal && prevFrame != null
              ? prevFrame.deviceHeight
              : _viewportHeight.toDouble(),
          revision: _frameRevision,
          isLossless: false,
        );
      }
    } catch (_) {}
  }

  Future<void> _stopScreencastInternal() async {
    _settleFrameTimer?.cancel();
    _settleFrameTimer = null;
    _screencastAckFallbackTimer?.cancel();
    _screencastAckFallbackTimer = null;
    _pendingScreencastAckSessionId = null;
    if (_pageWs == null || !_screencastRunning) {
      _screencastRunning = false;
      return;
    }
    _screencastRunning = false;
    _sendPageFireAndForget('Page.stopScreencast', const <String, Object?>{});
  }

  // --- Navigation, DOM, Screenshot & Cookies ---

  Future<bool> navigate(String url) async {
    if (!isRunning) {
      final started = await ensureRunning();
      if (started == null) return false;
    }
    if (_tabs.isEmpty) {
      await newTab(url: url);
      return true;
    }
    if (_pageWs == null && _activeTabId != null) {
      await _attachToPageTab(_activeTabId!);
    }
    if (_pageWs == null) return false;
    _updateActiveTabFields(url: url);
    _updateActiveTabLoading(true, progress: 0.15);
    try {
      if (!_attachedExternal) {
        _sendPageFireAndForget('Page.bringToFront', const <String, Object?>{});
      }
      await _sendPageRpc('Page.navigate', <String, Object?>{'url': url});
      return true;
    } catch (_) {
      _updateActiveTabLoading(false, progress: 0);
      return false;
    }
  }

  Future<void> goBack() async {
    if (_pageWs == null) return;
    try {
      final res = await _sendPageRpc(
        'Page.getNavigationHistory',
        const <String, Object?>{},
      );
      final result = res['result'];
      if (result is! Map<String, Object?>) return;
      final idx = (result['currentIndex'] as num?)?.toInt() ?? 0;
      final entries = result['entries'];
      if (idx > 0 && entries is List<Object?>) {
        final prev = entries[idx - 1];
        if (prev is Map<String, Object?> && prev['id'] is int) {
          await _sendPageRpc('Page.navigateToHistoryEntry', <String, Object?>{
            'entryId': prev['id'],
          });
        }
      }
    } catch (_) {}
  }

  Future<void> goForward() async {
    if (_pageWs == null) return;
    try {
      final res = await _sendPageRpc(
        'Page.getNavigationHistory',
        const <String, Object?>{},
      );
      final result = res['result'];
      if (result is! Map<String, Object?>) return;
      final idx = (result['currentIndex'] as num?)?.toInt() ?? 0;
      final entries = result['entries'];
      if (entries is List<Object?> && idx + 1 < entries.length) {
        final next = entries[idx + 1];
        if (next is Map<String, Object?> && next['id'] is int) {
          await _sendPageRpc('Page.navigateToHistoryEntry', <String, Object?>{
            'entryId': next['id'],
          });
        }
      }
    } catch (_) {}
  }

  Future<void> reload() async {
    if (_pageWs == null) return;
    try {
      if (!_attachedExternal) {
        _sendPageFireAndForget('Page.bringToFront', const <String, Object?>{});
      }
      await _sendPageRpc('Page.reload', const <String, Object?>{});
    } catch (_) {}
  }

  Future<void> stopLoading() async {
    if (_pageWs == null) return;
    try {
      await _sendPageRpc('Page.stopLoading', const <String, Object?>{});
      _updateActiveTabLoading(false, progress: 0);
    } catch (_) {}
  }

  Future<Object?> evaluateJavaScript(String script) async {
    if (_pageWs == null) return null;
    try {
      final res = await _sendPageRpc('Runtime.evaluate', <String, Object?>{
        'expression': script,
        'returnByValue': true,
        'awaitPromise': true,
      });
      final result = res['result'];
      if (result is Map<String, Object?>) {
        final inner = result['result'];
        if (inner is Map<String, Object?>) {
          return inner['value'];
        }
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  Future<Uint8List?> takeScreenshot() async {
    if (_pageWs == null) return null;
    try {
      final res = await _sendPageRpc('Page.captureScreenshot', const {
        'format': 'png',
      });
      final result = res['result'];
      final data = result is Map<String, Object?>
          ? result['data'] as String?
          : null;
      if (data == null || data.isEmpty) return null;
      return base64Decode(data);
    } catch (_) {
      return null;
    }
  }

  Future<List<BrowserSessionCookie>> getAllCookies() async {
    final ep = _endpointUrl;
    if (ep == null) return const [];
    final raw = await cdpBridge.fetchCookies(ep);
    return raw
        .map(
          (c) => BrowserSessionCookie(
            name: c.name,
            value: c.value,
            domain: c.domain,
            path: c.path,
            expires: c.expires,
            secure: c.secure,
            httpOnly: c.httpOnly,
            source: _attachedExternal ? 'cdp' : 'docked_browser',
          ),
        )
        .toList(growable: false);
  }

  Future<void> clearAllCookies() async {
    if (_browserWs == null) return;
    try {
      await _sendBrowserRpc('Storage.clearCookies', const <String, Object?>{});
    } catch (_) {}
  }

  // --- Interactive Input Forwarding ---

  Future<void> dispatchMouseEvent({
    required String type,
    required double x,
    required double y,
    String button = 'none',
    int buttons = 0,
    int clickCount = 0,
    double deltaX = 0,
    double deltaY = 0,
    int modifiers = 0,
    bool fireAndForget = false,
  }) async {
    if (_pageWs == null) return;
    _inputEpoch += 1;
    _settleFrameTimer?.cancel();
    final params = <String, Object?>{
      'type': type,
      'x': x,
      'y': y,
      'button': button,
      'buttons': buttons,
      if (clickCount > 0) 'clickCount': clickCount,
      if (type == 'mouseWheel') 'deltaX': deltaX,
      if (type == 'mouseWheel') 'deltaY': deltaY,
      if (modifiers != 0) 'modifiers': modifiers,
    };
    if (fireAndForget) {
      _sendPageFireAndForget('Input.dispatchMouseEvent', params);
      return;
    }
    try {
      await _sendPageRpc('Input.dispatchMouseEvent', params);
    } catch (_) {}
  }

  Future<void> dispatchKeyEvent({
    required String type,
    String? key,
    String? code,
    int? windowsVirtualKeyCode,
    String? text,
    int modifiers = 0,
    List<String>? commands,
    bool fireAndForget = false,
  }) async {
    if (_pageWs == null) return;
    _inputEpoch += 1;
    _settleFrameTimer?.cancel();
    final params = <String, Object?>{
      'type': type,
      'key': ?key,
      'code': ?code,
      'windowsVirtualKeyCode': ?windowsVirtualKeyCode,
      'nativeVirtualKeyCode': ?windowsVirtualKeyCode,
      'text': ?text,
      'unmodifiedText': ?text,
      if (modifiers != 0) 'modifiers': modifiers,
      if (commands != null && commands.isNotEmpty) 'commands': commands,
    };
    if (fireAndForget) {
      _sendPageFireAndForget('Input.dispatchKeyEvent', params);
      return;
    }
    try {
      await _sendPageRpc('Input.dispatchKeyEvent', params);
    } catch (_) {}
  }

  Future<void> insertText(String text, {bool fireAndForget = false}) async {
    if (_pageWs == null || text.isEmpty) return;
    _inputEpoch += 1;
    _settleFrameTimer?.cancel();
    final params = <String, Object?>{'text': text};
    if (fireAndForget) {
      _sendPageFireAndForget('Input.insertText', params);
      return;
    }
    try {
      await _sendPageRpc('Input.insertText', params);
    } catch (_) {}
  }

  // --- Low-level CDP JSON-RPC helpers ---

  Future<Map<String, Object?>> _sendBrowserRpc(
    String method,
    Map<String, Object?> params, {
    Duration timeout = const Duration(seconds: 4),
  }) async {
    final ws = _browserWs;
    if (ws == null) return const <String, Object?>{};
    final id = ++_browserRpcId;
    final completer = Completer<Map<String, Object?>>();
    _browserPending[id] = completer;
    ws.add(jsonEncode(<String, Object?>{'id': id, 'method': method, 'params': params}));
    try {
      return await completer.future.timeout(timeout);
    } finally {
      _browserPending.remove(id);
    }
  }

  void _sendPageFireAndForget(String method, Map<String, Object?> params) {
    final ws = _pageWs;
    if (ws == null) return;
    final id = ++_pageRpcId;
    try {
      ws.add(
        jsonEncode(<String, Object?>{
          'id': id,
          'method': method,
          'params': params,
        }),
      );
    } catch (_) {}
  }

  Future<Map<String, Object?>> _sendPageRpc(
    String method,
    Map<String, Object?> params, {
    Duration timeout = const Duration(seconds: 5),
  }) async {
    final ws = _pageWs;
    if (ws == null) return const <String, Object?>{};
    final id = ++_pageRpcId;
    final completer = Completer<Map<String, Object?>>();
    _pagePending[id] = completer;
    ws.add(jsonEncode(<String, Object?>{'id': id, 'method': method, 'params': params}));
    try {
      return await completer.future.timeout(timeout);
    } finally {
      _pagePending.remove(id);
    }
  }

  Future<void> _detachPageSocket() async {
    _settleFrameTimer?.cancel();
    _settleFrameTimer = null;
    _settleCaptureInFlight = false;
    _screencastAckFallbackTimer?.cancel();
    _screencastAckFallbackTimer = null;
    _pendingScreencastAckSessionId = null;
    _screencastRunning = false;
    _attachedPageTabId = null;
    for (final c in _pagePending.values) {
      if (!c.isCompleted) c.complete(const <String, Object?>{});
    }
    _pagePending.clear();
    try {
      await _pageWsSub?.cancel();
    } catch (_) {}
    _pageWsSub = null;
    try {
      await _pageWs?.close();
    } catch (_) {}
    _pageWs = null;
  }

  Future<void> _disconnectSocketsOnly({bool clearEndpoint = true}) async {
    await _detachPageSocket();
    for (final c in _browserPending.values) {
      if (!c.isCompleted) c.complete(const <String, Object?>{});
    }
    _browserPending.clear();
    try {
      await _browserWsSub?.cancel();
    } catch (_) {}
    _browserWsSub = null;
    try {
      await _browserWs?.close();
    } catch (_) {}
    _browserWs = null;
    if (clearEndpoint) {
      _endpointUrl = null;
      _cdpPort = null;
      _browserVersion = null;
      _attachedExternal = false;
      _tabs.clear();
      _activeTabId = null;
      _lastSeenHttpUrlByTab.clear();
      _reclaimedIgnoredTargetIds.clear();
      _canGoBack = false;
      _canGoForward = false;
      if (!_disposed) {
        frameNotifier.value = null;
      }
      _safeNotify();
    }
  }

  /// Stops sockets and terminates the managed headless Chromium process (never
  /// kills an externally attached user browser).
  Future<void> stop() async {
    _resizeDebounce?.cancel();
    _resizeDebounce = null;
    _settleFrameTimer?.cancel();
    _settleFrameTimer = null;
    _settleCaptureInFlight = false;
    _screencastAckFallbackTimer?.cancel();
    _screencastAckFallbackTimer = null;
    _pendingScreencastAckSessionId = null;
    final ws = _browserWs;
    if (!_attachedExternal && ws != null) {
      try {
        ws.add(
          jsonEncode(<String, Object?>{
            'id': ++_browserRpcId,
            'method': 'Browser.close',
            'params': const <String, Object?>{},
          }),
        );
      } catch (_) {}
    }
    await _disconnectSocketsOnly();
    final proc = _managedProcess;
    _managedProcess = null;
    if (proc != null) {
      try {
        proc.kill();
      } catch (_) {}
    }
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(stop());
    frameNotifier.dispose();
    super.dispose();
  }

  void _safeNotify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  static Future<int?> _pickFreeLoopbackPort(int preferred) async {
    if (preferred >= 1024 && preferred <= 65535) {
      try {
        final s = await ServerSocket.bind(
          InternetAddress.loopbackIPv4,
          preferred,
        );
        final port = s.port;
        await s.close();
        return port;
      } catch (_) {}
    }
    try {
      final s = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final port = s.port;
      await s.close();
      return port;
    } catch (_) {
      return null;
    }
  }

  static bool _isHttpUrl(String url) =>
      url.startsWith('http://') || url.startsWith('https://');

  static bool _isErrorPageUrl(String url) =>
      url.startsWith('chrome-error://') || url.startsWith('edge-error://');

  static bool _isIgnoredUrl(String url) =>
      url.startsWith('devtools://') ||
      url.startsWith('chrome-extension://') ||
      url.startsWith('edge://') ||
      url.startsWith('chrome://') ||
      url.startsWith('chrome-untrusted://');

  static bool _isManagedAutoCloseInternalUrl(String url) =>
      url.startsWith('chrome://') ||
      url.startsWith('edge://') ||
      url.startsWith('chrome-untrusted://');

  static String _fallbackTitle(String url) {
    if (url.isEmpty || url == 'about:blank') return 'New Tab';
    final uri = Uri.tryParse(url);
    if (uri != null && uri.host.isNotEmpty) return uri.host;
    return url;
  }
}
