import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot/agents/agent_adapter.dart';
import 'package:polyglot/agents/agent_detector.dart';
import 'package:polyglot/agents/agent_profile.dart';
import 'package:polyglot/agents/agent_registry.dart';
import 'package:polyglot/infra/json_store.dart';
import 'package:polyglot/infra/process_runner.dart';
import 'package:polyglot/services/app_settings.dart';
import 'package:polyglot/ui/design/polyglot_theme.dart';
import 'package:polyglot/ui/features/settings/antigravity_config_dialog.dart';

final class _FakeAgyRunner implements ProcessRunner {
  @override
  Future<String?> findExecutable(
    String command, {
    List<String> extraSearchPaths = const [],
  }) async => command == 'agy' ? '/usr/local/bin/agy' : null;

  @override
  Future<CommandOutput> run(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
    Duration? timeout,
  }) async {
    if (arguments.contains('--version')) {
      return const CommandOutput(exitCode: 0, stdout: 'agy 1.25.0\n', stderr: '');
    }
    return const CommandOutput(exitCode: 0, stdout: '', stderr: '');
  }

  @override
  Future<ManagedProcess> start(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
  }) => throw UnimplementedError();
}

void main() {
  group('Antigravity custom API key & endpoint configuration', () {
    test('persists settings, materializes isolated settings.json, and updates AgentRegistry reactively', () async {
      final tempDir = await Directory.systemTemp.createTemp('polyglot_agy_cfg_');
      addTearDown(() async {
        if (tempDir.existsSync()) await tempDir.delete(recursive: true);
      });

      final fakeEnv = <String, String>{
        'HOME': tempDir.path,
        'USERPROFILE': tempDir.path,
      };

      // Seed a global `~/.gemini/antigravity-cli/settings.json` to prove Polyglot never touches it.
      final globalCliSettings = File(
        p.join(tempDir.path, '.gemini', 'antigravity-cli', 'settings.json'),
      );
      await globalCliSettings.parent.create(recursive: true);
      await globalCliSettings.writeAsString('{"model":"default-oauth"}');

      final settingsPath = p.join(tempDir.path, 'settings.json');
      final settingsService = SettingsService(
        store: JsonStore(filePath: settingsPath),
      );
      await settingsService.load();
      final registry = AgentRegistry(
        processRunner: _FakeAgyRunner(),
        settingsService: settingsService,
        environment: fakeEnv,
      );
      addTearDown(registry.dispose);
      addTearDown(settingsService.dispose);

      // Default mode: Google Account OAuth.
      final initialAdapter = registry.adapterById('agy')! as AntigravityAgentAdapter;
      expect(initialAdapter.isCustomApiMode, isFalse);
      expect(initialAdapter.supportsSubscriptionQuota, isTrue);
      expect(initialAdapter.profile.args, const ['acp']);

      // Enable custom Gemini API Key + custom endpoint.
      await settingsService.setAgyApiConfig(
        useCustomApi: true,
        apiKey: 'AIza-custom-test-key',
        baseUrl: 'https://gemini-proxy.example.com',
      );

      final customAdapter = registry.adapterById('agy')! as AntigravityAgentAdapter;
      expect(customAdapter.isCustomApiMode, isTrue);
      expect(customAdapter.supportsSubscriptionQuota, isFalse);
      expect(
        customAdapter.profile.args,
        const ['acp', '--app-data-dir', AgentPresets.agyCustomApiAppDataDir],
      );
      expect(customAdapter.profile.env['GEMINI_API_KEY'], 'AIza-custom-test-key');
      expect(
        customAdapter.profile.env['GOOGLE_GEMINI_BASE_URL'],
        'https://gemini-proxy.example.com',
      );
      expect(registry.tierLabelFor('agy'), 'API · gemini-proxy.example.com');

      final detection = await customAdapter.detect(_FakeAgyRunner());
      expect(detection.installed, isTrue);
      expect(detection.authStatus, AgentAuthStatus.signedIn);
      expect(detection.isReady, isTrue);
      expect(detection.tierLabel, 'API · gemini-proxy.example.com');

      // Isolated settings file created with modelProvider: "gemini"; global file untouched.
      final isolatedFile = File(
        p.join(
          tempDir.path,
          '.gemini',
          AgentPresets.agyCustomApiAppDataDir,
          'settings.json',
        ),
      );
      expect(isolatedFile.existsSync(), isTrue);
      final decoded = jsonDecode(isolatedFile.readAsStringSync()) as Map<String, Object?>;
      expect(decoded['modelProvider'], 'gemini');
      expect(globalCliSettings.readAsStringSync(), '{"model":"default-oauth"}');

      // Settings round-trip from disk.
      final reloaded = SettingsService(store: JsonStore(filePath: settingsPath));
      await reloaded.load();
      addTearDown(reloaded.dispose);
      expect(reloaded.settings.agyUseCustomApi, isTrue);
      expect(reloaded.settings.agyApiKey, 'AIza-custom-test-key');
      expect(reloaded.settings.agyBaseUrl, 'https://gemini-proxy.example.com');

      // Switching back to Google Account restores default args and empty env.
      await settingsService.setAgyApiConfig(
        useCustomApi: false,
        apiKey: 'AIza-custom-test-key',
        baseUrl: 'https://gemini-proxy.example.com',
      );
      final restoredAdapter = registry.adapterById('agy')! as AntigravityAgentAdapter;
      expect(restoredAdapter.isCustomApiMode, isFalse);
      expect(restoredAdapter.supportsSubscriptionQuota, isTrue);
      expect(restoredAdapter.profile.args, const ['acp']);
      expect(restoredAdapter.profile.env, isEmpty);
    });

    testWidgets('AntigravityConfigDialog validates and saves custom API key & endpoint', (tester) async {
      late Directory tempDir;
      late SettingsService settingsService;
      await tester.runAsync(() async {
        tempDir = await Directory.systemTemp.createTemp('polyglot_agy_dlg_');
        settingsService = SettingsService(
          store: JsonStore(filePath: p.join(tempDir.path, 'settings.json')),
        );
        await settingsService.load();
      });
      final registry = AgentRegistry(
        processRunner: _FakeAgyRunner(),
        settingsService: settingsService,
        environment: {'HOME': tempDir.path, 'USERPROFILE': tempDir.path},
      );
      addTearDown(() async {
        registry.dispose();
        settingsService.dispose();
        if (tempDir.existsSync()) await tempDir.delete(recursive: true);
      });

      await tester.pumpWidget(
        MaterialApp(
          theme: buildPolyglotTheme(
            brightness: Brightness.dark,
            accentId: 'supernova',
          ),
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => AntigravityConfigDialog.show(
                  context,
                  settingsService: settingsService,
                  agentRegistry: registry,
                ),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();

      // Switch to Custom API Key & Endpoint mode.
      await tester.tap(find.byKey(const ValueKey<String>('agy-mode-custom-api')));
      await tester.pumpAndSettle();
      expect(find.text('Enter a Gemini API key to use custom API mode.'), findsOneWidget);

      // Enter key and invalid URL -> shows URL validation error.
      await tester.enterText(
        find.byKey(const ValueKey<String>('agy-api-key-input')),
        'AIza-widget-key',
      );
      await tester.enterText(
        find.byKey(const ValueKey<String>('agy-base-url-input')),
        'not-a-url',
      );
      await tester.pump();
      expect(find.text('Base URL must be a valid http:// or https:// URL.'), findsOneWidget);

      // Fix URL and save.
      await tester.enterText(
        find.byKey(const ValueKey<String>('agy-base-url-input')),
        'https://gateway.internal.example.com',
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey<String>('agy-config-save-button')));
      await tester.pumpAndSettle();

      expect(settingsService.settings.agyUseCustomApi, isTrue);
      expect(settingsService.settings.agyApiKey, 'AIza-widget-key');
      expect(
        settingsService.settings.agyBaseUrl,
        'https://gateway.internal.example.com',
      );
      expect(registry.tierLabelFor('agy'), 'API · gateway.internal.example.com');
    });
  });
}
