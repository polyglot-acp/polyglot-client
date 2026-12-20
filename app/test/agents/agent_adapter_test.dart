import 'dart:convert';
import 'dart:io';

import 'package:acp/acp.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot/agents/agent_adapter.dart';
import 'package:polyglot/agents/agent_detector.dart';
import 'package:polyglot/agents/agent_profile.dart';
import 'package:polyglot/agents/agent_registry.dart';
import 'package:polyglot/agents/composer_attachment.dart';
import 'package:polyglot/infra/json_store.dart';
import 'package:polyglot/infra/process_runner.dart';
import 'package:polyglot/services/app_settings.dart';
import 'package:polyglot/session/polyglot_db.dart';

final class _StubProcessRunner implements ProcessRunner {
  _StubProcessRunner({
    this.foundExecutables = const {},
    this.stdoutByExecutable = const {},
  });

  final Map<String, String> foundExecutables;
  final Map<String, String> stdoutByExecutable;

  @override
  Future<String?> findExecutable(
    String command, {
    List<String> extraSearchPaths = const [],
  }) async => foundExecutables[command];

  @override
  Future<CommandOutput> run(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
    Duration? timeout,
  }) async => CommandOutput(
    exitCode: 0,
    stdout: stdoutByExecutable[executable] ?? '1.5.25',
    stderr: '',
  );

  @override
  Future<ManagedProcess> start(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
  }) => throw UnimplementedError();
}

void main() {
  group('AgentAdapter unification', () {
    test(
      'maps Antigravity and Codex heterogeneous configOptions into canonical slots',
      () {
        const codexOptions = [
          ConfigOption(
            id: 'model',
            name: 'Model',
            category: 'model',
            type: 'select',
            currentValue: '6.2-astra',
            options: [ConfigOptionChoice(value: '6.2-astra', name: '6.2 Astra')],
          ),
          ConfigOption(
            id: 'reasoning_effort',
            name: 'Reasoning Effort',
            category: 'thought_level',
            type: 'select',
            currentValue: 'xhigh',
            options: [
              ConfigOptionChoice(value: 'low', name: 'Low'),
              ConfigOptionChoice(value: 'medium', name: 'Medium'),
              ConfigOptionChoice(value: 'high', name: 'High'),
              ConfigOptionChoice(value: 'xhigh', name: 'Xhigh'),
              ConfigOptionChoice(value: 'max', name: 'Max'),
              ConfigOptionChoice(value: 'ultra', name: 'Ultra'),
            ],
          ),
          ConfigOption(
            id: 'fast-mode',
            name: 'Fast Mode',
            category: 'speed',
            type: 'select',
            currentValue: 'on',
            options: [
              ConfigOptionChoice(value: 'off', name: 'Off'),
              ConfigOptionChoice(value: 'on', name: 'On'),
            ],
          ),
          ConfigOption(
            id: 'mode',
            name: 'Mode',
            category: 'mode',
            type: 'select',
            currentValue: 'auto-review',
            options: [
              ConfigOptionChoice(value: 'auto-review', name: 'Auto review'),
            ],
          ),
          ConfigOption(
            id: 'collaboration_mode',
            name: 'Collaboration Mode',
            category: 'collaboration_mode',
            type: 'select',
            currentValue: 'plan',
            options: [
              ConfigOptionChoice(value: 'default', name: 'Default'),
              ConfigOptionChoice(value: 'plan', name: 'Plan'),
            ],
          ),
        ];

        expect(
          AgentAdapter.findOptionForSlot(codexOptions, AgentConfigSlot.model)?.id,
          equals('model'),
        );
        expect(
          AgentAdapter.findOptionForSlot(
            codexOptions,
            AgentConfigSlot.thoughtLevel,
          )?.options,
          hasLength(6),
        );
        expect(
          AgentAdapter.findOptionForSlot(codexOptions, AgentConfigSlot.speed)
              ?.currentValue,
          equals('on'),
        );
        expect(
          AgentAdapter.findOptionForSlot(
            codexOptions,
            AgentConfigSlot.collaborationMode,
          )?.currentValue,
          equals('plan'),
        );
      },
    );

    test(
      'extracts Antigravity _meta.antigravity.tier.name symmetrically',
      () {
        final session = SessionNewResult.fromJson({
          'sessionId': 'agy-1',
          '_meta': {
            'antigravity': {
              'tier': {'id': 'g1-ultra-tier', 'name': 'Google AI Ultra'},
            },
          },
        });
        expect(session.tierName, equals('Google AI Ultra'));
        final adapter = AntigravityAgentAdapter(AgentPresets.agy());
        expect(
          adapter.extractTierLabel(sessionResult: session),
          equals('Google AI Ultra'),
        );
      },
    );

    test(
      'CodexAgentAdapter reads local ~/.codex/auth.json JWT plan tier cleanly',
      () async {
        final tempDir = await Directory.systemTemp.createTemp('polyglot_codex_');
        try {
          final codexDir = Directory(p.join(tempDir.path, '.codex'))
            ..createSync(recursive: true);
          final payloadB64 = base64Url.encode(
            utf8.encode(
              jsonEncode({
                'https://api.openai.com/auth': {'chatgpt_plan_type': 'plus'},
              }),
            ),
          );
          final fakeJwt = 'eyJhbGciOiJub25lIn0.$payloadB64.sig';
          File(p.join(codexDir.path, 'auth.json')).writeAsStringSync(
            jsonEncode({
              'auth_mode': 'chatgpt',
              'tokens': {'id_token': fakeJwt},
            }),
          );

          final adapter = CodexAgentAdapter(
            AgentPresets.codex(),
            environment: {'USERPROFILE': tempDir.path, 'HOME': tempDir.path},
          );
          final det = await adapter.detect(
            _StubProcessRunner(foundExecutables: {'npx': r'C:\nodejs\npx.cmd'}),
          );
          expect(det.installed, isTrue);
          expect(det.authStatus, equals(AgentAuthStatus.signedIn));
          expect(det.tierLabel, equals('ChatGPT Plus'));
        } finally {
          await tempDir.delete(recursive: true);
        }
      },
    );

    test(
      'buildPromptBlocks encodes file resource_link and base64 image blocks',
      () async {
        final tempDir = await Directory.systemTemp.createTemp('polyglot_att_');
        try {
          final imgFile = File(p.join(tempDir.path, 'shot.png'))
            ..writeAsBytesSync(const [137, 80, 78, 71, 13, 10, 26, 10]);
          final codeFile = File(p.join(tempDir.path, 'main.dart'))
            ..writeAsStringSync('void main() {}');

          final adapter = AntigravityAgentAdapter(AgentPresets.agy());
          final blocks = await adapter.buildPromptBlocks(
            text: 'Inspect this screenshot and file',
            capabilities: const PromptCapabilities(
              image: true,
              embeddedContext: true,
            ),
            attachments: [
              ComposerAttachment(
                id: 'a1',
                kind: ComposerAttachmentKind.file,
                path: codeFile.path,
                displayName: 'main.dart',
              ),
              ComposerAttachment(
                id: 'a2',
                kind: ComposerAttachmentKind.image,
                path: imgFile.path,
                displayName: 'shot.png',
                mimeType: 'image/png',
              ),
            ],
          );

          expect(blocks, hasLength(3));
          expect(blocks[0], isA<TextContent>());
          expect(blocks[1], isA<EmbeddedResourceContent>());
          expect(blocks[2], isA<ImageContent>());
          final imgBlock = blocks[2] as ImageContent;
          expect(imgBlock.mimeType, equals('image/png'));
          expect(base64Decode(imgBlock.data), equals([137, 80, 78, 71, 13, 10, 26, 10]));
        } finally {
          await tempDir.delete(recursive: true);
        }
      },
    );

    test(
      'GrokAgentAdapter detects local ~/.grok/auth.json, XAI_API_KEY, and CLI version cleanly',
      () async {
        final tempDir = await Directory.systemTemp.createTemp('polyglot_grok_');
        try {
          final grokDir = Directory(p.join(tempDir.path, '.grok'))
            ..createSync(recursive: true);
          final authFile = File(p.join(grokDir.path, 'auth.json'))
            ..writeAsStringSync('{}');

          final runner = _StubProcessRunner(
            foundExecutables: {'grok': r'C:\npm\grok.cmd'},
            stdoutByExecutable: {
              r'C:\npm\grok.cmd': 'grok 1.0.104 (c886b8920efa)',
            },
          );

          final adapter = GrokAgentAdapter(
            AgentPresets.grok(),
            environment: {'USERPROFILE': tempDir.path, 'HOME': tempDir.path},
          );

          // Empty auth.json -> not signed in
          final unsigned = await adapter.detect(runner);
          expect(unsigned.installed, isTrue);
          expect(unsigned.version, equals('1.0.104'));
          expect(unsigned.authStatus, equals(AgentAuthStatus.notSignedIn));

          // Issuer-keyed auth.json token -> signed in
          authFile.writeAsStringSync(
            jsonEncode({
              'https://accounts.x.ai/sign-in': {'key': 'tok-live-123'},
            }),
          );
          final signed = await adapter.detect(runner);
          expect(signed.installed, isTrue);
          expect(signed.authStatus, equals(AgentAuthStatus.signedIn));

          // XAI_API_KEY env takes precedence and labels tier as API Key
          final apiKeyAdapter = GrokAgentAdapter(
            AgentPresets.grok(),
            environment: {
              'USERPROFILE': tempDir.path,
              'HOME': tempDir.path,
              'XAI_API_KEY': 'xai-test-key',
            },
          );
          final apiKeyDet = await apiKeyAdapter.detect(runner);
          expect(apiKeyDet.authStatus, equals(AgentAuthStatus.signedIn));
          expect(apiKeyDet.tierLabel, equals('API Key'));
        } finally {
          await tempDir.delete(recursive: true);
        }
      },
    );

    test(
      'GrokAgentAdapter normalizes descending session reasoning_effort and init commands',
      () {
        final init = InitializeResult.fromJson({
          'protocolVersion': 1,
          'agentCapabilities': {'loadSession': true},
          '_meta': {
            'agentVersion': '1.0.104',
            'availableCommands': [
              {
                'name': 'goal',
                'description': 'Set, manage, or check an autonomous goal',
                'input': {'hint': '<objective>'},
              },
              {'name': 'compact', 'description': 'Compress history', 'input': null},
            ],
          },
        });
        final session = SessionNewResult(
          sessionId: 's1',
          configOptions: const [
            ConfigOption(
              id: 'reasoning_effort',
              name: 'Reasoning Effort',
              category: 'thought_level',
              type: 'select',
              currentValue: 'high',
              options: [
                ConfigOptionChoice(value: 'xhigh', name: 'Extra High'),
                ConfigOptionChoice(value: 'high', name: 'High'),
                ConfigOptionChoice(value: 'medium', name: 'Medium'),
                ConfigOptionChoice(value: 'low', name: 'Low'),
              ],
            ),
          ],
        );

        final adapter = GrokAgentAdapter(AgentPresets.grok());
        final opts = adapter.extractConfigOptions(
          initResult: init,
          sessionResult: session,
        );
        final effortOpt = AgentAdapter.findOptionForSlot(
          opts,
          AgentConfigSlot.thoughtLevel,
        );
        expect(effortOpt?.currentValue, equals('high'));
        expect(
          effortOpt?.options.map((o) => o.value).toList(),
          equals(['low', 'medium', 'high', 'xhigh']),
        );

        final cmds = adapter.extractCommands(initResult: init);
        expect(cmds.map((c) => c.name).toList(), equals(['goal', 'compact']));
        expect(cmds.first.inputHint, equals('<objective>'));
      },
    );

    test(
      'GrokAuthStderrParser extracts browser OAuth URL and device-code URL + code',
      () {
        final oauthParser = GrokAuthStderrParser();
        expect(oauthParser.feedLine('Signing in with Grok...'), isNull);
        expect(oauthParser.feedLine('Open this URL to sign in:'), isNull);
        final oauthPrompt = oauthParser.feedLine(
          '  https://auth.x.ai/oauth2/authorize?response_type=code&client_id=abc',
        );
        expect(oauthPrompt, isNotNull);
        expect(oauthPrompt!.url, startsWith('https://auth.x.ai/oauth2/authorize'));
        expect(oauthPrompt.deviceCode, isNull);

        final deviceParser = GrokAuthStderrParser();
        expect(
          deviceParser.feedLine('To sign in, open this URL in your browser:'),
          isNull,
        );
        final devicePrompt = deviceParser.feedLine(
          '  https://accounts.x.ai/oauth2/device?user_code=TBAA-VZYH',
        );
        expect(devicePrompt, isNotNull);
        expect(
          devicePrompt!.url,
          equals('https://accounts.x.ai/oauth2/device?user_code=TBAA-VZYH'),
        );
        expect(devicePrompt.deviceCode, equals('TBAA-VZYH'));
        final req = devicePrompt.toElicitationRequest();
        expect(req.isUrlMode, isTrue);
        expect(req.message, contains('TBAA-VZYH'));
      },
    );

    test(
      'AgentRegistry defaults to Antigravity + Codex + Grok and persists Custom ACP',
      () async {
        final tempDir = await Directory.systemTemp.createTemp('polyglot_reg_');
        final db = PolyglotDatabase.inMemory();
        try {
          final settings = SettingsService(
            store: JsonStore(filePath: p.join(tempDir.path, 'settings.json')),
          );
          final registry = AgentRegistry(
            processRunner: _StubProcessRunner(),
            settingsService: settings,
            database: db,
          );

          expect(
            registry.adapters.map((a) => a.id).toList(),
            equals(['agy', 'codex', 'grok']),
          );
          expect(registry.defaultAgentId, equals('agy'));

          await registry.upsertCustomProfile(
            const AgentProfile(
              id: 'custom-opencode',
              name: 'OpenCode',
              command: 'opencode',
              args: ['acp'],
              providerKind: AgentProviderKind.custom,
              isBuiltIn: false,
            ),
          );
          expect(registry.adapters, hasLength(4));
          expect(db.loadCustomAgentProfiles(), hasLength(1));

          await registry.removeCustomProfile('custom-opencode');
          expect(registry.adapters, hasLength(3));
          expect(db.loadCustomAgentProfiles(), isEmpty);

          // Pre-existing cached SQLite Grok capabilities with descending efforts
          // normalize to ascending low -> xhigh on reload and live updates.
          db.saveCapabilityProfile(
            const AgentCapabilityProfile(
              agentId: 'grok',
              agentName: 'Grok',
              capabilities: AgentCapabilities(),
              configOptions: [
                ConfigOption(
                  id: 'reasoning_effort',
                  name: 'Reasoning Effort',
                  category: 'thought_level',
                  type: 'select',
                  currentValue: 'high',
                  options: [
                    ConfigOptionChoice(value: 'xhigh', name: 'Extra High'),
                    ConfigOptionChoice(value: 'high', name: 'High'),
                    ConfigOptionChoice(value: 'medium', name: 'Medium'),
                    ConfigOptionChoice(value: 'low', name: 'Low'),
                  ],
                ),
              ],
            ),
          );
          final reloaded = AgentRegistry(
            processRunner: _StubProcessRunner(),
            settingsService: settings,
            database: db,
          );
          final grokEfforts = reloaded
              .capabilitiesFor('grok')
              ?.optionForSlot(AgentConfigSlot.thoughtLevel)
              ?.options
              .map((o) => o.value)
              .toList();
          expect(grokEfforts, equals(['low', 'medium', 'high', 'xhigh']));

          reloaded.dispose();
          registry.dispose();
          settings.dispose();
        } finally {
          db.close();
          await tempDir.delete(recursive: true);
        }
      },
    );
  });
}
