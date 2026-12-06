import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:desktop_webview_window/desktop_webview_window.dart';
import 'package:flutter/foundation.dart';

import '../infra/app_paths.dart';
import '../infra/cdp_browser_bridge.dart';
import '../infra/chromium_profile_importer.dart';
import '../infra/polyglot_browser_mcp_server.dart';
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
    implements BrowserMcpDelegate {
  BuiltInBrowserService({
    required this.settingsService,
    required this.paths,
    BuiltInBrowserBackend? backend,
    ChromiumProfileImporter? profileImporter,
    CdpBrowserBridge? cdpBridge,
    this.httpFetcher,
  }) : _backend = backend ?? const DesktopWebviewWindowBackend(),
       _importer = profileImporter ?? ChromiumProfileImporter(),
       _cdpBridge = cdpBridge ?? const CdpBrowserBridge();

  final SettingsService settingsService;
  final AppPaths paths;
  final BuiltInBrowserBackend _backend;
  final ChromiumProfileImporter _importer;
  final CdpBrowserBridge _cdpBridge;
  final Future<BrowserFetchResult> Function(
    Uri uri,
    Map<String, String> headers,
  )?
  httpFetcher;

  BuiltInBrowserWindowHandle? _activeWindow;
  bool _isWebviewAvailable = true;
  bool _hasCheckedAvailability = false;
  bool _isDiscoveringProfiles = false;
  bool _isImporting = false;
  bool _isProbingCdp = false;
  String? _lastError;

  List<ChromiumBrowserInstallation> _installations = const [];
  ChromiumProfileImportResult? _lastImport;
  CdpProbeResult? _lastCdpProbe;
  List<BrowserSessionCookie> _cookies = const [];
  DateTime? _cookiesUpdatedAt;

  bool get isWindowOpen => _activeWindow != null && !_activeWindow!.isClosed;
  String? get activeUrl => _activeWindow?.currentUrl;
  String? get activeTitle => _activeWindow?.currentTitle;
  bool get isWebviewAvailable => _isWebviewAvailable;
  bool get hasCheckedAvailability => _hasCheckedAvailability;
  bool get isDiscoveringProfiles => _isDiscoveringProfiles;
  bool get isImporting => _isImporting;
  bool get isProbingCdp => _isProbingCdp;
  String? get lastError => _lastError;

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

  /// Opens or navigates Polyglot's built-in desktop browser window to [rawUrl].
  ///
  /// Automatically synchronizes cookies whenever the user navigates or closes
  /// the window so Interactive Website Chips (`M4-I` Phase 2) immediately pick
  /// up newly signed-in sessions.
  Future<bool> openUrl(String rawUrl, {Brightness? brightness}) async {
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
        unawaited(syncCookiesFromActiveWindow());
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
      unawaited(syncCookiesFromActiveWindow());
      notifyListeners();
      return true;
    } catch (error) {
      _lastError = 'Could not launch built-in browser: $error';
      notifyListeners();
      return false;
    }
  }

  /// Syncs cookies from the active built-in browser window (and optionally CDP).
  Future<int> syncCookiesFromActiveWindow() async {
    final merged = <BrowserSessionCookie>[];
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

  /// Performs a bounded, session-authenticated HTTP GET for [uri], attaching
  /// matching built-in browser / CDP cookies (`Cookie` header) and cleanly
  /// identifying login walls or anti-bot challenges without bypassing them.
  Future<BrowserFetchResult> fetchWithSession(
    Uri uri, {
    Duration timeout = const Duration(seconds: 7),
    int maxBytes = 256 * 1024,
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

    // Refresh cookies from CDP on demand when enabled and none are cached yet.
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

    final client = HttpClient()..connectionTimeout = timeout;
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
        path.startsWith('/session')) {
      return true;
    }
    final lower = body.length > 4096 ? body.substring(0, 4096).toLowerCase() : body.toLowerCase();
    return lower.contains('sign in to continue') ||
        lower.contains('log in to continue') ||
        lower.contains('type="password"');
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

  @override
  Future<Map<String, Object?>> getBrowserStatus() async => <String, Object?>{
    'ok': true,
    'builtInBrowserEnabled': settingsService.settings.builtInBrowserEnabled,
    'isWindowOpen': isWindowOpen,
    'activeUrl': activeUrl,
    'activeTitle': activeTitle,
    'authenticatedDomains': authenticatedDomains,
    'cdpAttachEnabled': settingsService.settings.cdpAttachEnabled,
    'cdpConnected': _lastCdpProbe?.connected ?? false,
    'importConsentGranted': settingsService.settings.browserImportConsentGranted,
    'importedBookmarksCount': importedBookmarks.length,
    'importedHistoryCount': importedHistory.length,
  };

  @override
  Future<Map<String, Object?>> mcpOpenUrl(String url) async {
    final ok = await openUrl(url);
    return <String, Object?>{
      'ok': ok,
      'url': url,
      if (!ok && _lastError != null) 'error': _lastError,
    };
  }

  @override
  Future<Map<String, Object?>> readPage({String? url}) async {
    if (url == null && _activeWindow != null && !_activeWindow!.isClosed) {
      try {
        final raw = await _activeWindow!.evaluateJavaScript(
          'JSON.stringify({title: document.title, url: location.href, '
          'text: (document.body ? document.body.innerText : "").slice(0, 4000)})',
        );
        if (raw is String && raw.isNotEmpty) {
          final parsed = jsonDecode(raw);
          if (parsed is Map<String, Object?>) {
            return <String, Object?>{'ok': true, ...parsed};
          }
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
