import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:webview_cef/webview_cef.dart';

import 'cdp_browser_bridge.dart';
import 'managed_cdp_browser.dart';

/// Callbacks surfaced by a single [CefTabHandle].
final class CefTabCallbacks {
  const CefTabCallbacks({
    this.onTitleChanged,
    this.onUrlChanged,
    this.onLoadStart,
    this.onLoadEnd,
    this.onPopupRequested,
  });

  final void Function(String title)? onTitleChanged;
  final void Function(String url)? onUrlChanged;
  final void Function(String url)? onLoadStart;
  final void Function(String url)? onLoadEnd;
  final void Function(String url)? onPopupRequested;
}

/// Abstract handle for a single embedded CEF browser tab (unit-testable).
abstract interface class CefTabHandle {
  int? get nativeBrowserId;
  ValueListenable<bool> get readyListenable;
  Widget buildWidget();
  void setCallbacks(CefTabCallbacks callbacks);
  Future<void> initialize(String url);
  Future<void> loadUrl(String url);
  Future<void> goBack();
  Future<void> goForward();
  Future<void> reload();
  Future<void> setClientFocus(bool focused);
  Future<Object?> evaluateJavascript(String script);
  Future<void> dispose();
}

/// Abstract CEF process runtime adapter so [CefBrowserEngine] can be unit
/// tested cleanly without native desktop binaries.
abstract interface class CefRuntimeAdapter {
  Future<void> initialize({
    String? userAgent,
    String? rootCachePath,
    int? remoteDebuggingPort,
    String? proxyServer,
    String? proxyBypassList,
    bool noProxyServer = false,
    bool allowRemoteOrigins = true,
  });

  void setPopupLifecycleHandlers({
    void Function(CefTabHandle tab, String initialUrl)? onPopupTabCreated,
    void Function(int nativeBrowserId)? onBrowserClosed,
  });

  /// Whether this runtime hosts CEF out-of-process and supports repeatable
  /// `quit()` -> `initialize()` cycles (`ADR 0017`).
  ///
  /// Phase 1 implements the out-of-process host on Windows only; macOS remains
  /// in-process until Phase 2, so idle auto-shutdown MUST be gated on this flag.
  bool get supportsIdleShutdown;

  /// Notifies the CEF host whether any browser surface is currently visible so
  /// it can pause VSync ticks and call `WasHidden(true)` while hidden (`ADR 0017`).
  Future<void> setVisible(bool visible);

  /// Registers host process lifecycle callbacks (`ADR 0017` crash recovery).
  void setHostLifecycleHandlers({
    void Function(int exitCode)? onHostExited,
  });

  CefTabHandle createTab();
  Future<void> quit();
}

final class _DefaultCefTabHandle implements CefTabHandle {
  _DefaultCefTabHandle(this._controller);

  final WebViewController _controller;

  @override
  int? get nativeBrowserId => _controller.browserId;

  @override
  ValueListenable<bool> get readyListenable => _controller;

  @override
  Widget buildWidget() => ValueListenableBuilder<bool>(
    valueListenable: _controller,
    builder: (_, ready, _) =>
        ready ? _controller.webviewWidget : _controller.loadingWidget,
  );

  @override
  void setCallbacks(CefTabCallbacks callbacks) {
    _controller.setWebviewListener(
      WebviewEventsListener(
        onTitleChanged: callbacks.onTitleChanged,
        onUrlChanged: callbacks.onUrlChanged,
        onLoadStart: (_, url) => callbacks.onLoadStart?.call(url),
        onLoadEnd: (_, url) => callbacks.onLoadEnd?.call(url),
        onPopupRequested: callbacks.onPopupRequested,
      ),
    );
  }

  @override
  Future<void> initialize(String url) => _controller.initialize(url);

  @override
  Future<void> loadUrl(String url) => _controller.loadUrl(url);

  @override
  Future<void> goBack() => _controller.goBack();

  @override
  Future<void> goForward() => _controller.goForward();

  @override
  Future<void> reload() => _controller.reload();

  @override
  Future<void> setClientFocus(bool focused) async {
    if (!_controller.value) return;
    await _controller.setClientFocus(focused);
  }

  @override
  Future<Object?> evaluateJavascript(String script) =>
      _controller.evaluateJavascript(script);

  @override
  Future<void> dispose() => _controller.dispose();
}

/// Production [CefRuntimeAdapter] backed by `polyglot-acp/polyglot-webview-cef`
/// (out-of-process CEF 149 host on Windows with cross-process DXGI GPU texture
/// ring + IOSurface zero-copy on macOS + native CDP).
final class DefaultCefRuntimeAdapter implements CefRuntimeAdapter {
  const DefaultCefRuntimeAdapter();

  @override
  Future<void> initialize({
    String? userAgent,
    String? rootCachePath,
    int? remoteDebuggingPort,
    String? proxyServer,
    String? proxyBypassList,
    bool noProxyServer = false,
    bool allowRemoteOrigins = true,
  }) => WebviewManager().initialize(
    userAgent: userAgent,
    rootCachePath: rootCachePath,
    remoteDebuggingPort: remoteDebuggingPort,
    proxyServer: proxyServer,
    proxyBypassList: proxyBypassList,
    noProxyServer: noProxyServer,
    allowRemoteOrigins: allowRemoteOrigins,
  );

  @override
  void setPopupLifecycleHandlers({
    void Function(CefTabHandle tab, String initialUrl)? onPopupTabCreated,
    void Function(int nativeBrowserId)? onBrowserClosed,
  }) {
    WebviewManager().onPopupBrowserCreated = onPopupTabCreated == null
        ? null
        : (controller, url) =>
              onPopupTabCreated(_DefaultCefTabHandle(controller), url);
    WebviewManager().onBrowserClosed = onBrowserClosed;
  }

  @override
  bool get supportsIdleShutdown => Platform.isWindows;

  @override
  Future<void> setVisible(bool visible) => WebviewManager().setVisible(visible);

  @override
  void setHostLifecycleHandlers({
    void Function(int exitCode)? onHostExited,
  }) {
    WebviewManager().onHostExited = onHostExited;
  }

  @override
  CefTabHandle createTab() => _DefaultCefTabHandle(
    WebviewManager().createWebView(
      loading: const Center(child: CircularProgressIndicator(strokeWidth: 2)),
    ),
  );

  @override
  Future<void> quit() => WebviewManager().quit();
}

final class _CefTabEntry {
  _CefTabEntry({
    required this.id,
    required this.handle,
    required this.info,
  });

  final String id;
  final CefTabHandle handle;
  BrowserTabInfo info;
  final List<String> history = <String>[];
  int historyIndex = -1;
}

/// Unified embedded Chromium (CEF 149) browser engine powering Polyglot's
/// 120Hz GPU zero-copy side-panel browser on macOS & Windows while exposing a
/// standard localhost CDP endpoint (`http://127.0.0.1:<port>`) for
/// `@playwright/mcp`, `chrome-devtools-mcp`, and cookie sync.
///
/// Falls back cleanly to [ManagedCdpBrowserEngine] if native CEF is unavailable
/// (e.g. Linux, unit tests without native MethodChannel, or external Chrome CDP
/// attach mode).
final class CefBrowserEngine extends ChangeNotifier {
  /// Default hidden idle window before terminating the out-of-process CEF host
  /// to reclaim 100% of Chromium RAM (`ADR 0017`). Pass [Duration.zero] to disable.
  static const Duration defaultIdleShutdownTimeout = Duration(minutes: 10);

  CefBrowserEngine({
    required this.userDataDir,
    this.preferredPort = 9223,
    this.cdpBridge = const CdpBrowserBridge(),
    this.proxyConfigProvider,
    this.onLiveNavigation,
    this.onPageFinished,
    CefRuntimeAdapter? runtimeAdapter,
    this.supportedOverride,
    this.processAliveChecker,
    this.localHostnameOverride,
    this.idleShutdownTimeout = defaultIdleShutdownTimeout,
    DateTime Function()? clock,
    this.portPicker,
  }) : _runtime = runtimeAdapter ?? const DefaultCefRuntimeAdapter(),
       _clock = clock ?? DateTime.now {
    _lastActivityAt = _clock();
  }

  final String userDataDir;
  final int preferredPort;
  final CdpBrowserBridge cdpBridge;
  final BrowserProxyConfig Function()? proxyConfigProvider;
  final void Function(String url)? onLiveNavigation;
  final VoidCallback? onPageFinished;
  final CefRuntimeAdapter _runtime;
  final bool? supportedOverride;
  final Future<bool> Function(int pid)? processAliveChecker;
  final String? localHostnameOverride;
  final Duration idleShutdownTimeout;
  final DateTime Function() _clock;
  final Future<int?> Function(int preferred)? portPicker;

  final List<_CefTabEntry> _entries = <_CefTabEntry>[];
  final Map<String, String> _lastSeenHttpUrlByTab = <String, String>{};
  String? _activeTabId;
  int _nextTabSeq = 0;

  bool _initialized = false;
  bool _unavailable = false;
  bool _disposed = false;
  bool _isVisible = false;
  bool _usingIsolatedProfile = false;
  String? _activeProfileDir;
  String? _endpointUrl;
  int? _cdpPort;
  String? _lastError;
  double _loadProgress = 0;
  Future<String?>? _startingFuture;
  Future<void>? _shuttingDownFuture;

  List<String> _suspendedTabUrls = <String>[];
  int _suspendedActiveIndex = 0;
  int _idleShutdownCount = 0;
  int _crashRestartCount = 0;
  int _activeMcpOperations = 0;
  late DateTime _lastActivityAt;
  Timer? _idleShutdownTimer;

  bool get isSupported =>
      supportedOverride ?? (Platform.isMacOS || Platform.isWindows);
  bool get isUnavailable => _unavailable;
  bool get isRunning => _initialized && !_unavailable && _endpointUrl != null;
  bool get isVisible => _isVisible;
  List<String> get suspendedTabUrls =>
      List<String>.unmodifiable(_suspendedTabUrls);
  bool get hasSuspendedTabs => _suspendedTabUrls.isNotEmpty;
  String? get suspendedActiveUrl {
    if (_suspendedTabUrls.isEmpty) return null;
    final idx = _suspendedActiveIndex.clamp(0, _suspendedTabUrls.length - 1);
    return _suspendedTabUrls[idx];
  }
  int get idleShutdownCount => _idleShutdownCount;
  int get crashRestartCount => _crashRestartCount;
  bool get isUsingIsolatedProfile => _usingIsolatedProfile;
  String get activeProfileDir => _activeProfileDir ?? userDataDir;
  String? get endpointUrl => _endpointUrl;
  int? get cdpPort => _cdpPort;
  String? get lastError => _lastError;
  double get loadProgress => _loadProgress;

  List<BrowserTabInfo> get tabs =>
      List<BrowserTabInfo>.unmodifiable(_entries.map((e) => e.info));

  String? get activeTabId => _activeTabId;

  _CefTabEntry? get _activeEntry {
    final id = _activeTabId;
    if (id != null) {
      for (final e in _entries) {
        if (e.id == id) return e;
      }
    }
    return _entries.isNotEmpty ? _entries.first : null;
  }

  BrowserTabInfo? get activeTab => _activeEntry?.info;
  String? get currentUrl => activeTab?.url;
  String? get currentTitle => activeTab?.title;
  bool get isLoading => activeTab?.isLoading ?? false;
  bool get canGoBack {
    final entry = _activeEntry;
    return entry != null && entry.historyIndex > 0;
  }

  bool get canGoForward {
    final entry = _activeEntry;
    return entry != null &&
        entry.historyIndex >= 0 &&
        entry.historyIndex < entry.history.length - 1;
  }

  /// Resolves CEF proxy launch settings matching [ManagedCdpBrowserEngine]'s
  /// proxy & bypass-allowlist semantics.
  static ({String? proxyServer, String? proxyBypassList, bool noProxyServer})
  resolveProxyParams(BrowserProxyConfig config) {
    if (config.forceDirect) {
      return (proxyServer: null, proxyBypassList: null, noProxyServer: true);
    }
    final rawUrl = config.proxyUrl.trim();
    if (!config.enabled || rawUrl.isEmpty) {
      return (proxyServer: null, proxyBypassList: null, noProxyServer: false);
    }
    if (!config.applyToBuiltInBrowser) {
      return (proxyServer: null, proxyBypassList: null, noProxyServer: true);
    }
    final normalized = ManagedCdpBrowserEngine.normalizeChromiumProxyServer(
      rawUrl,
    );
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
    return (
      proxyServer: normalized,
      proxyBypassList: bypassEntries.join(';'),
      noProxyServer: false,
    );
  }

  /// Refreshes the last-activity timestamp and reschedules the one-shot hidden
  /// idle shutdown timer when CEF is running in the background (`ADR 0017`).
  void touchActivity() {
    if (_disposed) return;
    _lastActivityAt = _clock();
    if (!_isVisible && isRunning && _activeMcpOperations == 0) {
      _rescheduleIdleShutdownTimer();
    }
  }

  /// Guards an asynchronous Browser MCP operation so idle auto-shutdown never
  /// reaps the CEF host while an MCP request is in flight (`ADR 0017`).
  Future<T> runWithMcpActivity<T>(Future<T> Function() action) async {
    _activeMcpOperations += 1;
    touchActivity();
    _cancelIdleShutdownTimer();
    try {
      return await action();
    } finally {
      _activeMcpOperations -= 1;
      touchActivity();
    }
  }

  /// Updates docked browser panel visibility (`ADR 0017`).
  ///
  /// When hidden, pauses host VSync/rendering via [CefRuntimeAdapter.setVisible]
  /// and arms a one-shot idle shutdown timer when supported by the runtime.
  void setVisible(bool visible) {
    if (_disposed || _isVisible == visible) return;
    _isVisible = visible;
    if (isRunning) {
      unawaited(_runtime.setVisible(visible));
    }
    if (visible) {
      _cancelIdleShutdownTimer();
      touchActivity();
    } else if (isRunning) {
      _rescheduleIdleShutdownTimer();
    }
  }

  List<_CefTabEntry> _resetRuntimeState({required bool snapshotTabs}) {
    _cancelIdleShutdownTimer();
    if (snapshotTabs) {
      _snapshotTabsForRestore();
    } else {
      _suspendedTabUrls = <String>[];
      _suspendedActiveIndex = 0;
    }
    final previousEntries = List<_CefTabEntry>.of(_entries);
    _entries.clear();
    _lastSeenHttpUrlByTab.clear();
    _activeTabId = null;
    _initialized = false;
    _endpointUrl = null;
    _cdpPort = null;
    _loadProgress = 0;
    return previousEntries;
  }

  /// Terminates the idle out-of-process CEF host to reclaim 100% of Chromium
  /// memory while snapshotting open HTTP(S) tab URLs for transparent restore
  /// on the next [ensureRunning] (`ADR 0017`).
  Future<bool> _shutdownForIdle() async {
    if (_disposed ||
        !_runtime.supportsIdleShutdown ||
        !isRunning ||
        _startingFuture != null ||
        _shuttingDownFuture != null ||
        _activeMcpOperations > 0 ||
        _isVisible ||
        idleShutdownTimeout <= Duration.zero ||
        _clock().difference(_lastActivityAt) < idleShutdownTimeout) {
      return false;
    }

    final completer = Completer<void>();
    _shuttingDownFuture = completer.future;
    try {
      final toDispose = _resetRuntimeState(snapshotTabs: true);
      for (final entry in toDispose) {
        try {
          await entry.handle.dispose();
        } catch (_) {}
      }
      try {
        await _runtime.quit();
      } catch (_) {}

      _idleShutdownCount += 1;
      _safeNotify();
      return true;
    } finally {
      if (identical(_shuttingDownFuture, completer.future)) {
        _shuttingDownFuture = null;
      }
      completer.complete();
    }
  }

  /// Handles unexpected termination of the out-of-process CEF host helper
  /// (`ADR 0017`).
  ///
  /// Clears dead tab handles and snapshots their last HTTP(S) URLs without
  /// permanently setting [isUnavailable], allowing automatic clean relaunch.
  void _handleHostExited(int exitCode) {
    if (_disposed || !_initialized) return;
    _resetRuntimeState(snapshotTabs: true);
    _crashRestartCount += 1;
    _lastError =
        'Embedded CEF browser host exited unexpectedly (code $exitCode). '
        'Relaunching will restore open tabs.';
    _safeNotify();
  }

  void _cancelIdleShutdownTimer() {
    _idleShutdownTimer?.cancel();
    _idleShutdownTimer = null;
  }

  void _rescheduleIdleShutdownTimer() {
    _cancelIdleShutdownTimer();
    if (_disposed ||
        !_runtime.supportsIdleShutdown ||
        _isVisible ||
        !isRunning ||
        _activeMcpOperations > 0 ||
        idleShutdownTimeout <= Duration.zero) {
      return;
    }
    final elapsed = _clock().difference(_lastActivityAt);
    final remaining = idleShutdownTimeout - elapsed;
    final delay = remaining > Duration.zero ? remaining : Duration.zero;
    _idleShutdownTimer = Timer(delay, () {
      _idleShutdownTimer = null;
      unawaited(_shutdownForIdle());
    });
  }

  void _snapshotTabsForRestore() {
    final existingSuspended = List<String>.of(_suspendedTabUrls);
    final hadPendingSuspended = existingSuspended.isNotEmpty;
    final urls = <String>[];
    final seen = <String>{};
    var activeIdx = 0;
    for (final entry in _entries) {
      final candidate = _isHttpUrl(entry.info.url)
          ? entry.info.url
          : _lastSeenHttpUrlByTab[entry.id];
      if (candidate == null || !_isHttpUrl(candidate)) continue;
      if (entry.id == _activeTabId) {
        activeIdx = urls.length;
      }
      urls.add(candidate);
      seen.add(candidate);
    }
    for (final url in existingSuspended) {
      if (_isHttpUrl(url) && seen.add(url)) {
        urls.add(url);
      }
    }
    _suspendedTabUrls = urls;
    final resolvedActive = hadPendingSuspended
        ? _suspendedActiveIndex
        : activeIdx;
    _suspendedActiveIndex = urls.isEmpty
        ? 0
        : resolvedActive.clamp(0, urls.length - 1);
  }

  /// Lazily initializes the embedded CEF 149 runtime with persistent profile
  /// storage and a localhost CDP endpoint (`http://127.0.0.1:<port>`).
  ///
  /// Returns `null` if embedded CEF is unsupported or unavailable on this host
  /// so callers can transparently fall back to [ManagedCdpBrowserEngine].
  Future<String?> ensureRunning({
    Duration timeout = const Duration(seconds: 10),
  }) async {
    if (_disposed || !isSupported || _unavailable) return null;
    final shuttingDown = _shuttingDownFuture;
    if (shuttingDown != null) {
      await shuttingDown;
      if (_disposed || !isSupported || _unavailable) return null;
    }
    touchActivity();
    final inflight = _startingFuture;
    if (inflight != null) return inflight;
    if (isRunning) return _endpointUrl;

    final future = _startInternal(timeout: timeout);
    _startingFuture = future;
    try {
      return await future;
    } finally {
      if (identical(_startingFuture, future)) {
        _startingFuture = null;
      }
    }
  }

  Future<String?> _startInternal({required Duration timeout}) async {
    _lastError = null;
    try {
      final resolvedProfileDir = await _prepareProfileDir();
      final port = await (portPicker ?? _pickFreeLoopbackPort)(preferredPort);
      if (port == null) {
        _lastError = 'Could not reserve a local CDP port for embedded CEF.';
        _safeNotify();
        return null;
      }

      final proxyConfig =
          proxyConfigProvider?.call() ?? const BrowserProxyConfig();
      final proxy = resolveProxyParams(proxyConfig);

      _runtime.setPopupLifecycleHandlers(
        onPopupTabCreated: _attachPopupTab,
        onBrowserClosed: _onNativeBrowserClosed,
      );
      _runtime.setHostLifecycleHandlers(onHostExited: _handleHostExited);

      await _runtime
          .initialize(
            rootCachePath: resolvedProfileDir,
            remoteDebuggingPort: port,
            proxyServer: proxy.proxyServer,
            proxyBypassList: proxy.proxyBypassList,
            noProxyServer: proxy.noProxyServer,
            allowRemoteOrigins: true,
          )
          .timeout(timeout);

      if (_disposed) return null;
      _initialized = true;
      _cdpPort = port;
      _endpointUrl = 'http://127.0.0.1:$port';
      _lastActivityAt = _clock();
      unawaited(_runtime.setVisible(_isVisible));

      // Restore tabs snapshotted before idle shutdown or host crash, or create
      // an initial `about:blank` target so `/json/list` is immediately
      // discoverable by `@playwright/mcp` / `chrome-devtools-mcp`.
      if (_suspendedTabUrls.isNotEmpty) {
        final targetActiveIndex = _suspendedActiveIndex;
        final urlsToRestore = List<String>.of(_suspendedTabUrls);
        final restoredIds = <String>[];
        var aborted = false;
        for (final url in urlsToRestore) {
          if (_disposed || !isRunning) {
            aborted = true;
            break;
          }
          final created = await _createTabInternal(url: url, activate: false);
          if (_disposed || !isRunning) {
            aborted = true;
            break;
          }
          if (created != null) {
            restoredIds.add(created.id);
          }
          if (_suspendedTabUrls.isNotEmpty && _suspendedTabUrls.first == url) {
            _suspendedTabUrls.removeAt(0);
          }
        }
        if (!aborted && !_disposed && isRunning) {
          _suspendedActiveIndex = 0;
          if (restoredIds.isNotEmpty) {
            final clampedIdx = targetActiveIndex.clamp(
              0,
              restoredIds.length - 1,
            );
            await selectTab(restoredIds[clampedIdx]);
          }
        }
      }
      if (!_disposed && isRunning && _entries.isEmpty) {
        await _createTabInternal(url: 'about:blank');
      }
      if (!_isVisible && isRunning) {
        _rescheduleIdleShutdownTimer();
      }
      _safeNotify();
      return _endpointUrl;
    } on MissingPluginException catch (e) {
      _unavailable = true;
      _lastError = 'Embedded CEF plugin not registered: ${e.message}';
      _safeNotify();
      return null;
    } on UnsupportedError catch (e) {
      _unavailable = true;
      _lastError = 'Embedded CEF is not supported on this platform: $e';
      _safeNotify();
      return null;
    } catch (error) {
      // Transient launch/timeout errors leave `_unavailable` false so a later
      // interaction or crash recovery attempt can retry cleanly.
      _lastError = 'Embedded CEF failed to initialize: $error';
      _safeNotify();
      return null;
    }
  }

  /// Creates a new embedded CEF tab, activates it, and returns its metadata.
  Future<BrowserTabInfo?> newTab({String url = 'about:blank'}) async {
    if (!isRunning) {
      final started = await ensureRunning();
      if (started == null) return null;
    }
    if (_disposed || !isRunning) return null;
    return _createTabInternal(url: url);
  }

  /// Creates a tab assuming the CEF runtime is already initialized (used both
  /// by [newTab] and by [_startInternal] during suspended-tab restoration so
  /// restoration never re-enters [ensureRunning]).
  Future<BrowserTabInfo?> _createTabInternal({
    required String url,
    bool activate = true,
  }) async {
    if (_disposed || !isRunning) return null;
    touchActivity();

    final id = 'cef-tab-${++_nextTabSeq}';
    final shouldActivate = activate || _activeTabId == null;
    final handle = _runtime.createTab();
    final entry = _CefTabEntry(
      id: id,
      handle: handle,
      info: BrowserTabInfo(
        id: id,
        title: _fallbackTitle(url),
        url: url,
        isActive: shouldActivate,
        isLoading: _isHttpUrl(url),
      ),
    );
    if (_isHttpUrl(url)) {
      entry.history.add(url);
      entry.historyIndex = 0;
      _lastSeenHttpUrlByTab[id] = url;
    }

    handle.setCallbacks(
      CefTabCallbacks(
        onTitleChanged: (title) => _onTabTitleChanged(id, title),
        onUrlChanged: (nextUrl) => _onTabUrlChanged(id, nextUrl),
        onLoadStart: (startUrl) => _onTabLoadStart(id, startUrl),
        onLoadEnd: (endUrl) => _onTabLoadEnd(id, endUrl),
        onPopupRequested: (popupUrl) {
          if (_disposed || popupUrl.trim().isEmpty) return;
          unawaited(newTab(url: popupUrl.trim()));
        },
      ),
    );

    if (shouldActivate) {
      unawaited(blurAllTabs());
      _activeTabId = id;
    }
    _entries.add(entry);
    _markActiveFlags();
    _safeNotify();

    try {
      await handle.initialize(url);
    } catch (error) {
      _lastError = 'Could not create CEF tab: $error';
      _entries.removeWhere((e) => e.id == id);
      _lastSeenHttpUrlByTab.remove(id);
      if (_activeTabId == id) {
        _activeTabId = _entries.isNotEmpty ? _entries.last.id : null;
        _markActiveFlags();
      }
      _safeNotify();
      return null;
    }

    if (_disposed || !isRunning) {
      _entries.removeWhere((e) => e.id == id);
      _lastSeenHttpUrlByTab.remove(id);
      return null;
    }

    if (_isHttpUrl(url)) {
      onLiveNavigation?.call(url);
    }
    _safeNotify();
    return entry.info;
  }

  /// Attaches a live OSR popup browser created natively by CEF (`window.open`
  /// or `target="_blank"`) as a real tab, preserving its `WindowProxy`,
  /// synchronous `popup.location` redirects, SAML POST payloads, and
  /// `window.opener` relationship.
  void _attachPopupTab(CefTabHandle handle, String initialUrl) {
    if (_disposed) {
      unawaited(handle.dispose());
      return;
    }
    touchActivity();
    final url = initialUrl.trim().isEmpty ? 'about:blank' : initialUrl.trim();
    final id = 'cef-tab-${++_nextTabSeq}';
    final entry = _CefTabEntry(
      id: id,
      handle: handle,
      info: BrowserTabInfo(
        id: id,
        title: _fallbackTitle(url),
        url: url,
        isActive: true,
        isLoading: _isHttpUrl(url),
      ),
    );
    if (_isHttpUrl(url)) {
      entry.history.add(url);
      entry.historyIndex = 0;
      _lastSeenHttpUrlByTab[id] = url;
    }

    handle.setCallbacks(
      CefTabCallbacks(
        onTitleChanged: (title) => _onTabTitleChanged(id, title),
        onUrlChanged: (nextUrl) => _onTabUrlChanged(id, nextUrl),
        onLoadStart: (startUrl) => _onTabLoadStart(id, startUrl),
        onLoadEnd: (endUrl) => _onTabLoadEnd(id, endUrl),
        onPopupRequested: (popupUrl) {
          if (_disposed || popupUrl.trim().isEmpty) return;
          unawaited(newTab(url: popupUrl.trim()));
        },
      ),
    );

    unawaited(blurAllTabs());
    _entries.add(entry);
    _activeTabId = id;
    _markActiveFlags();
    if (_isHttpUrl(url)) {
      onLiveNavigation?.call(url);
    }
    _safeNotify();
  }

  void _onNativeBrowserClosed(int nativeBrowserId) {
    if (_disposed) return;
    final idx = _entries.indexWhere(
      (e) => e.handle.nativeBrowserId == nativeBrowserId,
    );
    if (idx < 0) return;
    final removed = _entries.removeAt(idx);
    _lastSeenHttpUrlByTab.remove(removed.id);
    if (_activeTabId == removed.id) {
      if (_entries.isNotEmpty) {
        final nextIdx = idx < _entries.length ? idx : _entries.length - 1;
        _activeTabId = _entries[nextIdx].id;
      } else {
        _activeTabId = null;
      }
      _markActiveFlags();
    }
    _safeNotify();
  }

  /// Releases native CEF keyboard/IME focus on every open tab so keystrokes
  /// typed into Flutter inputs (composer, URL bar, dialogs) can never leak
  /// into an embedded browser page.
  Future<void> blurAllTabs({String? exceptTabId}) async {
    if (_disposed) return;
    for (final entry in List<_CefTabEntry>.of(_entries)) {
      if (exceptTabId != null && entry.id == exceptTabId) continue;
      if (!entry.handle.readyListenable.value) continue;
      try {
        await entry.handle.setClientFocus(false);
      } catch (_) {
        // Ignore if native browser is already closing.
      }
    }
  }

  /// Selects an existing CEF tab by [tabId].
  Future<bool> selectTab(String tabId) async {
    if (!_entries.any((e) => e.id == tabId)) return false;
    touchActivity();
    final previousId = _activeTabId;
    _activeTabId = tabId;
    _markActiveFlags();
    if (previousId != null && previousId != tabId) {
      unawaited(blurAllTabs(exceptTabId: tabId));
    }
    _safeNotify();
    return true;
  }

  /// Closes [tabId] and disposes its CEF controller & GPU texture.
  Future<bool> closeTab(String tabId) async {
    final idx = _entries.indexWhere((e) => e.id == tabId);
    if (idx < 0) return false;
    touchActivity();
    final removed = _entries.removeAt(idx);
    _lastSeenHttpUrlByTab.remove(tabId);
    if (_activeTabId == tabId) {
      if (_entries.isNotEmpty) {
        final nextIdx = idx < _entries.length ? idx : _entries.length - 1;
        _activeTabId = _entries[nextIdx].id;
      } else {
        _activeTabId = null;
      }
      _markActiveFlags();
    }
    _safeNotify();
    try {
      await removed.handle.dispose();
    } catch (_) {}
    return true;
  }

  /// Navigates the active tab (creating one if needed) to [url].
  Future<bool> navigate(String url) async {
    if (!isRunning) {
      final started = await ensureRunning();
      if (started == null) return false;
    }
    if (_entries.isEmpty) {
      final created = await newTab(url: url);
      return created != null;
    }
    final entry = _activeEntry;
    if (entry == null) return false;
    touchActivity();

    _recordHistory(entry, url);
    entry.info = entry.info.copyWith(
      url: url,
      title: _fallbackTitle(url),
      isLoading: _isHttpUrl(url),
    );
    _loadProgress = _isHttpUrl(url) ? 0.2 : 0;
    if (_isHttpUrl(url)) {
      _lastSeenHttpUrlByTab[entry.id] = url;
    }
    _safeNotify();

    try {
      await entry.handle.loadUrl(url);
      if (_isHttpUrl(url)) {
        onLiveNavigation?.call(url);
      }
      return true;
    } catch (error) {
      entry.info = entry.info.copyWith(isLoading: false);
      _loadProgress = 0;
      _lastError = 'Could not navigate CEF tab: $error';
      _safeNotify();
      return false;
    }
  }

  Future<void> goBack() async {
    final entry = _activeEntry;
    if (entry == null) return;
    touchActivity();
    if (entry.historyIndex > 0) {
      entry.historyIndex -= 1;
    }
    try {
      await entry.handle.goBack();
    } catch (_) {}
    _safeNotify();
  }

  Future<void> goForward() async {
    final entry = _activeEntry;
    if (entry == null) return;
    touchActivity();
    if (entry.historyIndex >= 0 &&
        entry.historyIndex < entry.history.length - 1) {
      entry.historyIndex += 1;
    }
    try {
      await entry.handle.goForward();
    } catch (_) {}
    _safeNotify();
  }

  Future<void> reload() async {
    final entry = _activeEntry;
    if (entry == null) return;
    touchActivity();
    entry.info = entry.info.copyWith(isLoading: true);
    _loadProgress = 0.25;
    _safeNotify();
    try {
      await entry.handle.reload();
    } catch (_) {}
  }

  Future<void> stopLoading() async {
    final entry = _activeEntry;
    if (entry == null) return;
    touchActivity();
    try {
      await entry.handle.evaluateJavascript('window.stop()');
    } catch (_) {}
    entry.info = entry.info.copyWith(isLoading: false);
    _loadProgress = 0;
    _safeNotify();
  }

  Future<Object?> evaluateJavaScript(String script) async {
    final entry = _activeEntry;
    if (entry == null) return null;
    return runWithMcpActivity(() async {
      try {
        return await entry.handle.evaluateJavascript(script);
      } catch (_) {
        return null;
      }
    });
  }

  /// Captures a PNG screenshot of the active tab over CEF's localhost CDP port.
  Future<Uint8List?> takeScreenshot() async {
    final ep = _endpointUrl;
    if (ep == null) return null;
    return runWithMcpActivity(() async {
      try {
        final probe = await cdpBridge.probe(
          ep,
          timeout: const Duration(seconds: 2),
        );
        if (!probe.connected || probe.pages.isEmpty) return null;
        final activeUrl = currentUrl;
        CdpPageTarget target = probe.pages.first;
        if (activeUrl != null && activeUrl.isNotEmpty) {
          for (final p in probe.pages) {
            if (p.url == activeUrl) {
              target = p;
              break;
            }
          }
        }
        final wsUrl = target.webSocketDebuggerUrl;
        if (wsUrl == null || wsUrl.isEmpty) return null;
        final ws = await WebSocket.connect(
          wsUrl,
        ).timeout(const Duration(seconds: 3));
        try {
          final completer = Completer<Uint8List?>();
          ws.listen(
            (dynamic raw) {
              if (raw is! String || completer.isCompleted) return;
              try {
                final decoded = jsonDecode(raw);
                if (decoded is Map<String, Object?> && decoded['id'] == 1) {
                  final res = decoded['result'];
                  final data = res is Map<String, Object?>
                      ? res['data'] as String?
                      : null;
                  completer.complete(
                    data != null && data.isNotEmpty ? base64Decode(data) : null,
                  );
                }
              } catch (_) {}
            },
            onDone: () {
              if (!completer.isCompleted) completer.complete(null);
            },
            onError: (_) {
              if (!completer.isCompleted) completer.complete(null);
            },
          );
          ws.add(
            jsonEncode(const <String, Object?>{
              'id': 1,
              'method': 'Page.captureScreenshot',
              'params': <String, Object?>{'format': 'png'},
            }),
          );
          return await completer.future.timeout(
            const Duration(seconds: 4),
            onTimeout: () => null,
          );
        } finally {
          await ws.close();
        }
      } catch (_) {
        return null;
      }
    });
  }

  /// Fetches live cookies across all tabs from CEF's localhost CDP endpoint.
  Future<List<BrowserSessionCookie>> getAllCookies() async {
    final ep = _endpointUrl;
    if (ep == null) return const [];
    return runWithMcpActivity(() async {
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
              source: 'docked_browser',
            ),
          )
          .toList(growable: false);
    });
  }

  /// Clears all cookies from CEF's persistent profile via CDP.
  Future<void> clearAllCookies() async {
    final ep = _endpointUrl;
    if (ep == null) return;
    await runWithMcpActivity(() async {
      try {
        final probe = await cdpBridge.probe(
          ep,
          timeout: const Duration(seconds: 2),
        );
        final wsUrl = probe.webSocketDebuggerUrl;
        if (!probe.connected || wsUrl == null || wsUrl.isEmpty) return;
        final ws = await WebSocket.connect(
          wsUrl,
        ).timeout(const Duration(seconds: 3));
        try {
          ws.add(
            jsonEncode(const <String, Object?>{
              'id': 1,
              'method': 'Storage.clearCookies',
              'params': <String, Object?>{},
            }),
          );
          await Future<void>.delayed(const Duration(milliseconds: 80));
        } finally {
          await ws.close();
        }
      } catch (_) {}
    });
  }

  /// Returns the live Flutter `Texture` widget for [tabId], or `null` if unknown.
  Widget? buildTabViewport(String tabId) {
    for (final e in _entries) {
      if (e.id == tabId) {
        return e.handle.buildWidget();
      }
    }
    return null;
  }

  void _onTabTitleChanged(String id, String title) {
    if (_disposed) return;
    final idx = _entries.indexWhere((e) => e.id == id);
    if (idx < 0) return;
    final clean = title.trim();
    if (clean.isEmpty) return;
    _entries[idx].info = _entries[idx].info.copyWith(title: clean);
    _safeNotify();
  }

  static bool _shouldPreserveExistingHttpUrl(
    String currentUrl,
    String incomingUrl,
  ) {
    if (!_isHttpUrl(currentUrl)) return false;
    final trimmed = incomingUrl.trim();
    if (trimmed.isEmpty) return true;
    // Never downgrade a live HTTP(S) tab to a blank/subframe/error URL such as
    // `about:blank`, `about:srcdoc`, `javascript:`, `blob:`, or `chrome-error://`,
    // which would hide the viewport and snap back to the Start Page.
    return !_isHttpUrl(trimmed);
  }

  void _onTabUrlChanged(String id, String url) {
    if (_disposed) return;
    final idx = _entries.indexWhere((e) => e.id == id);
    if (idx < 0) return;
    final entry = _entries[idx];
    if (_shouldPreserveExistingHttpUrl(entry.info.url, url)) {
      return;
    }
    final prevHttp = _lastSeenHttpUrlByTab[id];
    final navigatedToNewHttp = _isHttpUrl(url) && prevHttp != url;
    if (_isHttpUrl(url)) {
      _lastSeenHttpUrlByTab[id] = url;
      _recordHistory(entry, url);
    }
    entry.info = entry.info.copyWith(
      url: url,
      title: entry.info.title.isEmpty || entry.info.title == 'New Tab'
          ? _fallbackTitle(url)
          : entry.info.title,
    );
    if (navigatedToNewHttp) {
      onLiveNavigation?.call(url);
    }
    _safeNotify();
  }

  void _onTabLoadStart(String id, String url) {
    if (_disposed) return;
    final idx = _entries.indexWhere((e) => e.id == id);
    if (idx < 0) return;
    final entry = _entries[idx];
    final nextUrl =
        _shouldPreserveExistingHttpUrl(entry.info.url, url) || url.trim().isEmpty
        ? entry.info.url
        : url;
    entry.info = entry.info.copyWith(url: nextUrl, isLoading: true);
    if (id == _activeTabId) {
      _loadProgress = 0.3;
    }
    _safeNotify();
  }

  void _onTabLoadEnd(String id, String url) {
    if (_disposed) return;
    final idx = _entries.indexWhere((e) => e.id == id);
    if (idx < 0) return;
    final entry = _entries[idx];
    final nextUrl =
        _shouldPreserveExistingHttpUrl(entry.info.url, url) || url.trim().isEmpty
        ? entry.info.url
        : url;
    entry.info = entry.info.copyWith(url: nextUrl, isLoading: false);
    if (id == _activeTabId) {
      _loadProgress = 1.0;
    }
    if (_isHttpUrl(nextUrl)) {
      _lastSeenHttpUrlByTab[id] = nextUrl;
      onPageFinished?.call();
    }
    _safeNotify();
  }

  void _recordHistory(_CefTabEntry entry, String url) {
    if (!_isHttpUrl(url)) return;
    if (entry.historyIndex >= 0 &&
        entry.historyIndex < entry.history.length &&
        entry.history[entry.historyIndex] == url) {
      return;
    }
    if (entry.historyIndex >= 0 &&
        entry.historyIndex < entry.history.length - 1) {
      entry.history.removeRange(entry.historyIndex + 1, entry.history.length);
    }
    entry.history.add(url);
    entry.historyIndex = entry.history.length - 1;
  }

  void _markActiveFlags() {
    for (final e in _entries) {
      final active = e.id == _activeTabId;
      if (e.info.isActive != active) {
        e.info = e.info.copyWith(isActive: active);
      }
    }
  }

  @override
  void dispose() {
    final wasInitialized = _initialized;
    _disposed = true;
    _runtime.setPopupLifecycleHandlers();
    _runtime.setHostLifecycleHandlers();
    final toDispose = _resetRuntimeState(snapshotTabs: false);
    for (final entry in toDispose) {
      unawaited(entry.handle.dispose());
    }
    if (wasInitialized) {
      unawaited(_runtime.quit());
    }
    super.dispose();
  }

  void _safeNotify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  /// Prepares the CEF `root_cache_path` directory before calling `CefInitialize`.
  ///
  /// - Removes stale `SingletonLock`/`SingletonSocket`/`SingletonCookie` entries
  ///   left behind by a dead local process (e.g. after a hard kill or crash).
  /// - If another live process currently holds the profile lock (for example,
  ///   a second Polyglot instance running concurrently), leaves the existing
  ///   process untouched and falls back to an isolated per-PID profile folder
  ///   so CEF still boots cleanly without failing with exit code 21.
  Future<String> _prepareProfileDir() async {
    final dir = Directory(userDataDir);
    if (!dir.existsSync()) {
      await dir.create(recursive: true);
    }
    _usingIsolatedProfile = false;

    if (Platform.isWindows) {
      final lockFile = File(p.join(userDataDir, 'lockfile'));
      if (lockFile.existsSync()) {
        try {
          final raf = lockFile.openSync(mode: FileMode.append);
          raf.closeSync();
        } on FileSystemException {
          final fallback = await _createIsolatedProfileDir();
          _activeProfileDir = fallback;
          return fallback;
        }
      }
      _activeProfileDir = userDataDir;
      return userDataDir;
    }

    final lockPath = p.join(userDataDir, 'SingletonLock');
    if (FileSystemEntity.typeSync(lockPath, followLinks: false) ==
        FileSystemEntityType.link) {
      try {
        final target = Link(lockPath).targetSync();
        final dash = target.lastIndexOf('-');
        if (dash > 0 && dash < target.length - 1) {
          final lockHost = target.substring(0, dash);
          final lockPid = int.tryParse(target.substring(dash + 1));
          final localHost = localHostnameOverride ?? Platform.localHostname;
          if (lockPid != null && _hostMatchesLocal(lockHost, localHost)) {
            if (lockPid != pid && await _isProcessAlive(lockPid)) {
              final fallback = await _createIsolatedProfileDir();
              _activeProfileDir = fallback;
              return fallback;
            }
            _removeStaleSingletonEntries(userDataDir);
          }
        }
      } catch (_) {}
    }

    _activeProfileDir = userDataDir;
    return userDataDir;
  }

  Future<String> _createIsolatedProfileDir() async {
    _usingIsolatedProfile = true;
    final dirPath = p.join(
      p.dirname(userDataDir),
      '${p.basename(userDataDir)}_pid_$pid',
    );
    await Directory(dirPath).create(recursive: true);
    return dirPath;
  }

  static void _removeStaleSingletonEntries(String dirPath) {
    for (final name in const <String>[
      'SingletonLock',
      'SingletonSocket',
      'SingletonCookie',
    ]) {
      final entryPath = p.join(dirPath, name);
      final type = FileSystemEntity.typeSync(entryPath, followLinks: false);
      if (type == FileSystemEntityType.notFound) continue;
      try {
        if (type == FileSystemEntityType.link) {
          Link(entryPath).deleteSync();
        } else if (type == FileSystemEntityType.file) {
          File(entryPath).deleteSync();
        }
      } catch (_) {}
    }
  }

  static bool _hostMatchesLocal(String lockHost, String localHost) {
    String norm(String h) {
      final lower = h.trim().toLowerCase();
      return lower.endsWith('.local')
          ? lower.substring(0, lower.length - '.local'.length)
          : lower;
    }

    return norm(lockHost) == norm(localHost);
  }

  Future<bool> _isProcessAlive(int targetPid) async {
    if (targetPid <= 0) return false;
    final checker = processAliveChecker;
    if (checker != null) {
      return checker(targetPid);
    }
    try {
      final res = await Process.run('kill', <String>['-0', '$targetPid']);
      if (res.exitCode == 0) return true;
      final stderrText = '${res.stderr}'.toLowerCase();
      return stderrText.contains('operation not permitted');
    } catch (_) {
      return false;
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

  static String _fallbackTitle(String url) {
    if (url.isEmpty || url == 'about:blank') return 'New Tab';
    final uri = Uri.tryParse(url);
    if (uri != null && uri.host.isNotEmpty) return uri.host;
    return url;
  }
}
