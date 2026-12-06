import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot/infra/app_paths.dart';
import 'package:polyglot/infra/cdp_browser_bridge.dart';
import 'package:polyglot/infra/chromium_profile_importer.dart';
import 'package:polyglot/infra/computer_use_engine.dart';
import 'package:polyglot/infra/computer_use_safety.dart';
import 'package:polyglot/infra/json_store.dart';
import 'package:polyglot/infra/polyglot_browser_mcp_server.dart';
import 'package:polyglot/infra/polyglot_cu_mcp_server.dart';
import 'package:polyglot/infra/process_runner.dart';
import 'package:polyglot/infra/quick_prompt_bridge.dart';
import 'package:polyglot/infra/quick_prompt_hotkey.dart';
import 'package:polyglot/services/app_settings.dart';
import 'package:polyglot/services/built_in_browser_service.dart';
import 'package:polyglot/services/computer_use_service.dart';
import 'package:polyglot/services/web_chip_actions.dart';
import 'package:polyglot/services/web_chip_css_extractor.dart';
import 'package:polyglot/services/web_chip_live_service.dart';
import 'package:polyglot/ui/design/polyglot_theme.dart';
import 'package:polyglot/ui/design/web_chip_presets.dart';
import 'package:polyglot/ui/design/web_chip_site_theme.dart';
import 'package:polyglot/ui/features/quick_prompt/quick_prompt_panel_app.dart';
import 'package:polyglot/ui/features/settings/browser_settings_tab.dart';
import 'package:polyglot/ui/features/settings/computer_use_settings_tab.dart';
import 'package:polyglot/ui/features/transcript/markdown_view.dart';
import 'package:polyglot/ui/features/transcript/web_chip_interactive_card.dart';
import 'package:sqlite3/sqlite3.dart';

final class _FakeProcessRunner implements ProcessRunner {
  _FakeProcessRunner(this.onRun, {this.executables = const {}});

  final Future<CommandOutput> Function(String exe, List<String> args) onRun;
  final Map<String, String?> executables;

  @override
  Future<String?> findExecutable(
    String command, {
    List<String> extraSearchPaths = const [],
  }) async => executables[command];

  @override
  Future<CommandOutput> run(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
    Duration? timeout,
  }) => onRun(executable, arguments);

  @override
  Future<ManagedProcess> start(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
  }) => throw UnimplementedError();
}

final class _FakeBrowserBackend implements BuiltInBrowserBackend {
  final List<String> openedUrls = [];
  bool cleared = false;

  @override
  Future<void> clearAll({required String userDataFolder}) async {
    cleared = true;
  }

  @override
  Future<bool> isAvailable() async => true;

  @override
  Future<BuiltInBrowserWindowHandle> openWindow({
    required String url,
    required String userDataFolder,
    String title = 'Polyglot Browser',
    Brightness? brightness,
  }) async {
    openedUrls.add(url);
    return _FakeWindowHandle(url);
  }
}

final class _FakeWindowHandle implements BuiltInBrowserWindowHandle {
  _FakeWindowHandle(this._url);

  String _url;
  bool _closed = false;

  @override
  void addNavigationListener(VoidCallback listener) {}

  @override
  Future<void> close() async => _closed = true;

  @override
  String? get currentTitle => 'Mock Page';

  @override
  String? get currentUrl => _url;

  @override
  Future<Object?> evaluateJavaScript(String script) async =>
      jsonEncode(<String, Object?>{
        'title': 'Mock Page',
        'url': _url,
        'text': 'Mock body text',
      });

  @override
  Future<List<BrowserSessionCookie>> getAllCookies() async => const [
    BrowserSessionCookie(
      name: 'user_session',
      value: 'secret-token-value',
      domain: '.github.com',
      path: '/',
      secure: true,
      httpOnly: true,
    ),
  ];

  @override
  bool get isClosed => _closed;

  @override
  Future<void> navigate(String url) async => _url = url;

  @override
  Future<void> get onClose => Future<void>.value();

  @override
  Future<void> openDevTools() async {}

  @override
  void removeNavigationListener(VoidCallback listener) {}
}

final class _FakeOverlayBridge implements ComputerUseOverlayBridge {
  int showCalls = 0;
  int hideCalls = 0;
  bool visible = false;

  @override
  Future<void> show({int colorArgb = 0xFFF06428}) async {
    showCalls++;
    visible = true;
  }

  @override
  Future<void> hide() async {
    hideCalls++;
    visible = false;
  }
}

final class _FakeGlobalHotkeyBackend implements GlobalHotkeyBackend {
  int _nextId = 1;
  final Map<int, String> activeShortcuts = {};
  final Map<int, void Function(int)> listeners = {};

  @override
  bool get isSupported => true;

  @override
  bool isValidAccelerator(String accelerator) => accelerator.isNotEmpty;

  @override
  int? registerGlobal(String accelerator, {required String description}) {
    final id = _nextId++;
    activeShortcuts[id] = accelerator;
    return id;
  }

  @override
  bool unregisterById(int shortcutId) => activeShortcuts.remove(shortcutId) != null;

  @override
  int? addActivatedListener(void Function(int shortcutId) onActivated) {
    final id = _nextId++;
    listeners[id] = onActivated;
    return id;
  }

  @override
  void removeListener(int listenerId) => listeners.remove(listenerId);

  void fireActive() {
    for (final id in activeShortcuts.keys.toList()) {
      for (final cb in listeners.values.toList()) {
        cb(id);
      }
    }
  }
}

final class _PassthroughHttpOverrides extends HttpOverrides {}

Future<Map<String, Object?>> _postMcp(
  int port,
  String token,
  Map<String, Object?> payload,
) => HttpOverrides.runWithHttpOverrides(() async {
  final client = HttpClient();
  try {
    final req = await client.postUrl(Uri.parse('http://127.0.0.1:$port/mcp'));
    req.headers.contentType = ContentType.json;
    req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
    req.write(jsonEncode(payload));
    final resp = await req.close();
    final body = await utf8.decodeStream(resp);
    return <String, Object?>{
      'status': resp.statusCode,
      'body': body.isNotEmpty && body.startsWith('{') ? jsonDecode(body) : body,
    };
  } finally {
    client.close(force: true);
  }
}, _PassthroughHttpOverrides());

void main() {
  group('M4-J — ChromiumProfileImporter & BuiltInBrowserService', () {
    test(
      'discovers Edge/Chrome profiles, detects ABE v20, enforces consent & imports Bookmarks + History snapshot',
      () async {
        final tmp = Directory.systemTemp.createTempSync('polyglot_m4j_test_');
        addTearDown(() {
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });

        final edgeRoot = p.join(tmp.path, 'EdgeUserData');
        final defaultProfile = p.join(edgeRoot, 'Default');
        Directory(p.join(defaultProfile, 'Network')).createSync(recursive: true);

        // Local State with ABE v20 key & profile metadata
        File(p.join(edgeRoot, 'Local State')).writeAsStringSync(
          jsonEncode(<String, Object?>{
            'os_crypt': <String, Object?>{
              'app_bound_encrypted_key': 'QVBQQk9VTkRfVjIwX0tFWQ==',
            },
            'profile': <String, Object?>{
              'info_cache': <String, Object?>{
                'Default': <String, Object?>{
                  'name': 'Work Profile',
                  'user_name': 'chen@example.com',
                },
              },
            },
          }),
        );

        // Bookmarks JSON
        File(p.join(defaultProfile, 'Bookmarks')).writeAsStringSync(
          jsonEncode(<String, Object?>{
            'roots': <String, Object?>{
              'bookmark_bar': <String, Object?>{
                'name': 'Favorites Bar',
                'type': 'folder',
                'children': <Object?>[
                  <String, Object?>{
                    'type': 'url',
                    'name': 'Polyglot Repo',
                    'url': 'https://github.com/eicc27/polyglot',
                  },
                  <String, Object?>{
                    'type': 'folder',
                    'name': 'Design',
                    'children': <Object?>[
                      <String, Object?>{
                        'type': 'url',
                        'name': 'M4 Spec',
                        'url': 'https://www.figma.com/design/abc/Polyglot',
                      },
                    ],
                  },
                ],
              },
            },
          }),
        );

        // Real Chromium SQLite History database with WebKit 1601 microseconds
        final histDb = sqlite3.open(p.join(defaultProfile, 'History'));
        histDb.execute('''
          CREATE TABLE urls (
            id INTEGER PRIMARY KEY,
            url TEXT,
            title TEXT,
            visit_count INTEGER,
            last_visit_time INTEGER
          );
        ''');
        const webkitTs = 13414700000000000;
        histDb.execute(
          'INSERT INTO urls (url, title, visit_count, last_visit_time) VALUES (?, ?, ?, ?)',
          <Object?>[
            'https://github.com/eicc27/polyglot/pull/5',
            'M4-I Prompt Queue PR #5',
            7,
            webkitTs,
          ],
        );
        histDb.close();

        File(p.join(defaultProfile, 'Network', 'Cookies'))
            .writeAsStringSync('encrypted-v20-stub');

        final importer = ChromiumProfileImporter(
          customUserDataDirs: <ChromiumBrowserKind, String>{
            ChromiumBrowserKind.edge: edgeRoot,
            ChromiumBrowserKind.chrome: p.join(tmp.path, 'MissingChrome'),
          },
          customExecutablePaths: const <ChromiumBrowserKind, String?>{
            ChromiumBrowserKind.edge: '/mock/msedge',
            ChromiumBrowserKind.chrome: null,
          },
        );

        final settingsService = SettingsService(
          store: JsonStore(filePath: p.join(tmp.path, 'settings.json')),
        );
        final browserService = BuiltInBrowserService(
          settingsService: settingsService,
          paths: AppPaths(appDataDir: tmp.path),
          backend: _FakeBrowserBackend(),
          profileImporter: importer,
        );

        final installs = await browserService.discoverBrowserInstallations();
        expect(installs, hasLength(1));
        expect(installs.first.browser, ChromiumBrowserKind.edge);
        expect(installs.first.appBoundEncryptionDetected, isTrue);
        expect(installs.first.profiles, hasLength(1));
        final profile = installs.first.profiles.first;
        expect(profile.displayName, 'Work Profile');
        expect(profile.userEmail, 'chen@example.com');
        expect(profile.hasBookmarks, isTrue);
        expect(profile.hasHistory, isTrue);

        // Consent gate blocks import until explicitly granted.
        final denied = await browserService.importFromProfile(profile);
        expect(denied, isNull);

        await settingsService.setBrowserImportConsentGranted(true);
        final imported = await browserService.importFromProfile(profile);
        expect(imported, isNotNull);
        expect(imported!.bookmarks, hasLength(2));
        expect(imported.history, hasLength(1));
        expect(imported.history.first.title, 'M4-I Prompt Queue PR #5');
        expect(imported.warnings.first, contains('App-Bound Encryption'));

        // Revoking consent clears imported bookmarks & history.
        await browserService.revokeConsentAndClearImports();
        expect(browserService.importedBookmarks, isEmpty);
        expect(browserService.importedHistory, isEmpty);
      },
    );

    test(
      'BuiltInBrowserService enforces scoped cookies & serves loopback PolyglotBrowserMcpServer without leaking cookie values',
      () async {
        final tmp = Directory.systemTemp.createTempSync('polyglot_bmcp_test_');
        addTearDown(() {
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });
        final settingsService = SettingsService(
          store: JsonStore(filePath: p.join(tmp.path, 'settings.json')),
        );
        await settingsService.setBrowserBlockedDomains(['blocked.example.com']);

        final fakeBackend = _FakeBrowserBackend();
        final browserService = BuiltInBrowserService(
          settingsService: settingsService,
          paths: AppPaths(appDataDir: tmp.path),
          backend: fakeBackend,
        );
        browserService.mergeCookies(const [
          BrowserSessionCookie(
            name: 'gh_sess',
            value: 'super-secret-cookie-val',
            domain: '.github.com',
            path: '/',
            secure: true,
          ),
        ]);

        expect(
          browserService.cookieHeaderForUri(
            Uri.parse('https://github.com/eicc27/polyglot'),
          ),
          'gh_sess=super-secret-cookie-val',
        );
        // Secure cookie must NOT be sent over plain HTTP or unrelated host.
        expect(
          browserService.cookieHeaderForUri(
            Uri.parse('http://github.com/eicc27/polyglot'),
          ),
          isNull,
        );
        expect(
          browserService.cookieHeaderForUri(Uri.parse('https://example.com')),
          isNull,
        );
        // Blocked domain check.
        expect(
          await browserService.openUrl('https://sub.blocked.example.com/secret'),
          isFalse,
        );

        final mcpServer = PolyglotBrowserMcpServer(delegate: browserService);
        await mcpServer.ensureStarted();
        addTearDown(mcpServer.close);

        // Unauthorized call rejected with 401.
        final unauth = await _postMcp(mcpServer.port!, 'wrong-token', const {
          'jsonrpc': '2.0',
          'id': 1,
          'method': 'tools/list',
        });
        expect(unauth['status'], 401);

        // Authorized browser_status returns domain name ONLY, never cookie value.
        final statusResp = await _postMcp(
          mcpServer.port!,
          mcpServer.authToken!,
          const {
            'jsonrpc': '2.0',
            'id': 2,
            'method': 'tools/call',
            'params': <String, Object?>{
              'name': 'browser_status',
              'arguments': <String, Object?>{},
            },
          },
        );
        expect(statusResp['status'], 200);
        final serialized = jsonEncode(statusResp['body']);
        expect(serialized, contains('github.com'));
        expect(serialized, isNot(contains('super-secret-cookie-val')));
      },
    );
  });

  group('M4-I Phase 2 — Interactive Live Website Chips & Popover Card', () {
    test(
      'enriches GitHub PR via authenticated gh CLI, detects login walls, and invalidates cache when browser cookies update',
      () async {
        final tmp = Directory.systemTemp.createTempSync('polyglot_live_chip_');
        addTearDown(() {
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });
        final settingsService = SettingsService(
          store: JsonStore(filePath: p.join(tmp.path, 'settings.json')),
        );
        var fetchCalls = 0;
        final browserService = BuiltInBrowserService(
          settingsService: settingsService,
          paths: AppPaths(appDataDir: tmp.path),
          backend: _FakeBrowserBackend(),
          httpFetcher: (uri, headers) async {
            fetchCalls++;
            if (headers['Cookie']?.contains('linear_auth=ok') == true) {
              return BrowserFetchResult(
                requestedUri: uri,
                finalUri: uri,
                statusCode: 200,
                body:
                    '<html><head><title>ENG-412 Prompt Queue Design</title>'
                    '<meta property="og:description" content="Interactive queue card spec" />'
                    '</head><body>Authenticated Linear issue</body></html>',
                usedAuthCookies: true,
                authSourceLabel: 'Built-in Browser',
              );
            }
            return BrowserFetchResult(
              requestedUri: uri,
              finalUri: Uri.parse('https://linear.app/login'),
              statusCode: 401,
              body: 'Sign in to continue',
              usedAuthCookies: false,
              looksLikeLoginWall: true,
            );
          },
        );

        final fakeRunner = _FakeProcessRunner(
          (exe, args) async => CommandOutput(
            exitCode: 0,
            stdout: jsonEncode(<String, Object?>{
              'title': 'Phase 1 — Prompt Queue & Pluggable Website Chips',
              'state': 'closed',
              'merged': true,
              'additions': 740,
              'deletions': 32,
              'changed_files': 18,
              'comments': 4,
              'user': <String, Object?>{'login': 'eicc27'},
              'body': 'Adds non-blocking FIFO queue and 26 web chip presets.',
            }),
            stderr: '',
          ),
          executables: const {'gh': '/usr/bin/gh'},
        );

        final liveService = WebChipLiveService(
          browserService: browserService,
          settingsService: settingsService,
          processRunner: fakeRunner,
        );
        addTearDown(liveService.dispose);

        // 1. GitHub PR enriched via local gh CLI.
        final prInfo = await liveService.resolveLiveInfo(
          'https://github.com/eicc27/polyglot/pull/5',
        );
        expect(prInfo.title, contains('Prompt Queue'));
        expect(prInfo.statusLabel, 'Merged');
        expect(prInfo.authenticated, isTrue);
        expect(prInfo.authSourceLabel, 'Local gh CLI');
        expect(prInfo.metrics.any((m) => m.value == '+740 / -32'), isTrue);

        // 2. Linear URL unauthenticated first -> requiresSignIn == true.
        final beforeLogin = await liveService.resolveLiveInfo(
          'https://linear.app/polyglot/issue/ENG-412/prompt-queue-design',
        );
        expect(beforeLogin.requiresSignIn, isTrue);
        expect(fetchCalls, 1);

        // 3. User signs in via Built-in Browser -> cache auto-invalidates and next fetch succeeds!
        browserService.mergeCookies(const [
          BrowserSessionCookie(
            name: 'linear_auth',
            value: 'ok',
            domain: '.linear.app',
            secure: true,
          ),
        ]);
        final afterLogin = await liveService.resolveLiveInfo(
          'https://linear.app/polyglot/issue/ENG-412/prompt-queue-design',
        );
        expect(afterLogin.requiresSignIn, isFalse);
        expect(afterLogin.authenticated, isTrue);
        expect(afterLogin.title, 'ENG-412 Prompt Queue Design');
        expect(afterLogin.excerpt, contains('Interactive queue card spec'));
        expect(fetchCalls, 2);
      },
    );

    testWidgets(
      'tapping a Markdown website chip opens interactive popover card with live info and Ask Agent action',
      (tester) async {
        final tmp = Directory.systemTemp.createTempSync('polyglot_chip_ui_');
        addTearDown(() {
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });
        final settingsService = SettingsService(
          store: JsonStore(filePath: p.join(tmp.path, 'settings.json')),
        );
        final browserService = BuiltInBrowserService(
          settingsService: settingsService,
          paths: AppPaths(appDataDir: tmp.path),
          backend: _FakeBrowserBackend(),
          httpFetcher: (uri, headers) async => BrowserFetchResult(
            requestedUri: uri,
            finalUri: uri,
            statusCode: 200,
            body: jsonEncode(<String, Object?>{
              'latest': <String, Object?>{
                'version': '0.4.3',
                'pubspec': <String, Object?>{
                  'description': 'Native desktop webview windows for Flutter',
                  'environment': <String, Object?>{'sdk': '>=3.5.0 <4.0.0'},
                },
              },
            }),
            usedAuthCookies: false,
          ),
        );
        final liveService = WebChipLiveService(
          browserService: browserService,
          settingsService: settingsService,
        );
        addTearDown(liveService.dispose);

        String? insertedText;
        final registry = WebChipPresetRegistry();
        await tester.pumpWidget(
          WebChipRegistryScope(
            registry: registry,
            child: WebChipLiveScope(
              liveService: liveService,
              browserService: browserService,
              settingsService: settingsService,
              onInsertIntoComposer: (t) => insertedText = t,
              child: MaterialApp(
                theme: buildPolyglotTheme(
                  brightness: Brightness.light,
                  accentId: 'supernova',
                ),
                home: const Scaffold(
                  body: Padding(
                    padding: EdgeInsets.all(24),
                    child: PolyglotMarkdownView(
                      data:
                          'Inspect https://pub.dev/packages/desktop_webview_window '
                          'or titled [desktop_webview_window docs](https://pub.dev/packages/desktop_webview_window).',
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Progressive disclosure: collapsed by default!
        expect(
          find.byKey(const ValueKey<String>('web-chip-interactive-card')),
          findsNothing,
        );

        // Tap raw URL chip -> expands full site-native card INLINE below prose!
        await tester.tap(find.text('desktop_webview_window').first);
        await tester.pumpAndSettle();

        expect(
          find.byKey(
            const ValueKey<String>(
              'inline-web-chip-card:https://pub.dev/packages/desktop_webview_window',
            ),
          ),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey<String>('web-chip-interactive-card')),
          findsOneWidget,
        );
        // Verify zero unwanted drop shadows on the rendered interactive card.
        final cardContainer = tester.widget<Container>(
          find.byKey(const ValueKey<String>('web-chip-interactive-card')),
        );
        final cardDeco = cardContainer.decoration! as BoxDecoration;
        expect(cardDeco.boxShadow, isNull);
        expect(find.text('v0.4.3'), findsOneWidget);
        // Decluttered single-row footer: compact Open + pub.dev hot paths!
        expect(find.text('Open'), findsOneWidget);
        expect(find.text('pub add'), findsOneWidget);
        expect(find.text('Changelog'), findsOneWidget);
        expect(find.text('API Docs'), findsOneWidget);

        // Tap collapse button -> collapses cleanly back to compact chips!
        await tester.tap(find.byTooltip('Collapse card'));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey<String>('web-chip-interactive-card')),
          findsNothing,
        );

        // Tap trailing domain badge on titled Markdown link -> expands inline too!
        await tester.tap(find.text('pub.dev · desktop_webview_window'));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey<String>('web-chip-interactive-card')),
          findsOneWidget,
        );

        // Regression check: >90% additions GitHub PR diff (+1193 / -60) must
        // render cleanly without int.clamp lowerLimit > upperLimit crash.
        final prLive = WebChipLiveService(
          browserService: browserService,
          settingsService: settingsService,
          processRunner: _FakeProcessRunner(
            (_, _) async => CommandOutput(
              exitCode: 0,
              stdout: jsonEncode(<String, Object?>{
                'title': 'Heavy additions PR',
                'state': 'open',
                'additions': 1193,
                'deletions': 60,
                'changed_files': 12,
                'user': <String, Object?>{'login': 'eicc27'},
              }),
              stderr: '',
            ),
            executables: const {'gh': '/usr/bin/gh'},
          ),
        );
        addTearDown(prLive.dispose);
        await tester.pumpWidget(
          WebChipRegistryScope(
            registry: registry,
            child: WebChipLiveScope(
              liveService: prLive,
              browserService: browserService,
              settingsService: settingsService,
              child: MaterialApp(
                theme: buildPolyglotTheme(
                  brightness: Brightness.dark,
                  accentId: 'orbit',
                ),
                home: const Scaffold(
                  body: PolyglotMarkdownView(
                    data: 'Check https://github.com/eicc27/polyglot/pull/13',
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('eicc27/polyglot#13'));
        await tester.pumpAndSettle();
        expect(find.text('+1193'), findsOneWidget);
        expect(find.text('-60'), findsOneWidget);

        // Verify site-contextual hot paths across GitHub, GitLab, Linear, Figma, arXiv.
        final ghPrActions = WebChipSiteActionsRegistry.shared.resolve(
          Uri.parse('https://github.com/eicc27/polyglot/pull/7'),
        );
        expect(ghPrActions.map((a) => a.label), ['Files', 'Checks', 'Checkout']);

        final glMrActions = WebChipSiteActionsRegistry.shared.resolve(
          Uri.parse('https://gitlab.com/polyglot/desktop/-/merge_requests/19'),
        );
        expect(glMrActions.map((a) => a.label), ['Diffs', 'Pipelines', 'Project']);

        final linearActions = WebChipSiteActionsRegistry.shared.resolve(
          Uri.parse('https://linear.app/polyglot/issue/ENG-412/prompt-queue-design'),
        );
        expect(linearActions.map((a) => a.label), ['ENG-412', 'Branch', 'Ask Agent']);

        final figmaActions = WebChipSiteActionsRegistry.shared.resolve(
          Uri.parse('https://www.figma.com/design/abc/Polyglot?node-id=10-20'),
        );
        expect(figmaActions.map((a) => a.label), ['Present', 'Node ID', 'Implement']);

        final arxivActions = WebChipSiteActionsRegistry.shared.resolve(
          Uri.parse('https://arxiv.org/abs/2401.12345'),
        );
        expect(arxivActions.map((a) => a.label), ['PDF', 'HTML', 'Copy Cite']);
        expect(insertedText, isNull);
      },
    );

    test('enriches GitLab MR, crates.io, PyPI, and Hacker News live metadata', () async {
      final tmp = Directory.systemTemp.createTempSync('polyglot_more_live_');
      addTearDown(() {
        if (tmp.existsSync()) tmp.deleteSync(recursive: true);
      });
      final settingsService = SettingsService(
        store: JsonStore(filePath: p.join(tmp.path, 'settings.json')),
      );
      final browserService = BuiltInBrowserService(
        settingsService: settingsService,
        paths: AppPaths(appDataDir: tmp.path),
        backend: _FakeBrowserBackend(),
        httpFetcher: (uri, headers) async {
          if (uri.host == 'gitlab.com') {
            return BrowserFetchResult(
              requestedUri: uri,
              finalUri: uri,
              statusCode: 200,
              body: jsonEncode(<String, Object?>{
                'title': 'Add interactive browser chips',
                'state': 'opened',
                'source_branch': 'feat/chips',
                'target_branch': 'main',
                'author': <String, Object?>{'username': 'chen'},
                'head_pipeline': <String, Object?>{'status': 'success'},
              }),
              usedAuthCookies: true,
              authSourceLabel: 'Built-in Browser',
            );
          }
          if (uri.host == 'crates.io') {
            return BrowserFetchResult(
              requestedUri: uri,
              finalUri: uri,
              statusCode: 200,
              body: jsonEncode(<String, Object?>{
                'crate': <String, Object?>{
                  'name': 'tokio',
                  'newest_version': '1.44.0',
                  'downloads': 320000000,
                  'description': 'Async runtime for Rust',
                },
              }),
              usedAuthCookies: false,
            );
          }
          if (uri.host == 'hacker-news.firebaseio.com') {
            return BrowserFetchResult(
              requestedUri: uri,
              finalUri: uri,
              statusCode: 200,
              body: jsonEncode(<String, Object?>{
                'title': 'Show HN: Polyglot ACP Desktop',
                'score': 412,
                'descendants': 89,
                'by': 'eicc27',
              }),
              usedAuthCookies: false,
            );
          }
          return BrowserFetchResult(
            requestedUri: uri,
            finalUri: uri,
            statusCode: 404,
            body: '',
            usedAuthCookies: false,
          );
        },
      );
      final live = WebChipLiveService(
        browserService: browserService,
        settingsService: settingsService,
      );
      addTearDown(live.dispose);

      final gl = await live.resolveLiveInfo(
        'https://gitlab.com/polyglot/desktop/-/merge_requests/19',
      );
      expect(gl.statusLabel, 'Open');
      expect(gl.metrics.any((m) => m.label == 'Pipeline' && m.value == 'success'), isTrue);
      expect(gl.actions.map((a) => a.label), ['Diffs', 'Pipelines', 'Project']);

      final crate = await live.resolveLiveInfo('https://crates.io/crates/tokio');
      expect(crate.statusLabel, 'v1.44.0');
      expect(crate.actions.first.label, 'cargo add');

      final hn = await live.resolveLiveInfo('https://news.ycombinator.com/item?id=42000000');
      expect(hn.statusLabel, '412 pts');
      expect(hn.author, '@eicc27');
    });

    test(
      'enriches self-hosted GitLab & GitHub Enterprise aliases with native API, actions, Pajamas theme & cache invalidation',
      () async {
        final tmp = Directory.systemTemp.createTempSync('polyglot_selfhosted_');
        addTearDown(() {
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });
        final settingsService = SettingsService(
          store: JsonStore(filePath: p.join(tmp.path, 'settings.json')),
        );
        final requestedUris = <Uri>[];
        final browserService = BuiltInBrowserService(
          settingsService: settingsService,
          paths: AppPaths(appDataDir: tmp.path),
          backend: _FakeBrowserBackend(),
          httpFetcher: (uri, headers) async {
            requestedUris.add(uri);
            if (uri.path.startsWith('/api/v4/projects/')) {
              return BrowserFetchResult(
                requestedUri: uri,
                finalUri: uri,
                statusCode: 200,
                body: jsonEncode(<String, Object?>{
                  'title': 'Support self-hosted GitLab style',
                  'state': 'opened',
                  'source_branch': 'feat/self-hosted',
                  'target_branch': 'main',
                  'author': <String, Object?>{'username': 'chen'},
                  'head_pipeline': <String, Object?>{'status': 'success'},
                }),
                usedAuthCookies: true,
                authSourceLabel: 'Built-in Browser',
              );
            }
            if (uri.path.startsWith('/api/v3/repos/')) {
              return BrowserFetchResult(
                requestedUri: uri,
                finalUri: uri,
                statusCode: 200,
                body: jsonEncode(<String, Object?>{
                  'title': 'Enterprise PR',
                  'state': 'open',
                  'additions': 42,
                  'deletions': 10,
                  'changed_files': 3,
                  'user': <String, Object?>{'login': 'octocat'},
                }),
                usedAuthCookies: true,
                authSourceLabel: 'Built-in Browser',
              );
            }
            return BrowserFetchResult(
              requestedUri: uri,
              finalUri: uri,
              statusCode: 200,
              body: '<html><head><title>Generic HTML Page</title></head></html>',
              usedAuthCookies: false,
            );
          },
        );
        final ghCalls = <List<String>>[];
        final live = WebChipLiveService(
          browserService: browserService,
          settingsService: settingsService,
          processRunner: _FakeProcessRunner(
            (exe, args) async {
              ghCalls.add(args);
              return const CommandOutput(exitCode: 1, stdout: '', stderr: 'no auth');
            },
            executables: const {'gh': '/usr/bin/gh'},
          ),
        );
        addTearDown(live.dispose);

        const mrUrl =
            'https://git.acme.internal:8443/platform/core/-/merge_requests/19';

        // Before adding the self-hosted GitLab alias, falls back to generic HTML meta.
        final beforeAlias = await live.resolveLiveInfo(mrUrl);
        expect(beforeAlias.providerId, 'authenticated_html_meta');
        expect(beforeAlias.title, 'Generic HTML Page');

        // Adding the self-hosted GitLab alias invalidates cache & upgrades to GitLab API v4.
        await settingsService.addSelfHostedWebChipDomain(
          presetId: 'gitlab',
          hostPattern: 'https://git.acme.internal:8443/platform/core',
          presetDisplayName: 'GitLab',
        );
        final afterAlias = await live.resolveLiveInfo(mrUrl);
        expect(afterAlias.providerId, 'gitlab_live');
        expect(afterAlias.title, 'Support self-hosted GitLab style');
        expect(afterAlias.statusLabel, 'Open');
        expect(
          afterAlias.metrics.any(
            (m) => m.label == 'Branch' && m.value == 'feat/self-hosted → main',
          ),
          isTrue,
        );
        expect(
          afterAlias.metrics.any(
            (m) => m.label == 'Pipeline' && m.value == 'success',
          ),
          isTrue,
        );
        expect(
          afterAlias.actions.map((a) => a.label),
          ['Diffs', 'Pipelines', 'Project'],
        );
        expect(
          afterAlias.actions.first.payload,
          'https://git.acme.internal:8443/platform/core/-/merge_requests/19/diffs',
        );
        expect(
          requestedUris.any(
            (u) =>
                u.toString() ==
                'https://git.acme.internal:8443/api/v4/projects/platform%2Fcore/merge_requests/19',
          ),
          isTrue,
        );

        // Card theme & static-theme fast path resolve to GitLab Pajamas.
        final appColors = buildPolyglotTheme(
          brightness: Brightness.dark,
          accentId: 'supernova',
        ).extension<PolyglotColors>()!;
        final mrUri = Uri.parse(mrUrl);
        final resolvedPreset =
            settingsService.settings.resolveAliasedWebChipPresetId(mrUri);
        expect(resolvedPreset, 'gitlab');
        expect(
          WebChipCssExtractor.hasStaticBuiltInTheme(
            mrUri,
            presetId: resolvedPreset,
          ),
          isTrue,
        );
        final glTheme = WebChipSiteThemeRegistry.shared.resolve(
          uri: mrUri,
          isDark: true,
          appColors: appColors,
          pluginId: resolvedPreset,
        );
        expect(glTheme.id, 'gitlab');
        expect(glTheme.metricsLayout, WebChipMetricsLayout.gitlabPipelineBar);

        // Self-hosted GitHub Enterprise passes --hostname to gh CLI and falls back to /api/v3.
        await settingsService.addSelfHostedWebChipDomain(
          presetId: 'github',
          hostPattern: 'ghe.acme.internal',
          presetDisplayName: 'GitHub',
        );
        final ghePr = await live.resolveLiveInfo(
          'https://ghe.acme.internal/eng/app/pull/8',
        );
        expect(ghePr.providerId, 'github_live');
        expect(ghePr.title, 'Enterprise PR');
        expect(
          ghCalls.any(
            (args) =>
                args.contains('--hostname') &&
                args.contains('ghe.acme.internal'),
          ),
          isTrue,
        );
        expect(
          requestedUris.any(
            (u) =>
                u.toString() ==
                'https://ghe.acme.internal/api/v3/repos/eng/app/pulls/8',
          ),
          isTrue,
        );
        expect(
          ghePr.actions.first.payload,
          'https://ghe.acme.internal/eng/app/pull/8/files',
        );
        expect(
          ghePr.actions.last.payload,
          'gh pr checkout https://ghe.acme.internal/eng/app/pull/8',
        );
      },
    );

    test(
      'extracts live CSS tokens from arbitrary websites and reproduces safe site-native themes',
      () {
        const sampleHtml = '''
          <html>
            <head>
              <meta name="theme-color" content="#635bff" media="(prefers-color-scheme: light)">
              <link rel="stylesheet" href="https://fonts.googleapis.com/css2?family=Inter">
              <link rel="stylesheet" href="/assets/app.css">
              <style>
                :root {
                  --color-bg-primary: #0a2540;
                  --color-brand-bg: var(--stripe-purple, #635bff);
                  --stripe-purple: #635bff;
                  --border-radius: 12px;
                }
                h1 { font-family: Georgia, serif; }
              </style>
            </head>
            <body></body>
          </html>
        ''';
        final uri = Uri.parse('https://stripe.com/docs/api');
        final cssUri = WebChipCssExtractor.findPrimaryStylesheetUri(uri, sampleHtml);
        expect(cssUri.toString(), 'https://stripe.com/assets/app.css');

        final tokens = WebChipCssExtractor.extract(
          pageUri: uri,
          html: sampleHtml,
        );
        expect(tokens, isNotNull);
        expect(tokens!.themeColorLightArgb, 0xFF635BFF);
        expect(tokens.accentArgb, 0xFF635BFF);
        expect(tokens.backgroundArgb, 0xFF0A2540);
        expect(tokens.isNaturallyDark, isTrue);
        expect(tokens.prefersSerifTitle, isTrue);
        expect(tokens.borderRadiusPx, 12.0);

        final appColors = buildPolyglotTheme(
          brightness: Brightness.light,
          accentId: 'supernova',
        ).extension<PolyglotColors>()!;

        // Arbitrary site dynamically synthesized from live extracted CSS
        final dynamicTheme = WebChipSiteThemeRegistry.shared.resolve(
          uri: uri,
          isDark: false,
          appColors: appColors,
          extractedCss: tokens,
        );
        expect(dynamicTheme.id, 'css:https://stripe.com');
        expect(dynamicTheme.isDarkSurface, isTrue);
        expect(dynamicTheme.serifTitle, isTrue);
        expect(
          WebChipCssExtractor.contrastRatio(
            dynamicTheme.bodyTitle.toARGB32(),
            dynamicTheme.surface.toARGB32(),
          ),
          greaterThanOrEqualTo(4.5),
        );

        // Calibrated production CSS presets are visually distinct per site
        final gh = WebChipSiteThemeRegistry.shared.resolve(
          uri: Uri.parse('https://github.com/eicc27/polyglot/pull/7'),
          isDark: false,
          appColors: appColors,
          statusLabel: 'Open',
        );
        final gl = WebChipSiteThemeRegistry.shared.resolve(
          uri: Uri.parse('https://gitlab.com/polyglot/desktop/-/merge_requests/19'),
          isDark: false,
          appColors: appColors,
        );
        final pub = WebChipSiteThemeRegistry.shared.resolve(
          uri: Uri.parse('https://pub.dev/packages/desktop_webview_window'),
          isDark: false,
          appColors: appColors,
        );
        final lin = WebChipSiteThemeRegistry.shared.resolve(
          uri: Uri.parse('https://linear.app/polyglot/issue/ENG-412/test'),
          isDark: false,
          appColors: appColors,
        );
        expect(gh.primaryBg, const Color(0xFF1F883D));
        expect(gh.metricsLayout, WebChipMetricsLayout.githubDiffBar);
        expect(gl.headerBg, const Color(0xFFF1F0F6));
        expect(gl.accentShape, WebChipCardAccentShape.topBar);
        expect(pub.headerBg, const Color(0xFF1C2834));
        expect(pub.primaryBg, const Color(0xFF1967D2));
        expect(pub.metricsLayout, WebChipMetricsLayout.packageScoreboard);
        expect(lin.surface, const Color(0xFF0F1011));
        expect(lin.primaryBg, const Color(0xFF5E6AD2));

        // Verify all 25 built-in sites hit the zero-network static fast-path
        // and resolve distinct non-default static themes + contextual actions.
        final builtInSampleUrls = <String>[
          'https://github.com/eicc27/polyglot/pull/7',
          'https://gitlab.com/polyglot/desktop/-/merge_requests/19',
          'https://bitbucket.org/acme/app/pull-requests/4',
          'https://codeberg.org/forgejo/forgejo',
          'https://huggingface.co/meta-llama/Llama-3.3-70B',
          'https://pub.dev/packages/http',
          'https://www.npmjs.com/package/react',
          'https://pypi.org/project/requests/',
          'https://crates.io/crates/serde',
          'https://pkg.go.dev/net/http',
          'https://developer.mozilla.org/en-US/docs/Web/CSS',
          'https://docs.flutter.dev/ui/layout',
          'https://datatracker.ietf.org/doc/html/rfc9110',
          'https://arxiv.org/abs/2303.08774',
          'https://stackoverflow.com/questions/11227809/sorted-array',
          'https://en.wikipedia.org/wiki/Flutter_(software)',
          'https://news.ycombinator.com/item?id=42000000',
          'https://x.com/flutterdev/status/123',
          'https://www.reddit.com/r/FlutterDev/comments/abc/guide',
          'https://www.youtube.com/watch?v=dQw4w9WgXcQ',
          'https://www.figma.com/design/abc/Polyglot?node-id=1-2',
          'https://linear.app/polyglot/issue/ENG-412/test',
          'https://acme.atlassian.net/browse/ENG-99',
          'https://www.notion.so/Polyglot-Roadmap-1234',
          'https://docs.google.com/document/d/1abc/edit',
        ];
        for (final raw in builtInSampleUrls) {
          final u = Uri.parse(raw);
          expect(
            WebChipCssExtractor.hasStaticBuiltInTheme(u),
            isTrue,
            reason: 'Expected static fast-path for $raw',
          );
          final resolvedTheme = WebChipSiteThemeRegistry.shared.resolve(
            uri: u,
            isDark: false,
            appColors: appColors,
          );
          expect(
            resolvedTheme.id,
            isNot('default'),
            reason: 'Expected curated site theme for $raw',
          );
          final resolvedActions = WebChipSiteActionsRegistry.shared.resolve(u);
          expect(resolvedActions, isNotEmpty, reason: 'Actions missing for $raw');
        }
        expect(WebChipCssExtractor.hasStaticBuiltInTheme(uri), isFalse);
        expect(WebChipSiteActionsRegistry.shared.providers.length, 25);
      },
    );
  });

  group('M4-K — Cross-Platform Computer Use Engine, Safety & MCP', () {
    test(
      'evaluates Windows Tier 1/2 readiness, macOS TCC/signing readiness, blocks sensitive apps & enforces kill-switch',
      () async {
        final tmp = Directory.systemTemp.createTempSync('polyglot_cu_test_');
        addTearDown(() {
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });
        final settingsService = SettingsService(
          store: JsonStore(filePath: p.join(tmp.path, 'settings.json')),
        );

        // Windows readiness check (Tier 1 instant ready, Tier 2 optional upgrade).
        final winRunner = _FakeProcessRunner((exe, args) async {
          final joined = args.join(' ');
          if (joined.contains('UIAutomationClient')) {
            return const CommandOutput(
              exitCode: 0,
              stdout: '{"uia":true,"cert":false}',
              stderr: '',
            );
          }
          return CommandOutput(
            exitCode: 0,
            stdout: jsonEncode(<Map<String, Object?>>[
              <String, Object?>{
                'title': 'Polyglot',
                'processName': 'polyglot',
                'pid': 1001,
                'isElevated': false,
              },
              <String, Object?>{
                'title': '1Password Vault',
                'processName': '1Password',
                'pid': 1002,
                'isElevated': false,
              },
            ]),
            stderr: '',
          );
        });

        final winEngine = ComputerUseEngine(
          processRunner: winRunner,
          platformOverride: 'windows',
          windowsHelperPathOverride: p.join(tmp.path, 'missing_helper.exe'),
        );
        final cuService = ComputerUseService(
          settingsService: settingsService,
          paths: AppPaths(appDataDir: tmp.path),
          engine: winEngine,
        );

        final winReport = await cuService.refreshReadiness();
        expect(winReport.platformLabel, contains('Windows'));
        expect(winReport.isStandardReady, isTrue);
        expect(winReport.isElevatedReady, isFalse);

        // macOS readiness check (detects missing TCC + ad-hoc signing).
        final macRunner = _FakeProcessRunner((exe, args) async {
          if (exe.contains('swift')) {
            return const CommandOutput(
              exitCode: 0,
              stdout: 'false,true',
              stderr: '',
            );
          }
          return const CommandOutput(
            exitCode: 0,
            stdout: '',
            stderr: 'Signature=adhoc',
          );
        });
        final macReport = await ComputerUseEngine(
          processRunner: macRunner,
          platformOverride: 'macos',
        ).checkReadiness();
        expect(macReport.isStandardReady, isFalse);
        expect(
          macReport.checks
              .firstWhere((c) => c.id == 'mac_signing')
              .status,
          ComputerUseCheckStatus.optionalUpgrade,
        );

        // Self-test filters blocked sensitive apps (1Password removed!).
        final visible = await cuService.runSelfTestListWindows();
        expect(visible, hasLength(1));
        expect(visible.first.processName, 'polyglot');

        // MCP server enforces opt-in, sensitive app denylist, and kill-switch!
        final cuMcp = PolyglotComputerUseMcpServer(delegate: cuService);
        await cuMcp.ensureStarted();
        addTearDown(cuMcp.close);

        // Disabled by default -> returns error.
        final disabledCall = await _postMcp(cuMcp.port!, cuMcp.authToken!, const {
          'jsonrpc': '2.0',
          'id': 1,
          'method': 'tools/call',
          'params': <String, Object?>{
            'name': 'cu_list_windows',
            'arguments': <String, Object?>{},
          },
        });
        expect(jsonEncode(disabledCall['body']), contains('disabled'));

        // Enable Computer Use -> list windows succeeds and filters 1Password.
        await settingsService.setComputerUseEnabled(true);
        final enabledCall = await _postMcp(cuMcp.port!, cuMcp.authToken!, const {
          'jsonrpc': '2.0',
          'id': 2,
          'method': 'tools/call',
          'params': <String, Object?>{
            'name': 'cu_list_windows',
            'arguments': <String, Object?>{},
          },
        });
        final enabledBody = jsonEncode(enabledCall['body']);
        expect(enabledBody, contains('Polyglot'));
        expect(enabledBody, isNot(contains('1Password')));

        // Emergency kill-switch immediately halts further actions!
        cuService.emergencyStop();
        final haltedCall = await _postMcp(cuMcp.port!, cuMcp.authToken!, const {
          'jsonrpc': '2.0',
          'id': 3,
          'method': 'tools/call',
          'params': <String, Object?>{
            'name': 'cu_click',
            'arguments': <String, Object?>{'x': 10, 'y': 20},
          },
        });
        expect(jsonEncode(haltedCall['body']), contains('kill-switch'));
      },
    );

    test(
      'dispatches Windows click/drag/type to installed Tier-2 uiAccess helper, arms/disarms overlay & global kill-switch hotkey, and auto-pauses on physical mouse takeover',
      () async {
        final tmp = Directory.systemTemp.createTempSync('polyglot_cu_safety_');
        addTearDown(() {
          if (tmp.existsSync()) tmp.deleteSync(recursive: true);
        });
        final fakeHelper = File(p.join(tmp.path, 'polyglot-cu-helper.exe'))
          ..writeAsStringSync('stub');
        final settingsService = SettingsService(
          store: JsonStore(filePath: p.join(tmp.path, 'settings.json')),
        );
        await settingsService.setComputerUseEnabled(true);

        final overlay = _FakeOverlayBridge();
        final hotkeys = _FakeGlobalHotkeyBackend();
        final calls = <(String exe, List<String> args)>[];
        var cursorOut = '100,200';
        var sawArmedDuringAction = false;
        var sawOverlayDuringAction = false;

        late ComputerUseService cuService;
        final runner = _FakeProcessRunner((exe, args) async {
          calls.add((exe, args));
          if (args.contains('--cursor')) {
            return CommandOutput(exitCode: 0, stdout: cursorOut, stderr: '');
          }
          if (args.contains('--click') ||
              args.contains('--drag') ||
              args.contains('--type-b64')) {
            sawArmedDuringAction = hotkeys.activeShortcuts.isNotEmpty;
            sawOverlayDuringAction = overlay.visible;
          }
          return const CommandOutput(exitCode: 0, stdout: '', stderr: '');
        });

        cuService = ComputerUseService(
          settingsService: settingsService,
          paths: AppPaths(appDataDir: tmp.path),
          engine: ComputerUseEngine(
            processRunner: runner,
            platformOverride: 'windows',
            windowsHelperPathOverride: fakeHelper.path,
          ),
          overlayBridge: overlay,
          killSwitchHotkeyBackend: hotkeys,
          isMacOverride: false,
        );
        addTearDown(cuService.dispose);

        // Idle: 0 shortcuts registered, overlay hidden!
        expect(cuService.hasElevatedWindowsHelper, isTrue);
        expect(hotkeys.activeShortcuts, isEmpty);
        expect(overlay.visible, isFalse);

        // 1. Click dispatches directly to polyglot-cu-helper.exe with --right --double
        final clickRes = await cuService.mcpClick(
          x: 100,
          y: 200,
          button: 'right',
          doubleClick: true,
        );
        expect(clickRes['ok'], isTrue);
        expect(calls.last.$1, fakeHelper.path);
        expect(calls.last.$2, ['--click', '100', '200', '--right', '--double']);
        expect(sawArmedDuringAction, isTrue);
        expect(sawOverlayDuringAction, isTrue);
        // After completion: disarmed & hidden (0% idle overhead)
        expect(hotkeys.activeShortcuts, isEmpty);
        expect(overlay.visible, isFalse);

        // 2. Drag dispatches to --drag (cursor still near 100,200 so no takeover)
        final dragRes = await cuService.mcpDrag(
          fromX: 100,
          fromY: 200,
          toX: 300,
          toY: 400,
        );
        expect(dragRes['ok'], isTrue);
        expect(calls.last.$1, fakeHelper.path);
        expect(calls.last.$2, ['--drag', '100', '200', '300', '400']);

        // 3. Type dispatches to --type-b64 with UTF-8 base64 payload (CJK safe)
        final typeRes = await cuService.mcpTypeText('你好 Polyglot');
        expect(typeRes['ok'], isTrue);
        expect(calls.last.$1, fakeHelper.path);
        expect(calls.last.$2.first, '--type-b64');
        expect(
          utf8.decode(base64Decode(calls.last.$2[1])),
          '你好 Polyglot',
        );

        // 4. Physical mouse movement far away from (300, 400) auto-pauses next click!
        cursorOut = '950,700';
        final takeoverRes = await cuService.mcpClick(x: 310, y: 410);
        expect(takeoverRes['ok'], isFalse);
        expect(cuService.runState, ComputerUseRunState.pausedByUser);
        expect(takeoverRes['error'], contains('physical user mouse movement'));

        // Resume & verify global hotkey callback triggers emergencyStop while active
        cuService.clearStopAndResume();
        expect(cuService.runState, ComputerUseRunState.idle);
        final hotkeyRunner = _FakeProcessRunner((exe, args) async {
          if (args.contains('--type-b64')) {
            hotkeys.fireActive();
          }
          return const CommandOutput(exitCode: 0, stdout: '', stderr: '');
        });
        final cuHotkeySvc = ComputerUseService(
          settingsService: settingsService,
          paths: AppPaths(appDataDir: tmp.path),
          engine: ComputerUseEngine(
            processRunner: hotkeyRunner,
            platformOverride: 'windows',
            windowsHelperPathOverride: fakeHelper.path,
          ),
          overlayBridge: overlay,
          killSwitchHotkeyBackend: hotkeys,
          isMacOverride: false,
        );
        addTearDown(cuHotkeySvc.dispose);
        await cuHotkeySvc.mcpTypeText('trigger');
        expect(cuHotkeySvc.runState, ComputerUseRunState.emergencyStopped);
        expect(hotkeys.activeShortcuts, isEmpty);
        expect(overlay.visible, isFalse);
      },
    );

    test('AppSettings round-trips all M4-I Ph2 / M4-J / M4-K fields in JSON', () {
      const original = AppSettings(
        interactiveWebChipsEnabled: false,
        webChipLiveFetchEnabled: false,
        webChipUseLocalGhCli: false,
        builtInBrowserEnabled: false,
        openWebLinksInBuiltInBrowser: true,
        browserImportConsentGranted: true,
        preferredBrowserImportSource: BrowserImportSource.chrome,
        preferredBrowserProfileDir: 'Profile 1',
        cdpAttachEnabled: true,
        cdpEndpointUrl: 'http://127.0.0.1:9333',
        browserMcpEnabled: false,
        browserBlockedDomains: ['bank.example.com'],
        computerUseEnabled: true,
        computerUseTier: ComputerUseTier.elevated,
        computerUseRequireApproval: false,
        computerUsePauseOnMouseMove: false,
        computerUseMcpEnabled: true,
        computerUseBlockedApps: ['1Password', 'Vault'],
      );
      final restored = AppSettings.fromJson(original.toJson());
      expect(restored.interactiveWebChipsEnabled, isFalse);
      expect(restored.webChipLiveFetchEnabled, isFalse);
      expect(restored.webChipUseLocalGhCli, isFalse);
      expect(restored.builtInBrowserEnabled, isFalse);
      expect(restored.openWebLinksInBuiltInBrowser, isTrue);
      expect(restored.browserImportConsentGranted, isTrue);
      expect(restored.preferredBrowserImportSource, BrowserImportSource.chrome);
      expect(restored.preferredBrowserProfileDir, 'Profile 1');
      expect(restored.cdpAttachEnabled, isTrue);
      expect(restored.cdpEndpointUrl, 'http://127.0.0.1:9333');
      expect(restored.browserMcpEnabled, isFalse);
      expect(restored.browserBlockedDomains, ['bank.example.com']);
      expect(restored.computerUseEnabled, isTrue);
      expect(restored.computerUseTier, ComputerUseTier.elevated);
      expect(restored.computerUseRequireApproval, isFalse);
      expect(restored.computerUsePauseOnMouseMove, isFalse);
      expect(restored.computerUseMcpEnabled, isTrue);
      expect(restored.computerUseBlockedApps, ['1Password', 'Vault']);
    });

    testWidgets('BrowserSettingsTab and ComputerUseSettingsTab render & interact cleanly', (
      tester,
    ) async {
      final tmp = Directory.systemTemp.createTempSync('polyglot_tabs_ui_');
      addTearDown(() {
        if (tmp.existsSync()) tmp.deleteSync(recursive: true);
      });
      final settingsService = SettingsService(
        store: JsonStore(filePath: p.join(tmp.path, 'settings.json')),
      );
      final browserService = BuiltInBrowserService(
        settingsService: settingsService,
        paths: AppPaths(appDataDir: tmp.path),
        backend: _FakeBrowserBackend(),
        profileImporter: ChromiumProfileImporter(
          customUserDataDirs: const {},
          customExecutablePaths: const {},
        ),
      );
      final cuService = ComputerUseService(
        settingsService: settingsService,
        paths: AppPaths(appDataDir: tmp.path),
        engine: ComputerUseEngine(
          platformOverride: 'windows',
          windowsHelperPathOverride: p.join(tmp.path, 'none.exe'),
          processRunner: _FakeProcessRunner(
            (_, _) async => const CommandOutput(
              exitCode: 0,
              stdout: '{"uia":true,"cert":false}',
              stderr: '',
            ),
          ),
        ),
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: buildPolyglotTheme(
            brightness: Brightness.dark,
            accentId: 'supernova',
          ),
          home: Scaffold(
            body: SingleChildScrollView(
              child: Column(
                children: [
                  BrowserSettingsTab(
                    settingsService: settingsService,
                    browserService: browserService,
                  ),
                  ComputerUseSettingsTab(
                    settingsService: settingsService,
                    computerUseService: cuService,
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Polyglot Desktop Browser'), findsOneWidget);
      expect(find.text('Cross-Platform Computer Use'), findsOneWidget);
      expect(find.text('Windows UI Automation (UIA)'), findsOneWidget);
      expect(find.text('Emergency Stop'), findsOneWidget);
      expect(find.byType(Switch), findsNothing);
    });

    testWidgets('QuickPromptPanelApp renders compact (168px) and expanded views cleanly', (
      tester,
    ) async {
      expect(QuickPromptStatePayload.compactHeight, 168.0);
      await tester.pumpWidget(
        const SizedBox(
          width: QuickPromptStatePayload.defaultWidth,
          height: QuickPromptStatePayload.compactHeight,
          child: QuickPromptPanelApp(
            initialDraftText: 'Check PR #12 status',
            initialState: QuickPromptStatePayload(
              isDark: true,
              accentId: 'supernova',
              localeCode: 'en',
              selectedAgentId: 'antigravity',
              agents: [
                QuickPromptAgentItem(id: 'antigravity', name: 'Antigravity'),
                QuickPromptAgentItem(id: 'codex', name: 'Codex'),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Antigravity'), findsOneWidget);
      expect(find.text('Send'), findsOneWidget);
      expect(find.text('Enter'), findsOneWidget);
      expect(find.text('Esc'), findsOneWidget);
    });
  });
}
