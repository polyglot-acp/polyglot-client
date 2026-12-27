import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:desktop_webview_window/desktop_webview_window.dart';
import 'package:flutter/foundation.dart';

import '../infra/app_paths.dart';
import '../infra/cdp_browser_bridge.dart';
import '../infra/cef_browser_engine.dart';
import '../infra/chromium_profile_importer.dart';
import '../infra/host_memory_governance.dart';
import '../infra/http_client_factory.dart';
import '../infra/managed_cdp_browser.dart';
import '../infra/polyglot_browser_mcp_server.dart';
import '../infra/process_runner.dart';
import 'app_settings.dart';

/// Authenticated HTTP fetch outcome returned by [BuiltInBrowserService.fetchWithSession].
@immutable
final class BrowserFetchResult {
  const BrowserFetchResult({
    required this.requestedUri,
    required this.finalUri,
    required this.statusCode,
    required this.body,
    required this.usedAuthCookies,
    this.contentType,
    this.authSourceLabel,
    this.looksLikeLoginWall = false,
    this.looksLikeBotChallenge = false,
    this.error,
  });

  final Uri requestedUri;
  final Uri finalUri;
  final int statusCode;
  final String body;
  final String? contentType;
  final bool usedAuthCookies;
  final String? authSourceLabel;
  final bool looksLikeLoginWall;
  final bool looksLikeBotChallenge;
  final String? error;

  bool get isOk => statusCode >= 200 && statusCode < 300 && error == null;
}

/// Abstract native browser window backend so [BuiltInBrowserService] works with
/// `desktop_webview_window` (WebView2 on Windows, WKWebView on macOS) in
/// production while staying 100% unit-testable in headless Dart/Flutter tests.
abstract interface class BuiltInBrowserBackend {
  Future<bool> isAvailable();

  Future<BuiltInBrowserWindowHandle> openWindow({
    required String url,
    required String userDataFolder,
    String title = 'Polyglot Browser',
    Brightness? brightness,
  });

  Future<void> clearAll({required String userDataFolder});
}

/// Active inline docked browser controller registered by `DockedBrowserTab`
/// (`flutter_inappwebview`) so `BuiltInBrowserService` can navigate, sync
/// cookies, capture screenshots, and execute Browser MCP actions without
/// importing UI widgets into the Services layer (ADR 0003).
abstract interface class DockedBrowserController {
  String? get currentUrl;
  String? get currentTitle;
  bool get canGoBack;
  bool get canGoForward;
  bool get isLoading;
  int? get cdpDebugPort;
  Future<void> navigate(String url);
  Future<void> goBack();
  Future<void> goForward();
  Future<void> reload();
  Future<Object?> evaluateJavaScript(String script);
  Future<Uint8List?> takeScreenshot();
  Future<List<BrowserSessionCookie>> getAllCookies();
  Future<void> clearAllCookies();
}

/// Active native desktop browser window handle.
abstract interface class BuiltInBrowserWindowHandle {
  String? get currentUrl;
  String? get currentTitle;
  bool get isClosed;
  Future<void> get onClose;
  void addNavigationListener(VoidCallback listener);
  void removeNavigationListener(VoidCallback listener);
  Future<void> navigate(String url);
  Future<Object?> evaluateJavaScript(String script);
  Future<List<BrowserSessionCookie>> getAllCookies();
  Future<void> openDevTools();
  Future<void> close();
}

/// Production [BuiltInBrowserBackend] backed by `desktop_webview_window`
/// (Microsoft Edge WebView2 on Windows; Apple WKWebView on macOS).
final class DesktopWebviewWindowBackend implements BuiltInBrowserBackend {
  const DesktopWebviewWindowBackend();

  @override
  Future<bool> isAvailable() => WebviewWindow.isWebviewAvailable();

  @override
  Future<BuiltInBrowserWindowHandle> openWindow({
    required String url,
    required String userDataFolder,
    String title = 'Polyglot Browser',
    Brightness? brightness,
  }) async {
    await Directory(userDataFolder).create(recursive: true);
    final webview = await WebviewWindow.create(
      configuration: CreateConfiguration(
        windowWidth: 1180,
        windowHeight: 800,
        title: title,
        brightness: brightness,
        windows: WindowsWebviewOptions(userDataFolder: userDataFolder),
      ),
    );
    await webview.launch(url);
    return _DesktopWebviewHandle(webview);
  }

  @override
  Future<void> clearAll({required String userDataFolder}) =>
      WebviewWindow.clearAll(
        windows: WindowsWebviewOptions(userDataFolder: userDataFolder),
      );
}

final class _DesktopWebviewHandle implements BuiltInBrowserWindowHandle {
  _DesktopWebviewHandle(this._webview) {
    unawaited(
      _webview.onClose.whenComplete(() {
        _closed = true;
      }),
    );
  }

  final Webview _webview;
  bool _closed = false;

  @override
  String? get currentUrl => _webview.navigationState.value.url;

  @override
  String? get currentTitle => _webview.navigationState.value.title;

  @override
  bool get isClosed => _closed;

  @override
  Future<void> get onClose => _webview.onClose;

  @override
  void addNavigationListener(VoidCallback listener) =>
      _webview.navigationState.addListener(listener);

  @override
  void removeNavigationListener(VoidCallback listener) =>
      _webview.navigationState.removeListener(listener);

  @override
  Future<void> navigate(String url) => _webview.launch(url);

  @override
  Future<Object?> evaluateJavaScript(String script) =>
      _webview.evaluateJavaScript(script);

  @override
  Future<List<BrowserSessionCookie>> getAllCookies() async {
    final raw = await _webview.getAllCookies();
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
            source: 'built_in_browser',
          ),
        )
        .toList(growable: false);
  }

  @override
  Future<void> openDevTools() => _webview.openDevToolsWindow();

  @override
  Future<void> close() => _webview.close();
}

/// Centralized service owning Polyglot's Built-in Desktop Browser (`M4-J`),
/// consented Edge/Chrome profile/bookmarks/history imports, sanctioned CDP
/// session reuse, scoped in-memory cookie caching for interactive website chips
/// (`M4-I` Phase 2), and the [BrowserMcpDelegate] backing `PolyglotBrowserMcpServer`.
final class BuiltInBrowserService extends ChangeNotifier
    implements BrowserMcpDelegate, HostMemoryParticipant {
  BuiltInBrowserService({
    required this.settingsService,
    required this.paths,
    BuiltInBrowserBackend? backend,
    ChromiumProfileImporter? profileImporter,
    CdpBrowserBridge? cdpBridge,
    ProcessRunner? processRunner,
    ManagedCdpBrowserEngine? cdpEngine,
    CefBrowserEngine? cefEngine,
    this.httpFetcher,
  }) : _backend = backend ?? const DesktopWebviewWindowBackend(),
       _importer = profileImporter ?? ChromiumProfileImporter(),
       _cdpBridge = cdpBridge ?? const CdpBrowserBridge(),
       _processRunner = processRunner ?? const IoProcessRunner() {
    BrowserProxyConfig currentProxyConfig() {
      final s = settingsService.settings;
      return BrowserProxyConfig(
        enabled: s.proxyEnabled,
        forceDirect: s.proxyMode == AppProxyMode.direct,
        proxyUrl: s.proxyUrl,
        applyToBuiltInBrowser: s.proxyApplyToBuiltInBrowser,
        bypassDomains: s.builtInBrowserProxyBypassDomains,
      );
    }

    _cdpEngine =
        cdpEngine ??
        ManagedCdpBrowserEngine(
          userDataDir: paths.browserProfileDirPath,
          preferredPort: settingsService.settings.builtInBrowserCdpPort,
          importer: _importer,
          cdpBridge: _cdpBridge,
          proxyConfigProvider: currentProxyConfig,
          onLiveNavigation: (_) => revealDockedBrowser(),
          onPageFinished: () => scheduleAutoCookieSync(),
        );
    _cefEngine =
        cefEngine ??
        CefBrowserEngine(
          userDataDir: paths.cefBrowserProfileDirPath,
          preferredPort: settingsService.settings.builtInBrowserCdpPort,
          cdpBridge: _cdpBridge,
          proxyConfigProvider: currentProxyConfig,
          onLiveNavigation: (_) => revealDockedBrowser(),
          onPageFinished: () => scheduleAutoCookieSync(),
        );
    _cdpEngine.addListener(_onEngineChanged);
    _cefEngine.addListener(_onEngineChanged);
  }

  late final ManagedCdpBrowserEngine _cdpEngine;
  late final CefBrowserEngine _cefEngine;
  final SettingsService settingsService;
  final AppPaths paths;
  final BuiltInBrowserBackend _backend;
  final ChromiumProfileImporter _importer;
  final CdpBrowserBridge _cdpBridge;
  final ProcessRunner _processRunner;
  final Future<BrowserFetchResult> Function(
    Uri uri,
    Map<String, String> headers,
  )?
  httpFetcher;

  void _onEngineChanged() {
    if (!_disposed) notifyListeners();
  }

  /// Headless Chrome / External CDP browser engine (used for External Chrome/Edge
  /// CDP attach mode, Linux, and automatic fallback when embedded CEF is unavailable).
  ManagedCdpBrowserEngine get cdpEngine => _cdpEngine;

  @override
  String get memoryParticipantId => 'built_in_browser';

  @override
  List<HostMemoryBudget> collectMemoryBudgets() => <HostMemoryBudget>[
    HostMemoryBudget(metric: 'cefTabs', current: _cefEngine.tabs.length),
    HostMemoryBudget(metric: 'cdpTabs', current: _cdpEngine.tabs.length),
    HostMemoryBudget(metric: 'cefRunning', current: _cefEngine.isRunning ? 1 : 0, maxAllowed: 1),
    HostMemoryBudget(metric: 'cefSuspendedTabs', current: _cefEngine.suspendedTabUrls.length),
    HostMemoryBudget(metric: 'cefIdleShutdowns', current: _cefEngine.idleShutdownCount),
    HostMemoryBudget(metric: 'cefCrashRestarts', current: _cefEngine.crashRestartCount),
  ];

  /// Forwards docked browser visibility to both engines (`ADR 0017`).
  void setViewportVisible(bool visible) {
    _cdpEngine.setViewportVisible(visible);
    _cefEngine.setVisible(visible);
  }

  /// Native 120Hz GPU zero-copy embedded Chromium (CEF 149) engine for macOS & Windows.
  CefBrowserEngine get cefEngine => _cefEngine;

  /// Whether the embedded 120Hz CEF engine should be preferred for the docked
  /// browser (disabled when External Chrome/Edge CDP attach mode is enabled).
  bool get shouldPreferEmbeddedCef =>
      !settingsService.settings.cdpAttachEnabled &&
      _cefEngine.isSupported &&
      !_cefEngine.isUnavailable &&
      !_cdpEngine.isRunning;

  /// Whether the active docked browser session is currently backed by CEF.
  bool get isUsingEmbeddedCef =>
      _cefEngine.isRunning && !settingsService.settings.cdpAttachEnabled;

  BuiltInBrowserWindowHandle? _activeWindow;
  DockedBrowserController? _dockedController;
  void Function(String? url)? _onRequestDockedOpen;
  VoidCallback? _onRequestDockedWarmUp;
  String? _pendingDockedUrl;
  Timer? _autoCookieSyncTimer;
  bool _disposed = false;

  bool _isWebviewAvailable = true;
  bool _hasCheckedAvailability = false;
  bool _hasCheckedNpx = false;
  String? _npxExecutablePath;
  bool _isDiscoveringProfiles = false;
  bool _isImporting = false;
  bool _isProbingCdp = false;
  String? _lastError;

  List<ChromiumBrowserInstallation> _installations = const [];
  ChromiumProfileImportResult? _lastImport;
  CdpProbeResult? _lastCdpProbe;
  List<BrowserSessionCookie> _cookies = const [];
  DateTime? _cookiesUpdatedAt;
  bool _hydratedFromPersistedProfile = false;
  Future<bool>? _profileCookieHydrationFuture;

  bool get isDockedAttached =>
      _dockedController != null || _cefEngine.isRunning || _cdpEngine.isRunning;
  bool get hasDockedHost => _onRequestDockedOpen != null;
  bool get isWindowOpen => _activeWindow != null && !_activeWindow!.isClosed;
  bool get isAnyBrowserOpen =>
      isDockedAttached ||
      _cefEngine.isRunning ||
      _cdpEngine.isRunning ||
      isWindowOpen;
  String? get activeUrl =>
      _dockedController?.currentUrl ??
      (isUsingEmbeddedCef ? _cefEngine.currentUrl : null) ??
      _cdpEngine.currentUrl ??
      _activeWindow?.currentUrl ??
      _pendingDockedUrl;
  String? get activeTitle =>
      _dockedController?.currentTitle ??
      (isUsingEmbeddedCef ? _cefEngine.currentTitle : null) ??
      _cdpEngine.currentTitle ??
      _activeWindow?.currentTitle;
  String? get pendingDockedUrl => _pendingDockedUrl;
  int? get dockedCdpPort =>
      _dockedController?.cdpDebugPort ??
      (isUsingEmbeddedCef ? _cefEngine.cdpPort : null) ??
      _cdpEngine.cdpPort;
  List<BrowserTabInfo> get openTabs =>
      isUsingEmbeddedCef ? _cefEngine.tabs : _cdpEngine.tabs;
  bool get isWebviewAvailable => _isWebviewAvailable;
  bool get hasCheckedAvailability => _hasCheckedAvailability;
  bool get hasCheckedNpx => _hasCheckedNpx;
  bool get isNpxAvailable =>
      _npxExecutablePath != null && _npxExecutablePath!.isNotEmpty;
  String? get npxExecutablePath => _npxExecutablePath;
  bool get isDiscoveringProfiles => _isDiscoveringProfiles;
  bool get isImporting => _isImporting;
  bool get isProbingCdp => _isProbingCdp;
  String? get lastError => _lastError;

  /// Registers the UI shell host callbacks that open/focus or silently warm
  /// the inline docked `ContextPanelTab.browser` pane.
  void registerDockedHost(
    void Function(String? url)? onRequestOpen, {
    VoidCallback? onRequestWarmUp,
  }) {
    _onRequestDockedOpen = onRequestOpen;
    _onRequestDockedWarmUp = onRequestWarmUp;
  }

  /// Opens and focuses the inline docked `Browser` tab inside `ContextPanel`
  /// without forcing a re-navigation (called when an external CDP agent
  /// navigates Polyglot's docked WebView2 to a live page).
  void revealDockedBrowser() {
    if (_disposed) return;
    _onRequestDockedOpen?.call(null);
  }

  /// Ensures Polyglot's unified cross-platform Chromium CDP browser engine is
  /// running and ready (Windows, macOS, Linux) so both the side-panel multi-tab
  /// browser and `@playwright/mcp` / `chrome-devtools-mcp` share the exact same
  /// live browser session with zero standalone Chrome popups.
  Future<String?> ensureDockedCdpReady({
    Duration timeout = const Duration(seconds: 8),
  }) async {
    final settings = settingsService.settings;
    if (!settings.builtInBrowserEnabled) return null;

    // Preserve unit-test fake docked controller override when explicitly set.
    if (_onRequestDockedWarmUp != null &&
        _cdpEngine.resolveChromiumExecutable() == null) {
      _onRequestDockedWarmUp?.call();
    }
    if (_dockedController != null && _dockedController!.cdpDebugPort != null) {
      final port = _dockedController!.cdpDebugPort!;
      final endpoint = 'http://127.0.0.1:$port';
      final probe = await _cdpBridge.probe(
        endpoint,
        timeout: const Duration(milliseconds: 900),
      );
      if (probe.connected && probe.pages.isNotEmpty) {
        return endpoint;
      }
    }

    if (!settings.cdpAttachEnabled &&
        (_cefEngine.isRunning || shouldPreferEmbeddedCef)) {
      final cefEndpoint = await _cefEngine.ensureRunning(timeout: timeout);
      if (cefEndpoint != null) {
        return cefEndpoint;
      }
    }

    final external = settings.cdpAttachEnabled ? settings.cdpEndpointUrl : null;
    final endpoint = await _cdpEngine.ensureRunning(
      externalEndpointUrl: external,
      timeout: timeout,
    );
    if (endpoint == null && _cdpEngine.lastError != null) {
      _lastError = _cdpEngine.lastError;
      notifyListeners();
    }
    return endpoint;
  }

  /// Attaches the live `DockedBrowserTab` WebView controller.
  void attachDockedController(DockedBrowserController controller) {
    _dockedController = controller;
    scheduleMicrotask(() {
      if (!_disposed) notifyListeners();
    });
  }

  /// Detaches the docked controller when unmounted.
  void detachDockedController(DockedBrowserController controller) {
    if (identical(_dockedController, controller)) {
      _dockedController = null;
      scheduleMicrotask(() {
        if (!_disposed) notifyListeners();
      });
    }
  }

  /// Consumes and clears any queued URL waiting for first docked WebView mount.
  String? consumePendingDockedUrl() {
    final next = _pendingDockedUrl;
    _pendingDockedUrl = null;
    return next;
  }

  /// Called by `DockedBrowserTab` when navigation/title/load state changes.
  void notifyDockedStateChanged({bool pageFinished = false}) {
    if (_disposed) return;
    if (pageFinished) {
      scheduleAutoCookieSync();
    }
    notifyListeners();
  }

  /// Schedules a debounced cookie sync from the active docked/popup WebView
  /// so logging in immediately unlocks authenticated inline Website Chips.
  void scheduleAutoCookieSync({
    Duration delay = const Duration(milliseconds: 550),
  }) {
    if (_disposed) return;
    _autoCookieSyncTimer?.cancel();
    _autoCookieSyncTimer = Timer(delay, () {
      if (!_disposed) {
        unawaited(syncCookiesFromActiveWindow());
      }
    });
  }

  /// Checks whether Node's `npx` is available on `PATH` for official
  /// third-party Browser MCP servers (`@playwright/mcp`, `chrome-devtools-mcp`).
  Future<bool> checkNpxAvailability() async {
    try {
      _npxExecutablePath = await _processRunner.findExecutable('npx');
    } catch (_) {
      _npxExecutablePath = null;
    }
    _hasCheckedNpx = true;
    if (!_disposed) notifyListeners();
    return isNpxAvailable;
  }

  /// Builds optional official third-party Browser Use ACP stdio `mcpServers`
  /// entries (`@playwright/mcp` or `chrome-devtools-mcp`) based on Settings.
  Future<List<Map<String, Object?>>> buildThirdPartyMcpConfigs() async {
    final settings = settingsService.settings;
    if (!settings.builtInBrowserEnabled || !settings.browserMcpEnabled) {
      return const [];
    }
    final provider = settings.browserMcpProvider;
    if (provider == BrowserMcpProvider.builtIn) {
      return const [];
    }
    if (!_hasCheckedNpx) {
      await checkNpxAvailability();
    }
    final npx = _npxExecutablePath;
    if (npx == null || npx.isEmpty) {
      return const [];
    }

    // Unified cross-platform CDP attachment (identical on Windows, macOS & Linux):
    // 1. User-approved external Edge/Chrome CDP if `cdpAttachEnabled` is on.
    // 2. Chrome 144+ `--autoConnect` if explicitly enabled for DevTools mode.
    // 3. Otherwise, attach directly to Polyglot's managed multi-tab Chromium
    //    CDP engine (`ManagedCdpBrowserEngine`), so Playwright & DevTools drive
    //    Polyglot's inline side-panel browser identically across all platforms!
    String? effectiveCdpUrl;
    final useChromeAutoConnect =
        provider == BrowserMcpProvider.chromeDevToolsMcp &&
        settings.chromeDevToolsAutoConnect;

    if (settings.cdpAttachEnabled) {
      effectiveCdpUrl = settings.cdpEndpointUrl;
      // Also attach our side-panel viewport to the user's external CDP browser
      // in the background if reachable so they can view tabs inline.
      unawaited(_cdpEngine.ensureRunning(externalEndpointUrl: effectiveCdpUrl));
    } else if (!useChromeAutoConnect) {
      if (_dockedController != null && _dockedController!.cdpDebugPort != null) {
        // Test/headless host with an already-attached fake docked controller.
        effectiveCdpUrl = 'http://127.0.0.1:${_dockedController!.cdpDebugPort}';
      } else if (_onRequestDockedWarmUp != null &&
          _cdpEngine.resolveChromiumExecutable() == null) {
        _onRequestDockedWarmUp?.call();
        if (dockedCdpPort != null) {
          effectiveCdpUrl = 'http://127.0.0.1:$dockedCdpPort';
        }
      } else {
        effectiveCdpUrl = await ensureDockedCdpReady();
        if (effectiveCdpUrl == null) {
          // Managed Chromium unavailable (e.g., no Chrome/Edge installed) — fall
          // back cleanly to Built-in MCP rather than spawning a broken server.
          return const [];
        }
      }
    }

    return switch (provider) {
      BrowserMcpProvider.builtIn => const [],
      BrowserMcpProvider.playwrightMcp => <Map<String, Object?>>[
        PolyglotBrowserMcpServer.buildPlaywrightStdioConfig(
          npxCommand: npx,
          cdpEndpoint: effectiveCdpUrl,
        ),
      ],
      BrowserMcpProvider.chromeDevToolsMcp => <Map<String, Object?>>[
        PolyglotBrowserMcpServer.buildChromeDevToolsStdioConfig(
          npxCommand: npx,
          autoConnect: useChromeAutoConnect,
          browserUrl: effectiveCdpUrl,
        ),
      ],
    };
  }

  @override
  void dispose() {
    _disposed = true;
    _autoCookieSyncTimer?.cancel();
    _autoCookieSyncTimer = null;
    _cdpEngine.removeListener(_onEngineChanged);
    _cefEngine.removeListener(_onEngineChanged);
    _cefEngine.dispose();
    _cdpEngine.dispose();
    super.dispose();
  }

  List<ChromiumBrowserInstallation> get installations => _installations;
  ChromiumProfileImportResult? get lastImport => _lastImport;
  CdpProbeResult? get lastCdpProbe => _lastCdpProbe;
  DateTime? get cookiesUpdatedAt => _cookiesUpdatedAt;

  List<ImportedBookmark> get importedBookmarks =>
      _lastImport?.bookmarks ?? const [];
  List<ImportedHistoryItem> get importedHistory =>
      _lastImport?.history ?? const [];

  /// Total scoped cookies currently synced from the built-in browser / CDP.
  int get totalCookieCount => _cookies.length;

  /// Distinct normalized domain names for which Polyglot currently holds
  /// session cookies (domain names only — never exposes cookie values).
  List<String> get authenticatedDomains {
    final now = DateTime.now();
    final hosts = <String>{};
    for (final c in _cookies) {
      if (c.expires != null && c.expires!.isBefore(now)) continue;
      final clean = c.domain.trim().toLowerCase().replaceFirst(
        RegExp(r'^\.+'),
        '',
      );
      if (clean.isNotEmpty) hosts.add(clean);
    }
    final sorted = hosts.toList()..sort();
    return List<String>.unmodifiable(sorted);
  }

  /// Returns cookies matching [uri] per RFC 6265 domain/path/secure/expiry rules.
  List<BrowserSessionCookie> cookiesForUri(Uri uri) {
    final now = DateTime.now();
    return _cookies
        .where((c) => c.matchesUri(uri, now: now))
        .toList(growable: false);
  }

  /// Whether Polyglot currently holds at least one valid session cookie for [uri].
  bool hasSessionForUri(Uri uri) => cookiesForUri(uri).isNotEmpty;

  /// Builds a valid RFC 6265 `Cookie` header for [uri], or `null` if none match.
  String? cookieHeaderForUri(Uri uri) {
    final matching = cookiesForUri(uri);
    if (matching.isEmpty) return null;
    final seen = <String, String>{};
    for (final c in matching) {
      seen[c.name] = c.value;
    }
    return seen.entries.map((e) => '${e.key}=${e.value}').join('; ');
  }

  /// Seeds or replaces scoped cookies in memory (used by WebView sync, CDP,
  /// optional Companion Extension sync, and unit tests).
  void mergeCookies(Iterable<BrowserSessionCookie> incoming) {
    final byKey = <String, BrowserSessionCookie>{
      for (final c in _cookies) '${c.domain}|${c.path}|${c.name}': c,
    };
    for (final c in incoming) {
      byKey['${c.domain}|${c.path}|${c.name}'] = c;
    }
    _cookies = List<BrowserSessionCookie>.unmodifiable(byKey.values);
    _cookiesUpdatedAt = DateTime.now();
    notifyListeners();
  }

  /// Checks whether the platform WebView runtime (WebView2 / WKWebView) is available.
  Future<bool> checkAvailability() async {
    try {
      _isWebviewAvailable = await _backend.isAvailable();
    } catch (_) {
      _isWebviewAvailable = false;
    }
    _hasCheckedAvailability = true;
    notifyListeners();
    return _isWebviewAvailable;
  }

  /// Checks if [uri] is blocked by the user's configured browser domain denylist.
  bool isDomainBlocked(Uri uri) {
    final host = uri.host.trim().toLowerCase();
    for (final blocked in settingsService.settings.browserBlockedDomains) {
      final clean = blocked.trim().toLowerCase();
      if (clean.isEmpty) continue;
      if (host == clean || host.endsWith('.$clean')) return true;
    }
    return false;
  }

  /// Opens or navigates Polyglot's built-in desktop browser to [rawUrl].
  ///
  /// When [popOut] is `false` (default) and a docked `ContextPanel` host is
  /// registered, opens and focuses the inline `Browser` tab inside
  /// `ContextPanel`. Pass `popOut: true` (or call without a docked host) to
  /// launch the standalone native `desktop_webview_window` popup.
  Future<bool> openUrl(
    String rawUrl, {
    Brightness? brightness,
    bool popOut = false,
  }) async {
    final uri = Uri.tryParse(rawUrl.trim());
    if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) {
      _lastError = 'Only http and https URLs are supported.';
      notifyListeners();
      return false;
    }
    if (!settingsService.settings.builtInBrowserEnabled) {
      _lastError = 'Built-in browser is disabled in Settings → Browser.';
      notifyListeners();
      return false;
    }
    if (isDomainBlocked(uri)) {
      _lastError = 'Blocked domain: ${uri.host}';
      notifyListeners();
      return false;
    }

    _lastError = null;

    // Prefer the inline docked ContextPanel Browser tab unless explicitly popped out.
    if (!popOut &&
        (_dockedController != null ||
            _onRequestDockedOpen != null ||
            _cefEngine.isRunning ||
            _cdpEngine.isRunning)) {
      _pendingDockedUrl = uri.toString();
      _onRequestDockedOpen?.call(uri.toString());
      final docked = _dockedController;
      if (docked != null) {
        try {
          if (docked.currentUrl != uri.toString()) {
            await docked.navigate(uri.toString());
          }
          _pendingDockedUrl = null;
          scheduleAutoCookieSync();
        } catch (error) {
          _lastError = 'Could not navigate docked browser: $error';
          notifyListeners();
          return false;
        }
        notifyListeners();
        return true;
      }

      // Prefer the embedded 120Hz CEF engine on macOS/Windows unless External
      // Chrome/Edge CDP attach mode is active or CEF fell back.
      if (!settingsService.settings.cdpAttachEnabled &&
          (_cefEngine.isRunning || shouldPreferEmbeddedCef)) {
        final cefEndpoint = await _cefEngine.ensureRunning();
        if (cefEndpoint != null) {
          final ok = await _cefEngine.navigate(uri.toString());
          _pendingDockedUrl = null;
          if (ok) {
            scheduleAutoCookieSync();
            notifyListeners();
            return true;
          }
        }
      }

      // Drive the ManagedCdpBrowserEngine fallback / external CDP engine.
      final external = settingsService.settings.cdpAttachEnabled
          ? settingsService.settings.cdpEndpointUrl
          : null;
      final endpoint = await _cdpEngine.ensureRunning(
        externalEndpointUrl: external,
      );
      if (endpoint != null) {
        final ok = await _cdpEngine.navigate(uri.toString());
        _pendingDockedUrl = null;
        if (ok) {
          scheduleAutoCookieSync();
          notifyListeners();
          return true;
        }
      }
      if (_cdpEngine.lastError != null) {
        _lastError = _cdpEngine.lastError;
      }
      notifyListeners();
      return endpoint != null;
    }

    try {
      if (_activeWindow != null && !_activeWindow!.isClosed) {
        await _activeWindow!.navigate(uri.toString());
        unawaited(syncCookiesFromActiveWindow());
        notifyListeners();
        return true;
      }

      final handle = await _backend.openWindow(
        url: uri.toString(),
        userDataFolder: paths.browserProfileDirPath,
        title: 'Polyglot Browser',
        brightness: brightness,
      );
      _activeWindow = handle;
      void onNavChanged() {
        scheduleAutoCookieSync();
        notifyListeners();
      }

      handle.addNavigationListener(onNavChanged);
      unawaited(
        handle.onClose.whenComplete(() async {
          handle.removeNavigationListener(onNavChanged);
          if (identical(_activeWindow, handle)) {
            _activeWindow = null;
          }
          notifyListeners();
        }),
      );
      scheduleAutoCookieSync();
      notifyListeners();
      return true;
    } catch (error) {
      _lastError = 'Could not launch built-in browser: $error';
      notifyListeners();
      return false;
    }
  }

  /// Restarts the managed headless Built-in Browser instance so updated
  /// Chromium CLI proxy flags (`--proxy-server` / `--proxy-bypass-list` /
  /// `--no-proxy-server`) take effect immediately while reopening the active
  /// page if one was loaded.
  Future<bool> restartEngineForProxyChange() async {
    if (!_cdpEngine.isRunning || _cdpEngine.isExternalAttached) {
      return true;
    }
    final previousUrl = _cdpEngine.currentUrl;
    await _cdpEngine.stop();
    final endpoint = await _cdpEngine.ensureRunning();
    if (endpoint == null) return false;
    if (previousUrl != null &&
        (previousUrl.startsWith('http://') ||
            previousUrl.startsWith('https://'))) {
      await _cdpEngine.navigate(previousUrl);
    }
    return true;
  }

  /// Syncs cookies from the active docked browser tab, standalone popup window,
  /// and optionally localhost CDP.
  Future<int> syncCookiesFromActiveWindow() async {
    final merged = <BrowserSessionCookie>[];
    final docked = _dockedController;
    if (docked != null) {
      try {
        merged.addAll(await docked.getAllCookies());
      } catch (_) {}
    }
    if (_cefEngine.isRunning) {
      try {
        merged.addAll(await _cefEngine.runWithMcpActivity(_cefEngine.getAllCookies));
      } catch (_) {}
    }
    if (_cdpEngine.isRunning) {
      try {
        merged.addAll(await _cdpEngine.getAllCookies());
      } catch (_) {}
    }
    final window = _activeWindow;
    if (window != null && !window.isClosed) {
      try {
        merged.addAll(await window.getAllCookies());
      } catch (_) {}
    }
    if (settingsService.settings.cdpAttachEnabled) {
      try {
        final cdpCookies = await _cdpBridge.fetchCookies(
          settingsService.settings.cdpEndpointUrl,
        );
        merged.addAll(cdpCookies);
      } catch (_) {}
    }
    if (merged.isNotEmpty) {
      mergeCookies(merged);
    }
    return _cookies.length;
  }

  /// Closes the built-in browser window if open.
  Future<void> closeWindow() async {
    final w = _activeWindow;
    if (w != null && !w.isClosed) {
      await syncCookiesFromActiveWindow();
      await w.close();
    }
    _activeWindow = null;
    notifyListeners();
  }

  /// Clears built-in browser cookies, cache, and storage.
  Future<void> clearSessionData() async {
    _cookies = const [];
    _cookiesUpdatedAt = null;
    _hydratedFromPersistedProfile = false;
    final docked = _dockedController;
    if (docked != null) {
      try {
        await docked.clearAllCookies();
      } catch (_) {}
    }
    if (_cefEngine.isRunning) {
      try {
        await _cefEngine.runWithMcpActivity(_cefEngine.clearAllCookies);
      } catch (_) {}
    }
    if (_cdpEngine.isRunning) {
      try {
        await _cdpEngine.clearAllCookies();
      } catch (_) {}
    }
    if (_activeWindow != null && !_activeWindow!.isClosed) {
      try {
        await _activeWindow!.close();
      } catch (_) {}
    }
    _activeWindow = null;
    try {
      await _backend.clearAll(userDataFolder: paths.browserProfileDirPath);
    } catch (_) {}
    notifyListeners();
  }

  /// Discovers installed Microsoft Edge and Google Chrome profiles.
  Future<List<ChromiumBrowserInstallation>> discoverBrowserInstallations() async {
    _isDiscoveringProfiles = true;
    notifyListeners();
    try {
      _installations = await _importer.discoverInstallations();
      return _installations;
    } finally {
      _isDiscoveringProfiles = false;
      notifyListeners();
    }
  }

  /// Imports Bookmarks and a read-only History snapshot from [profile].
  ///
  /// Enforces explicit user consent (`settings.browserImportConsentGranted`).
  Future<ChromiumProfileImportResult?> importFromProfile(
    ChromiumProfileInfo profile,
  ) async {
    if (!settingsService.settings.browserImportConsentGranted) {
      _lastError =
          'Explicit user consent is required before reading Edge or Chrome profile data.';
      notifyListeners();
      return null;
    }
    _isImporting = true;
    _lastError = null;
    notifyListeners();
    try {
      final result = await _importer.importProfileData(profile);
      _lastImport = result;
      await settingsService.setPreferredBrowserProfile(
        source: profile.browser == ChromiumBrowserKind.edge
            ? BrowserImportSource.edge
            : BrowserImportSource.chrome,
        profileDir: profile.profileDirName,
      );
      return result;
    } catch (error) {
      _lastError = 'Import failed: $error';
      return null;
    } finally {
      _isImporting = false;
      notifyListeners();
    }
  }

  /// Revokes browser profile import consent and purges imported bookmarks/history
  /// from memory.
  Future<void> revokeConsentAndClearImports() async {
    await settingsService.setBrowserImportConsentGranted(false);
    _lastImport = null;
    notifyListeners();
  }

  /// Probes the configured localhost Chrome/Edge CDP endpoint and optionally
  /// syncs live session cookies if connected.
  Future<CdpProbeResult> probeCdpEndpoint({String? endpointOverride}) async {
    final target =
        endpointOverride?.trim().isNotEmpty == true
        ? endpointOverride!.trim()
        : settingsService.settings.cdpEndpointUrl;
    _isProbingCdp = true;
    notifyListeners();
    try {
      final result = await _cdpBridge.probe(target);
      _lastCdpProbe = result;
      if (result.connected && settingsService.settings.cdpAttachEnabled) {
        final cookies = await _cdpBridge.fetchCookies(target);
        if (cookies.isNotEmpty) {
          mergeCookies(cookies);
        }
      }
      return result;
    } finally {
      _isProbingCdp = false;
      notifyListeners();
    }
  }

  /// Launches Edge or Chrome with a dedicated persistent Polyglot debug profile
  /// (`--remote-debugging-port`) so the user can reuse live Edge/Chrome auth.
  Future<bool> launchDebugBrowserProfile(
    ChromiumBrowserKind browser, {
    String? initialUrl,
  }) async {
    final uri = CdpBrowserBridge.parseLoopbackEndpoint(
      settingsService.settings.cdpEndpointUrl,
    );
    final port = uri?.hasPort == true ? uri!.port : 9222;
    final launched = await _cdpBridge.launchDebugProfile(
      browser: browser,
      userDataDir: '${paths.cdpBrowserProfileDirPath}_${browser.id}',
      port: port,
      initialUrl: initialUrl,
      importer: _importer,
    );
    if (!launched) {
      _lastError =
          'Could not locate ${browser.displayName} executable on this device.';
      notifyListeners();
    }
    return launched;
  }

  bool _hasActiveBuiltInBrowserInstance() =>
      _dockedController != null ||
      _cefEngine.isRunning ||
      _cdpEngine.isRunning ||
      (_activeWindow != null && !_activeWindow!.isClosed);

  bool _hasPersistedBuiltInProfile() {
    for (final profilePath in <String>[
      paths.cefBrowserProfileDirPath,
      paths.browserProfileDirPath,
    ]) {
      try {
        final dir = Directory(profilePath);
        if (dir.existsSync() && dir.listSync().isNotEmpty) {
          return true;
        }
      } catch (_) {}
    }
    return false;
  }

  /// Syncs cookies from the Built-in Browser (active window/engine, or by
  /// lazily hydrating from the persisted Chromium `browser_profile` on disk
  /// when [allowLazyProfileStart] is true).
  Future<bool> _syncCookiesFromBuiltInBrowser({
    bool allowLazyProfileStart = false,
  }) async {
    final merged = <BrowserSessionCookie>[];
    final docked = _dockedController;
    if (docked != null) {
      try {
        merged.addAll(await docked.getAllCookies());
      } catch (_) {}
    }
    if (_cefEngine.isRunning) {
      try {
        merged.addAll(await _cefEngine.runWithMcpActivity(_cefEngine.getAllCookies));
      } catch (_) {}
    }
    if (_cdpEngine.isRunning) {
      try {
        merged.addAll(await _cdpEngine.getAllCookies());
      } catch (_) {}
    }
    final window = _activeWindow;
    if (window != null && !window.isClosed) {
      try {
        merged.addAll(await window.getAllCookies());
      } catch (_) {}
    }
    if (merged.isNotEmpty) {
      mergeCookies(merged);
      return true;
    }

    if (!allowLazyProfileStart ||
        _disposed ||
        !settingsService.settings.builtInBrowserEnabled ||
        _hydratedFromPersistedProfile ||
        _cdpEngine.isRunning ||
        !_hasPersistedBuiltInProfile()) {
      return false;
    }

    final inflight = _profileCookieHydrationFuture;
    if (inflight != null) {
      return inflight;
    }

    final future = _hydrateCookiesFromPersistedProfile();
    _profileCookieHydrationFuture = future;
    try {
      return await future;
    } finally {
      if (identical(_profileCookieHydrationFuture, future)) {
        _profileCookieHydrationFuture = null;
      }
    }
  }

  Future<bool> _hydrateCookiesFromPersistedProfile() async {
    _hydratedFromPersistedProfile = true;
    try {
      final endpoint = await _cdpEngine.ensureRunning(
        timeout: const Duration(seconds: 6),
      );
      if (endpoint == null || _disposed) return false;
      final profileCookies = await _cdpEngine.getAllCookies();
      if (profileCookies.isNotEmpty) {
        mergeCookies(profileCookies);
        return true;
      }
    } catch (_) {}
    return false;
  }

  /// Performs a bounded, session-authenticated HTTP GET for [uri], attaching
  /// matching built-in browser / CDP cookies (`Cookie` header) and cleanly
  /// identifying login walls or anti-bot challenges without bypassing them.
  ///
  /// When the target requires authentication (or is a self-hosted site alias),
  /// Polyglot automatically pulls cookies from the Built-in Browser session —
  /// including lazily hydrating from the persisted `browser_profile` on disk
  /// so previews work immediately after restart without opening the Browser tab.
  Future<BrowserFetchResult> fetchWithSession(
    Uri uri, {
    Duration timeout = const Duration(seconds: 7),
    int maxBytes = 256 * 1024,
    bool retryWithBuiltInProfileOnNotFound = false,
  }) async {
    if (isDomainBlocked(uri)) {
      return BrowserFetchResult(
        requestedUri: uri,
        finalUri: uri,
        statusCode: 0,
        body: '',
        usedAuthCookies: false,
        error: 'Blocked by browser domain denylist.',
      );
    }

    var syncedBuiltInThisCall = false;
    // 1. Pull fresh cookies from an already-running Built-in Browser if needed.
    if (!hasSessionForUri(uri) && _hasActiveBuiltInBrowserInstance()) {
      syncedBuiltInThisCall = true;
      await _syncCookiesFromBuiltInBrowser(allowLazyProfileStart: false);
    }

    // 2. Refresh cookies from external CDP on demand when enabled.
    if (settingsService.settings.cdpAttachEnabled && !hasSessionForUri(uri)) {
      try {
        final cdpCookies = await _cdpBridge.fetchCookies(
          settingsService.settings.cdpEndpointUrl,
          targetUri: uri,
          timeout: const Duration(seconds: 2),
        );
        if (cdpCookies.isNotEmpty) {
          mergeCookies(cdpCookies);
        }
      } catch (_) {}
    }

    // 3. For configured self-hosted domain aliases (e.g. internal GitLab/Jira),
    // hydrate cookies from the persisted Built-in Browser profile before the
    // first request to avoid a wasted unauthenticated round-trip.
    if (!hasSessionForUri(uri) &&
        settingsService.settings.resolveAliasedWebChipPresetId(uri) != null) {
      syncedBuiltInThisCall = true;
      await _syncCookiesFromBuiltInBrowser(allowLazyProfileStart: true);
    }

    var result = await _performFetch(uri, timeout: timeout, maxBytes: maxBytes);

    // 4. If an unauthenticated fetch hit a login wall (or a private API 404),
    // lazily sync from the Built-in Browser / persisted profile and retry once.
    final shouldRetryWithBuiltInSession =
        result.looksLikeLoginWall ||
        (retryWithBuiltInProfileOnNotFound &&
            !result.usedAuthCookies &&
            result.statusCode == 404);
    if (shouldRetryWithBuiltInSession) {
      final previousCookieHeader = cookieHeaderForUri(uri);
      final canTryLazyHydration =
          !syncedBuiltInThisCall ||
          (!_hydratedFromPersistedProfile && !_cdpEngine.isRunning);
      if (canTryLazyHydration) {
        await _syncCookiesFromBuiltInBrowser(allowLazyProfileStart: true);
        final updatedCookieHeader = cookieHeaderForUri(uri);
        if (updatedCookieHeader != null &&
            updatedCookieHeader.isNotEmpty &&
            updatedCookieHeader != previousCookieHeader) {
          result = await _performFetch(
            uri,
            timeout: timeout,
            maxBytes: maxBytes,
          );
        }
      }
    }

    return result;
  }

  Future<BrowserFetchResult> _performFetch(
    Uri uri, {
    required Duration timeout,
    required int maxBytes,
  }) async {
    final matching = cookiesForUri(uri);
    final cookieHeader = cookieHeaderForUri(uri);
    final usedAuth = cookieHeader != null && cookieHeader.isNotEmpty;
    final authSource = usedAuth
        ? (matching.any((c) => c.source == 'cdp')
              ? 'Edge/Chrome CDP'
              : 'Built-in Browser')
        : null;

    final headers = <String, String>{
      'User-Agent':
          'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
          '(KHTML, like Gecko) Polyglot/1.0 Chrome/144.0.0.0 Safari/537.36',
      'Accept': 'text/html,application/xhtml+xml,application/json;q=0.9,*/*;q=0.8',
      'Accept-Language': 'en-US,en;q=0.9',
      if (usedAuth) 'Cookie': cookieHeader,
    };

    final customFetcher = httpFetcher;
    if (customFetcher != null) {
      final raw = await customFetcher(uri, headers);
      return BrowserFetchResult(
        requestedUri: raw.requestedUri,
        finalUri: raw.finalUri,
        statusCode: raw.statusCode,
        body: raw.body,
        contentType: raw.contentType,
        usedAuthCookies: usedAuth || raw.usedAuthCookies,
        authSourceLabel: raw.authSourceLabel ?? authSource,
        looksLikeLoginWall:
            raw.looksLikeLoginWall ||
            _detectLoginWall(raw.statusCode, raw.finalUri, raw.body),
        looksLikeBotChallenge:
            raw.looksLikeBotChallenge || _detectBotChallenge(raw.statusCode, raw.body),
        error: raw.error,
      );
    }

    final s = settingsService.settings;
    final client = PolyglotHttpClient.create(
      connectionTimeout: timeout,
      applyProxy:
          s.proxyMode != AppProxyMode.direct &&
          (!s.proxyEnabled || s.proxyApplyToBuiltInBrowser),
      bypassDomains: s.builtInBrowserProxyBypassDomains,
    );
    try {
      var currentUri = uri;
      HttpClientResponse? response;
      for (var hop = 0; hop < 4; hop++) {
        final req = await client.getUrl(currentUri).timeout(timeout);
        req.followRedirects = false;
        headers.forEach((k, v) {
          if (k == 'Cookie') {
            final hopCookie = cookieHeaderForUri(currentUri);
            if (hopCookie != null && hopCookie.isNotEmpty) {
              req.headers.set(k, hopCookie);
            }
          } else {
            req.headers.set(k, v);
          }
        });
        response = await req.close().timeout(timeout);
        if (response.isRedirect) {
          final loc = response.headers.value(HttpHeaders.locationHeader);
          await response.drain<void>();
          if (loc == null || loc.isEmpty) break;
          currentUri = currentUri.resolve(loc);
          continue;
        }
        break;
      }

      if (response == null) {
        return BrowserFetchResult(
          requestedUri: uri,
          finalUri: currentUri,
          statusCode: 0,
          body: '',
          usedAuthCookies: usedAuth,
          authSourceLabel: authSource,
          error: 'No HTTP response received.',
        );
      }

      final chunks = <int>[];
      await for (final chunk in response.timeout(timeout)) {
        final remaining = maxBytes - chunks.length;
        if (remaining <= 0) break;
        if (chunk.length <= remaining) {
          chunks.addAll(chunk);
        } else {
          chunks.addAll(chunk.sublist(0, remaining));
          break;
        }
      }
      final body = utf8.decode(chunks, allowMalformed: true);
      final status = response.statusCode;
      final contentType = response.headers.contentType?.mimeType;
      return BrowserFetchResult(
        requestedUri: uri,
        finalUri: currentUri,
        statusCode: status,
        body: body,
        contentType: contentType,
        usedAuthCookies: usedAuth,
        authSourceLabel: authSource,
        looksLikeLoginWall: _detectLoginWall(status, currentUri, body),
        looksLikeBotChallenge: _detectBotChallenge(status, body),
      );
    } catch (error) {
      return BrowserFetchResult(
        requestedUri: uri,
        finalUri: uri,
        statusCode: 0,
        body: '',
        usedAuthCookies: usedAuth,
        authSourceLabel: authSource,
        error: '$error',
      );
    } finally {
      client.close(force: true);
    }
  }

  /// Searches consented imported bookmarks and history by case-insensitive substring.
  List<Map<String, Object?>> searchImportedEntries(
    String query, {
    int limit = 15,
  }) {
    final needle = query.trim().toLowerCase();
    final matches = <Map<String, Object?>>[];
    for (final b in importedBookmarks) {
      if (needle.isEmpty ||
          b.title.toLowerCase().contains(needle) ||
          b.url.toLowerCase().contains(needle)) {
        matches.add(<String, Object?>{
          'kind': 'bookmark',
          'title': b.title,
          'url': b.url,
          'folder': b.folderPath,
          'browser': b.sourceBrowser.displayName,
        });
        if (matches.length >= limit) return matches;
      }
    }
    for (final h in importedHistory) {
      if (needle.isEmpty ||
          h.title.toLowerCase().contains(needle) ||
          h.url.toLowerCase().contains(needle)) {
        matches.add(<String, Object?>{
          'kind': 'history',
          'title': h.title,
          'url': h.url,
          'visitCount': h.visitCount,
          if (h.lastVisited != null)
            'lastVisited': h.lastVisited!.toIso8601String(),
          'browser': h.sourceBrowser.displayName,
        });
        if (matches.length >= limit) return matches;
      }
    }
    return matches;
  }

  static bool _detectLoginWall(int statusCode, Uri finalUri, String body) {
    if (statusCode == 401 || statusCode == 403) return true;
    final host = finalUri.host.toLowerCase();
    final path = finalUri.path.toLowerCase();
    if (host == 'accounts.google.com' ||
        host == 'login.microsoftonline.com' ||
        host == 'login.live.com' ||
        path.startsWith('/login') ||
        path.startsWith('/signin') ||
        path.startsWith('/sign_in') ||
        path.startsWith('/sign-in') ||
        path.startsWith('/session') ||
        path.contains('/users/sign_in') ||
        path.contains('/auth/login') ||
        path.contains('/oauth/authorize')) {
      return true;
    }
    final lower = body.length > 4096
        ? body.substring(0, 4096).toLowerCase()
        : body.toLowerCase();
    if (lower.contains('sign in to continue') ||
        lower.contains('log in to continue') ||
        lower.contains('type="password"')) {
      return true;
    }
    final headSlice = body.length > 16384 ? body.substring(0, 16384) : body;
    final titleMatch = RegExp(
      r'<title[^>]*>([\s\S]*?)</title>',
      caseSensitive: false,
    ).firstMatch(headSlice);
    if (titleMatch != null) {
      final normalizedTitle = titleMatch
          .group(1)!
          .replaceAll(RegExp(r'\s+'), ' ')
          .trim()
          .toLowerCase();
      if (RegExp(r'^(sign\s*in|log\s*in)\b').hasMatch(normalizedTitle)) {
        return true;
      }
    }
    return false;
  }

  static bool _detectBotChallenge(int statusCode, String body) {
    final lower = body.length > 4096 ? body.substring(0, 4096).toLowerCase() : body.toLowerCase();
    return (statusCode == 403 || statusCode == 503) &&
        (lower.contains('just a moment...') ||
            lower.contains('cf-turnstile') ||
            lower.contains('g-recaptcha') ||
            lower.contains('hcaptcha'));
  }

  // --------------------------------------------------------------------------
  // BrowserMcpDelegate implementation
  // --------------------------------------------------------------------------

  Future<Object?> _evalOnActiveWebView(String script) async {
    final docked = _dockedController;
    if (docked != null) {
      return docked.evaluateJavaScript(script);
    }
    if (isUsingEmbeddedCef) {
      return _cefEngine.runWithMcpActivity(() => _cefEngine.evaluateJavaScript(script));
    }
    if (_cdpEngine.isRunning) {
      return _cdpEngine.evaluateJavaScript(script);
    }
    final window = _activeWindow;
    if (window != null && !window.isClosed) {
      return window.evaluateJavaScript(script);
    }
    return null;
  }

  Map<String, Object?>? _decodeJsJsonResult(Object? raw) {
    if (raw is Map<Object?, Object?>) {
      return raw.map((k, v) => MapEntry('$k', v));
    }
    if (raw is String && raw.isNotEmpty) {
      try {
        final first = jsonDecode(raw);
        if (first is Map<Object?, Object?>) {
          return first.map((k, v) => MapEntry('$k', v));
        }
        // WebView2 / WKWebView sometimes JSON-encodes a returned JS string.
        if (first is String && first.isNotEmpty) {
          final second = jsonDecode(first);
          if (second is Map<Object?, Object?>) {
            return second.map((k, v) => MapEntry('$k', v));
          }
        }
      } catch (_) {}
    }
    return null;
  }

  @override
  Future<Map<String, Object?>> getBrowserStatus() async {
    if (isUsingEmbeddedCef) _cefEngine.touchActivity();
    return <String, Object?>{
    'ok': true,
    'builtInBrowserEnabled': settingsService.settings.builtInBrowserEnabled,
    'isDockedOpen': isDockedAttached,
    'isWindowOpen': isWindowOpen,
    'activeUrl': activeUrl,
    'activeTitle': activeTitle,
    'dockedCdpPort': dockedCdpPort,
    'engineKind': isUsingEmbeddedCef ? 'cef' : 'cdp',
    'tabCount': openTabs.length,
    'tabs': openTabs.map((t) => t.toJson()).toList(growable: false),
    'browserMcpProvider': settingsService.settings.browserMcpProvider.wireValue,
    'authenticatedDomains': authenticatedDomains,
    'cdpAttachEnabled': settingsService.settings.cdpAttachEnabled,
    'cdpConnected': _lastCdpProbe?.connected ?? false,
    'importConsentGranted': settingsService.settings.browserImportConsentGranted,
    'importedBookmarksCount': importedBookmarks.length,
    'importedHistoryCount': importedHistory.length,
    };
  }

  @override
  Future<Map<String, Object?>> mcpOpenUrl(String url) async {
    final ok = await _cefEngine.runWithMcpActivity(() => openUrl(url));
    return <String, Object?>{
      'ok': ok,
      'url': url,
      'mode': isDockedAttached || hasDockedHost ? 'docked' : 'popup',
      if (!ok && _lastError != null) 'error': _lastError,
    };
  }

  @override
  Future<Map<String, Object?>> readPage({String? url}) async {
    final targetUri = url != null ? Uri.tryParse(url) : null;
    if (targetUri != null && isDomainBlocked(targetUri)) {
      return <String, Object?>{
        'ok': false,
        'error': 'Blocked by browser domain denylist: ${targetUri.host}',
      };
    }

    // Prefer reading live rendered DOM when targeting the active page (supports
    // JS-rendered SPAs such as Linear, Notion, Figma, GitHub, X).
    final activeNormalized = activeUrl?.trim();
    final sameAsActive =
        url == null ||
        (activeNormalized != null && activeNormalized == url.trim());

    if (isAnyBrowserOpen && sameAsActive) {
      try {
        final raw = await _evalOnActiveWebView(
          'JSON.stringify({title: document.title || "", url: location.href, '
          'text: (document.body ? document.body.innerText : "").slice(0, 6000)})',
        );
        final parsed = _decodeJsJsonResult(raw);
        if (parsed != null) {
          return <String, Object?>{
            'ok': true,
            'source': isDockedAttached ? 'docked_dom' : 'popup_dom',
            ...parsed,
          };
        }
      } catch (_) {}
    }

    final target = url ?? activeUrl;
    if (target == null || target.isEmpty) {
      return const <String, Object?>{
        'ok': false,
        'error': 'No active browser page open and no url provided.',
      };
    }
    final uri = Uri.tryParse(target);
    if (uri == null) {
      return <String, Object?>{'ok': false, 'error': 'Invalid URL: $target'};
    }
    final fetched = await fetchWithSession(uri);
    final strippedText = fetched.body
        .replaceAll(RegExp(r'<script[\s\S]*?</script>', caseSensitive: false), ' ')
        .replaceAll(RegExp(r'<style[\s\S]*?</style>', caseSensitive: false), ' ')
        .replaceAll(RegExp(r'<[^>]+>'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    final excerpt = strippedText.length > 4000
        ? '${strippedText.substring(0, 4000)}…'
        : strippedText;
    return <String, Object?>{
      'ok': fetched.isOk && !fetched.looksLikeBotChallenge,
      'url': fetched.finalUri.toString(),
      'statusCode': fetched.statusCode,
      'usedAuthCookies': fetched.usedAuthCookies,
      'authSource': fetched.authSourceLabel,
      'requiresSignIn': fetched.looksLikeLoginWall,
      'botChallenge': fetched.looksLikeBotChallenge,
      'excerpt': excerpt,
      if (fetched.error != null) 'error': fetched.error,
    };
  }

  @override
  Future<Map<String, Object?>> snapshotPage({int maxElements = 60}) async {
    if (!isAnyBrowserOpen) {
      return const <String, Object?>{
        'ok': false,
        'error': 'No active built-in browser tab open. Call browser_open first.',
      };
    }
    final cap = maxElements.clamp(10, 150);
    final script = '''
(() => {
  const sel = 'a[href],button,input,textarea,select,[role="button"],[role="link"],[role="tab"],[contenteditable="true"],h1,h2';
  const nodes = Array.from(document.querySelectorAll(sel));
  const out = [];
  let idx = 0;
  for (const el of nodes) {
    if (out.length >= $cap) break;
    const rect = el.getBoundingClientRect();
    if (rect.width <= 0 || rect.height <= 0) continue;
    const style = window.getComputedStyle(el);
    if (style.visibility === 'hidden' || style.display === 'none') continue;
    idx += 1;
    const ref = 'e' + idx;
    el.setAttribute('data-polyglot-ref', ref);
    const label = (el.getAttribute('aria-label') || el.innerText || el.getAttribute('placeholder') || el.getAttribute('title') || '').replace(/\\s+/g, ' ').trim().slice(0, 100);
    const item = { ref, tag: el.tagName.toLowerCase(), label };
    const role = el.getAttribute('role');
    if (role) item.role = role;
    if (el.tagName === 'A' && el.href) item.href = el.href.slice(0, 180);
    if (el.tagName === 'INPUT' || el.tagName === 'TEXTAREA' || el.tagName === 'SELECT') {
      item.type = el.type || el.tagName.toLowerCase();
      if (el.placeholder) item.placeholder = el.placeholder.slice(0, 60);
      if (el.type !== 'password' && el.value) item.value = String(el.value).slice(0, 80);
    }
    out.push(item);
  }
  return JSON.stringify({ ok: true, url: location.href, title: document.title || '', count: out.length, elements: out });
})()
''';
    try {
      final raw = await _evalOnActiveWebView(script);
      final parsed = _decodeJsJsonResult(raw);
      if (parsed != null) return parsed;
    } catch (error) {
      return <String, Object?>{'ok': false, 'error': 'Snapshot failed: $error'};
    }
    return const <String, Object?>{
      'ok': false,
      'error': 'Browser did not return a valid DOM snapshot.',
    };
  }

  @override
  Future<Map<String, Object?>> clickElement({
    String? ref,
    String? selector,
    String? text,
  }) async {
    if (!isAnyBrowserOpen) {
      return const <String, Object?>{
        'ok': false,
        'error': 'No active built-in browser tab open. Call browser_open first.',
      };
    }
    if ((ref == null || ref.isEmpty) &&
        (selector == null || selector.isEmpty) &&
        (text == null || text.isEmpty)) {
      return const <String, Object?>{
        'ok': false,
        'error': 'Provide at least one of ref, selector, or text.',
      };
    }
    final refJson = jsonEncode(ref ?? '');
    final selJson = jsonEncode(selector ?? '');
    final textJson = jsonEncode(text ?? '');
    final script = '''
(() => {
  const ref = $refJson, sel = $selJson, needle = ($textJson).toLowerCase();
  let el = null;
  if (ref) el = document.querySelector('[data-polyglot-ref="' + ref.replace(/"/g, '') + '"]');
  if (!el && sel) { try { el = document.querySelector(sel); } catch (_) {} }
  if (!el && needle) {
    const cands = Array.from(document.querySelectorAll('a,button,[role="button"],[role="link"],input[type="submit"]'));
    el = cands.find(n => ((n.innerText || n.getAttribute('aria-label') || n.value || '').toLowerCase()).includes(needle));
  }
  if (!el) return JSON.stringify({ ok: false, error: 'Matching element not found.' });
  el.scrollIntoView({ behavior: 'instant', block: 'center' });
  el.click();
  return JSON.stringify({
    ok: true,
    tag: el.tagName.toLowerCase(),
    label: (el.innerText || el.getAttribute('aria-label') || '').replace(/\\s+/g, ' ').trim().slice(0, 100),
    url: location.href
  });
})()
''';
    try {
      final raw = await _evalOnActiveWebView(script);
      final parsed = _decodeJsJsonResult(raw);
      if (parsed != null) {
        if (parsed['ok'] == true) scheduleAutoCookieSync();
        return parsed;
      }
    } catch (error) {
      return <String, Object?>{'ok': false, 'error': 'Click failed: $error'};
    }
    return const <String, Object?>{'ok': false, 'error': 'Click returned no result.'};
  }

  @override
  Future<Map<String, Object?>> typeIntoElement({
    required String text,
    String? ref,
    String? selector,
    bool clearFirst = true,
    bool submit = false,
  }) async {
    if (!isAnyBrowserOpen) {
      return const <String, Object?>{
        'ok': false,
        'error': 'No active built-in browser tab open. Call browser_open first.',
      };
    }
    final refJson = jsonEncode(ref ?? '');
    final selJson = jsonEncode(selector ?? '');
    final textJson = jsonEncode(text);
    final script = '''
(() => {
  const ref = $refJson, sel = $selJson, val = $textJson, clearFirst = $clearFirst, submit = $submit;
  let el = null;
  if (ref) el = document.querySelector('[data-polyglot-ref="' + ref.replace(/"/g, '') + '"]');
  if (!el && sel) { try { el = document.querySelector(sel); } catch (_) {} }
  if (!el) el = document.activeElement;
  if (!el || el === document.body) return JSON.stringify({ ok: false, error: 'Target input element not found.' });
  el.scrollIntoView({ behavior: 'instant', block: 'center' });
  el.focus();
  if (el.isContentEditable) {
    el.textContent = clearFirst ? val : (el.textContent + val);
    el.dispatchEvent(new Event('input', { bubbles: true }));
  } else {
    const next = clearFirst ? val : ((el.value || '') + val);
    const proto = el.tagName === 'TEXTAREA' ? window.HTMLTextAreaElement.prototype : window.HTMLInputElement.prototype;
    const setter = Object.getOwnPropertyDescriptor(proto, 'value')?.set;
    if (setter) setter.call(el, next); else el.value = next;
    el.dispatchEvent(new Event('input', { bubbles: true }));
    el.dispatchEvent(new Event('change', { bubbles: true }));
  }
  if (submit) {
    el.dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', code: 'Enter', keyCode: 13, bubbles: true }));
    el.dispatchEvent(new KeyboardEvent('keyup', { key: 'Enter', code: 'Enter', keyCode: 13, bubbles: true }));
    if (el.form && typeof el.form.requestSubmit === 'function') { el.form.requestSubmit(); }
  }
  return JSON.stringify({ ok: true, tag: el.tagName.toLowerCase(), submitted: submit, url: location.href });
})()
''';
    try {
      final raw = await _evalOnActiveWebView(script);
      final parsed = _decodeJsJsonResult(raw);
      if (parsed != null) return parsed;
    } catch (error) {
      return <String, Object?>{'ok': false, 'error': 'Type failed: $error'};
    }
    return const <String, Object?>{'ok': false, 'error': 'Type returned no result.'};
  }

  @override
  Future<Map<String, Object?>> scrollPage({
    required String direction,
    int pixels = 640,
  }) async {
    if (!isAnyBrowserOpen) {
      return const <String, Object?>{
        'ok': false,
        'error': 'No active built-in browser tab open.',
      };
    }
    final dir = direction.trim().toLowerCase();
    final expr = switch (dir) {
      'up' => 'window.scrollBy(0, -$pixels)',
      'top' => 'window.scrollTo(0, 0)',
      'bottom' => 'window.scrollTo(0, document.body.scrollHeight)',
      _ => 'window.scrollBy(0, $pixels)',
    };
    final script =
        '(() => { $expr; return JSON.stringify({ ok: true, direction: ${jsonEncode(dir)}, scrollY: Math.round(window.scrollY), scrollHeight: document.body ? document.body.scrollHeight : 0 }); })()';
    try {
      final raw = await _evalOnActiveWebView(script);
      final parsed = _decodeJsJsonResult(raw);
      if (parsed != null) return parsed;
    } catch (error) {
      return <String, Object?>{'ok': false, 'error': 'Scroll failed: $error'};
    }
    return const <String, Object?>{'ok': true};
  }

  @override
  Future<Map<String, Object?>> navigateHistory(String action) async {
    if (!isAnyBrowserOpen) {
      return const <String, Object?>{
        'ok': false,
        'error': 'No active built-in browser tab open.',
      };
    }
    final act = action.trim().toLowerCase();
    final docked = _dockedController;
    try {
      if (docked != null) {
        switch (act) {
          case 'back':
            await docked.goBack();
          case 'forward':
            await docked.goForward();
          default:
            await docked.reload();
        }
      } else if (isUsingEmbeddedCef) {
        await _cefEngine.runWithMcpActivity(() => switch (act) {
          'back' => _cefEngine.goBack(),
          'forward' => _cefEngine.goForward(),
          _ => _cefEngine.reload(),
        });
      } else if (_cdpEngine.isRunning) {
        switch (act) {
          case 'back':
            await _cdpEngine.goBack();
          case 'forward':
            await _cdpEngine.goForward();
          default:
            await _cdpEngine.reload();
        }
      } else {
        final js = switch (act) {
          'back' => 'history.back()',
          'forward' => 'history.forward()',
          _ => 'location.reload()',
        };
        await _evalOnActiveWebView(js);
      }
      return <String, Object?>{'ok': true, 'action': act, 'url': activeUrl};
    } catch (error) {
      return <String, Object?>{'ok': false, 'error': 'Navigation failed: $error'};
    }
  }

  @override
  Future<Map<String, Object?>> captureScreenshot() async {
    final docked = _dockedController;
    try {
      final Uint8List? bytes;
      final String? shotUrl;
      final String? shotTitle;
      if (docked != null) {
        bytes = await docked.takeScreenshot();
        shotUrl = docked.currentUrl;
        shotTitle = docked.currentTitle;
      } else if (isUsingEmbeddedCef) {
        bytes = await _cefEngine.runWithMcpActivity(_cefEngine.takeScreenshot);
        shotUrl = _cefEngine.currentUrl;
        shotTitle = _cefEngine.currentTitle;
      } else if (_cdpEngine.isRunning) {
        bytes = await _cdpEngine.takeScreenshot();
        shotUrl = _cdpEngine.currentUrl;
        shotTitle = _cdpEngine.currentTitle;
      } else {
        return const <String, Object?>{
          'ok': false,
          'error':
              'No active side-panel browser tab is open. Call browser_open first.',
        };
      }
      if (bytes == null || bytes.isEmpty) {
        return const <String, Object?>{
          'ok': false,
          'error': 'Docked browser returned an empty screenshot.',
        };
      }
      return <String, Object?>{
        'ok': true,
        'url': shotUrl,
        'title': shotTitle,
        'mimeType': 'image/png',
        'byteSize': bytes.length,
        'imageBase64': base64Encode(bytes),
      };
    } catch (error) {
      return <String, Object?>{
        'ok': false,
        'error': 'Screenshot capture failed: $error',
      };
    }
  }

  @override
  Future<Map<String, Object?>> manageTabs({
    required String action,
    String? url,
    String? tabId,
    int? index,
  }) async {
    final act = action.trim().toLowerCase();
    final docked = _dockedController;
    if (docked != null && !_cefEngine.isRunning && !_cdpEngine.isRunning) {
      // Single-tab fake controller fallback used in unit tests.
      final fakeTab = <String, Object?>{
        'id': 'docked-0',
        'title': docked.currentTitle ?? 'Polyglot Browser',
        'url': docked.currentUrl ?? 'about:blank',
        'active': true,
        'loading': docked.isLoading,
      };
      if (act == 'new' && url != null && url.isNotEmpty) {
        await openUrl(url);
      }
      return <String, Object?>{
        'ok': true,
        'action': act,
        'tabs': <Map<String, Object?>>[fakeTab],
        'activeTabId': 'docked-0',
      };
    }

    if (!_cefEngine.isRunning && !_cdpEngine.isRunning) {
      if (act == 'list') {
        return const <String, Object?>{
          'ok': true,
          'action': 'list',
          'tabs': <Map<String, Object?>>[],
          'activeTabId': null,
        };
      }
      final endpoint = await ensureDockedCdpReady();
      if (endpoint == null) {
        return <String, Object?>{
          'ok': false,
          'error':
              _cdpEngine.lastError ??
              _cefEngine.lastError ??
              'Side-panel browser engine could not start.',
        };
      }
    }

    if (isUsingEmbeddedCef) {
      return _cefEngine.runWithMcpActivity(() async {
      switch (act) {
        case 'list':
          return <String, Object?>{
            'ok': true,
            'action': 'list',
            'activeTabId': _cefEngine.activeTabId,
            'tabs': _cefEngine.tabs.map((t) => t.toJson()).toList(growable: false),
          };
        case 'new':
          final targetUrl = (url != null && url.isNotEmpty) ? url : 'about:blank';
          if (targetUrl != 'about:blank') {
            final parsed = Uri.tryParse(targetUrl);
            if (parsed == null ||
                (parsed.scheme != 'http' && parsed.scheme != 'https')) {
              return const <String, Object?>{
                'ok': false,
                'error': 'Only http and https URLs are supported.',
              };
            }
            if (isDomainBlocked(parsed)) {
              return <String, Object?>{
                'ok': false,
                'error': 'Blocked domain: ${parsed.host}',
              };
            }
          }
          final created = await _cefEngine.newTab(url: targetUrl);
          if (targetUrl != 'about:blank') {
            revealDockedBrowser();
          }
          return <String, Object?>{
            'ok': created != null,
            'action': 'new',
            'activeTabId': _cefEngine.activeTabId,
            if (created != null) 'tab': created.toJson(),
            'tabs': _cefEngine.tabs.map((t) => t.toJson()).toList(growable: false),
          };
        case 'select':
          String? resolvedId = tabId;
          if ((resolvedId == null || resolvedId.isEmpty) && index != null) {
            final list = _cefEngine.tabs;
            if (index >= 0 && index < list.length) {
              resolvedId = list[index].id;
            }
          }
          if (resolvedId == null || resolvedId.isEmpty) {
            return const <String, Object?>{
              'ok': false,
              'error': 'Provide tab_id or a valid 0-based index.',
            };
          }
          final ok = await _cefEngine.selectTab(resolvedId);
          return <String, Object?>{
            'ok': ok,
            'action': 'select',
            'activeTabId': _cefEngine.activeTabId,
            'tabs': _cefEngine.tabs.map((t) => t.toJson()).toList(growable: false),
            if (!ok) 'error': 'Tab not found: $resolvedId',
          };
        case 'close':
          String? resolvedId = tabId;
          if ((resolvedId == null || resolvedId.isEmpty) && index != null) {
            final list = _cefEngine.tabs;
            if (index >= 0 && index < list.length) {
              resolvedId = list[index].id;
            }
          }
          resolvedId ??= _cefEngine.activeTabId;
          if (resolvedId == null || resolvedId.isEmpty) {
            return const <String, Object?>{
              'ok': false,
              'error': 'No tab to close.',
            };
          }
          final ok = await _cefEngine.closeTab(resolvedId);
          return <String, Object?>{
            'ok': ok,
            'action': 'close',
            'activeTabId': _cefEngine.activeTabId,
            'tabs': _cefEngine.tabs.map((t) => t.toJson()).toList(growable: false),
          };
        default:
          return <String, Object?>{
            'ok': false,
            'error': 'Unsupported tab action: $action',
          };
      }
      });
    }

    switch (act) {
      case 'list':
        final list = await _cdpEngine.refreshTabs();
        return <String, Object?>{
          'ok': true,
          'action': 'list',
          'activeTabId': _cdpEngine.activeTabId,
          'tabs': list.map((t) => t.toJson()).toList(growable: false),
        };
      case 'new':
        final targetUrl = (url != null && url.isNotEmpty) ? url : 'about:blank';
        if (targetUrl != 'about:blank') {
          final parsed = Uri.tryParse(targetUrl);
          if (parsed == null ||
              (parsed.scheme != 'http' && parsed.scheme != 'https')) {
            return const <String, Object?>{
              'ok': false,
              'error': 'Only http and https URLs are supported.',
            };
          }
          if (isDomainBlocked(parsed)) {
            return <String, Object?>{
              'ok': false,
              'error': 'Blocked domain: ${parsed.host}',
            };
          }
        }
        final created = await _cdpEngine.newTab(url: targetUrl);
        if (targetUrl != 'about:blank') {
          revealDockedBrowser();
        }
        return <String, Object?>{
          'ok': created != null,
          'action': 'new',
          'activeTabId': _cdpEngine.activeTabId,
          if (created != null) 'tab': created.toJson(),
          'tabs': _cdpEngine.tabs.map((t) => t.toJson()).toList(growable: false),
        };
      case 'select':
        String? resolvedId = tabId;
        if ((resolvedId == null || resolvedId.isEmpty) && index != null) {
          final list = _cdpEngine.tabs;
          if (index >= 0 && index < list.length) {
            resolvedId = list[index].id;
          }
        }
        if (resolvedId == null || resolvedId.isEmpty) {
          return const <String, Object?>{
            'ok': false,
            'error': 'Provide tab_id or a valid 0-based index.',
          };
        }
        final ok = await _cdpEngine.selectTab(resolvedId);
        return <String, Object?>{
          'ok': ok,
          'action': 'select',
          'activeTabId': _cdpEngine.activeTabId,
          'tabs': _cdpEngine.tabs.map((t) => t.toJson()).toList(growable: false),
          if (!ok) 'error': 'Tab not found: $resolvedId',
        };
      case 'close':
        String? resolvedId = tabId;
        if ((resolvedId == null || resolvedId.isEmpty) && index != null) {
          final list = _cdpEngine.tabs;
          if (index >= 0 && index < list.length) {
            resolvedId = list[index].id;
          }
        }
        resolvedId ??= _cdpEngine.activeTabId;
        if (resolvedId == null || resolvedId.isEmpty) {
          return const <String, Object?>{
            'ok': false,
            'error': 'No tab to close.',
          };
        }
        final ok = await _cdpEngine.closeTab(resolvedId);
        return <String, Object?>{
          'ok': ok,
          'action': 'close',
          'activeTabId': _cdpEngine.activeTabId,
          'tabs': _cdpEngine.tabs.map((t) => t.toJson()).toList(growable: false),
        };
      default:
        return <String, Object?>{
          'ok': false,
          'error': 'Unsupported tab action: $action',
        };
    }
  }

  @override
  Future<Map<String, Object?>> searchHistory(
    String query, {
    int limit = 15,
  }) async {
    if (!settingsService.settings.browserImportConsentGranted) {
      return const <String, Object?>{
        'ok': false,
        'error':
            'Edge/Chrome history import consent has not been granted by the user.',
      };
    }
    final results = searchImportedEntries(query, limit: limit);
    return <String, Object?>{
      'ok': true,
      'query': query,
      'count': results.length,
      'results': results,
    };
  }
}
