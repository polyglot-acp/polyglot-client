import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:acp/acp.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot/agents/agent_adapter.dart';
import 'package:polyglot/agents/agent_detector.dart';
import 'package:polyglot/agents/agent_profile.dart';
import 'package:polyglot/agents/agent_registry.dart';
import 'package:polyglot/infra/app_paths.dart';
import 'package:polyglot/infra/cdp_browser_bridge.dart';
import 'package:polyglot/infra/cef_browser_engine.dart';
import 'package:polyglot/infra/chromium_profile_importer.dart';
import 'package:polyglot/infra/http_client_factory.dart';
import 'package:polyglot/infra/json_store.dart';
import 'package:polyglot/infra/managed_cdp_browser.dart';
import 'package:polyglot/infra/process_runner.dart';
import 'package:polyglot/services/app_settings.dart';
import 'package:polyglot/services/built_in_browser_service.dart';

final class _FakeProcessRunner implements ProcessRunner {
  _FakeProcessRunner({this.resolvedExecutable});

  final String? resolvedExecutable;

  @override
  Future<String?> findExecutable(
    String command, {
    List<String> extraSearchPaths = const <String>[],
  }) async => resolvedExecutable;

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

final class _FakeDockedBrowserController implements DockedBrowserController {
  _FakeDockedBrowserController(this.cookies);

  final List<BrowserSessionCookie> cookies;

  @override
  String? get currentUrl => 'https://192.0.2.10';

  @override
  String? get currentTitle => 'GitLab';

  @override
  bool get canGoBack => false;

  @override
  bool get canGoForward => false;

  @override
  bool get isLoading => false;

  @override
  int? get cdpDebugPort => 9223;

  @override
  Future<void> navigate(String url) async {}

  @override
  Future<void> goBack() async {}

  @override
  Future<void> goForward() async {}

  @override
  Future<void> reload() async {}

  @override
  Future<Object?> evaluateJavaScript(String script) async => null;

  @override
  Future<Uint8List?> takeScreenshot() async => null;

  @override
  Future<List<BrowserSessionCookie>> getAllCookies() async => cookies;

  @override
  Future<void> clearAllCookies() async {}
}

void main() {
  group('PolyglotHttpClient SOCKS5 proxy guard', () {
    test('falls back to DIRECT when HTTPS_PROXY uses socks5h://', () {
      final directive = PolyglotHttpClient.resolveProxy(
        Uri.parse('https://192.0.2.10/api/v4/projects/acme%2Fdemo-app'),
        environment: const <String, String>{
          'HTTPS_PROXY': 'socks5h://127.0.0.1:17890',
          'HTTP_PROXY': 'socks5h://127.0.0.1:17890',
          'ALL_PROXY': 'socks5h://127.0.0.1:17890',
        },
      );
      expect(directive, 'DIRECT');
    });

    test('preserves valid HTTP proxy and NO_PROXY rules', () {
      final proxied = PolyglotHttpClient.resolveProxy(
        Uri.parse('https://github.com/eicc27/polyglot'),
        environment: const <String, String>{
          'HTTPS_PROXY': 'http://127.0.0.1:7890',
          'NO_PROXY': '192.0.2.10,localhost',
        },
      );
      expect(proxied, 'PROXY 127.0.0.1:7890');

      final bypassed = PolyglotHttpClient.resolveProxy(
        Uri.parse('https://192.0.2.10/acme/demo-app'),
        environment: const <String, String>{
          'HTTPS_PROXY': 'http://127.0.0.1:7890',
          'NO_PROXY': '192.0.2.10,localhost',
        },
      );
      expect(bypassed, 'DIRECT');
    });

    test('always returns DIRECT for loopback endpoints', () {
      final directive = PolyglotHttpClient.resolveProxy(
        Uri.parse('http://127.0.0.1:9223/json/version'),
        environment: const <String, String>{
          'HTTP_PROXY': 'http://127.0.0.1:7890',
        },
      );
      expect(directive, 'DIRECT');
    });
  });

  group('DesktopShellEnvironment parsing & PATH merging', () {
    test('parses NUL-delimited env output and merges PATH cleanly', () {
      final parsed = DesktopShellEnvironment.parseNullDelimitedEnv(
        'CUSTOM_GATEWAY_API_KEY=secret123\x00PATH=/opt/homebrew/bin:/Users/me/.local/bin\x00EMPTY=\x00',
      );
      expect(parsed['CUSTOM_GATEWAY_API_KEY'], 'secret123');
      expect(parsed['PATH'], '/opt/homebrew/bin:/Users/me/.local/bin');

      final merged = DesktopShellEnvironment.mergeWithParent(
        parsed,
        const <String, String>{
          'PATH': '/usr/bin:/bin:/opt/homebrew/bin',
          'EXISTING': 'keep-me',
        },
      );
      expect(merged['CUSTOM_GATEWAY_API_KEY'], 'secret123');
      expect(merged['EXISTING'], 'keep-me');
      expect(
        merged['PATH'],
        '/opt/homebrew/bin:/Users/me/.local/bin:/usr/bin:/bin',
      );
    });
  });

  group('ChromiumProfileImporter false-positive suppression', () {
    test('skips browser with stray empty directory and no executable', () async {
      final tmp = await Directory.systemTemp.createTemp(
        'polyglot_empty_edge_test_',
      );
      addTearDown(() async {
        if (await tmp.exists()) {
          await tmp.delete(recursive: true);
        }
      });

      final strayEdgeDir = Directory(p.join(tmp.path, 'Microsoft Edge'));
      await Directory(
        p.join(strayEdgeDir.path, 'NativeMessagingHosts'),
      ).create(recursive: true);

      final importer = ChromiumProfileImporter(
        customUserDataDirs: <ChromiumBrowserKind, String>{
          ChromiumBrowserKind.edge: strayEdgeDir.path,
          ChromiumBrowserKind.chrome: p.join(tmp.path, 'MissingChrome'),
        },
        customExecutablePaths: const <ChromiumBrowserKind, String?>{
          ChromiumBrowserKind.edge: null,
          ChromiumBrowserKind.chrome: null,
        },
      );

      final installs = await importer.discoverInstallations();
      expect(installs, isEmpty);
    });
  });

  group('CodexAgentAdapter custom config.toml env_key auth detection', () {
    test('detects signedIn when custom model_provider env_key is set', () async {
      final tmp = await Directory.systemTemp.createTemp(
        'polyglot_codex_custom_provider_',
      );
      addTearDown(() async {
        if (await tmp.exists()) {
          await tmp.delete(recursive: true);
        }
      });

      final codexDir = Directory(p.join(tmp.path, '.codex'));
      await codexDir.create(recursive: true);
      await File(p.join(codexDir.path, 'config.toml')).writeAsString('''
model = "gpt-6.2-sol"
model_provider = "custom_gateway"

[model_providers.custom_gateway]
name = "CustomGateway"
base_url = "https://llm.gateway.example/v1"
env_key = "CUSTOM_GATEWAY_API_KEY"
''');

      final env = <String, String>{
        'HOME': tmp.path,
        'USERPROFILE': tmp.path,
        'CUSTOM_GATEWAY_API_KEY': 'test-token-value',
      };
      final adapter = CodexAgentAdapter(
        AgentPresets.codex(environment: env),
        environment: env,
      );
      final detection = await adapter.detect(
        _FakeProcessRunner(resolvedExecutable: '/usr/local/bin/npx'),
      );
      expect(detection.installed, isTrue);
      expect(detection.authStatus, AgentAuthStatus.signedIn);
      expect(detection.tierLabel, 'CustomGateway');
      expect(detection.statusDetail, 'CUSTOM_GATEWAY_API_KEY configured');
    });

    test('finds cached codex-acp binary inside npm _npx cache', () async {
      final tmp = await Directory.systemTemp.createTemp(
        'polyglot_codex_npx_cache_',
      );
      addTearDown(() async {
        if (await tmp.exists()) {
          await tmp.delete(recursive: true);
        }
      });

      final binName = Platform.isWindows ? 'codex-acp.cmd' : 'codex-acp';
      final env = <String, String>{
        'HOME': tmp.path,
        'USERPROFILE': tmp.path,
        'npm_config_cache': p.join(tmp.path, 'npm-cache'),
      };
      expect(
        CodexAgentAdapter.findCachedCodexAcpBinary(environment: env),
        isNull,
      );
      expect(
        CodexAgentAdapter.needsFirstTimeDownload(environment: env),
        isTrue,
      );

      final cachedBin = File(
        p.join(
          tmp.path,
          'npm-cache',
          '_npx',
          'abc123',
          'node_modules',
          '.bin',
          binName,
        ),
      );
      await cachedBin.parent.create(recursive: true);
      await cachedBin.writeAsString('#!/bin/sh\n');

      final found = CodexAgentAdapter.findCachedCodexAcpBinary(
        environment: env,
      );
      expect(found, cachedBin.path);
      expect(
        CodexAgentAdapter.needsFirstTimeDownload(environment: env),
        isFalse,
      );
    });
  });

  group('ManagedCdpBrowserEngine stale DevToolsActivePort recovery', () {
    test(
      'sends Browser.close and falls back to reusing live orphan endpoint',
      () async {
        final tmp = await Directory.systemTemp.createTemp(
          'polyglot_stale_cdp_profile_',
        );
        addTearDown(() async {
          if (await tmp.exists()) {
            await tmp.delete(recursive: true);
          }
        });

        var browserCloseCount = 0;
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() async => server.close(force: true));

        server.listen((HttpRequest req) async {
          if (req.uri.path == '/json/version') {
            req.response.headers.contentType = ContentType.json;
            req.response.write(
              jsonEncode(<String, Object?>{
                'Browser': 'Chrome/158.0',
                'webSocketDebuggerUrl':
                    'ws://127.0.0.1:${server.port}/devtools/browser/orphan',
              }),
            );
            await req.response.close();
            return;
          }
          if (req.uri.path == '/json/list') {
            req.response.headers.contentType = ContentType.json;
            req.response.write('[]');
            await req.response.close();
            return;
          }
          if (req.uri.path == '/devtools/browser/orphan') {
            final ws = await WebSocketTransformer.upgrade(req);
            ws.listen((Object? raw) {
              if (raw is! String) return;
              final msg = jsonDecode(raw) as Map<String, Object?>;
              final method = msg['method'] as String?;
              if (method == 'Browser.close') {
                browserCloseCount += 1;
              } else if (msg['id'] != null) {
                ws.add(
                  jsonEncode(<String, Object?>{
                    'id': msg['id'],
                    'result': const <String, Object?>{},
                  }),
                );
              }
            });
            return;
          }
          req.response.statusCode = 404;
          await req.response.close();
        });

        await File(
          p.join(tmp.path, 'DevToolsActivePort'),
        ).writeAsString('${server.port}\n/devtools/browser/orphan\n');

        final engine = ManagedCdpBrowserEngine(userDataDir: tmp.path);
        addTearDown(() async => engine.dispose());

        final endpoint = await engine.ensureRunning();
        expect(browserCloseCount, greaterThanOrEqualTo(1));
        expect(endpoint, 'http://127.0.0.1:${server.port}');
      },
    );

    test('parses POSIX SingletonLock symlink targets cleanly', () {
      expect(
        ManagedCdpBrowserEngine.parseSingletonLockPid(
          'U-DL416XC1-0215.local-14814',
        ),
        14814,
      );
      expect(
        ManagedCdpBrowserEngine.parseSingletonLockPid('invalid-target'),
        isNull,
      );
      expect(ManagedCdpBrowserEngine.parseSingletonLockPid('host-1'), isNull);
    });
  });

  group('BuiltInBrowserService auth preview & GitLab login wall detection', () {
    test(
      'pulls cookies from active Built-in Browser on demand before fetching',
      () async {
        final tmp = await Directory.systemTemp.createTemp(
          'polyglot_browser_auth_sync_',
        );
        addTearDown(() async {
          if (await tmp.exists()) {
            await tmp.delete(recursive: true);
          }
        });

        final paths = AppPaths(appDataDir: tmp.path);
        final settings = SettingsService(
          store: JsonStore(filePath: paths.settingsFilePath),
        );
        String? capturedCookie;
        final service = BuiltInBrowserService(
          settingsService: settings,
          paths: paths,
          httpFetcher: (Uri uri, Map<String, String> headers) async {
            capturedCookie = headers['Cookie'];
            return BrowserFetchResult(
              requestedUri: uri,
              finalUri: uri,
              statusCode: 200,
              body: '{"title":"Fix MR","state":"merged"}',
              usedAuthCookies: false,
            );
          },
        );
        addTearDown(service.dispose);

        service.attachDockedController(
          _FakeDockedBrowserController(const <BrowserSessionCookie>[
            BrowserSessionCookie(
              name: '_gitlab_session',
              value: 'secret-session',
              domain: '192.0.2.10',
              source: 'docked_browser',
            ),
          ]),
        );

        final result = await service.fetchWithSession(
          Uri.parse('https://192.0.2.10/api/v4/projects/acme%2Fdemo-app/merge_requests/42'),
        );
        expect(capturedCookie, contains('_gitlab_session=secret-session'));
        expect(result.usedAuthCookies, isTrue);
        expect(result.authSourceLabel, 'Built-in Browser');
        expect(result.looksLikeLoginWall, isFalse);
      },
    );

    test(
      'detects GitLab /users/sign_in and <title>Sign in past 4KB without false positives',
      () async {
        final tmp = await Directory.systemTemp.createTemp(
          'polyglot_login_wall_detect_',
        );
        addTearDown(() async {
          if (await tmp.exists()) {
            await tmp.delete(recursive: true);
          }
        });

        final paths = AppPaths(appDataDir: tmp.path);
        final settings = SettingsService(
          store: JsonStore(filePath: paths.settingsFilePath),
        );
        final paddedHead = '<!-- ${'x' * 5000} -->';
        final service = BuiltInBrowserService(
          settingsService: settings,
          paths: paths,
          httpFetcher: (Uri uri, Map<String, String> headers) async {
            if (uri.path.contains('gitlab-redirect')) {
              return BrowserFetchResult(
                requestedUri: uri,
                finalUri: Uri.parse('https://192.0.2.10/users/sign_in'),
                statusCode: 200,
                body: '<html><head>$paddedHead<title>Sign in · GitLab</title></head></html>',
                usedAuthCookies: false,
              );
            }
            if (uri.path.contains('title-only')) {
              return BrowserFetchResult(
                requestedUri: uri,
                finalUri: uri,
                statusCode: 200,
                body: '<html><head>$paddedHead<title>Sign in · GitLab</title></head></html>',
                usedAuthCookies: false,
              );
            }
            return BrowserFetchResult(
              requestedUri: uri,
              finalUri: uri,
              statusCode: 200,
              body: '<html><head><title>Troubleshooting Sign In Flow</title></head></html>',
              usedAuthCookies: false,
            );
          },
        );
        addTearDown(service.dispose);

        final redirectRes = await service.fetchWithSession(
          Uri.parse('https://192.0.2.10/gitlab-redirect'),
        );
        expect(redirectRes.looksLikeLoginWall, isTrue);

        final titleRes = await service.fetchWithSession(
          Uri.parse('https://192.0.2.10/title-only'),
        );
        expect(titleRes.looksLikeLoginWall, isTrue);

        final docRes = await service.fetchWithSession(
          Uri.parse('https://docs.example.com/guide'),
        );
        expect(docRes.looksLikeLoginWall, isFalse);
      },
    );
  });

  group('Model-bound reasoning capability schema', () {
    test(
      'round-trips thoughtLevelByModel including explicit null and projects per-model configOptions',
      () {
        const neonThought = ConfigOption(
          id: 'thought_level',
          name: 'Thinking Level',
          category: 'thought_level',
          type: 'select',
          currentValue: 'high',
          options: <ConfigOptionChoice>[
            ConfigOptionChoice(value: 'low', name: 'Low'),
            ConfigOptionChoice(value: 'medium', name: 'Medium'),
            ConfigOptionChoice(value: 'high', name: 'High'),
            ConfigOptionChoice(value: 'xhigh', name: 'Extra'),
          ],
        );
        const carbonThought = ConfigOption(
          id: 'thought_level',
          name: 'Thinking Level',
          category: 'thought_level',
          type: 'select',
          currentValue: 'high',
          options: <ConfigOptionChoice>[
            ConfigOptionChoice(value: 'low', name: 'Low'),
            ConfigOptionChoice(value: 'medium', name: 'Medium'),
            ConfigOptionChoice(value: 'high', name: 'High'),
          ],
        );
        const profile = AgentCapabilityProfile(
          agentId: 'agy',
          configOptions: <ConfigOption>[
            ConfigOption(
              id: 'model',
              name: 'Model',
              category: 'model',
              type: 'select',
              currentValue: 'gemini-4-neon',
              options: <ConfigOptionChoice>[
                ConfigOptionChoice(value: 'gemini-4-neon', name: 'Gemini 4 Neon'),
                ConfigOptionChoice(value: 'gemini-4-carbon', name: 'Gemini 4 Carbon'),
                ConfigOptionChoice(
                  value: 'gemini-pro-orchestrator-neon',
                  name: 'Orchestrator (Neon)',
                ),
              ],
            ),
            neonThought,
          ],
          thoughtLevelByModel: <String, ConfigOption?>{
            'gemini-4-neon': neonThought,
            'gemini-4-carbon': carbonThought,
            'gemini-pro-orchestrator-neon': null,
          },
        );

        final decoded = AgentCapabilityProfile.fromJson(profile.toJson());
        expect(decoded.hasThoughtLevelMetadataForModel('gemini-4-carbon'), isTrue);
        expect(
          decoded.hasThoughtLevelMetadataForModel('gemini-pro-orchestrator-neon'),
          isTrue,
        );
        expect(
          decoded.thoughtLevelForModel('gemini-4-carbon')?.options.map((o) => o.value),
          <String>['low', 'medium', 'high'],
        );
        expect(
          decoded.thoughtLevelForModel('gemini-pro-orchestrator-neon'),
          isNull,
        );

        final orchestratorConfigs = decoded.configOptionsForModel(
          'gemini-pro-orchestrator-neon',
        );
        expect(
          AgentAdapter.findOptionForSlot(
            orchestratorConfigs,
            AgentConfigSlot.model,
          )?.currentValue,
          'gemini-pro-orchestrator-neon',
        );
        expect(
          AgentAdapter.findOptionForSlot(
            orchestratorConfigs,
            AgentConfigSlot.thoughtLevel,
          ),
          isNull,
        );

        final carbonConfigs = decoded.configOptionsForModel('gemini-4-carbon');
        expect(
          AgentAdapter.findOptionForSlot(
            carbonConfigs,
            AgentConfigSlot.thoughtLevel,
          )?.options.length,
          3,
        );
      },
    );

    test(
      'AgentRegistry.recordLiveCapabilities preserves per-model thought levels across switches',
      () async {
        final tmp = await Directory.systemTemp.createTemp(
          'polyglot_registry_model_thought_',
        );
        addTearDown(() async {
          if (await tmp.exists()) {
            await tmp.delete(recursive: true);
          }
        });
        final paths = AppPaths(appDataDir: tmp.path);
        final settings = SettingsService(
          store: JsonStore(filePath: paths.settingsFilePath),
        );
        final registry = AgentRegistry(
          processRunner: _FakeProcessRunner(),
          settingsService: settings,
        );

        const modelChoices = <ConfigOptionChoice>[
          ConfigOptionChoice(value: 'gemini-4-neon', name: 'Gemini 4 Neon'),
          ConfigOptionChoice(value: 'gemini-4-carbon', name: 'Gemini 4 Carbon'),
          ConfigOptionChoice(
            value: 'gemini-pro-orchestrator',
            name: 'Orchestrator',
          ),
        ];

        registry.recordLiveCapabilities(
          agentId: 'agy',
          configOptions: const <ConfigOption>[
            ConfigOption(
              id: 'model',
              name: 'Model',
              category: 'model',
              type: 'select',
              currentValue: 'gemini-4-carbon',
              options: modelChoices,
            ),
            ConfigOption(
              id: 'thought_level',
              name: 'Thinking Level',
              category: 'thought_level',
              type: 'select',
              currentValue: 'high',
              options: <ConfigOptionChoice>[
                ConfigOptionChoice(value: 'low', name: 'Low'),
                ConfigOptionChoice(value: 'medium', name: 'Medium'),
                ConfigOptionChoice(value: 'high', name: 'High'),
              ],
            ),
          ],
        );

        // Switching to Orchestrator (no thought_level) must NOT erase Carbon's entry.
        registry.recordLiveCapabilities(
          agentId: 'agy',
          configOptions: const <ConfigOption>[
            ConfigOption(
              id: 'model',
              name: 'Model',
              category: 'model',
              type: 'select',
              currentValue: 'gemini-pro-orchestrator',
              options: modelChoices,
            ),
          ],
        );

        final caps = registry.capabilitiesFor('agy')!;
        expect(caps.thoughtLevelForModel('gemini-pro-orchestrator'), isNull);
        expect(
          caps.thoughtLevelForModel('gemini-4-carbon')?.options.map((o) => o.value),
          <String>['low', 'medium', 'high'],
        );
      },
    );
  });

  group('Custom proxy & Built-in Browser bypass allowlist', () {
    test('AppSettings persists proxy settings and bypass allowlist', () {
      const original = AppSettings(
        proxyEnabled: true,
        proxyUrl: 'socks5h://127.0.0.1:17890',
        proxyApplyToBuiltInBrowser: false,
        builtInBrowserProxyBypassDomains: <String>[
          '192.0.2.10',
          '*.internal.example',
        ],
      );
      expect(original.effectiveProxyUrl, 'socks5h://127.0.0.1:17890');
      final decoded = AppSettings.fromJson(original.toJson());
      expect(decoded.proxyEnabled, isTrue);
      expect(decoded.proxyUrl, 'socks5h://127.0.0.1:17890');
      expect(decoded.proxyApplyToBuiltInBrowser, isFalse);
      expect(
        decoded.builtInBrowserProxyBypassDomains,
        <String>['192.0.2.10', '*.internal.example'],
      );
    });

    test('DesktopShellEnvironment.applyProxyOverride sets proxy vars & loopback NO_PROXY', () {
      final env = DesktopShellEnvironment.applyProxyOverride(
        const <String, String>{
          'PATH': '/usr/bin',
          'NO_PROXY': 'intranet.local',
        },
        proxyOverrideUrl: 'socks5h://127.0.0.1:17890',
      );
      expect(env['HTTPS_PROXY'], 'socks5h://127.0.0.1:17890');
      expect(env['HTTP_PROXY'], 'socks5h://127.0.0.1:17890');
      expect(env['ALL_PROXY'], 'socks5h://127.0.0.1:17890');
      expect(env['NO_PROXY'], 'intranet.local,localhost,127.0.0.1,::1');
    });

    test('DesktopShellEnvironment.applyProxyOverride normalizes *.domain NO_PROXY wildcards and strips SOCKS for unsupported providers', () {
      final normalized = DesktopShellEnvironment.applyProxyOverride(
        const <String, String>{
          'PATH': '/usr/bin',
          'NO_PROXY': '*.gateway.example,*.internal.example',
        },
        proxyOverrideUrl: 'http://127.0.0.1:7890',
      );
      expect(normalized['HTTPS_PROXY'], 'http://127.0.0.1:7890');
      expect(
        normalized['NO_PROXY'],
        '*.gateway.example,.gateway.example,*.internal.example,.internal.example,localhost,127.0.0.1,::1',
      );

      final codexSocks = DesktopShellEnvironment.applyProxyOverride(
        const <String, String>{
          'PATH': '/usr/bin',
          'HTTPS_PROXY': 'socks5h://127.0.0.1:17890',
          'ALL_PROXY': 'socks5h://127.0.0.1:17890',
        },
        proxyOverrideUrl: 'socks5h://127.0.0.1:17890',
        stripSocksProxy: true,
      );
      expect(codexSocks.containsKey('HTTPS_PROXY'), isFalse);
      expect(codexSocks.containsKey('HTTP_PROXY'), isFalse);
      expect(codexSocks.containsKey('ALL_PROXY'), isFalse);

      final codexHttp = DesktopShellEnvironment.applyProxyOverride(
        const <String, String>{'PATH': '/usr/bin'},
        proxyOverrideUrl: 'http://127.0.0.1:7890',
        stripSocksProxy: true,
      );
      expect(codexHttp['HTTPS_PROXY'], 'http://127.0.0.1:7890');
    });

    test('ManagedCdpBrowserEngine builds Chromium proxy args & opt-out env cleanly', () {
      final enabledArgs = ManagedCdpBrowserEngine.buildProxyArgs(
        const BrowserProxyConfig(
          enabled: true,
          proxyUrl: 'socks5h://127.0.0.1:17890',
          applyToBuiltInBrowser: true,
          bypassDomains: <String>['192.0.2.10', '*.internal.example'],
        ),
      );
      expect(enabledArgs, <String>[
        '--proxy-server=socks5://127.0.0.1:17890',
        '--proxy-bypass-list=localhost;127.0.0.1;[::1];192.0.2.10;*.internal.example',
      ]);

      const optOutCfg = BrowserProxyConfig(
        enabled: true,
        proxyUrl: 'socks5h://127.0.0.1:17890',
        applyToBuiltInBrowser: false,
      );
      expect(
        ManagedCdpBrowserEngine.buildProxyArgs(optOutCfg),
        <String>['--no-proxy-server'],
      );
      final cleanedEnv = ManagedCdpBrowserEngine.buildLaunchEnvironment(
        optOutCfg,
        baseEnvironment: const <String, String>{
          'PATH': '/usr/bin',
          'HTTPS_PROXY': 'socks5h://127.0.0.1:17890',
          'all_proxy': 'socks5h://127.0.0.1:17890',
        },
      );
      expect(cleanedEnv, isNotNull);
      expect(cleanedEnv!.containsKey('HTTPS_PROXY'), isFalse);
      expect(cleanedEnv.containsKey('all_proxy'), isFalse);
      expect(cleanedEnv['PATH'], '/usr/bin');

      expect(
        ManagedCdpBrowserEngine.buildProxyArgs(const BrowserProxyConfig()),
        isEmpty,
      );
    });

    test('PolyglotHttpClient respects applyProxy=false and bypassDomains rules', () {
      const env = <String, String>{'HTTPS_PROXY': 'http://127.0.0.1:7890'};
      expect(
        PolyglotHttpClient.resolveProxy(
          Uri.parse('https://github.com/eicc27/polyglot'),
          environment: env,
          applyProxy: false,
        ),
        'DIRECT',
      );
      expect(
        PolyglotHttpClient.resolveProxy(
          Uri.parse('https://git.internal.example/foo/bar'),
          environment: env,
          bypassDomains: const <String>['192.0.2.10', '*.internal.example'],
        ),
        'DIRECT',
      );
      expect(
        PolyglotHttpClient.resolveProxy(
          Uri.parse('https://192.0.2.10/acme/demo-app'),
          environment: env,
          bypassDomains: const <String>['192.0.2.10', '*.internal.example'],
        ),
        'DIRECT',
      );
      expect(
        PolyglotHttpClient.resolveProxy(
          Uri.parse('https://github.com/eicc27/polyglot'),
          environment: env,
          bypassDomains: const <String>['192.0.2.10', '*.internal.example'],
        ),
        'PROXY 127.0.0.1:7890',
      );
      expect(
        PolyglotHttpClient.resolveProxy(
          Uri.parse('http://127.0.1.1:8787/v1/health'),
          environment: env,
        ),
        'DIRECT',
      );
    });

    test('AppSettings supports 3-mode proxyMode with legacy proxyEnabled compatibility', () {
      final legacy = AppSettings.fromJson(const <String, Object?>{
        'proxyEnabled': true,
        'proxyUrl': 'socks5h://127.0.0.1:17890',
      });
      expect(legacy.proxyMode, AppProxyMode.custom);
      expect(legacy.proxyEnabled, isTrue);
      expect(legacy.effectiveProxyUrl, 'socks5h://127.0.0.1:17890');

      const direct = AppSettings(
        proxyMode: AppProxyMode.direct,
        proxyUrl: 'socks5h://127.0.0.1:17890',
      );
      expect(direct.proxyEnabled, isFalse);
      expect(direct.effectiveProxyUrl, isNull);
      final decodedDirect = AppSettings.fromJson(direct.toJson());
      expect(decodedDirect.proxyMode, AppProxyMode.direct);
      expect(decodedDirect.proxyEnabled, isFalse);
      expect(decodedDirect.proxyUrl, 'socks5h://127.0.0.1:17890');
    });

    test('DesktopShellEnvironment.applyProxyOverride strips inherited proxy vars in direct mode', () {
      final stripped = DesktopShellEnvironment.applyProxyOverride(
        const <String, String>{
          'PATH': '/usr/bin',
          'HTTP_PROXY': 'socks5h://127.0.0.1:17890',
          'HTTPS_PROXY': 'socks5h://127.0.0.1:17890',
          'ALL_PROXY': 'socks5h://127.0.0.1:17890',
          'http_proxy': 'socks5h://127.0.0.1:17890',
          'https_proxy': 'socks5h://127.0.0.1:17890',
          'all_proxy': 'socks5h://127.0.0.1:17890',
        },
        mode: AppProxyMode.direct,
      );
      expect(stripped['PATH'], '/usr/bin');
      expect(stripped.containsKey('HTTP_PROXY'), isFalse);
      expect(stripped.containsKey('HTTPS_PROXY'), isFalse);
      expect(stripped.containsKey('ALL_PROXY'), isFalse);
      expect(stripped.containsKey('http_proxy'), isFalse);
      expect(stripped.containsKey('https_proxy'), isFalse);
      expect(stripped.containsKey('all_proxy'), isFalse);
    });

    test('BrowserProxyConfig forceDirect disables proxy in both CDP and CEF engines', () {
      const directCfg = BrowserProxyConfig(
        forceDirect: true,
        proxyUrl: 'socks5h://127.0.0.1:17890',
        applyToBuiltInBrowser: true,
      );
      expect(
        ManagedCdpBrowserEngine.buildProxyArgs(directCfg),
        <String>['--no-proxy-server'],
      );
      final cleaned = ManagedCdpBrowserEngine.buildLaunchEnvironment(
        directCfg,
        baseEnvironment: const <String, String>{
          'PATH': '/usr/bin',
          'HTTPS_PROXY': 'socks5h://127.0.0.1:17890',
        },
      );
      expect(cleaned, isNotNull);
      expect(cleaned!.containsKey('HTTPS_PROXY'), isFalse);
      final cefParams = CefBrowserEngine.resolveProxyParams(directCfg);
      expect(cefParams.noProxyServer, isTrue);
      expect(cefParams.proxyServer, isNull);
    });

    test('DesktopShellEnvironment.probeProxyReachability distinguishes working SOCKS5 vs broken port', () async {
      final goodServer = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      goodServer.listen((client) {
        client.listen((data) {
          if (data.isNotEmpty && data[0] == 0x05) {
            client.add(const <int>[0x05, 0x00]);
            client.flush().whenComplete(client.destroy);
          }
        });
      });

      final badServer = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      badServer.listen((client) {
        // Immediately drop connection on SOCKS5 greeting (mirrors stale port).
        client.destroy();
      });

      try {
        final okRes = await DesktopShellEnvironment.probeProxyReachability(
          'socks5h://127.0.0.1:${goodServer.port}',
        );
        expect(okRes.ok, isTrue);

        final badRes = await DesktopShellEnvironment.probeProxyReachability(
          'socks5://127.0.0.1:${badServer.port}',
        );
        expect(badRes.ok, isFalse);
        expect(badRes.reason, isNotNull);

        final invalidRes = await DesktopShellEnvironment.probeProxyReachability(
          'not-a-valid-proxy',
        );
        expect(invalidRes.ok, isFalse);
      } finally {
        await goodServer.close();
        await badServer.close();
      }
    });
  });

  group('UI polish regressions: hover color lerp guard', () {
    test(
      'no AnimatedContainer under lib/ui pairs with Colors.transparent (prevents Light-mode dark hover flash)',
      () {
        final uiDir = Directory(p.join(Directory.current.path, 'lib', 'ui'));
        expect(uiDir.existsSync(), isTrue);
        final offenders = <String>[];
        for (final entity in uiDir.listSync(recursive: true)) {
          if (entity is! File || !entity.path.endsWith('.dart')) continue;
          final lines = entity.readAsLinesSync();
          for (var i = 0; i < lines.length; i++) {
            if (!lines[i].contains('AnimatedContainer(')) continue;
            final end = (i + 25).clamp(0, lines.length);
            final window = lines.sublist(i, end).join('\n');
            if (window.contains('Colors.transparent')) {
              offenders.add('${p.relative(entity.path)}:${i + 1}');
            }
          }
        }
        expect(
          offenders,
          isEmpty,
          reason:
              'AnimatedContainer interpolating with Colors.transparent (#00000000) flashes dark gray in Light mode. Use AnimatedOpacity or same-hue alpha 0.0 instead.',
        );
      },
    );
  });
}
