import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot/infra/app_paths.dart';
import 'package:polyglot/infra/cdp_browser_bridge.dart';
import 'package:polyglot/infra/chromium_profile_importer.dart';
import 'package:polyglot/infra/json_store.dart';
import 'package:polyglot/infra/log_buffer.dart';
import 'package:polyglot/infra/managed_cdp_browser.dart';
import 'package:polyglot/infra/polyglot_browser_mcp_server.dart';
import 'package:polyglot/l10n/l10n.dart';
import 'package:polyglot/services/app_settings.dart';
import 'package:polyglot/services/built_in_browser_service.dart';
import 'package:polyglot/ui/design/polyglot_theme.dart';
import 'package:polyglot/ui/features/browser/docked_browser_tab.dart';
import 'package:polyglot/ui/features/settings/browser_settings_tab.dart';
import 'package:polyglot/ui/shell/context_panel.dart';

import '../helpers/test_fakes.dart';

final class _FakePopupBackend implements BuiltInBrowserBackend {
  final List<String> openedPopupUrls = <String>[];

  @override
  Future<void> clearAll({required String userDataFolder}) async {}

  @override
  Future<bool> isAvailable() async => true;

  @override
  Future<BuiltInBrowserWindowHandle> openWindow({
    required String url,
    required String userDataFolder,
    String title = 'Polyglot Browser',
    Brightness? brightness,
  }) async {
    openedPopupUrls.add(url);
    throw StateError('stub-opened:$url');
  }
}

final class _FakeDockedController implements DockedBrowserController {
  String? url;
  String? title = 'Fake SPA Page';
  bool back = true;
  bool forward = false;
  bool loading = false;
  int? debugPort;
  final List<String> historyActions = <String>[];
  final List<String> evaluatedScripts = <String>[];
  List<BrowserSessionCookie> cookies = const [
    BrowserSessionCookie(
      name: 'gh_sess',
      value: 'secret-token',
      domain: 'github.com',
      source: 'docked_browser',
    ),
  ];

  @override
  bool get canGoBack => back;

  @override
  bool get canGoForward => forward;

  @override
  int? get cdpDebugPort => debugPort;

  @override
  String? get currentTitle => title;

  @override
  String? get currentUrl => url;

  @override
  bool get isLoading => loading;

  @override
  Future<void> clearAllCookies() async {
    cookies = const [];
  }

  @override
  Future<Object?> evaluateJavaScript(String script) async {
    evaluatedScripts.add(script);
    if (script.contains('data-polyglot-ref') && script.contains('elements')) {
      return jsonEncode({
        'ok': true,
        'url': url ?? 'https://linear.app/polyglot',
        'title': title,
        'count': 2,
        'elements': [
          {'ref': 'e1', 'tag': 'button', 'label': 'Create Issue'},
          {
            'ref': 'e2',
            'tag': 'input',
            'type': 'search',
            'placeholder': 'Search issues',
          },
        ],
      });
    }
    if (script.contains('el.click()')) {
      return jsonEncode({
        'ok': true,
        'tag': 'button',
        'label': 'Create Issue',
        'url': url ?? 'https://linear.app/polyglot',
      });
    }
    if (script.contains('HTMLTextAreaElement')) {
      return jsonEncode({
        'ok': true,
        'tag': 'input',
        'submitted': true,
        'url': url ?? 'https://linear.app/polyglot',
      });
    }
    if (script.contains('window.scroll')) {
      return jsonEncode({
        'ok': true,
        'direction': 'down',
        'scrollY': 640,
        'scrollHeight': 2400,
      });
    }
    return jsonEncode({
      'title': title,
      'url': url ?? 'https://linear.app/polyglot',
      'text': 'Rendered SPA content from docked WebView',
    });
  }

  @override
  Future<List<BrowserSessionCookie>> getAllCookies() async => cookies;

  @override
  Future<void> goBack() async => historyActions.add('back');

  @override
  Future<void> goForward() async => historyActions.add('forward');

  @override
  Future<void> navigate(String nextUrl) async {
    url = nextUrl;
  }

  @override
  Future<void> reload() async => historyActions.add('reload');

  @override
  Future<Uint8List?> takeScreenshot() async =>
      Uint8List.fromList(const <int>[0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A]);
}

Future<Map<String, Object?>> _postMcp(
  PolyglotBrowserMcpServer server,
  Map<String, Object?> payload,
) async {
  final prevOverrides = HttpOverrides.current;
  HttpOverrides.global = null;
  final client = HttpClient();
  try {
    final req = await client.postUrl(
      Uri.parse('http://127.0.0.1:${server.port}/mcp'),
    );
    req.headers.set(HttpHeaders.authorizationHeader, 'Bearer ${server.authToken}');
    req.headers.contentType = ContentType.json;
    req.write(jsonEncode(payload));
    final res = await req.close();
    final body = await utf8.decoder.bind(res).join();
    return jsonDecode(body) as Map<String, Object?>;
  } finally {
    client.close(force: true);
    HttpOverrides.global = prevOverrides;
  }
}

void main() {
  group('M4-J — Third-Party Browser MCP & Interactive Docked Browser', () {
    test(
      'AppSettings persists browserMcpProvider, chromeDevToolsAutoConnect, and builtInBrowserCdpPort',
      () {
        const original = AppSettings(
          browserMcpProvider: BrowserMcpProvider.chromeDevToolsMcp,
          chromeDevToolsAutoConnect: true,
          builtInBrowserCdpPort: 9333,
        );
        final restored = AppSettings.fromJson(original.toJson());
        expect(restored.browserMcpProvider, BrowserMcpProvider.chromeDevToolsMcp);
        expect(restored.chromeDevToolsAutoConnect, isTrue);
        expect(restored.builtInBrowserCdpPort, 9333);
      },
    );

    test(
      'BuiltInBrowserService builds canonical Playwright MCP & Chrome DevTools MCP stdio configs',
      () async {
        final tmp = Directory.systemTemp.createTempSync('pg_browser_mcp_cfg_');
        addTearDown(() {
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });

        final settings = SettingsService(
          store: JsonStore(filePath: p.join(tmp.path, 'settings.json')),
        );
        final service = BuiltInBrowserService(
          settingsService: settings,
          paths: AppPaths(appDataDir: tmp.path),
          processRunner: const NoopProcessRunner(
            foundPaths: <String, String?>{'npx': r'C:\nodejs\npx.cmd'},
          ),
          profileImporter: ChromiumProfileImporter(
            customUserDataDirs: const {},
            customExecutablePaths: const {},
          ),
        );
        addTearDown(service.dispose);

        // Built-in mode emits zero third-party stdio entries.
        expect(await service.buildThirdPartyMcpConfigs(), isEmpty);

        // Playwright MCP attaches to docked WebView2 CDP port when external CDP is off.
        final docked = _FakeDockedController()..debugPort = 9223;
        service.attachDockedController(docked);
        await settings.setBrowserMcpProvider(BrowserMcpProvider.playwrightMcp);
        final pwConfigs = await service.buildThirdPartyMcpConfigs();
        expect(pwConfigs, hasLength(1));
        expect(pwConfigs.first['name'], 'playwright_browser');
        expect(pwConfigs.first['command'], r'C:\nodejs\npx.cmd');
        expect(
          pwConfigs.first['args'],
          ['-y', '@playwright/mcp@latest', '--cdp-endpoint=http://127.0.0.1:9223'],
        );

        // When external CDP attach is enabled, external CDP URL takes precedence.
        await settings.setCdpAttachEnabled(true);
        await settings.setCdpEndpointUrl('http://127.0.0.1:9222');
        final pwExternal = await service.buildThirdPartyMcpConfigs();
        expect(
          pwExternal.first['args'],
          ['-y', '@playwright/mcp@latest', '--cdp-endpoint=http://127.0.0.1:9222'],
        );

        // Chrome DevTools MCP supports --autoConnect and --browserUrl.
        await settings.setBrowserMcpProvider(
          BrowserMcpProvider.chromeDevToolsMcp,
        );
        await settings.setChromeDevToolsAutoConnect(true);
        final cdtAuto = await service.buildThirdPartyMcpConfigs();
        expect(cdtAuto.first['name'], 'chrome_devtools_browser');
        expect(cdtAuto.first['args'], [
          '-y',
          'chrome-devtools-mcp@latest',
          '--autoConnect',
        ]);

        await settings.setChromeDevToolsAutoConnect(false);
        final cdtUrl = await service.buildThirdPartyMcpConfigs();
        expect(cdtUrl.first['args'], [
          '-y',
          'chrome-devtools-mcp@latest',
          '--browserUrl=http://127.0.0.1:9222',
        ]);

        // macOS/Linux channel hint is included only when no CDP endpoint is set.
        final channelCfg = PolyglotBrowserMcpServer.buildPlaywrightStdioConfig(
          npxCommand: '/usr/local/bin/npx',
          browserChannel: 'chrome',
        );
        expect(
          channelCfg['args'],
          ['-y', '@playwright/mcp@latest', '--browser=chrome'],
        );
      },
    );

    test(
      'ManagedCdpBrowserEngine manages multi-tab lifecycle, live screencast frames, ack & input forwarding over CDP',
      () async {
        final prevOverrides = HttpOverrides.current;
        HttpOverrides.global = null;
        final cdpServer = await HttpServer.bind(
          InternetAddress.loopbackIPv4,
          0,
        );
        final tmp = Directory.systemTemp.createTempSync('pg_cdp_multitab_');
        addTearDown(() async {
          HttpOverrides.global = prevOverrides;
          await cdpServer.close(force: true);
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });

        final pages = <Map<String, Object?>>[
          {
            'id': 'tab-1',
            'type': 'page',
            'title': 'GitHub',
            'url': 'https://github.com/eicc27/polyglot',
            'webSocketDebuggerUrl':
                'ws://127.0.0.1:${cdpServer.port}/devtools/page/tab-1',
          },
        ];
        final browserMethods = <String>[];
        final pageMethods = <String>[];
        final insertedTexts = <String>[];
        final liveNavUrls = <String>[];

        cdpServer.listen((HttpRequest req) async {
          if (req.uri.path == '/json/version') {
            req.response.headers.contentType = ContentType.json;
            req.response.write(
              jsonEncode({
                'Browser': 'Edg/158.0.0.0',
                'webSocketDebuggerUrl':
                    'ws://127.0.0.1:${cdpServer.port}/devtools/browser/main',
              }),
            );
            await req.response.close();
            return;
          }
          if (req.uri.path == '/json/list') {
            req.response.headers.contentType = ContentType.json;
            req.response.write(jsonEncode(pages));
            await req.response.close();
            return;
          }
          if (req.uri.path == '/devtools/browser/main' &&
              WebSocketTransformer.isUpgradeRequest(req)) {
            final ws = await WebSocketTransformer.upgrade(req);
            ws.listen((dynamic raw) {
              final msg = jsonDecode(raw as String) as Map<String, Object?>;
              final method = msg['method']! as String;
              final params =
                  (msg['params'] as Map<String, Object?>?) ??
                  const <String, Object?>{};
              browserMethods.add(method);

              if (method == 'Target.createTarget') {
                final newUrl = (params['url'] as String?) ?? 'about:blank';
                pages.add({
                  'id': 'tab-2',
                  'type': 'page',
                  'title': 'Linear',
                  'url': newUrl,
                  'webSocketDebuggerUrl':
                      'ws://127.0.0.1:${cdpServer.port}/devtools/page/tab-2',
                });
                ws.add(
                  jsonEncode({
                    'id': msg['id'],
                    'result': {'targetId': 'tab-2'},
                  }),
                );
                ws.add(
                  jsonEncode({
                    'method': 'Target.targetCreated',
                    'params': {
                      'targetInfo': {
                        'targetId': 'tab-2',
                        'type': 'page',
                        'title': 'Linear',
                        'url': newUrl,
                      },
                    },
                  }),
                );
                return;
              }
              if (method == 'Target.closeTarget') {
                final id = params['targetId'] as String?;
                pages.removeWhere((p) => p['id'] == id);
                ws.add(jsonEncode({'id': msg['id'], 'result': {'success': true}}));
                ws.add(
                  jsonEncode({
                    'method': 'Target.targetDestroyed',
                    'params': {'targetId': id},
                  }),
                );
                return;
              }
              ws.add(jsonEncode({'id': msg['id'], 'result': const <String, Object?>{}}));
            });
            return;
          }
          if (req.uri.path.startsWith('/devtools/page/') &&
              WebSocketTransformer.isUpgradeRequest(req)) {
            final ws = await WebSocketTransformer.upgrade(req);
            ws.listen((dynamic raw) {
              final msg = jsonDecode(raw as String) as Map<String, Object?>;
              final method = msg['method']! as String;
              final params =
                  (msg['params'] as Map<String, Object?>?) ??
                  const <String, Object?>{};
              pageMethods.add(method);

              if (method == 'Input.insertText') {
                insertedTexts.add((params['text'] as String?) ?? '');
              }
              ws.add(jsonEncode({'id': msg['id'], 'result': const <String, Object?>{}}));

              if (method == 'Page.startScreencast') {
                // Emit a real screencast frame event and verify engine acks it.
                ws.add(
                  jsonEncode({
                    'method': 'Page.screencastFrame',
                    'params': {
                      'data': base64Encode(const <int>[0xFF, 0xD8, 0xFF, 0xD9]),
                      'sessionId': 42,
                      'metadata': {
                        'deviceWidth': 800,
                        'deviceHeight': 600,
                      },
                    },
                  }),
                );
              }
            });
            return;
          }
          req.response.statusCode = 404;
          await req.response.close();
        });

        final engine = ManagedCdpBrowserEngine(
          userDataDir: p.join(tmp.path, 'profile'),
          onLiveNavigation: liveNavUrls.add,
        );
        addTearDown(() async => engine.dispose());

        engine.setViewportVisible(true);
        final endpoint = await engine.ensureRunning(
          externalEndpointUrl: 'http://127.0.0.1:${cdpServer.port}',
        );
        expect(endpoint, 'http://127.0.0.1:${cdpServer.port}');
        expect(engine.tabs, hasLength(1));
        expect(engine.activeTabId, 'tab-1');

        // Screencast frame received & acknowledged.
        await waitUntilCondition(
          () =>
              engine.frameNotifier.value != null &&
              pageMethods.contains('Page.screencastFrameAck'),
        );
        expect(engine.frameNotifier.value, isNotNull);
        expect(engine.frameNotifier.value!.bytes, [0xFF, 0xD8, 0xFF, 0xD9]);
        expect(pageMethods, contains('Page.screencastFrameAck'));

        // Input forwarding (mouse + Unicode/CJK text).
        await engine.dispatchMouseEvent(
          type: 'mousePressed',
          x: 120,
          y: 80,
          button: 'left',
          buttons: 1,
          clickCount: 1,
        );
        await engine.insertText('你好 Polyglot');
        expect(pageMethods, contains('Input.dispatchMouseEvent'));
        expect(insertedTexts, ['你好 Polyglot']);

        // Open a second tab -> auto-activates & triggers auto-reveal callback.
        final tab2 = await engine.newTab(url: 'https://linear.app/polyglot');
        expect(tab2?.id, 'tab-2');
        expect(engine.tabs, hasLength(2));
        expect(engine.activeTabId, 'tab-2');
        expect(liveNavUrls, contains('https://linear.app/polyglot'));

        // Switch back to tab-1, then close tab-2 cleanly.
        expect(await engine.selectTab('tab-1'), isTrue);
        expect(engine.activeTabId, 'tab-1');
        expect(await engine.closeTab('tab-2'), isTrue);
        expect(engine.tabs, hasLength(1));
        expect(browserMethods, containsAll([
          'Target.setDiscoverTargets',
          'Target.createTarget',
          'Target.activateTarget',
          'Target.closeTarget',
        ]));
      },
    );

    test(
      'PolyglotBrowserMcpServer executes docked SPA read, snapshot, click, type, scroll, navigate & screenshot over loopback MCP',
      () async {
        final tmp = Directory.systemTemp.createTempSync('pg_browser_mcp_rpc_');
        addTearDown(() {
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });

        final settings = SettingsService(
          store: JsonStore(filePath: p.join(tmp.path, 'settings.json')),
        );
        final popup = _FakePopupBackend();
        final service = BuiltInBrowserService(
          settingsService: settings,
          paths: AppPaths(appDataDir: tmp.path),
          backend: popup,
          processRunner: const NoopProcessRunner(),
          profileImporter: ChromiumProfileImporter(
            customUserDataDirs: const {},
            customExecutablePaths: const {},
          ),
        );
        addTearDown(service.dispose);

        final dockedRequests = <String?>[];
        service.registerDockedHost(dockedRequests.add);
        final docked = _FakeDockedController();
        service.attachDockedController(docked);

        final mcp = PolyglotBrowserMcpServer(delegate: service);
        await mcp.ensureStarted();
        addTearDown(mcp.close);

        // 1. tools/list advertises all 11 browser tools (including multi-tab browser_tabs).
        final listRes = await _postMcp(mcp, {
          'jsonrpc': '2.0',
          'id': 1,
          'method': 'tools/list',
        });
        final tools = ((listRes['result']! as Map)['tools']! as List)
            .map((t) => (t as Map)['name'] as String)
            .toSet();
        expect(
          tools,
          containsAll([
            'browser_status',
            'browser_open',
            'browser_read_page',
            'browser_snapshot',
            'browser_click',
            'browser_type',
            'browser_scroll',
            'browser_navigate',
            'browser_screenshot',
            'browser_tabs',
            'browser_search_history',
          ]),
        );

        // 2. browser_open routes into docked tab (not popup).
        final openRes = await _postMcp(mcp, {
          'jsonrpc': '2.0',
          'id': 2,
          'method': 'tools/call',
          'params': {
            'name': 'browser_open',
            'arguments': {'url': 'https://linear.app/polyglot'},
          },
        });
        expect((openRes['result']! as Map)['isError'], isFalse);
        expect(docked.url, 'https://linear.app/polyglot');
        expect(dockedRequests, ['https://linear.app/polyglot']);
        expect(popup.openedPopupUrls, isEmpty);

        // 3. browser_read_page reads live rendered DOM on active SPA.
        final readRes = await _postMcp(mcp, {
          'jsonrpc': '2.0',
          'id': 3,
          'method': 'tools/call',
          'params': {
            'name': 'browser_read_page',
            'arguments': {'url': 'https://linear.app/polyglot'},
          },
        });
        final readText =
            (((readRes['result']! as Map)['content']! as List).first as Map)['text']
                as String;
        expect(readText, contains('Rendered SPA content from docked WebView'));
        expect(readText, contains('docked_dom'));

        // 4. browser_snapshot returns interactive element refs.
        final snapRes = await _postMcp(mcp, {
          'jsonrpc': '2.0',
          'id': 4,
          'method': 'tools/call',
          'params': {'name': 'browser_snapshot', 'arguments': const <String, Object?>{}},
        });
        final snapText =
            (((snapRes['result']! as Map)['content']! as List).first as Map)['text']
                as String;
        expect(snapText, contains('"ref": "e1"'));
        expect(snapText, contains('Create Issue'));

        // 5. browser_click, browser_type, browser_scroll, browser_navigate.
        for (final call in [
          (5, 'browser_click', {'ref': 'e1'}),
          (6, 'browser_type', {'ref': 'e2', 'text': 'bug', 'submit': true}),
          (7, 'browser_scroll', {'direction': 'down', 'pixels': 640}),
          (8, 'browser_navigate', {'action': 'back'}),
        ]) {
          final res = await _postMcp(mcp, {
            'jsonrpc': '2.0',
            'id': call.$1,
            'method': 'tools/call',
            'params': {'name': call.$2, 'arguments': call.$3},
          });
          expect((res['result']! as Map)['isError'], isFalse);
        }
        expect(docked.historyActions, ['back']);

        // 6. browser_screenshot returns a standard MCP image content block.
        final shotRes = await _postMcp(mcp, {
          'jsonrpc': '2.0',
          'id': 9,
          'method': 'tools/call',
          'params': {'name': 'browser_screenshot', 'arguments': const <String, Object?>{}},
        });
        final shotContent =
            (shotRes['result']! as Map)['content']! as List<Object?>;
        final imageBlock = shotContent.first! as Map<Object?, Object?>;
        expect(imageBlock['type'], 'image');
        expect(imageBlock['mimeType'], 'image/png');
        expect((imageBlock['data']! as String).isNotEmpty, isTrue);

        // 7. Auto-cookie sync harvests cookies from docked controller cleanly.
        service.notifyDockedStateChanged(pageFinished: true);
        await waitUntilCondition(
          () => service.authenticatedDomains.contains('github.com'),
        );
        expect(service.authenticatedDomains, contains('github.com'));
      },
    );

    testWidgets(
      'ContextPanel hosts inline DockedBrowserTab & BrowserSettingsTab switches MCP providers',
      (tester) async {
        tester.view.physicalSize = const Size(1200, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final tmp = Directory.systemTemp.createTempSync('pg_docked_ui_');
        addTearDown(() {
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });

        final settings = SettingsService(
          store: JsonStore(filePath: p.join(tmp.path, 'settings.json')),
        );
        final browserService = BuiltInBrowserService(
          settingsService: settings,
          paths: AppPaths(appDataDir: tmp.path),
          processRunner: const NoopProcessRunner(
            foundPaths: <String, String?>{'npx': r'C:\nodejs\npx.cmd'},
          ),
          profileImporter: ChromiumProfileImporter(
            customUserDataDirs: const {},
            customExecutablePaths: const {},
          ),
        );
        addTearDown(browserService.dispose);
        final logBuffer = LogBuffer();
        var activeTab = ContextPanelTab.browser;

        await tester.pumpWidget(
          MaterialApp(
            locale: const Locale('en'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            theme: buildPolyglotTheme(
              brightness: Brightness.dark,
              accentId: 'supernova',
            ),
            home: Scaffold(
              body: Row(
                children: [
                  Expanded(
                    child: SingleChildScrollView(
                      child: BrowserSettingsTab(
                        settingsService: settings,
                        browserService: browserService,
                      ),
                    ),
                  ),
                  ContextPanel(
                    isOpen: true,
                    activeTab: activeTab,
                    onSelectTab: (t) => activeTab = t,
                    logBuffer: logBuffer,
                    settings: settings.settings,
                    settingsService: settings,
                    browserService: browserService,
                    width: 440,
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byType(DockedBrowserTab), findsOneWidget);
        expect(find.text('Polyglot Docked Browser'), findsOneWidget);
        expect(find.text('New Tab'), findsOneWidget);
        expect(find.byTooltip('New tab'), findsOneWidget);
        expect(find.text('Playwright'), findsOneWidget);
        expect(find.text('DevTools'), findsOneWidget);

        // Switch AI browsing mode to Playwright in Settings -> Browser.
        await tester.ensureVisible(find.text('Playwright'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Playwright'));
        await tester.pumpAndSettle();
        expect(
          settings.settings.browserMcpProvider,
          BrowserMcpProvider.playwrightMcp,
        );
        // Happy path hides technical Node/npx warnings when npx is ready.
        expect(find.textContaining('Node.js is needed'), findsNothing);
      },
    );

    test(
      'CdpBrowserBridge.fetchCookies prefers browser-level Storage.getCookies across all tabs',
      () async {
        final prevOverrides = HttpOverrides.current;
        HttpOverrides.global = null;
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        final queriedMethods = <String>[];
        addTearDown(() async {
          HttpOverrides.global = prevOverrides;
          await server.close(force: true);
        });

        server.listen((HttpRequest req) async {
          if (req.uri.path == '/json/version') {
            req.response.headers.contentType = ContentType.json;
            req.response.write(
              jsonEncode({
                'Browser': 'Edg/158.0.0.0',
                'webSocketDebuggerUrl':
                    'ws://127.0.0.1:${server.port}/devtools/browser/1',
              }),
            );
            await req.response.close();
            return;
          }
          if (req.uri.path == '/json/list') {
            req.response.headers.contentType = ContentType.json;
            req.response.write(
              jsonEncode([
                {
                  'id': 'tab-0',
                  'type': 'page',
                  'title': 'about:blank',
                  'url': 'about:blank',
                  'webSocketDebuggerUrl':
                      'ws://127.0.0.1:${server.port}/devtools/page/tab-0',
                },
                {
                  'id': 'tab-1',
                  'type': 'page',
                  'title': 'Linear',
                  'url': 'https://linear.app/polyglot',
                  'webSocketDebuggerUrl':
                      'ws://127.0.0.1:${server.port}/devtools/page/tab-1',
                },
              ]),
            );
            await req.response.close();
            return;
          }
          if (req.uri.path == '/devtools/browser/1' &&
              WebSocketTransformer.isUpgradeRequest(req)) {
            final ws = await WebSocketTransformer.upgrade(req);
            ws.listen((dynamic raw) {
              final msg = jsonDecode(raw as String) as Map<String, Object?>;
              queriedMethods.add(msg['method']! as String);
              ws.add(
                jsonEncode({
                  'id': msg['id'],
                  'result': {
                    'cookies': [
                      {
                        'name': 'lin_sess',
                        'value': 'secret',
                        'domain': '.linear.app',
                        'path': '/',
                        'secure': true,
                        'httpOnly': true,
                      },
                    ],
                  },
                }),
              );
            });
            return;
          }
          req.response.statusCode = 404;
          await req.response.close();
        });

        const bridge = CdpBrowserBridge();
        final cookies = await bridge.fetchCookies(
          'http://127.0.0.1:${server.port}',
        );
        expect(queriedMethods, ['Storage.getCookies']);
        expect(cookies, hasLength(1));
        expect(cookies.first.domain, '.linear.app');
        expect(cookies.first.source, 'cdp');
      },
    );

    test(
      'ManagedCdpBrowserEngine preserves fractional Windows HiDPI scale in launch args & JPEG screencast params',
      () {
        expect(ManagedCdpBrowserEngine.formatDeviceScaleFactor(1.0), '1');
        expect(ManagedCdpBrowserEngine.formatDeviceScaleFactor(1.25), '1.25');
        expect(ManagedCdpBrowserEngine.formatDeviceScaleFactor(1.5), '1.5');
        expect(ManagedCdpBrowserEngine.formatDeviceScaleFactor(1.75), '1.75');
        expect(ManagedCdpBrowserEngine.formatDeviceScaleFactor(2.0), '2');
        expect(ManagedCdpBrowserEngine.formatDeviceScaleFactor(2.5), '2.5');
        expect(ManagedCdpBrowserEngine.formatDeviceScaleFactor(4.0), '2.5');

        expect(
          ManagedCdpBrowserEngine.resolveDefaultDeviceScaleFactor(
            detectedDpr: 1.5,
            isMacOS: false,
          ),
          1.5,
        );
        expect(
          ManagedCdpBrowserEngine.resolveDefaultDeviceScaleFactor(
            detectedDpr: 1.25,
            isMacOS: false,
          ),
          1.25,
        );

        final launchArgs = ManagedCdpBrowserEngine.buildLaunchArgs(
          port: 9223,
          userDataDir: '/tmp/polyglot-browser',
          viewportWidth: 900,
          viewportHeight: 600,
          deviceScaleFactor: 1.5,
        );
        expect(launchArgs, contains('--headless=new'));
        expect(launchArgs, contains('--window-size=900,600'));
        expect(launchArgs, contains('--force-device-scale-factor=1.5'));

        final screencast = ManagedCdpBrowserEngine.buildScreencastParams(
          viewportWidth: 900,
          viewportHeight: 600,
          deviceScaleFactor: 1.5,
        );
        expect(screencast['format'], 'jpeg');
        expect(screencast['quality'], 90);
        expect(screencast['maxWidth'], 1350);
        expect(screencast['maxHeight'], 900);
        expect(screencast['everyNthFrame'], 1);
      },
    );

    test(
      'ManagedCdpBrowserEngine streams JPEG, upgrades to crisp PNG settle frame on idle, and supports fire-and-forget input',
      () async {
        final prevOverrides = HttpOverrides.current;
        HttpOverrides.global = null;
        final cdpServer = await HttpServer.bind(
          InternetAddress.loopbackIPv4,
          0,
        );
        final tmp = Directory.systemTemp.createTempSync('pg_cdp_settle_');
        addTearDown(() async {
          HttpOverrides.global = prevOverrides;
          await cdpServer.close(force: true);
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });

        Map<String, Object?>? lastScreencastParams;
        final dispatchedMouseEvents = <Map<String, Object?>>[];
        var screenshotRequests = 0;
        const fakeJpeg = <int>[0xFF, 0xD8, 0xFF, 0xD9];
        const fakePng = <int>[0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A];

        cdpServer.listen((HttpRequest req) async {
          if (req.uri.path == '/json/version') {
            req.response.headers.contentType = ContentType.json;
            req.response.write(
              jsonEncode({
                'Browser': 'Edg/158.0.0.0',
                'webSocketDebuggerUrl':
                    'ws://127.0.0.1:${cdpServer.port}/devtools/browser/main',
              }),
            );
            await req.response.close();
            return;
          }
          if (req.uri.path == '/json/list') {
            req.response.headers.contentType = ContentType.json;
            req.response.write(
              jsonEncode([
                {
                  'id': 'tab-1',
                  'type': 'page',
                  'title': 'GitHub',
                  'url': 'https://github.com',
                  'webSocketDebuggerUrl':
                      'ws://127.0.0.1:${cdpServer.port}/devtools/page/tab-1',
                },
              ]),
            );
            await req.response.close();
            return;
          }
          if (req.uri.path == '/devtools/browser/main' &&
              WebSocketTransformer.isUpgradeRequest(req)) {
            final ws = await WebSocketTransformer.upgrade(req);
            ws.listen((dynamic raw) {
              final msg = jsonDecode(raw as String) as Map<String, Object?>;
              ws.add(
                jsonEncode({
                  'id': msg['id'],
                  'result': const <String, Object?>{},
                }),
              );
            });
            return;
          }
          if (req.uri.path == '/devtools/page/tab-1' &&
              WebSocketTransformer.isUpgradeRequest(req)) {
            final ws = await WebSocketTransformer.upgrade(req);
            ws.listen((dynamic raw) {
              final msg = jsonDecode(raw as String) as Map<String, Object?>;
              final method = msg['method']! as String;
              final params =
                  (msg['params'] as Map<String, Object?>?) ??
                  const <String, Object?>{};
              if (method == 'Input.dispatchMouseEvent') {
                dispatchedMouseEvents.add(params);
                // Intentionally do NOT send a JSON-RPC reply to verify
                // fireAndForget returns immediately without timing out.
                return;
              }
              if (method == 'Page.startScreencast') {
                lastScreencastParams = params;
                ws.add(
                  jsonEncode({
                    'id': msg['id'],
                    'result': const <String, Object?>{},
                  }),
                );
                ws.add(
                  jsonEncode({
                    'method': 'Page.screencastFrame',
                    'params': {
                      'data': base64Encode(fakeJpeg),
                      'sessionId': 7,
                      'metadata': {'deviceWidth': 900, 'deviceHeight': 600},
                    },
                  }),
                );
                return;
              }
              if (method == 'Page.captureScreenshot') {
                screenshotRequests += 1;
                // First call is _captureInitialPreviewFrame (leave empty so
                // the live JPEG frame is tested cleanly); second call is the
                // idle settle PNG upgrade.
                final payload = screenshotRequests >= 2
                    ? <String, Object?>{'data': base64Encode(fakePng)}
                    : const <String, Object?>{};
                ws.add(jsonEncode({'id': msg['id'], 'result': payload}));
                return;
              }
              ws.add(
                jsonEncode({
                  'id': msg['id'],
                  'result': const <String, Object?>{},
                }),
              );
            });
            return;
          }
          req.response.statusCode = 404;
          await req.response.close();
        });

        final engine = ManagedCdpBrowserEngine(
          userDataDir: p.join(tmp.path, 'profile'),
          initialDeviceScaleFactor: 1.5,
          settleFrameDelay: const Duration(milliseconds: 60),
        );
        addTearDown(() async => engine.dispose());

        engine.setViewportSize(900, 600, deviceScaleFactor: 1.5);
        engine.setViewportVisible(true);
        await engine.ensureRunning(
          externalEndpointUrl: 'http://127.0.0.1:${cdpServer.port}',
        );

        await waitUntilCondition(
          () =>
              lastScreencastParams != null &&
              engine.frameNotifier.value != null,
        );
        expect(lastScreencastParams?['format'], 'jpeg');
        expect(lastScreencastParams?['quality'], 90);
        expect(lastScreencastParams?['maxWidth'], 1350);
        expect(lastScreencastParams?['maxHeight'], 900);
        expect(engine.frameNotifier.value?.bytes, fakeJpeg);
        expect(engine.frameNotifier.value?.isLossless, isFalse);

        // After idle settle debounce, engine upgrades frame to lossless PNG.
        await waitUntilCondition(
          () => engine.frameNotifier.value?.isLossless == true,
        );
        expect(engine.frameNotifier.value?.bytes, fakePng);
        expect(engine.frameNotifier.value?.isLossless, isTrue);
        expect(engine.frameNotifier.value?.deviceWidth, 900);

        // Fire-and-forget mouse move returns immediately even without RPC ack.
        await engine.dispatchMouseEvent(
          type: 'mouseMoved',
          x: 240,
          y: 180,
          fireAndForget: true,
        );
        await waitUntilCondition(() => dispatchedMouseEvents.isNotEmpty);
        expect(dispatchedMouseEvents, hasLength(1));
        expect(dispatchedMouseEvents.first['type'], 'mouseMoved');
        expect(dispatchedMouseEvents.first['x'], 240);
      },
    );

    test(
      'CdpInputCoalescer collapses high-frequency moves and sums wheel deltas over 16ms windows',
      () async {
        final moves = <(double x, double y)>[];
        final wheels = <(double dx, double dy)>[];

        final coalescer = CdpInputCoalescer(
          interval: const Duration(milliseconds: 20),
          onDispatchMove: ({
            required double x,
            required double y,
            required String button,
            required int buttons,
            required int modifiers,
          }) {
            moves.add((x, y));
          },
          onDispatchWheel: ({
            required double x,
            required double y,
            required double deltaX,
            required double deltaY,
            required int modifiers,
          }) {
            wheels.add((deltaX, deltaY));
          },
        );
        addTearDown(coalescer.dispose);

        // 20 rapid moves -> immediate leading edge + single trailing latest pos
        for (var i = 0; i < 20; i++) {
          coalescer.scheduleMove(x: i * 10.0, y: i * 5.0);
        }
        expect(moves, [(0.0, 0.0)]);
        await waitUntilCondition(() => moves.length >= 2);
        expect(moves, [(0.0, 0.0), (190.0, 95.0)]);

        // flushMoveNow delivers latest move synchronously before click
        coalescer.scheduleMove(x: 300, y: 100);
        coalescer.scheduleMove(x: 315, y: 112);
        coalescer.flushMoveNow();
        expect(moves.last, (315.0, 112.0));

        // 5 rapid wheel ticks -> leading tick immediately + summed remaining 4
        for (var i = 0; i < 5; i++) {
          coalescer.scheduleWheel(x: 100, y: 100, deltaX: 2.0, deltaY: 30.0);
        }
        expect(wheels, [(2.0, 30.0)]);
        await waitUntilCondition(() => wheels.length >= 2);
        expect(wheels, [(2.0, 30.0), (8.0, 120.0)]);
      },
    );

    testWidgets(
      'DockedBrowserTab syncs display DPR into ManagedCdpBrowserEngine before launch on Start Page',
      (tester) async {
        final tmp = Directory.systemTemp.createTempSync('pg_docked_dpr_');
        addTearDown(() {
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });

        final settings = SettingsService(
          store: JsonStore(filePath: p.join(tmp.path, 'settings.json')),
        );
        final engine = ManagedCdpBrowserEngine(
          userDataDir: p.join(tmp.path, 'browser_profile'),
          initialDeviceScaleFactor: 1.0,
        );
        final browserService = BuiltInBrowserService(
          settingsService: settings,
          paths: AppPaths(appDataDir: tmp.path),
          cdpEngine: engine,
        );
        addTearDown(browserService.dispose);

        tester.view.devicePixelRatio = 1.5;
        tester.view.physicalSize = const Size(1140, 930);
        addTearDown(() {
          tester.view.resetDevicePixelRatio();
          tester.view.resetPhysicalSize();
        });

        await tester.pumpWidget(
          MaterialApp(
            locale: const Locale('en'),
            theme: buildPolyglotTheme(
              brightness: Brightness.dark,
              accentId: 'supernova',
            ),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: SizedBox(
                width: 760,
                height: 620,
                child: DockedBrowserTab(
                  browserService: browserService,
                  settingsService: settings,
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        // Even before navigating away from the Start Page, the engine already
        // captured the host display's 1.5x HiDPI scale factor.
        expect(engine.deviceScaleFactor, 1.5);
      },
    );

    test(
      'ManagedCdpBrowserEngine detects Windows lockfile without DevToolsActivePort and reclaims orphaned CDP instance via Browser.close',
      () async {
        final prevOverrides = HttpOverrides.current;
        HttpOverrides.global = null;
        final tmp = Directory.systemTemp.createTempSync('pg_win_lockfile_');
        final orphanServer = await HttpServer.bind(
          InternetAddress.loopbackIPv4,
          0,
        );
        var serverClosed = false;
        var receivedBrowserClose = false;
        addTearDown(() async {
          HttpOverrides.global = prevOverrides;
          if (!serverClosed) {
            await orphanServer.close(force: true);
          }
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });

        // Simulate Windows Edge 158+ leaving `lockfile` with NO `SingletonLock`
        // and NO `DevToolsActivePort`.
        final lockFile = File(p.join(tmp.path, 'lockfile'));
        lockFile.writeAsStringSync('');

        orphanServer.listen((HttpRequest req) async {
          if (req.uri.path == '/json/version') {
            req.response.headers.contentType = ContentType.json;
            req.response.write(
              jsonEncode({
                'Browser': 'Edg/158.0.4370.61',
                'webSocketDebuggerUrl':
                    'ws://127.0.0.1:${orphanServer.port}/devtools/browser/orphan',
              }),
            );
            await req.response.close();
            return;
          }
          if (req.uri.path == '/json/list') {
            req.response.headers.contentType = ContentType.json;
            req.response.write(jsonEncode(const <Object?>[]));
            await req.response.close();
            return;
          }
          if (req.uri.path == '/devtools/browser/orphan' &&
              WebSocketTransformer.isUpgradeRequest(req)) {
            final ws = await WebSocketTransformer.upgrade(req);
            ws.listen((dynamic raw) async {
              final msg = jsonDecode(raw as String) as Map<String, Object?>;
              if (msg['method'] == 'Browser.close') {
                receivedBrowserClose = true;
                ws.add(
                  jsonEncode({
                    'id': msg['id'],
                    'result': const <String, Object?>{},
                  }),
                );
                await ws.close();
                if (!serverClosed) {
                  serverClosed = true;
                  await orphanServer.close(force: true);
                }
              }
            });
            return;
          }
          req.response.statusCode = 404;
          await req.response.close();
        });

        final engine = ManagedCdpBrowserEngine(
          userDataDir: tmp.path,
          preferredPort: orphanServer.port,
        );
        addTearDown(engine.dispose);

        final reused = await engine.reclaimProfileInstanceForTesting();
        expect(reused, isNull);
        expect(receivedBrowserClose, isTrue);
        if (Platform.isWindows) {
          expect(lockFile.existsSync(), isFalse);
        }
      },
    );

    test(
      'ManagedCdpBrowserEngine defaults to zero background PNG stalls, uses JPEG initial preview, applies decode-paced screencastFrameAck backpressure, and supports fire-and-forget keyboard input',
      () async {
        final prevOverrides = HttpOverrides.current;
        HttpOverrides.global = null;
        final cdpServer = await HttpServer.bind(
          InternetAddress.loopbackIPv4,
          0,
        );
        final tmp = Directory.systemTemp.createTempSync('pg_cdp_backpressure_');
        addTearDown(() async {
          HttpOverrides.global = prevOverrides;
          await cdpServer.close(force: true);
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });

        final screenshotCalls = <Map<String, Object?>>[];
        final ackedSessions = <int>[];
        final insertedTexts = <String>[];
        final dispatchedKeys = <Map<String, Object?>>[];
        const fakeJpeg = <int>[0xFF, 0xD8, 0xFF, 0xD9];

        cdpServer.listen((HttpRequest req) async {
          if (req.uri.path == '/json/version') {
            req.response.headers.contentType = ContentType.json;
            req.response.write(
              jsonEncode({
                'Browser': 'Edg/158.0.0.0',
                'webSocketDebuggerUrl':
                    'ws://127.0.0.1:${cdpServer.port}/devtools/browser/main',
              }),
            );
            await req.response.close();
            return;
          }
          if (req.uri.path == '/json/list') {
            req.response.headers.contentType = ContentType.json;
            req.response.write(
              jsonEncode([
                {
                  'id': 'tab-bp',
                  'type': 'page',
                  'title': 'GitHub Login',
                  'url': 'https://github.com/login',
                  'webSocketDebuggerUrl':
                      'ws://127.0.0.1:${cdpServer.port}/devtools/page/tab-bp',
                },
              ]),
            );
            await req.response.close();
            return;
          }
          if (req.uri.path == '/devtools/browser/main' &&
              WebSocketTransformer.isUpgradeRequest(req)) {
            final ws = await WebSocketTransformer.upgrade(req);
            ws.listen((dynamic raw) {
              final msg = jsonDecode(raw as String) as Map<String, Object?>;
              ws.add(
                jsonEncode({
                  'id': msg['id'],
                  'result': const <String, Object?>{},
                }),
              );
            });
            return;
          }
          if (req.uri.path == '/devtools/page/tab-bp' &&
              WebSocketTransformer.isUpgradeRequest(req)) {
            final ws = await WebSocketTransformer.upgrade(req);
            ws.listen((dynamic raw) {
              final msg = jsonDecode(raw as String) as Map<String, Object?>;
              final method = msg['method']! as String;
              final params =
                  (msg['params'] as Map<String, Object?>?) ??
                  const <String, Object?>{};
              if (method == 'Page.screencastFrameAck') {
                final sid = params['sessionId'];
                if (sid is int) ackedSessions.add(sid);
                return;
              }
              if (method == 'Input.insertText') {
                insertedTexts.add((params['text'] as String?) ?? '');
                // No reply sent -> verifies fireAndForget never blocks!
                return;
              }
              if (method == 'Input.dispatchKeyEvent') {
                dispatchedKeys.add(params);
                return;
              }
              if (method == 'Page.captureScreenshot') {
                screenshotCalls.add(params);
                ws.add(
                  jsonEncode({
                    'id': msg['id'],
                    'result': const <String, Object?>{},
                  }),
                );
                return;
              }
              if (method == 'Page.startScreencast') {
                ws.add(
                  jsonEncode({
                    'id': msg['id'],
                    'result': const <String, Object?>{},
                  }),
                );
                ws.add(
                  jsonEncode({
                    'method': 'Page.screencastFrame',
                    'params': {
                      'data': base64Encode(fakeJpeg),
                      'sessionId': 42,
                      'metadata': {'deviceWidth': 900, 'deviceHeight': 600},
                    },
                  }),
                );
                return;
              }
              ws.add(
                jsonEncode({
                  'id': msg['id'],
                  'result': const <String, Object?>{},
                }),
              );
            });
            return;
          }
          req.response.statusCode = 404;
          await req.response.close();
        });

        final engine = ManagedCdpBrowserEngine(
          userDataDir: p.join(tmp.path, 'profile'),
          initialDeviceScaleFactor: 1.5,
        );
        addTearDown(() async => engine.dispose());

        // Default settleFrameDelay is Duration.zero so caret blinks never
        // trigger 880ms Windows PNG capture stalls.
        expect(engine.settleFrameDelay, Duration.zero);

        // Attach a live viewport listener to activate decode-paced ack.
        int? receivedSessionId;
        void onFrame() {
          receivedSessionId = engine.frameNotifier.value?.screencastSessionId;
        }

        engine.frameNotifier.addListener(onFrame);
        addTearDown(() => engine.frameNotifier.removeListener(onFrame));

        engine.setViewportSize(900, 600, deviceScaleFactor: 1.5);
        engine.setViewportVisible(true);
        await engine.ensureRunning(
          externalEndpointUrl: 'http://127.0.0.1:${cdpServer.port}',
        );

        await waitUntilCondition(() => receivedSessionId == 42);
        expect(receivedSessionId, 42);
        // Ack is deferred until the renderer decodes and calls ackScreencastFrame!
        expect(ackedSessions, isEmpty);
        engine.ackScreencastFrame(receivedSessionId);
        await waitUntilCondition(() => ackedSessions.isNotEmpty);
        expect(ackedSessions, const <int>[42]);

        // Initial preview uses fast JPEG (not PNG), and no follow-up PNG
        // settle capture fires because settleFrameDelay == Duration.zero.
        expect(screenshotCalls, hasLength(1));
        expect(screenshotCalls.first['format'], 'jpeg');
        final settleBarrier = Completer<void>();
        Timer(const Duration(milliseconds: 50), settleBarrier.complete);
        await settleBarrier.future;
        expect(screenshotCalls, hasLength(1));

        // Fire-and-forget text & key dispatch return immediately without RPC replies.
        await engine.insertText('secret!@#', fireAndForget: true);
        await engine.dispatchKeyEvent(
          type: 'keyDown',
          key: 'Enter',
          code: 'Enter',
          windowsVirtualKeyCode: 13,
          text: '\r',
          fireAndForget: true,
        );
        await waitUntilCondition(
          () => insertedTexts.isNotEmpty && dispatchedKeys.isNotEmpty,
        );
        expect(insertedTexts, const <String>['secret!@#']);
        expect(dispatchedKeys, hasLength(1));
        expect(dispatchedKeys.first['type'], 'keyDown');
        expect(dispatchedKeys.first['text'], '\r');
      },
    );

    testWidgets(
      'DockedBrowserTab attaches TextInput with a valid viewId (required by Flutter Windows), commits text via Input.insertText, and dispatches Enter with text=\\r',
      (tester) async {
        final tmp = Directory.systemTemp.createTempSync('pg_docked_typing_');
        HttpServer? cdpServer;
        addTearDown(() async {
          await cdpServer?.close(force: true);
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });

        // Valid 1x1 transparent PNG so RawImage renders the live viewport.
        final tinyPngBytes = base64Decode(
          'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
        );
        final insertedTexts = <String>[];
        final dispatchedKeys = <Map<String, Object?>>[];

        final settingsService = SettingsService(
          store: JsonStore(filePath: p.join(tmp.path, 'settings.json')),
        );
        late final BuiltInBrowserService browserService;
        await tester.runAsync(() async {
          await settingsService.setBuiltInBrowserEnabled(true);
          browserService = BuiltInBrowserService(
            settingsService: settingsService,
            paths: AppPaths(appDataDir: tmp.path),
            processRunner: const NoopProcessRunner(),
          );
          await HttpOverrides.runWithHttpOverrides(() async {
            final server = await HttpServer.bind(
              InternetAddress.loopbackIPv4,
              0,
            );
            cdpServer = server;
            server.listen((HttpRequest req) async {
              if (req.uri.path == '/json/version') {
                req.response.headers.contentType = ContentType.json;
                req.response.write(
                  jsonEncode({
                    'Browser': 'Edg/158.0.0.0',
                    'webSocketDebuggerUrl':
                        'ws://127.0.0.1:${server.port}/devtools/browser/main',
                  }),
                );
                await req.response.close();
                return;
              }
              if (req.uri.path == '/json/list') {
                req.response.headers.contentType = ContentType.json;
                req.response.write(
                  jsonEncode([
                    {
                      'id': 'tab-login',
                      'type': 'page',
                      'title': 'Sign in to GitHub',
                      'url': 'https://github.com/login',
                      'webSocketDebuggerUrl':
                          'ws://127.0.0.1:${server.port}/devtools/page/tab-login',
                    },
                  ]),
                );
                await req.response.close();
                return;
              }
              if (req.uri.path == '/devtools/browser/main' &&
                  WebSocketTransformer.isUpgradeRequest(req)) {
                final ws = await WebSocketTransformer.upgrade(req);
                ws.listen((dynamic raw) {
                  final msg = jsonDecode(raw as String) as Map<String, Object?>;
                  ws.add(
                    jsonEncode({
                      'id': msg['id'],
                      'result': const <String, Object?>{},
                    }),
                  );
                });
                return;
              }
              if (req.uri.path == '/devtools/page/tab-login' &&
                  WebSocketTransformer.isUpgradeRequest(req)) {
                final ws = await WebSocketTransformer.upgrade(req);
                ws.listen((dynamic raw) {
                  final msg = jsonDecode(raw as String) as Map<String, Object?>;
                  final method = msg['method']! as String;
                  final params =
                      (msg['params'] as Map<String, Object?>?) ??
                      const <String, Object?>{};
                  if (method == 'Input.insertText') {
                    insertedTexts.add((params['text'] as String?) ?? '');
                    return;
                  }
                  if (method == 'Input.dispatchKeyEvent') {
                    dispatchedKeys.add(params);
                    return;
                  }
                  if (method == 'Page.startScreencast') {
                    ws.add(
                      jsonEncode({
                        'id': msg['id'],
                        'result': const <String, Object?>{},
                      }),
                    );
                    ws.add(
                      jsonEncode({
                        'method': 'Page.screencastFrame',
                        'params': {
                          'data': base64Encode(tinyPngBytes),
                          'sessionId': 9,
                          'metadata': {'deviceWidth': 800, 'deviceHeight': 600},
                        },
                      }),
                    );
                    return;
                  }
                  ws.add(
                    jsonEncode({
                      'id': msg['id'],
                      'result': const <String, Object?>{},
                    }),
                  );
                });
                return;
              }
              req.response.statusCode = 404;
              await req.response.close();
            });

            browserService.cdpEngine.setViewportVisible(true);
            await browserService.cdpEngine.ensureRunning(
              externalEndpointUrl: 'http://127.0.0.1:${server.port}',
            );
            await waitUntilCondition(
              () => browserService.cdpEngine.frameNotifier.value != null,
            );
          }, PassthroughHttpOverrides());
        });
        addTearDown(browserService.dispose);
        expect(browserService.cdpEngine.isRunning, isTrue);
        expect(browserService.cdpEngine.frameNotifier.value, isNotNull);

        await tester.pumpWidget(
          MaterialApp(
            theme: buildPolyglotTheme(
              brightness: Brightness.dark,
              accentId: 'supernova',
            ),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: SizedBox(
                width: 800,
                height: 600,
                child: DockedBrowserTab(
                  browserService: browserService,
                  settingsService: settingsService,
                  isVisible: true,
                ),
              ),
            ),
          ),
        );
        for (var i = 0; i < 40; i++) {
          await tester.pump();
          if (find.byType(RawImage).evaluate().isNotEmpty) break;
          await tester.runAsync(() async {
            final c = Completer<void>();
            Timer(const Duration(milliseconds: 15), c.complete);
            await c.future;
          });
        }
        await tester.pump();

        expect(find.byType(RawImage), findsOneWidget);

        // Tap the live viewport to focus it and open the TextInputConnection.
        await tester.tap(find.byType(RawImage));
        await tester.pump();

        // Flutter Windows TextInputPlugin rejects TextInput.setClient when
        // viewId is null; assert that DockedBrowserTab supplies an integer
        // viewId and valid collapsed selection (offset 0).
        final setClientCall = tester.testTextInput.log.lastWhere(
          (c) => c.method == 'TextInput.setClient',
        );
        final clientConfig =
            (setClientCall.arguments as List<dynamic>)[1]
                as Map<dynamic, dynamic>;
        expect(clientConfig['viewId'], isA<int>());
        expect(
          tester.testTextInput.editingState?['selectionBase'],
          0,
        );

        // Simulate OS TextInput committing ASCII and CJK characters.
        tester.testTextInput.updateEditingValue(
          const TextEditingValue(
            text: 'octocat@github.com',
            selection: TextSelection.collapsed(offset: 18),
          ),
        );
        await tester.pump();
        tester.testTextInput.updateEditingValue(
          const TextEditingValue(
            text: '你好',
            selection: TextSelection.collapsed(offset: 2),
          ),
        );
        await tester.pump();

        // Press Enter -> sends keyDown with text='\r' (submits HTML forms!).
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pump();

        await tester.runAsync(
          () => waitUntilCondition(
            () =>
                insertedTexts.length >= 2 &&
                dispatchedKeys.any(
                  (k) =>
                      k['type'] == 'keyDown' &&
                      k['key'] == 'Enter' &&
                      k['text'] == '\r',
                ),
            timeout: const Duration(seconds: 3),
          ),
        );
        expect(insertedTexts, const <String>['octocat@github.com', '你好']);
        expect(
          dispatchedKeys.any(
            (k) => k['type'] == 'keyDown' && k['key'] == 'Enter' && k['text'] == '\r',
          ),
          isTrue,
        );
      },
    );

    test(
      'ManagedCdpBrowserEngine reclaims foreground focus & refreshes screencast when Chrome spawns ignored chrome:// or extension pages in managed mode',
      () async {
        final prevOverrides = HttpOverrides.current;
        HttpOverrides.global = null;
        final cdpServer = await HttpServer.bind(
          InternetAddress.loopbackIPv4,
          0,
        );
        final tmp = Directory.systemTemp.createTempSync('pg_cdp_focus_');
        addTearDown(() async {
          HttpOverrides.global = prevOverrides;
          await cdpServer.close(force: true);
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });

        final pages = <Map<String, Object?>>[
          {
            'id': 'tab-1',
            'type': 'page',
            'title': 'Portal · Workspace',
            'url': 'https://portal.internal.example/',
            'webSocketDebuggerUrl':
                'ws://127.0.0.1:${cdpServer.port}/devtools/page/tab-1',
          },
        ];
        WebSocket? browserSocket;
        final activatedTargets = <String>[];
        final closedTargets = <String>[];
        var bringToFrontCount = 0;
        var startScreencastCount = 0;
        var nextSessionId = 100;

        cdpServer.listen((HttpRequest req) async {
          if (req.uri.path == '/json/version') {
            req.response.headers.contentType = ContentType.json;
            req.response.write(
              jsonEncode({
                'Browser': 'Chrome/158.0.0.0',
                'webSocketDebuggerUrl':
                    'ws://127.0.0.1:${cdpServer.port}/devtools/browser/main',
              }),
            );
            await req.response.close();
            return;
          }
          if (req.uri.path == '/json/list') {
            req.response.headers.contentType = ContentType.json;
            req.response.write(jsonEncode(pages));
            await req.response.close();
            return;
          }
          if (req.uri.path == '/devtools/browser/main' &&
              WebSocketTransformer.isUpgradeRequest(req)) {
            final ws = await WebSocketTransformer.upgrade(req);
            browserSocket = ws;
            ws.listen((dynamic raw) {
              final msg = jsonDecode(raw as String) as Map<String, Object?>;
              final method = msg['method']! as String;
              final params =
                  (msg['params'] as Map<String, Object?>?) ??
                  const <String, Object?>{};
              if (method == 'Target.activateTarget') {
                final id = params['targetId'] as String?;
                if (id != null) activatedTargets.add(id);
              } else if (method == 'Target.closeTarget') {
                final id = params['targetId'] as String?;
                if (id != null) closedTargets.add(id);
              }
              ws.add(
                jsonEncode({'id': msg['id'], 'result': const <String, Object?>{}}),
              );
            });
            return;
          }
          if (req.uri.path.startsWith('/devtools/page/') &&
              WebSocketTransformer.isUpgradeRequest(req)) {
            final ws = await WebSocketTransformer.upgrade(req);
            ws.listen((dynamic raw) {
              final msg = jsonDecode(raw as String) as Map<String, Object?>;
              final method = msg['method']! as String;
              if (method == 'Page.bringToFront') {
                bringToFrontCount += 1;
              } else if (method == 'Page.startScreencast') {
                startScreencastCount += 1;
              }
              ws.add(
                jsonEncode({'id': msg['id'], 'result': const <String, Object?>{}}),
              );
              if (method == 'Page.startScreencast') {
                ws.add(
                  jsonEncode({
                    'method': 'Page.screencastFrame',
                    'params': {
                      'data': base64Encode(const <int>[0xFF, 0xD8, 0xFF, 0xD9]),
                      'sessionId': ++nextSessionId,
                      'metadata': {'deviceWidth': 960, 'deviceHeight': 720},
                    },
                  }),
                );
              }
            });
            return;
          }
          req.response.statusCode = 404;
          await req.response.close();
        });

        final engine = ManagedCdpBrowserEngine(
          userDataDir: p.join(tmp.path, 'profile'),
        );
        addTearDown(() async => engine.dispose());

        engine.setViewportVisible(true);
        final endpoint = await engine.attachManagedEndpointForTesting(
          'http://127.0.0.1:${cdpServer.port}',
        );
        expect(endpoint, 'http://127.0.0.1:${cdpServer.port}');
        await waitUntilCondition(
          () =>
              activatedTargets.contains('tab-1') &&
              bringToFrontCount >= 1 &&
              startScreencastCount >= 1 &&
              engine.frameNotifier.value != null,
        );

        expect(activatedTargets, contains('tab-1'));
        expect(bringToFrontCount, greaterThanOrEqualTo(1));
        expect(startScreencastCount, 1);
        final initialRevision = engine.frameNotifier.value!.revision;

        // 1. Chrome auto-spawns `chrome://settings/help` in the foreground,
        //    followed by a title update (`Target.targetInfoChanged`).
        browserSocket!.add(
          jsonEncode({
            'method': 'Target.targetCreated',
            'params': {
              'targetInfo': {
                'targetId': 'chrome-help-1',
                'type': 'page',
                'title': '',
                'url': 'chrome://settings/help',
              },
            },
          }),
        );
        browserSocket!.add(
          jsonEncode({
            'method': 'Target.targetInfoChanged',
            'params': {
              'targetInfo': {
                'targetId': 'chrome-help-1',
                'type': 'page',
                'title': '设置 - 关于 Chrome',
                'url': 'chrome://settings/help',
              },
            },
          }),
        );
        await waitUntilCondition(
          () =>
              closedTargets.contains('chrome-help-1') &&
              startScreencastCount >= 2 &&
              engine.frameNotifier.value!.revision > initialRevision,
        );

        expect(engine.tabs.map((t) => t.id), ['tab-1']);
        expect(engine.activeTabId, 'tab-1');
        expect(closedTargets, ['chrome-help-1']);
        expect(startScreencastCount, 2);
        expect(engine.frameNotifier.value!.revision, greaterThan(initialRevision));

        // 2. An extension page opens: keep the extension target alive (do NOT
        //    close it), but still restore foreground focus & screencast to tab-1.
        final beforeExtStarts = startScreencastCount;
        final beforeExtActivations = activatedTargets.length;
        browserSocket!.add(
          jsonEncode({
            'method': 'Target.targetCreated',
            'params': {
              'targetInfo': {
                'targetId': 'ext-page-1',
                'type': 'page',
                'title': 'CloudShell',
                'url': 'chrome-extension://lgicgnlhilgggcolhnocfhlikbgclbdg/popup.html',
              },
            },
          }),
        );
        await waitUntilCondition(
          () =>
              activatedTargets.length > beforeExtActivations &&
              startScreencastCount > beforeExtStarts,
        );

        expect(closedTargets, ['chrome-help-1']);
        expect(activatedTargets.length, greaterThan(beforeExtActivations));
        expect(activatedTargets.last, 'tab-1');
        expect(startScreencastCount, greaterThan(beforeExtStarts));

        // 3. A newly spawned target briefly has an empty URL before navigating
        //    to `chrome://settings/help`: evict phantom tab & restore tab-1.
        browserSocket!.add(
          jsonEncode({
            'method': 'Target.targetCreated',
            'params': {
              'targetInfo': {
                'targetId': 'chrome-help-2',
                'type': 'page',
                'title': '',
                'url': '',
              },
            },
          }),
        );
        await waitUntilCondition(
          () => engine.tabs.any((t) => t.id == 'chrome-help-2'),
        );
        browserSocket!.add(
          jsonEncode({
            'method': 'Target.targetInfoChanged',
            'params': {
              'targetInfo': {
                'targetId': 'chrome-help-2',
                'type': 'page',
                'title': 'About Chrome',
                'url': 'chrome://settings/help',
              },
            },
          }),
        );
        await waitUntilCondition(
          () =>
              closedTargets.contains('chrome-help-2') &&
              engine.tabs.length == 1,
        );

        expect(engine.tabs.map((t) => t.id), ['tab-1']);
        expect(engine.activeTabId, 'tab-1');
        expect(closedTargets, contains('chrome-help-2'));

        // 4. Re-selecting the already-active tab refreshes screencast cleanly.
        final beforeReselect = startScreencastCount;
        expect(await engine.selectTab('tab-1'), isTrue);
        await waitUntilCondition(() => startScreencastCount > beforeReselect);
        expect(startScreencastCount, greaterThan(beforeReselect));
      },
    );

    test(
      'ManagedCdpBrowserEngine does not close or steal focus from chrome:// tabs in external CDP attach mode',
      () async {
        final prevOverrides = HttpOverrides.current;
        HttpOverrides.global = null;
        final cdpServer = await HttpServer.bind(
          InternetAddress.loopbackIPv4,
          0,
        );
        final tmp = Directory.systemTemp.createTempSync('pg_cdp_ext_focus_');
        addTearDown(() async {
          HttpOverrides.global = prevOverrides;
          await cdpServer.close(force: true);
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });

        final pages = <Map<String, Object?>>[
          {
            'id': 'tab-1',
            'type': 'page',
            'title': 'GitHub',
            'url': 'https://github.com/eicc27/polyglot-client',
            'webSocketDebuggerUrl':
                'ws://127.0.0.1:${cdpServer.port}/devtools/page/tab-1',
          },
        ];
        WebSocket? browserSocket;
        final browserMethods = <String>[];
        final pageMethods = <String>[];

        cdpServer.listen((HttpRequest req) async {
          if (req.uri.path == '/json/version') {
            req.response.headers.contentType = ContentType.json;
            req.response.write(
              jsonEncode({
                'Browser': 'Chrome/158.0.0.0',
                'webSocketDebuggerUrl':
                    'ws://127.0.0.1:${cdpServer.port}/devtools/browser/main',
              }),
            );
            await req.response.close();
            return;
          }
          if (req.uri.path == '/json/list') {
            req.response.headers.contentType = ContentType.json;
            req.response.write(jsonEncode(pages));
            await req.response.close();
            return;
          }
          if (req.uri.path == '/devtools/browser/main' &&
              WebSocketTransformer.isUpgradeRequest(req)) {
            final ws = await WebSocketTransformer.upgrade(req);
            browserSocket = ws;
            ws.listen((dynamic raw) {
              final msg = jsonDecode(raw as String) as Map<String, Object?>;
              browserMethods.add(msg['method']! as String);
              ws.add(
                jsonEncode({'id': msg['id'], 'result': const <String, Object?>{}}),
              );
            });
            return;
          }
          if (req.uri.path.startsWith('/devtools/page/') &&
              WebSocketTransformer.isUpgradeRequest(req)) {
            final ws = await WebSocketTransformer.upgrade(req);
            ws.listen((dynamic raw) {
              final msg = jsonDecode(raw as String) as Map<String, Object?>;
              pageMethods.add(msg['method']! as String);
              ws.add(
                jsonEncode({'id': msg['id'], 'result': const <String, Object?>{}}),
              );
            });
            return;
          }
          req.response.statusCode = 404;
          await req.response.close();
        });

        final engine = ManagedCdpBrowserEngine(
          userDataDir: p.join(tmp.path, 'profile'),
        );
        addTearDown(() async => engine.dispose());

        engine.setViewportVisible(true);
        await engine.ensureRunning(
          externalEndpointUrl: 'http://127.0.0.1:${cdpServer.port}',
        );
        await waitUntilCondition(() => browserSocket != null);

        browserSocket!.add(
          jsonEncode({
            'method': 'Target.targetCreated',
            'params': {
              'targetInfo': {
                'targetId': 'user-chrome-settings',
                'type': 'page',
                'title': 'Settings',
                'url': 'chrome://settings/help',
              },
            },
          }),
        );
        final extFlush = Completer<void>();
        Timer(const Duration(milliseconds: 40), extFlush.complete);
        await extFlush.future;

        expect(browserMethods, isNot(contains('Target.closeTarget')));
        expect(browserMethods, isNot(contains('Target.activateTarget')));
        expect(pageMethods, isNot(contains('Page.bringToFront')));
      },
    );

    test(
      'ManagedCdpBrowserEngine preserves attempted http(s) URL when Chrome renders chrome-error://chromewebdata/',
      () async {
        final prevOverrides = HttpOverrides.current;
        HttpOverrides.global = null;
        final cdpServer = await HttpServer.bind(
          InternetAddress.loopbackIPv4,
          0,
        );
        final tmp = Directory.systemTemp.createTempSync('pg_cdp_errpage_');
        addTearDown(() async {
          HttpOverrides.global = prevOverrides;
          await cdpServer.close(force: true);
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });

        const attemptedUrl =
            'https://rmqnext.console.aliyun.com/cn-shanghai/instances/rmq-test/dashboard';
        final pages = <Map<String, Object?>>[
          {
            'id': 'tab-1',
            'type': 'page',
            'title': 'rmqnext.console.aliyun.com',
            'url': attemptedUrl,
            'webSocketDebuggerUrl':
                'ws://127.0.0.1:${cdpServer.port}/devtools/page/tab-1',
          },
        ];
        WebSocket? browserSocket;
        WebSocket? pageSocket;

        cdpServer.listen((HttpRequest req) async {
          if (req.uri.path == '/json/version') {
            req.response.headers.contentType = ContentType.json;
            req.response.write(
              jsonEncode({
                'Browser': 'Chrome/158.0.0.0',
                'webSocketDebuggerUrl':
                    'ws://127.0.0.1:${cdpServer.port}/devtools/browser/main',
              }),
            );
            await req.response.close();
            return;
          }
          if (req.uri.path == '/json/list') {
            req.response.headers.contentType = ContentType.json;
            req.response.write(jsonEncode(pages));
            await req.response.close();
            return;
          }
          if (req.uri.path == '/devtools/browser/main' &&
              WebSocketTransformer.isUpgradeRequest(req)) {
            final ws = await WebSocketTransformer.upgrade(req);
            browserSocket = ws;
            ws.listen((dynamic raw) {
              final msg = jsonDecode(raw as String) as Map<String, Object?>;
              ws.add(
                jsonEncode({'id': msg['id'], 'result': const <String, Object?>{}}),
              );
            });
            return;
          }
          if (req.uri.path.startsWith('/devtools/page/') &&
              WebSocketTransformer.isUpgradeRequest(req)) {
            final ws = await WebSocketTransformer.upgrade(req);
            pageSocket = ws;
            ws.listen((dynamic raw) {
              final msg = jsonDecode(raw as String) as Map<String, Object?>;
              final method = msg['method']! as String;
              final params =
                  (msg['params'] as Map<String, Object?>?) ??
                  const <String, Object?>{};
              if (method == 'Runtime.evaluate') {
                final expr = params['expression'] as String?;
                final val = expr == 'location.href'
                    ? 'chrome-error://chromewebdata/'
                    : 'rmqnext.console.aliyun.com';
                ws.add(
                  jsonEncode({
                    'id': msg['id'],
                    'result': {
                      'result': {'type': 'string', 'value': val},
                    },
                  }),
                );
                return;
              }
              ws.add(
                jsonEncode({'id': msg['id'], 'result': const <String, Object?>{}}),
              );
            });
            return;
          }
          req.response.statusCode = 404;
          await req.response.close();
        });

        final engine = ManagedCdpBrowserEngine(
          userDataDir: p.join(tmp.path, 'profile'),
        );
        addTearDown(() async => engine.dispose());

        engine.setViewportVisible(true);
        await engine.attachManagedEndpointForTesting(
          'http://127.0.0.1:${cdpServer.port}',
        );
        await waitUntilCondition(
          () => browserSocket != null && pageSocket != null,
        );

        // 1. Simulate Chrome finishing an unreachable navigation with
        //    location.href == chrome-error://chromewebdata/
        pageSocket!.add(
          jsonEncode({
            'method': 'Page.frameNavigated',
            'params': {
              'frame': {'url': 'chrome-error://chromewebdata/'},
            },
          }),
        );
        pageSocket!.add(
          jsonEncode({
            'method': 'Page.frameStoppedLoading',
            'params': {'frameId': 'main'},
          }),
        );
        // 2. Also simulate Target.targetInfoChanged reporting chrome-error://
        browserSocket!.add(
          jsonEncode({
            'method': 'Target.targetInfoChanged',
            'params': {
              'targetInfo': {
                'targetId': 'tab-1',
                'type': 'page',
                'title': 'rmqnext.console.aliyun.com',
                'url': 'chrome-error://chromewebdata/',
              },
            },
          }),
        );
        final errFlush = Completer<void>();
        Timer(const Duration(milliseconds: 40), errFlush.complete);
        await errFlush.future;

        expect(engine.currentUrl, attemptedUrl);
        expect(engine.activeTab?.title, 'rmqnext.console.aliyun.com');
      },
    );
  });
}
