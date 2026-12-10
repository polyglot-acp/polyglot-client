import 'dart:io';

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
  _FakeCefTabHandle(this.tag, {this.nativeBrowserId, bool initiallyReady = false})
    : _ready = ValueNotifier<bool>(initiallyReady);

  final String tag;
  @override
  final int? nativeBrowserId;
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
  Future<Object?> evaluateJavascript(String script) async => 'eval:$tag:$script';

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
  });

  final bool throwMissingPlugin;
  final Object? initError;
  int initCalls = 0;
  int? lastPort;
  String? lastRootCachePath;
  String? lastProxyServer;
  String? lastProxyBypassList;
  bool lastNoProxyServer = false;
  bool lastAllowRemoteOrigins = false;
  bool quitCalled = false;
  final List<_FakeCefTabHandle> createdTabs = <_FakeCefTabHandle>[];
  void Function(CefTabHandle tab, String initialUrl)? onPopupTabCreated;
  void Function(int nativeBrowserId)? onBrowserClosed;

  @override
  void setPopupLifecycleHandlers({
    void Function(CefTabHandle tab, String initialUrl)? onPopupTabCreated,
    void Function(int nativeBrowserId)? onBrowserClosed,
  }) {
    this.onPopupTabCreated = onPopupTabCreated;
    this.onBrowserClosed = onBrowserClosed;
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
    final handle = _FakeCefTabHandle('t${createdTabs.length + 1}');
    createdTabs.add(handle);
    return handle;
  }

  @override
  Future<void> quit() async {
    quitCalled = true;
  }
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
      expect(engine.isUnavailable, isTrue);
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
  });
}
