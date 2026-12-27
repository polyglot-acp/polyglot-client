import 'dart:async';
import 'dart:convert';
import 'dart:io';

// ignore: depend_on_referenced_packages
import 'package:fake_async/fake_async.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot/infra/app_paths.dart';
import 'package:polyglot/infra/cef_browser_engine.dart';
import 'package:polyglot/infra/json_store.dart';
import 'package:polyglot/infra/managed_cdp_browser.dart';
import 'package:polyglot/l10n/l10n.dart';
import 'package:polyglot/services/app_settings.dart';
import 'package:polyglot/services/built_in_browser_service.dart';
import 'package:polyglot/ui/design/polyglot_theme.dart';
import 'package:polyglot/ui/features/browser/docked_browser_tab.dart';

final class _FakeCefTabHandle implements CefTabHandle {
  _FakeCefTabHandle(
    this.tag, {
    this.nativeBrowserId,
    bool initiallyReady = false,
    this.onInitialize,
    this.onEvaluateJs,
  }) : _ready = ValueNotifier<bool>(initiallyReady);

  final String tag;
  @override
  final int? nativeBrowserId;
  final Future<void> Function(String url)? onInitialize;
  final Future<Object?> Function(String script, String? currentUrl)? onEvaluateJs;
  final ValueNotifier<bool> _ready;
  CefTabCallbacks callbacks = const CefTabCallbacks();
  final List<String> loadedUrls = <String>[];
  int initializeCalls = 0;
  int goBackCalls = 0;
  int goForwardCalls = 0;
  int reloadCalls = 0;
  final List<bool> focusCalls = <bool>[];
  bool disposed = false;

  @override
  ValueListenable<bool> get readyListenable => _ready;

  @override
  Widget buildWidget() => ColoredBox(
    key: ValueKey<String>('fake-cef-texture:$tag'),
    color: Colors.black,
    child: Center(child: Text('CEF:$tag')),
  );

  @override
  void setCallbacks(CefTabCallbacks cb) {
    callbacks = cb;
  }

  @override
  Future<void> initialize(String url) async {
    initializeCalls += 1;
    if (onInitialize != null) {
      await onInitialize!(url);
    }
    loadedUrls.add(url);
    _ready.value = true;
    callbacks.onUrlChanged?.call(url);
    if (url.startsWith('http')) {
      callbacks.onLoadEnd?.call(url);
    }
  }

  @override
  Future<void> loadUrl(String url) async {
    loadedUrls.add(url);
    callbacks.onLoadStart?.call(url);
    callbacks.onUrlChanged?.call(url);
    callbacks.onLoadEnd?.call(url);
  }

  @override
  Future<void> goBack() async => goBackCalls += 1;

  @override
  Future<void> goForward() async => goForwardCalls += 1;

  @override
  Future<void> reload() async => reloadCalls += 1;

  @override
  Future<void> setClientFocus(bool focused) async => focusCalls.add(focused);

  @override
  Future<Object?> evaluateJavascript(String script) async {
    if (onEvaluateJs != null) {
      return onEvaluateJs!(
        script,
        loadedUrls.isNotEmpty ? loadedUrls.last : null,
      );
    }
    return 'eval:$tag:$script';
  }

  @override
  Future<void> dispose() async {
    disposed = true;
    _ready.dispose();
  }
}

final class _FakeCefRuntimeAdapter implements CefRuntimeAdapter {
  _FakeCefRuntimeAdapter({
    this.throwMissingPlugin = false,
    this.initError,
    this.supportsIdleShutdown = true,
    this.onQuit,
    this.onTabInitialize,
    this.onEvaluateJs,
  });

  final bool throwMissingPlugin;
  Object? initError;
  @override
  final bool supportsIdleShutdown;
  Future<void> Function()? onQuit;
  Future<void> Function(String url, int tabSeq)? onTabInitialize;
  Future<Object?> Function(String script, String? currentUrl)? onEvaluateJs;
  int initCalls = 0;
  int? lastPort;
  String? lastRootCachePath;
  String? lastProxyServer;
  String? lastProxyBypassList;
  bool lastNoProxyServer = false;
  bool lastAllowRemoteOrigins = false;
  bool quitCalled = false;
  int quitCalls = 0;
  final List<bool> visibilityCalls = <bool>[];
  final List<_FakeCefTabHandle> createdTabs = <_FakeCefTabHandle>[];
  void Function(CefTabHandle tab, String initialUrl)? onPopupTabCreated;
  void Function(int nativeBrowserId)? onBrowserClosed;
  void Function(int exitCode)? onHostExited;

  @override
  void setPopupLifecycleHandlers({
    void Function(CefTabHandle tab, String initialUrl)? onPopupTabCreated,
    void Function(int nativeBrowserId)? onBrowserClosed,
  }) {
    this.onPopupTabCreated = onPopupTabCreated;
    this.onBrowserClosed = onBrowserClosed;
  }

  @override
  Future<void> setVisible(bool visible) async {
    visibilityCalls.add(visible);
  }

  @override
  void setHostLifecycleHandlers({
    void Function(int exitCode)? onHostExited,
  }) {
    this.onHostExited = onHostExited;
  }

  @override
  Future<void> initialize({
    String? userAgent,
    String? rootCachePath,
    int? remoteDebuggingPort,
    String? proxyServer,
    String? proxyBypassList,
    bool noProxyServer = false,
    bool allowRemoteOrigins = true,
  }) async {
    initCalls += 1;
    if (throwMissingPlugin) {
      throw MissingPluginException('No implementation found for webview_cef');
    }
    if (initError != null) {
      throw initError!;
    }
    lastRootCachePath = rootCachePath;
    lastPort = remoteDebuggingPort;
    lastProxyServer = proxyServer;
    lastProxyBypassList = proxyBypassList;
    lastNoProxyServer = noProxyServer;
    lastAllowRemoteOrigins = allowRemoteOrigins;
  }

  @override
  CefTabHandle createTab() {
    final seq = createdTabs.length + 1;
    final handle = _FakeCefTabHandle(
      't$seq',
      onInitialize: onTabInitialize == null
          ? null
          : (url) => onTabInitialize!(url, seq),
      onEvaluateJs: onEvaluateJs,
    );
    createdTabs.add(handle);
    return handle;
  }

  @override
  Future<void> quit() async {
    quitCalled = true;
    quitCalls += 1;
    if (onQuit != null) {
      await onQuit!();
    }
  }
}

final class _CefLifecycleHarness {
  _CefLifecycleHarness({
    required this.tmpDir,
    required this.runtime,
    required this.settings,
    required this.engine,
    required this.service,
  });

  final Directory tmpDir;
  final _FakeCefRuntimeAdapter runtime;
  final SettingsService settings;
  final CefBrowserEngine engine;
  final BuiltInBrowserService service;
  bool _disposed = false;

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    service.dispose();
    settings.dispose();
    if (tmpDir.existsSync()) {
      tmpDir.deleteSync(recursive: true);
    }
  }
}

_CefLifecycleHarness _createLifecycleHarness({
  required DateTime Function() clock,
  bool supportsIdleShutdown = true,
  Duration idleShutdownTimeout = CefBrowserEngine.defaultIdleShutdownTimeout,
  int port = 9451,
  Future<void> Function()? onQuit,
  Future<void> Function(String url, int tabSeq)? onTabInitialize,
  Future<Object?> Function(String script, String? currentUrl)? onEvaluateJs,
}) {
  final tmp = Directory.systemTemp.createTempSync('pg_cef_lifecycle_');
  final profileDir = Directory(p.join(tmp.path, 'cef_profile'))
    ..createSync(recursive: true);
  final runtime = _FakeCefRuntimeAdapter(
    supportsIdleShutdown: supportsIdleShutdown,
    onQuit: onQuit,
    onTabInitialize: onTabInitialize,
    onEvaluateJs: onEvaluateJs,
  );
  final settings = SettingsService(
    store: JsonStore(filePath: p.join(tmp.path, 'settings.json')),
  );
  final engine = CefBrowserEngine(
    userDataDir: profileDir.path,
    runtimeAdapter: runtime,
    supportedOverride: true,
    idleShutdownTimeout: idleShutdownTimeout,
    clock: clock,
    portPicker: (_) async => port,
  );
  final service = BuiltInBrowserService(
    settingsService: settings,
    paths: AppPaths(appDataDir: tmp.path),
    cefEngine: engine,
  );
  final harness = _CefLifecycleHarness(
    tmpDir: tmp,
    runtime: runtime,
    settings: settings,
    engine: engine,
    service: service,
  );
  addTearDown(harness.dispose);
  return harness;
}

void main() {
  group('CefBrowserEngine (embedded 120Hz Chromium + CDP)', () {
    test(
      'initializes CEF with CDP port, persistent cache, normalized proxy & bypass list, manages tabs, popups, and error-page URL preservation',
      () async {
        final tmp = Directory.systemTemp.createTempSync('pg_cef_engine_');
        addTearDown(() {
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });

        final runtime = _FakeCefRuntimeAdapter();
        final liveNavUrls = <String>[];
        var pageFinishedCount = 0;

        final engine = CefBrowserEngine(
          userDataDir: p.join(tmp.path, 'browser_profile'),
          preferredPort: 9444,
          runtimeAdapter: runtime,
          supportedOverride: true,
          proxyConfigProvider: () => const BrowserProxyConfig(
            enabled: true,
            proxyUrl: 'socks5h://127.0.0.1:1080',
            applyToBuiltInBrowser: true,
            bypassDomains: <String>['*.internal.example', 'localhost'],
          ),
          onLiveNavigation: liveNavUrls.add,
          onPageFinished: () => pageFinishedCount += 1,
        );
        addTearDown(engine.dispose);

        final endpoint = await engine.ensureRunning();
        expect(endpoint, isNotNull);
        expect(engine.isRunning, isTrue);
        expect(runtime.initCalls, 1);
        expect(runtime.lastPort, engine.cdpPort);
        expect(runtime.lastRootCachePath, p.join(tmp.path, 'browser_profile'));
        expect(runtime.lastProxyServer, 'socks5://127.0.0.1:1080');
        expect(
          runtime.lastProxyBypassList,
          'localhost;127.0.0.1;[::1];*.internal.example',
        );
        expect(runtime.lastNoProxyServer, isFalse);
        expect(runtime.lastAllowRemoteOrigins, isTrue);
        // Initial about:blank target exists so /json/list is immediately discoverable.
        expect(engine.tabs, hasLength(1));
        expect(engine.currentUrl, 'about:blank');

        // Navigate tab 1 -> records history, emits live navigation & pageFinished.
        expect(await engine.navigate('https://github.com/eicc27/polyglot-client'), isTrue);
        expect(engine.currentUrl, 'https://github.com/eicc27/polyglot-client');
        expect(liveNavUrls, contains('https://github.com/eicc27/polyglot-client'));
        expect(pageFinishedCount, greaterThanOrEqualTo(1));

        // Navigate second URL -> canGoBack becomes true.
        expect(await engine.navigate('https://linear.app/polyglot'), isTrue);
        expect(engine.canGoBack, isTrue);
        await engine.goBack();
        expect(runtime.createdTabs.first.goBackCalls, 1);
        expect(engine.canGoForward, isTrue);

        // Simulate Chrome rendering chrome-error://chromewebdata/ on failed nav:
        // engine must preserve the attempted http(s) URL.
        runtime.createdTabs.first.callbacks.onUrlChanged?.call(
          'chrome-error://chromewebdata/',
        );
        expect(engine.currentUrl, 'https://linear.app/polyglot');

        // Simulate target="_blank" popup request -> spawns a new CEF tab automatically!
        runtime.createdTabs.first.callbacks.onPopupRequested?.call(
          'https://docs.flutter.dev/',
        );
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(engine.tabs, hasLength(2));
        expect(engine.currentUrl, 'https://docs.flutter.dev/');
        expect(runtime.createdTabs, hasLength(2));

        // Switch tabs & close popup tab cleanly.
        final firstTabId = engine.tabs.first.id;
        final popupTabId = engine.tabs.last.id;
        expect(await engine.selectTab(firstTabId), isTrue);
        expect(engine.activeTabId, firstTabId);
        expect(await engine.closeTab(popupTabId), isTrue);
        expect(engine.tabs, hasLength(1));
        expect(runtime.createdTabs.last.disposed, isTrue);
      },
    );

    test(
      'marks CEF unavailable on MissingPluginException so BuiltInBrowserService falls back cleanly',
      () async {
        final tmp = Directory.systemTemp.createTempSync('pg_cef_fallback_');
        addTearDown(() {
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });

        final runtime = _FakeCefRuntimeAdapter(throwMissingPlugin: true);
        final engine = CefBrowserEngine(
          userDataDir: p.join(tmp.path, 'browser_profile'),
          runtimeAdapter: runtime,
          supportedOverride: true,
        );
        addTearDown(engine.dispose);

        expect(await engine.ensureRunning(), isNull);
        expect(engine.isRunning, isFalse);
        expect(engine.isUnavailable, isTrue);
        expect(engine.lastError, contains('webview_cef'));
        // Subsequent calls short-circuit without retrying native init.
        expect(await engine.ensureRunning(), isNull);
        expect(runtime.initCalls, 1);
      },
    );

    testWidgets(
      'DockedBrowserTab renders live CEF Texture viewport when embedded CEF is active',
      (tester) async {
        final tmp = Directory.systemTemp.createTempSync('pg_cef_widget_');
        addTearDown(() {
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });

        final settingsService = SettingsService(
          store: JsonStore(filePath: p.join(tmp.path, 'settings.json')),
        );
        final runtime = _FakeCefRuntimeAdapter();
        final cefEngine = CefBrowserEngine(
          userDataDir: p.join(tmp.path, 'browser_profile'),
          runtimeAdapter: runtime,
          supportedOverride: true,
        );
        final browserService = BuiltInBrowserService(
          settingsService: settingsService,
          paths: AppPaths(appDataDir: tmp.path),
          cefEngine: cefEngine,
        );
        addTearDown(() {
          browserService.dispose();
          settingsService.dispose();
        });

        await tester.runAsync(() async {
          await cefEngine.ensureRunning();
          await cefEngine.navigate('https://github.com/eicc27/polyglot-client');
        });

        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            theme: buildPolyglotTheme(brightness: Brightness.dark, accentId: 'blue'),
            home: Scaffold(
              body: SizedBox(
                width: 640,
                height: 480,
                child: DockedBrowserTab(
                  browserService: browserService,
                  settingsService: settingsService,
                  isVisible: true,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey<String>('fake-cef-texture:t1')),
          findsOneWidget,
        );
        expect(browserService.isUsingEmbeddedCef, isTrue);
        expect(browserService.dockedCdpPort, cefEngine.cdpPort);
      },
    );

    test('AppPaths isolates CEF profile directory from Chrome browser_profile', () {
      const paths = AppPaths(appDataDir: '/tmp/polyglot-data');
      expect(paths.cefBrowserProfileDirPath, p.join('/tmp/polyglot-data', 'cef_profile'));
      expect(
        paths.cefBrowserProfileDirPath,
        isNot(equals(paths.browserProfileDirPath)),
      );
    });

    test(
      'removes stale POSIX SingletonLock from a dead process and keeps primary profile',
      () async {
        final tmp = await Directory.systemTemp.createTemp('polyglot_cef_stale_');
        addTearDown(() async {
          if (await tmp.exists()) await tmp.delete(recursive: true);
        });
        final profileDir = p.join(tmp.path, 'cef_profile');
        await Directory(profileDir).create(recursive: true);
        await Link(p.join(profileDir, 'SingletonLock')).create('test-host.local-999999');
        await Link(p.join(profileDir, 'SingletonCookie')).create('12345');

        final runtime = _FakeCefRuntimeAdapter();
        final engine = CefBrowserEngine(
          userDataDir: profileDir,
          runtimeAdapter: runtime,
          supportedOverride: true,
          localHostnameOverride: 'test-host.local',
          processAliveChecker: (_) async => false,
        );
        addTearDown(engine.dispose);

        final endpoint = await engine.ensureRunning();
        expect(endpoint, isNotNull);
        expect(engine.isUsingIsolatedProfile, isFalse);
        expect(engine.activeProfileDir, profileDir);
        expect(runtime.lastRootCachePath, profileDir);
        expect(
          FileSystemEntity.typeSync(
            p.join(profileDir, 'SingletonLock'),
            followLinks: false,
          ),
          FileSystemEntityType.notFound,
        );
        expect(
          FileSystemEntity.typeSync(
            p.join(profileDir, 'SingletonCookie'),
            followLinks: false,
          ),
          FileSystemEntityType.notFound,
        );
      },
      skip: Platform.isWindows,
    );

    test(
      'falls back to an isolated per-PID profile when a live process holds SingletonLock',
      () async {
        final tmp = await Directory.systemTemp.createTemp('polyglot_cef_live_');
        addTearDown(() async {
          if (await tmp.exists()) await tmp.delete(recursive: true);
        });
        final profileDir = p.join(tmp.path, 'cef_profile');
        await Directory(profileDir).create(recursive: true);
        final lockPath = p.join(profileDir, 'SingletonLock');
        await Link(lockPath).create('test-host.local-424242');

        final runtime = _FakeCefRuntimeAdapter();
        final engine = CefBrowserEngine(
          userDataDir: profileDir,
          runtimeAdapter: runtime,
          supportedOverride: true,
          localHostnameOverride: 'test-host.local',
          processAliveChecker: (targetPid) async => targetPid == 424242,
        );
        addTearDown(engine.dispose);

        final endpoint = await engine.ensureRunning();
        expect(endpoint, isNotNull);
        expect(engine.isUsingIsolatedProfile, isTrue);
        expect(engine.activeProfileDir, p.join(tmp.path, 'cef_profile_pid_$pid'));
        expect(runtime.lastRootCachePath, engine.activeProfileDir);
        // Live sibling's SingletonLock must stay untouched.
        expect(
          FileSystemEntity.typeSync(lockPath, followLinks: false),
          FileSystemEntityType.link,
        );
      },
      skip: Platform.isWindows,
    );

    test('surfaces PlatformException from CefInitialize cleanly without creating tabs', () async {
      final tmp = await Directory.systemTemp.createTemp('polyglot_cef_err_');
      addTearDown(() async {
        if (await tmp.exists()) await tmp.delete(recursive: true);
      });
      final runtime = _FakeCefRuntimeAdapter(
        initError: PlatformException(
          code: 'cef_error',
          message: 'CefInitialize failed (profile directory may be locked)',
        ),
      );
      final engine = CefBrowserEngine(
        userDataDir: p.join(tmp.path, 'cef_profile'),
        runtimeAdapter: runtime,
        supportedOverride: true,
      );
      addTearDown(engine.dispose);

      final endpoint = await engine.ensureRunning();
      expect(endpoint, isNull);
      expect(engine.isRunning, isFalse);
      // Transient PlatformException does not permanently wedge `_unavailable`.
      expect(engine.isUnavailable, isFalse);
      expect(engine.lastError, contains('CefInitialize failed'));
      expect(runtime.createdTabs, isEmpty);
    });

    test('attaches live native OSR popup tabs without re-initializing and removes tab on window.close', () async {
      final tmp = await Directory.systemTemp.createTemp('polyglot_cef_popup_');
      addTearDown(() async {
        if (await tmp.exists()) await tmp.delete(recursive: true);
      });
      final runtime = _FakeCefRuntimeAdapter();
      final engine = CefBrowserEngine(
        userDataDir: p.join(tmp.path, 'cef_profile'),
        runtimeAdapter: runtime,
        supportedOverride: true,
      );
      addTearDown(engine.dispose);

      await engine.ensureRunning();
      expect(engine.tabs.length, 1);
      final openerTabId = engine.activeTabId;

      // Simulate CEF OnBeforePopup -> OnAfterCreated handing over a live popup
      // (e.g. portal calling `o = window.open("https://sso.internal.example/"); o.location = ssoUrl;`).
      final popupHandle = _FakeCefTabHandle(
        'popup-99',
        nativeBrowserId: 99,
        initiallyReady: true,
      );
      runtime.onPopupTabCreated?.call(popupHandle, 'https://sso.internal.example/');

      expect(engine.tabs.length, 2);
      expect(popupHandle.initializeCalls, 0);
      expect(engine.activeTabId, isNot(equals(openerTabId)));
      expect(engine.currentUrl, 'https://sso.internal.example/');

      // Simulate `o.location = "/sso/login?..."` -> Aliyun Console.
      popupHandle.callbacks.onUrlChanged?.call('https://homenew.console.aliyun.com/');
      popupHandle.callbacks.onTitleChanged?.call('阿里云控制台');
      expect(engine.currentUrl, 'https://homenew.console.aliyun.com/');
      expect(engine.currentTitle, '阿里云控制台');

      // Simulate popup calling `window.close()` -> CEF OnBeforeClose.
      runtime.onBrowserClosed?.call(99);
      expect(engine.tabs.length, 1);
      expect(engine.activeTabId, openerTabId);
    });

    test('preserves active HTTP(S) tab URL when subframe emits about:blank or blob URLs', () async {
      final tmp = await Directory.systemTemp.createTemp('polyglot_cef_subframe_');
      addTearDown(() async {
        if (await tmp.exists()) await tmp.delete(recursive: true);
      });
      final runtime = _FakeCefRuntimeAdapter();
      final engine = CefBrowserEngine(
        userDataDir: p.join(tmp.path, 'cef_profile'),
        runtimeAdapter: runtime,
        supportedOverride: true,
      );
      addTearDown(engine.dispose);

      await engine.ensureRunning();
      const targetUrl = 'https://rmqnext.console.aliyun.com/cn-shanghai/instances/rmq-cn-example0001/dashboard';
      await engine.navigate(targetUrl);
      final tab = runtime.createdTabs.first;
      tab.callbacks.onTitleChanged?.call('ApsaraMQ for RocketMQ');
      expect(engine.currentUrl, targetUrl);

      // Simulate a lazy hover/analytics iframe emitting about:blank or about:srcdoc.
      tab.callbacks.onLoadStart?.call('about:blank');
      expect(engine.currentUrl, targetUrl);
      tab.callbacks.onLoadEnd?.call('about:srcdoc');
      expect(engine.currentUrl, targetUrl);
      tab.callbacks.onUrlChanged?.call('about:blank');
      expect(engine.currentUrl, targetUrl);
      tab.callbacks.onUrlChanged?.call('javascript:void(0)');
      expect(engine.currentUrl, targetUrl);
    });

    testWidgets(
      'excludes focus on inactive/hidden CEF tabs and blurs native CEF on tab switch or panel hide',
      (tester) async {
        final tmp = Directory.systemTemp.createTempSync('polyglot_cef_focus_');
        addTearDown(() {
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });
        final settings = SettingsService(
          store: JsonStore(filePath: p.join(tmp.path, 'settings.json')),
        );
        final runtime = _FakeCefRuntimeAdapter();
        final cef = CefBrowserEngine(
          userDataDir: p.join(tmp.path, 'cef_profile'),
          runtimeAdapter: runtime,
          supportedOverride: true,
        );
        final browserService = BuiltInBrowserService(
          settingsService: settings,
          paths: AppPaths(appDataDir: tmp.path),
          cefEngine: cef,
        );
        addTearDown(() {
          browserService.dispose();
          settings.dispose();
        });

        late final _FakeCefTabHandle tab1;
        late final String tab1Id;
        late final _FakeCefTabHandle tab2;
        late final String tab2Id;
        await tester.runAsync(() async {
          await cef.ensureRunning();
          await cef.navigate('https://example.com');
          tab1 = runtime.createdTabs.first;
          tab1Id = cef.activeTabId!;

          await cef.newTab(url: 'https://github.com');
          tab2 = runtime.createdTabs[1];
          tab2Id = cef.activeTabId!;
        });

        Widget buildTree({required bool visible}) => MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: buildPolyglotTheme(
            brightness: Brightness.dark,
            accentId: 'supernova',
          ),
          home: Scaffold(
            body: SizedBox(
              width: 640,
              height: 480,
              child: DockedBrowserTab(
                browserService: browserService,
                settingsService: settings,
                isVisible: visible,
              ),
            ),
          ),
        );

        await tester.pumpWidget(buildTree(visible: true));
        await tester.pumpAndSettle();

        // Active tab2 is focusable on click; inactive tab1 is excluded from focus.
        final tab1Exclude = tester.widget<ExcludeFocus>(
          find.byKey(
            ValueKey<String>('cef-viewport-focus:$tab1Id'),
            skipOffstage: false,
          ),
        );
        final tab2Exclude = tester.widget<ExcludeFocus>(
          find.byKey(
            ValueKey<String>('cef-viewport-focus:$tab2Id'),
            skipOffstage: false,
          ),
        );
        expect(tab1Exclude.excluding, isTrue);
        expect(tab2Exclude.excluding, isFalse);

        // Switching back to tab1 blurs tab2 natively.
        tab2.focusCalls.clear();
        await tester.runAsync(() => cef.selectTab(tab1Id));
        await tester.pumpAndSettle();
        expect(tab2.focusCalls, contains(false));

        // Hiding the docked browser panel excludes focus on all tabs and blurs CEF.
        tab1.focusCalls.clear();
        tab2.focusCalls.clear();
        await tester.pumpWidget(buildTree(visible: false));
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<ExcludeFocus>(
                find.byKey(ValueKey<String>('cef-viewport-focus:$tab1Id')),
              )
              .excluding,
          isTrue,
        );
        expect(tab1.focusCalls, contains(false));
        expect(tab2.focusCalls, contains(false));
      },
    );

    group('ADR 0017 Phase 1 lifecycle (visibility, idle 0-MB shutdown, crash recovery)', () {
      test(
        'forwards setVisible(true/false) without spam and gates idle shutdown on supportsIdleShutdown (R1 macOS guard)',
        () {
          fakeAsync((async) {
            final h = _createLifecycleHarness(
              clock: async.getClock(DateTime(2026, 12, 27)).now,
              supportsIdleShutdown: false,
              port: 9451,
            );

            h.service.setViewportVisible(true);
            expect(h.engine.isVisible, isTrue);
            unawaited(h.engine.ensureRunning());
            async.flushMicrotasks();
            expect(h.runtime.visibilityCalls, equals(<bool>[true]));

            // Identical visibility state does not spam native IPC.
            h.service.setViewportVisible(true);
            expect(h.runtime.visibilityCalls, equals(<bool>[true]));

            // Hiding forwards WasHidden(true), but macOS (supportsIdleShutdown=false)
            // MUST NEVER call quit() even after 15+ minutes hidden.
            h.service.setViewportVisible(false);
            expect(h.engine.isVisible, isFalse);
            expect(h.runtime.visibilityCalls, equals(<bool>[true, false]));

            async.elapse(const Duration(minutes: 20));
            expect(h.engine.isRunning, isTrue);
            expect(h.runtime.quitCalls, 0);
            expect(h.engine.idleShutdownCount, 0);

            h.service.setViewportVisible(true);
            expect(h.runtime.visibilityCalls, equals(<bool>[true, false, true]));
          });
        },
      );

      test(
        'idle 10m auto-shutdown reclaims host, updates collectMemoryBudgets, and restores tabs & active index on re-open',
        () {
          fakeAsync((async) {
            final h = _createLifecycleHarness(
              clock: async.getClock(DateTime(2026, 12, 27)).now,
              idleShutdownTimeout: const Duration(minutes: 10),
              port: 9452,
            );

            h.service.setViewportVisible(true);
            unawaited(h.engine.ensureRunning());
            async.flushMicrotasks();
            unawaited(h.engine.navigate('https://example.com/a'));
            async.flushMicrotasks();
            final tab0Id = h.engine.activeTabId!;
            unawaited(h.engine.newTab(url: 'https://example.com/b'));
            async.flushMicrotasks();
            unawaited(h.engine.selectTab(tab0Id));
            async.flushMicrotasks();
            expect(h.engine.tabs.map((t) => t.url), <String>[
              'https://example.com/a',
              'https://example.com/b',
            ]);

            h.service.setViewportVisible(false);
            async.elapse(const Duration(minutes: 9));
            expect(h.engine.isRunning, isTrue);
            expect(h.runtime.quitCalls, 0);

            async.elapse(const Duration(minutes: 1));
            expect(h.runtime.quitCalls, 1);
            expect(h.engine.isRunning, isFalse);
            expect(h.engine.isUnavailable, isFalse);
            expect(h.engine.tabs, isEmpty);
            expect(h.engine.hasSuspendedTabs, isTrue);
            expect(h.engine.suspendedTabUrls, <String>[
              'https://example.com/a',
              'https://example.com/b',
            ]);
            expect(h.engine.suspendedActiveUrl, 'https://example.com/a');
            expect(h.engine.idleShutdownCount, 1);

            final budgets = h.service.collectMemoryBudgets();
            expect(budgets.every((b) => b.isWithinBudget), isTrue);
            expect(budgets.firstWhere((b) => b.metric == 'cefRunning').current, 0);
            expect(
              budgets.firstWhere((b) => b.metric == 'cefSuspendedTabs').current,
              2,
            );
            expect(
              budgets.firstWhere((b) => b.metric == 'cefIdleShutdowns').current,
              1,
            );
            expect(
              budgets.firstWhere((b) => b.metric == 'cefCrashRestarts').current,
              0,
            );

            // Re-opening relaunches host and restores both tabs + active index.
            h.service.setViewportVisible(true);
            unawaited(h.engine.ensureRunning());
            async.flushMicrotasks();
            expect(h.runtime.initCalls, 2);
            expect(h.engine.isRunning, isTrue);
            expect(h.engine.hasSuspendedTabs, isFalse);
            expect(h.engine.tabs.map((t) => t.url), <String>[
              'https://example.com/a',
              'https://example.com/b',
            ]);
            expect(h.engine.activeTab?.url, 'https://example.com/a');
          });
        },
      );

      test(
        'runWithMcpActivity and touchActivity defer idle shutdown while active, then shut down 10m after completion',
        () {
          fakeAsync((async) {
            final h = _createLifecycleHarness(
              clock: async.getClock(DateTime(2026, 12, 27)).now,
              idleShutdownTimeout: const Duration(minutes: 10),
              port: 9453,
            );

            h.engine.setVisible(true);
            unawaited(h.engine.ensureRunning());
            async.flushMicrotasks();
            unawaited(h.engine.navigate('https://example.com/mcp'));
            async.flushMicrotasks();
            h.engine.setVisible(false);

            // touchActivity() at +8m pushes the idle deadline out by 10m.
            async.elapse(const Duration(minutes: 8));
            h.engine.touchActivity();
            async.elapse(const Duration(minutes: 8));
            expect(h.engine.isRunning, isTrue);
            expect(h.runtime.quitCalls, 0);

            // In-flight MCP call pins host even past 25 minutes hidden.
            final mcpGate = Completer<String>();
            String? mcpResult;
            unawaited(
              h.engine
                  .runWithMcpActivity(() => mcpGate.future)
                  .then((v) => mcpResult = v),
            );
            async.elapse(const Duration(minutes: 25));
            expect(h.engine.isRunning, isTrue);
            expect(h.runtime.quitCalls, 0);

            // Completing MCP call starts a fresh 10m hidden idle window.
            mcpGate.complete('done');
            async.flushMicrotasks();
            expect(mcpResult, 'done');
            async.elapse(const Duration(minutes: 9));
            expect(h.engine.isRunning, isTrue);
            async.elapse(const Duration(minutes: 1));
            expect(h.engine.isRunning, isFalse);
            expect(h.runtime.quitCalls, 1);
          });
        },
      );

      test(
        'host crash auto-recovers, updates collectMemoryBudgets, and transient relaunch errors do not permanently wedge _unavailable (N5)',
        () {
          fakeAsync((async) {
            final h = _createLifecycleHarness(
              clock: async.getClock(DateTime(2026, 12, 27)).now,
              port: 9454,
            );

            h.engine.setVisible(true);
            unawaited(h.engine.ensureRunning());
            async.flushMicrotasks();
            unawaited(h.engine.navigate('https://example.com/one'));
            async.flushMicrotasks();
            unawaited(h.engine.newTab(url: 'https://example.com/two'));
            async.flushMicrotasks();
            expect(h.engine.activeTab?.url, 'https://example.com/two');

            // Abrupt out-of-process host crash.
            h.runtime.onHostExited?.call(-1);
            expect(h.engine.isRunning, isFalse);
            expect(h.engine.isUnavailable, isFalse);
            expect(h.engine.tabs, isEmpty);
            expect(h.engine.suspendedTabUrls, <String>[
              'https://example.com/one',
              'https://example.com/two',
            ]);
            expect(h.engine.crashRestartCount, 1);
            expect(h.engine.lastError, contains('-1'));

            final budgets = h.service.collectMemoryBudgets();
            expect(budgets.every((b) => b.isWithinBudget), isTrue);
            expect(budgets.firstWhere((b) => b.metric == 'cefRunning').current, 0);
            expect(
              budgets.firstWhere((b) => b.metric == 'cefSuspendedTabs').current,
              2,
            );
            expect(
              budgets.firstWhere((b) => b.metric == 'cefCrashRestarts').current,
              1,
            );

            // N5: Transient relaunch error leaves `_unavailable == false` and
            // preserves suspended tabs so a subsequent retry succeeds cleanly.
            h.runtime.initError = PlatformException(
              code: 'host_launch_timeout',
              message: 'transient launch error',
            );
            String? failedEndpoint = 'unset';
            unawaited(
              h.engine.ensureRunning().then((v) => failedEndpoint = v),
            );
            async.flushMicrotasks();
            expect(failedEndpoint, isNull);
            expect(h.engine.isUnavailable, isFalse);
            expect(h.engine.suspendedTabUrls, <String>[
              'https://example.com/one',
              'https://example.com/two',
            ]);

            // Retry once transient error clears -> restores both tabs.
            h.runtime.initError = null;
            String? recoveredEndpoint;
            unawaited(
              h.engine.ensureRunning().then((v) => recoveredEndpoint = v),
            );
            async.flushMicrotasks();
            expect(recoveredEndpoint, isNotNull);
            expect(h.runtime.initCalls, 3);
            expect(h.engine.isRunning, isTrue);
            expect(h.engine.lastError, isNull);
            expect(h.engine.tabs.map((t) => t.url), <String>[
              'https://example.com/one',
              'https://example.com/two',
            ]);
            expect(h.engine.activeTab?.url, 'https://example.com/two');
          });
        },
      );

      test(
        'R5: concurrent ensureRunning waits for full tab restoration and mid-restore host exit preserves all un-restored URLs',
        () {
          fakeAsync((async) {
            Completer<void>? tab2Gate;
            final h = _createLifecycleHarness(
              clock: async.getClock(DateTime(2026, 12, 27)).now,
              idleShutdownTimeout: const Duration(minutes: 10),
              port: 9455,
              onTabInitialize: (url, _) async {
                if (url == 'https://example.com/b' && tab2Gate != null) {
                  final gate = tab2Gate!;
                  tab2Gate = null;
                  await gate.future;
                }
              },
            );

            // Seed 3 tabs (a, b, c) with `b` active, then idle-shutdown.
            h.engine.setVisible(true);
            unawaited(h.engine.ensureRunning());
            async.flushMicrotasks();
            unawaited(h.engine.navigate('https://example.com/a'));
            async.flushMicrotasks();
            unawaited(h.engine.newTab(url: 'https://example.com/b'));
            async.flushMicrotasks();
            final tabBId = h.engine.activeTabId!;
            unawaited(h.engine.newTab(url: 'https://example.com/c'));
            async.flushMicrotasks();
            unawaited(h.engine.selectTab(tabBId));
            async.flushMicrotasks();

            h.engine.setVisible(false);
            async.elapse(const Duration(minutes: 10));
            expect(h.engine.suspendedTabUrls, <String>[
              'https://example.com/a',
              'https://example.com/b',
              'https://example.com/c',
            ]);

            // Part A: Pause tab `b` restoration. Concurrent ensureRunning()
            // arriving while `isRunning == true` MUST wait for all 3 tabs.
            final gateA = Completer<void>();
            tab2Gate = gateA;
            h.engine.setVisible(true);
            String? caller1Result;
            String? caller2Result;
            unawaited(h.engine.ensureRunning().then((v) => caller1Result = v));
            async.flushMicrotasks();
            expect(h.engine.isRunning, isTrue);
            expect(caller1Result, isNull);

            unawaited(h.engine.ensureRunning().then((v) => caller2Result = v));
            async.flushMicrotasks();
            expect(caller2Result, isNull);

            gateA.complete();
            async.flushMicrotasks();
            expect(caller1Result, isNotNull);
            expect(caller2Result, caller1Result);
            expect(h.engine.tabs.map((t) => t.url), <String>[
              'https://example.com/a',
              'https://example.com/b',
              'https://example.com/c',
            ]);
            expect(h.engine.activeTab?.url, 'https://example.com/b');

            // Part B: Suspend again, then crash host mid-restore of tab `b`.
            // Zero tabs (neither restored `a`, in-flight `b`, nor pending `c`) may be lost.
            h.engine.setVisible(false);
            async.elapse(const Duration(minutes: 10));
            expect(h.engine.isRunning, isFalse);

            final gateB = Completer<void>();
            tab2Gate = gateB;
            h.engine.setVisible(true);
            unawaited(h.engine.ensureRunning());
            async.flushMicrotasks();

            h.runtime.onHostExited?.call(139);
            gateB.complete();
            async.flushMicrotasks();

            expect(h.engine.isRunning, isFalse);
            expect(h.engine.suspendedTabUrls, <String>[
              'https://example.com/a',
              'https://example.com/b',
              'https://example.com/c',
            ]);
            expect(h.engine.suspendedActiveUrl, 'https://example.com/b');

            // Relaunch restores all 3 tabs in exact order with `b` active.
            unawaited(h.engine.ensureRunning());
            async.flushMicrotasks();
            expect(h.engine.isRunning, isTrue);
            expect(h.engine.tabs.map((t) => t.url), <String>[
              'https://example.com/a',
              'https://example.com/b',
              'https://example.com/c',
            ]);
            expect(h.engine.activeTab?.url, 'https://example.com/b');
          });
        },
      );

      test(
        'R6: Browser MCP calls report suspended status without waking and transparently wake suspended CEF tabs for readPage/snapshotPage/manageTabs(list)',
        () {
          fakeAsync((async) {
            final h = _createLifecycleHarness(
              clock: async.getClock(DateTime(2026, 12, 27)).now,
              idleShutdownTimeout: const Duration(minutes: 10),
              port: 9456,
              onEvaluateJs: (script, currentUrl) async {
                if (script.contains('data-polyglot-ref')) {
                  return jsonEncode(<String, Object?>{
                    'ok': true,
                    'url': currentUrl ?? 'about:blank',
                    'title': 'Restored Page',
                    'count': 1,
                    'elements': const <Map<String, Object?>>[
                      <String, Object?>{
                        'ref': 'e1',
                        'tag': 'a',
                        'label': 'Docs',
                      },
                    ],
                  });
                }
                return jsonEncode(<String, Object?>{
                  'title': 'Restored Page',
                  'url': currentUrl ?? 'about:blank',
                  'text': 'Hello from restored CEF DOM',
                });
              },
            );

            h.service.setViewportVisible(true);
            unawaited(h.engine.ensureRunning());
            async.flushMicrotasks();
            unawaited(h.engine.navigate('https://example.com/a'));
            async.flushMicrotasks();
            final tab0Id = h.engine.activeTabId!;
            unawaited(h.engine.newTab(url: 'https://example.com/b'));
            async.flushMicrotasks();
            unawaited(h.engine.selectTab(tab0Id));
            async.flushMicrotasks();

            // Idle-shutdown CEF while hidden.
            h.service.setViewportVisible(false);
            async.elapse(const Duration(minutes: 10));
            expect(h.engine.isRunning, isFalse);
            expect(h.engine.hasSuspendedTabs, isTrue);

            // 1. getBrowserStatus() reports suspended CEF state WITHOUT waking.
            Map<String, Object?>? status;
            unawaited(h.service.getBrowserStatus().then((v) => status = v));
            async.flushMicrotasks();
            expect(h.engine.isRunning, isFalse);
            expect(h.runtime.initCalls, 1);
            expect(status?['engineKind'], 'cef');
            expect(status?['suspended'], isTrue);
            expect(status?['tabCount'], 2);
            expect(status?['activeUrl'], 'https://example.com/a');

            // 2. readPage() transparently wakes CEF and reads restored DOM.
            Map<String, Object?>? readRes;
            unawaited(h.service.readPage().then((v) => readRes = v));
            async.flushMicrotasks();
            expect(h.engine.isRunning, isTrue);
            expect(h.runtime.initCalls, 2);
            expect(readRes?['ok'], isTrue);
            expect(readRes?['source'], 'docked_dom');
            expect(readRes?['url'], 'https://example.com/a');

            // 3. Suspend again -> snapshotPage() transparently wakes CEF.
            async.elapse(const Duration(minutes: 10));
            expect(h.engine.isRunning, isFalse);
            Map<String, Object?>? snapRes;
            unawaited(h.service.snapshotPage().then((v) => snapRes = v));
            async.flushMicrotasks();
            expect(h.engine.isRunning, isTrue);
            expect(h.runtime.initCalls, 3);
            expect(snapRes?['ok'], isTrue);
            expect(snapRes?['count'], 1);

            // 4. Suspend again -> manageTabs(list) wakes CEF and returns live
            //    restored tabs (never falsely empty `[]`).
            async.elapse(const Duration(minutes: 10));
            expect(h.engine.isRunning, isFalse);
            Map<String, Object?>? listRes;
            unawaited(
              h.service.manageTabs(action: 'list').then((v) => listRes = v),
            );
            async.flushMicrotasks();
            expect(h.engine.isRunning, isTrue);
            expect(h.runtime.initCalls, 4);
            expect(listRes?['ok'], isTrue);
            final tabs = listRes?['tabs'] as List<Object?>;
            expect(tabs, hasLength(2));
            expect(listRes?['activeTabId'], h.engine.activeTabId);
          });
        },
      );

      test(
        'S8: ensureRunning awaits in-flight quit overlap, hidden-at-launch arms idle timer, and dispose cancels timers & handlers',
        () {
          fakeAsync((async) {
            Completer<void>? quitGate;
            final h = _createLifecycleHarness(
              clock: async.getClock(DateTime(2026, 12, 27)).now,
              idleShutdownTimeout: const Duration(minutes: 10),
              port: 9457,
              onQuit: () async {
                if (quitGate != null) {
                  final gate = quitGate!;
                  quitGate = null;
                  await gate.future;
                }
              },
            );

            // Hidden-at-launch: setVisible(false) BEFORE ensureRunning() must
            // still arm the 10m idle shutdown timer once running.
            h.engine.setVisible(false);
            unawaited(h.engine.ensureRunning());
            async.flushMicrotasks();
            unawaited(h.engine.navigate('https://example.com/hidden'));
            async.flushMicrotasks();
            expect(h.runtime.initCalls, 1);

            // Hold quit() on a Completer so ensureRunning() overlaps shutdown.
            final gate = Completer<void>();
            quitGate = gate;
            async.elapse(const Duration(minutes: 10));
            expect(h.runtime.quitCalls, 1);
            expect(h.engine.isRunning, isFalse);

            String? relaunchedEndpoint;
            unawaited(
              h.engine.ensureRunning().then((v) => relaunchedEndpoint = v),
            );
            async.flushMicrotasks();
            // Must still be waiting for quit() to complete before init #2.
            expect(h.runtime.initCalls, 1);
            expect(relaunchedEndpoint, isNull);

            gate.complete();
            async.flushMicrotasks();
            expect(h.runtime.initCalls, 2);
            expect(relaunchedEndpoint, isNotNull);
            expect(h.engine.isRunning, isTrue);
            expect(h.engine.tabs.map((t) => t.url), <String>[
              'https://example.com/hidden',
            ]);

            // Dispose while hidden timer is armed -> cancels timer & clears handlers.
            expect(h.runtime.onHostExited, isNotNull);
            h.dispose();
            expect(h.runtime.onHostExited, isNull);
            expect(h.runtime.onPopupTabCreated, isNull);
            expect(async.pendingTimers, isEmpty);
          });
        },
      );

      testWidgets(
        'DockedBrowserTab forwards visibility, shuts down idle host after 10m hidden, and auto-restores tabs when re-shown',
        (tester) async {
          final h = _createLifecycleHarness(
            clock: () => tester.binding.clock.now(),
            idleShutdownTimeout: const Duration(minutes: 10),
            port: 9458,
          );

          Widget buildTree({required bool visible}) => MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            theme: buildPolyglotTheme(
              brightness: Brightness.dark,
              accentId: 'blue',
            ),
            home: Scaffold(
              body: SizedBox(
                width: 640,
                height: 480,
                child: DockedBrowserTab(
                  browserService: h.service,
                  settingsService: h.settings,
                  isVisible: visible,
                ),
              ),
            ),
          );

          await tester.pumpWidget(buildTree(visible: true));
          await tester.pump();

          await h.engine.ensureRunning();
          await h.engine.navigate('https://example.com/a');
          final tab0Id = h.engine.activeTabId!;
          await h.engine.newTab(url: 'https://example.com/b');
          expect(await h.engine.selectTab(tab0Id), isTrue);

          await tester.pumpWidget(buildTree(visible: false));
          await tester.pump();
          expect(h.engine.isVisible, isFalse);

          await tester.pump(const Duration(minutes: 10));
          expect(h.runtime.quitCalls, 1);
          expect(h.engine.isRunning, isFalse);
          expect(h.engine.hasSuspendedTabs, isTrue);

          await tester.pumpWidget(buildTree(visible: true));
          await tester.pump();
          await tester.pump();
          expect(h.runtime.initCalls, 2);
          expect(h.engine.isRunning, isTrue);
          expect(h.engine.hasSuspendedTabs, isFalse);
          expect(h.engine.tabs.map((t) => t.url), <String>[
            'https://example.com/a',
            'https://example.com/b',
          ]);
          expect(h.engine.activeTab?.url, 'https://example.com/a');
        },
      );
    });
  });
}
