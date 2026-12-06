import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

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
import 'package:polyglot/infra/process_runner.dart';
import 'package:polyglot/l10n/l10n.dart';
import 'package:polyglot/services/app_settings.dart';
import 'package:polyglot/services/built_in_browser_service.dart';
import 'package:polyglot/ui/design/polyglot_theme.dart';
import 'package:polyglot/ui/features/browser/docked_browser_tab.dart';
import 'package:polyglot/ui/features/settings/browser_settings_tab.dart';
import 'package:polyglot/ui/shell/context_panel.dart';

final class _FakeRunner implements ProcessRunner {
  _FakeRunner({this.npxPath});

  final String? npxPath;

  @override
  Future<String?> findExecutable(
    String command, {
    List<String> extraSearchPaths = const [],
  }) async => command == 'npx' ? npxPath : null;

  @override
  Future<CommandOutput> run(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
    Duration? timeout,
  }) async => const CommandOutput(exitCode: 0, stdout: '', stderr: '');

  @override
  Future<ManagedProcess> start(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
  }) => throw UnimplementedError();
}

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
          processRunner: _FakeRunner(npxPath: r'C:\nodejs\npx.cmd'),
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
        await Future<void>.delayed(const Duration(milliseconds: 120));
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
          processRunner: _FakeRunner(),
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
        await Future<void>.delayed(const Duration(milliseconds: 650));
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
          processRunner: _FakeRunner(npxPath: r'C:\nodejs\npx.cmd'),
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
  });
}
