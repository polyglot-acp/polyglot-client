import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot/agents/agent_adapter.dart';
import 'package:polyglot/agents/agent_detector.dart';
import 'package:polyglot/agents/agent_profile.dart';
import 'package:polyglot/infra/chromium_profile_importer.dart';
import 'package:polyglot/infra/http_client_factory.dart';
import 'package:polyglot/infra/process_runner.dart';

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
}
