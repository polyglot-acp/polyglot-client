import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:acp/acp.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot/agents/agent_connection.dart';
import 'package:polyglot/agents/agent_profile.dart';
import 'package:polyglot/agents/agent_registry.dart';
import 'package:polyglot/infra/json_store.dart';
import 'package:polyglot/infra/process_runner.dart';
import 'package:polyglot/services/app_settings.dart';
import 'package:polyglot/services/skills_registry.dart';
import 'package:polyglot/session/agent_state_event.dart';
import 'package:polyglot/session/session_controller.dart';
import 'package:polyglot/session/slash_command_catalog.dart';
import 'package:polyglot/session/transcript_models.dart';
import 'package:polyglot/ui/design/polyglot_theme.dart';
import 'package:polyglot/ui/features/composer/composer_bar.dart';
import 'package:polyglot/ui/features/composer/composer_overlays.dart';
import 'package:polyglot/ui/features/composer/markdown_text_controller.dart';
import 'package:polyglot/ui/features/settings/settings_dialog.dart';

void main() {
  group('SlashCommandCatalog — grouped fuzzy picker & unsupported notices', () {
    final codexCommands = const <AvailableCommand>[
      AvailableCommand(
        name: 'goal',
        description: 'Run an autonomous goal until complete',
        inputHint: '<objective>',
      ),
      AvailableCommand(
        name: 'plan',
        description: 'Toggle Plan collaboration mode',
      ),
      AvailableCommand(
        name: 'review',
        description: 'Review current workspace diff',
        inputHint: '<scope>',
      ),
      AvailableCommand(
        name: 'status',
        description: 'Show active session and quota status',
      ),
      AvailableCommand(
        name: r'$codex-native-skill',
        description: 'Native Codex skill advertised with dollar prefix',
      ),
    ];

    final hubSkills = const <PolyglotSkill>[
      PolyglotSkill(
        slug: 'codex-native-skill',
        name: 'codex-native-skill',
        description: 'Native Codex skill in ~/.codex/skills',
        source: SkillSource.codex,
        directoryPath: '/home/.codex/skills/codex-native-skill',
        skillFilePath: '/home/.codex/skills/codex-native-skill/SKILL.md',
        body: 'Native instructions.',
        rawContent: 'Native instructions.',
      ),
      PolyglotSkill(
        slug: 'dart-run-static-analysis',
        name: 'dart-run-static-analysis',
        description: 'Run dart analyze and apply safe mechanical fixes',
        source: SkillSource.antigravity,
        directoryPath: '/home/.gemini/skills/dart-run-static-analysis',
        skillFilePath: '/home/.gemini/skills/dart-run-static-analysis/SKILL.md',
        body: 'Run dart analyze.',
        rawContent: 'Run dart analyze.',
        tags: ['dart', 'lint'],
      ),
    ];

    test('groups into Workflows, Universal, and deduplicated Skills Hub', () {
      final result = SlashCommandCatalog.build(
        query: '',
        providerKind: AgentProviderKind.codex,
        providerName: 'Codex',
        advertisedCommands: codexCommands,
        hubSkills: hubSkills,
      );

      expect(
        result.sections.map((s) => s.section).toList(),
        equals([
          SlashCommandSection.workflows,
          SlashCommandSection.universal,
          SlashCommandSection.skills,
        ]),
      );

      // `/goal` and `/plan` are top-ranked workflow mode pills.
      final workflows = result.sections.first.entries;
      expect(workflows[0].name, 'goal');
      expect(workflows[0].workflowMode, ComposerWorkflowMode.goal);
      expect(workflows[1].name, 'plan');
      expect(workflows[1].workflowMode, ComposerWorkflowMode.plan);

      // Polyglot Universal commands always present.
      final universalNames = result.sections[1].entries
          .map((e) => e.name)
          .toList();
      expect(
        universalNames,
        containsAll(['fork', 'usage', 'changes', 'switch', 'new']),
      );

      // Skills deduplicate Codex's `$codex-native-skill` with Hub entry and
      // surface Antigravity's skill as `Hub · Compat`.
      final skills = result.sections[2].entries;
      expect(skills.length, 2);
      final nativeSkill = skills.firstWhere(
        (s) => s.name == 'codex-native-skill',
      );
      expect(nativeSkill.origin, SlashCommandOrigin.skillNative);
      expect(nativeSkill.badgeLabel, 'Hub · Native');

      final compatSkill = skills.firstWhere(
        (s) => s.name == 'dart-run-static-analysis',
      );
      expect(compatSkill.origin, SlashCommandOrigin.skillCompat);
      expect(compatSkill.badgeLabel, 'Hub · Compat');
    });

    test('ranks fuzzy subsequence queries accurately', () {
      final result = SlashCommandCatalog.build(
        query: 'drsa',
        providerKind: AgentProviderKind.codex,
        providerName: 'Codex',
        advertisedCommands: codexCommands,
        hubSkills: hubSkills,
      );
      expect(result.entries.any((e) => e.name == 'dart-run-static-analysis'), isTrue);
    });

    test('detects Antigravity-only /browser on Codex, allows /goal on Codex', () {
      final profiles = [
        AgentPresets.agy(),
        AgentPresets.codex(),
      ];

      final browserNotice = SlashCommandCatalog.detectUnsupportedCommand(
        rawInput: '/browser open localhost:3000',
        providerKind: AgentProviderKind.codex,
        currentProviderName: 'Codex',
        advertisedCommands: codexCommands,
        availableProfiles: profiles,
      );
      expect(browserNotice, isNotNull);
      expect(browserNotice!.commandName, 'browser');
      expect(browserNotice.suggestedAgentId, 'agy');

      final goalNotice = SlashCommandCatalog.detectUnsupportedCommand(
        rawInput: '/goal finish tests',
        providerKind: AgentProviderKind.codex,
        currentProviderName: 'Codex',
        advertisedCommands: codexCommands,
        availableProfiles: profiles,
      );
      expect(goalNotice, isNull);
    });
  });

  group('SkillsRegistry & SkillCompatibilityBridge — 3-Tier Compat Layer', () {
    late Directory tempHome;
    late Directory tempWorkspace;

    setUp(() async {
      tempHome = await Directory.systemTemp.createTemp('polyglot_skills_home_');
      tempWorkspace = await Directory.systemTemp.createTemp(
        'polyglot_skills_ws_',
      );
    });

    tearDown(() {
      if (tempHome.existsSync()) tempHome.deleteSync(recursive: true);
      if (tempWorkspace.existsSync()) tempWorkspace.deleteSync(recursive: true);
    });

    test('scans, deduplicates, promotes, creates, and protects read-only skills', () async {
      // Seed an Antigravity skill with relative references & MCP mention.
      final agySkillDir = Directory(
        p.join(tempHome.path, '.gemini', 'antigravity', 'skills', 'figma-audit'),
      )..createSync(recursive: true);
      File(p.join(agySkillDir.path, 'SKILL.md')).writeAsStringSync('''
---
name: figma-audit
description: Audit visual parity against Figma design tokens
tags: [design, figma]
---

Read [tokens](references/tokens.md) and run `scripts/check.py` using Figma MCP `use_figma`.
''');

      // Seed a Codex skill with the same slug to verify deduplication & provenance.
      final codexSkillDir = Directory(
        p.join(tempHome.path, '.codex', 'skills', 'figma-audit'),
      )..createSync(recursive: true);
      File(p.join(codexSkillDir.path, 'SKILL.md')).writeAsStringSync('''
---
name: figma-audit
description: Codex copy
---
Body.
''');

      // Seed a workspace skill.
      final wsSkillDir = Directory(
        p.join(tempWorkspace.path, '.agents', 'skills', 'repo-release'),
      )..createSync(recursive: true);
      File(p.join(wsSkillDir.path, 'SKILL.md')).writeAsStringSync('''
---
name: repo-release
description: Tag and publish release
---
Run tests first.
''');

      final registry = SkillsRegistry(homeDirectoryOverride: tempHome.path);
      final list = await registry.refresh(workspacePath: tempWorkspace.path);

      expect(list.length, 2);
      final wsSkill = registry.bySlug('repo-release')!;
      expect(wsSkill.source, SkillSource.workspace);

      final agySkill = registry.bySlug('figma-audit')!;
      expect(agySkill.source, SkillSource.antigravity);
      expect(agySkill.alsoFoundIn, contains(SkillSource.codex));
      expect(agySkill.requiredMcpHints, contains('Figma MCP'));

      // Read-only federated skills cannot be deleted.
      expect(await registry.deleteEditableSkill(agySkill), isFalse);

      // Tier 3 compat injection rewrites relative asset paths & adds MCP notice.
      final compatPlan = SkillCompatibilityBridge.buildInvocation(
        skill: agySkill,
        userArgs: 'Check Settings dialog',
        providerKind: AgentProviderKind.codex,
        advertisedCommands: const [],
      );
      expect(compatPlan.tier, SkillCompatTier.embeddedCompat);
      expect(compatPlan.displayPrompt, '/figma-audit Check Settings dialog');
      expect(compatPlan.compatNotice, contains('Figma MCP'));
      final normalizedDir = agySkillDir.path.replaceAll('\\', '/');
      expect(compatPlan.wirePrompt, contains('$normalizedDir/references/tokens.md'));
      expect(compatPlan.wirePrompt, contains('$normalizedDir/scripts/check.py'));
      expect(compatPlan.wirePrompt, contains('Check Settings dialog'));

      // Tier 1 native pass-through when Codex natively advertises `$figma-audit`.
      final nativePlan = SkillCompatibilityBridge.buildInvocation(
        skill: agySkill,
        userArgs: 'Check Settings dialog',
        providerKind: AgentProviderKind.codex,
        advertisedCommands: const [
          AvailableCommand(name: r'$figma-audit', description: 'Native'),
        ],
      );
      expect(nativePlan.tier, SkillCompatTier.nativePassThrough);
      expect(nativePlan.wirePrompt, r'/$figma-audit Check Settings dialog');
      expect(nativePlan.compatNotice, isNull);

      // Promote Antigravity skill into canonical `~/.polyglot/skills` + `~/.agents/skills`.
      final promoted = await registry.promoteToHub(agySkill);
      expect(promoted.source, SkillSource.polyglotHub);
      expect(
        File(p.join(registry.canonicalHubDir, 'figma-audit', 'SKILL.md')).existsSync(),
        isTrue,
      );
      expect(
        File(p.join(registry.sharedAgentsSkillsDir, 'figma-audit', 'SKILL.md')).existsSync(),
        isTrue,
      );

      // Create & delete a new user-owned skill.
      final created = await registry.createSkill(
        rawSlug: 'Perf Audit!',
        description: 'Measure frame times',
        instructions: 'Capture timeline.',
      );
      expect(created.slug, 'perf-audit');
      expect(created.source, SkillSource.polyglotHub);
      expect(await registry.deleteEditableSkill(created), isTrue);
      expect(registry.bySlug('perf-audit'), isNull);
    });
  });

  group('SessionController — Codex /plan bridge, compat skill & goal RPC', () {
    test('bridges /plan <task> on Codex via collaboration_mode before prompting', () async {
      final harness = _FakeCodexHarness();
      final eventBus = AgentStateEventBus();
      final controller = SessionController(
        id: 'sess-codex-plan',
        profile: AgentPresets.codex(),
        workspacePath: '/workspace',
        eventBus: eventBus,
        connectAgent: harness.connect,
      );
      addTearDown(() async {
        await controller.close();
        controller.dispose();
        await eventBus.dispose();
      });

      await controller.connect();
      await controller.sendPrompt('/plan Refactor the preview hub');

      // Must set collaboration_mode=plan FIRST, then send raw task (NOT `/plan ...`).
      expect(
        harness.configCalls,
        contains(('collaboration_mode', 'plan')),
      );
      expect(harness.promptTexts.single, equals('Refactor the preview hub'));

      // Also test live AIR `_session/goal` control RPC!
      await controller.controlGoal('pause');
      expect(harness.goalControlActions, contains('pause'));
      expect(controller.state.activeGoal?.status, GoalStatus.paused);
    });

    test('routes cross-provider skill via Compat Layer and stamps UserPromptEntry', () async {
      final tempHome = await Directory.systemTemp.createTemp('polyglot_sc_');
      addTearDown(() {
        if (tempHome.existsSync()) tempHome.deleteSync(recursive: true);
      });
      final skillDir = Directory(
        p.join(tempHome.path, '.polyglot', 'skills', 'code-check'),
      )..createSync(recursive: true);
      File(p.join(skillDir.path, 'SKILL.md')).writeAsStringSync('''
---
name: code-check
description: Verify static checks
---
Always run `scripts/verify.sh` first.
''');
      final registry = SkillsRegistry(homeDirectoryOverride: tempHome.path);
      await registry.refresh();

      final harness = _FakeCodexHarness();
      final eventBus = AgentStateEventBus();
      final controller = SessionController(
        id: 'sess-codex-skill',
        profile: AgentPresets.codex(),
        workspacePath: '/workspace',
        eventBus: eventBus,
        connectAgent: harness.connect,
      );
      addTearDown(() async {
        await controller.close();
        controller.dispose();
        await eventBus.dispose();
      });

      await controller.connect();
      await controller.sendPrompt(
        '/code-check inspect app/lib',
        skillsRegistry: registry,
      );

      // Wire prompt carries `<polyglot_skill>` + rewritten absolute path.
      expect(harness.promptTexts.single, contains('<polyglot_skill name="code-check"'));
      expect(harness.promptTexts.single, contains('inspect app/lib'));

      // Transcript shows clean user prompt + skill provenance label.
      final promptEntry = controller.state.entries.whereType<UserPromptEntry>().single;
      expect(promptEntry.text, '/code-check inspect app/lib');
      expect(promptEntry.invokedSkillLabel, 'code-check');
      expect(promptEntry.compatNotice, isNotNull);
    });

    test(
      'Codex advertises _meta.jetbrains.air and cleanly finalizes unsolicited autonomous Turn 2 goal completion',
      () async {
        final harness = _FakeCodexHarness();
        final eventBus = AgentStateEventBus();
        final controller = SessionController(
          id: 'sess-codex-goal-multi',
          profile: AgentPresets.codex(),
          workspacePath: '/workspace',
          eventBus: eventBus,
          connectAgent: harness.connect,
        );
        addTearDown(() async {
          await controller.close();
          controller.dispose();
          await eventBus.dispose();
        });

        await controller.connect();
        // Codex handshake must advertise `_meta.jetbrains.air` so `codex-acp`
        // emits `session_info_update._meta.jetbrains.air.goal`.
        final initMeta =
            (harness.lastInitializeParams?['clientCapabilities']
                    as Map<Object?, Object?>?)?['_meta']
                as Map<Object?, Object?>?;
        expect(initMeta?['terminal_output_delta'], isTrue);
        expect(
          (initMeta?['jetbrains'] as Map<Object?, Object?>?)?.containsKey('air'),
          isTrue,
        );

        // Turn 1 starts goal and returns `end_turn` while goal stays active.
        await controller.sendPrompt('/goal Finish on turn 2');
        expect(controller.state.status, SessionStatus.idle);
        expect(controller.state.activeGoal?.status, GoalStatus.active);

        // Unsolicited autonomous Turn 2 starts via Codex threadStatus=active.
        harness.emitNotification('session/update', <String, Object?>{
          'sessionId': 'codex-sess-1',
          'update': <String, Object?>{
            'sessionUpdate': 'session_info_update',
            '_meta': <String, Object?>{
              'codex': <String, Object?>{
                'threadStatus': <String, Object?>{'type': 'active'},
              },
            },
          },
        });
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(controller.state.status, SessionStatus.running);

        harness.emitNotification('session/update', <String, Object?>{
          'sessionId': 'codex-sess-1',
          'update': <String, Object?>{
            'sessionUpdate': 'agent_message_chunk',
            'messageId': 'msg-turn-2',
            'content': <String, Object?>{
              'type': 'text',
              'text': 'Marking goal complete.',
            },
          },
        });

        // Codex emits AIR goal completion, then streams the final summary text,
        // then signals exact turn completion via threadStatus=idle!
        harness.emitNotification('session/update', <String, Object?>{
          'sessionId': 'codex-sess-1',
          'update': <String, Object?>{
            'sessionUpdate': 'session_info_update',
            '_meta': <String, Object?>{
              'jetbrains': <String, Object?>{
                'air': <String, Object?>{
                  'goal': <String, Object?>{
                    'status': 'complete',
                    'objective': 'Finish on turn 2',
                    'tokensUsed': 10588,
                    'timeUsedSeconds': 8,
                  },
                },
              },
            },
          },
        });
        harness.emitNotification('session/update', <String, Object?>{
          'sessionId': 'codex-sess-1',
          'update': <String, Object?>{
            'sessionUpdate': 'agent_message_chunk',
            'messageId': 'msg-turn-2-final',
            'content': <String, Object?>{
              'type': 'text',
              'text': 'Goal complete! Elapsed time: 8 seconds.',
            },
            '_meta': <String, Object?>{
              'jetbrains': <String, Object?>{
                'air': <String, Object?>{'phase': 'final_answer'},
              },
            },
          },
        });
        harness.emitNotification('session/update', <String, Object?>{
          'sessionId': 'codex-sess-1',
          'update': <String, Object?>{
            'sessionUpdate': 'session_info_update',
            '_meta': <String, Object?>{
              'codex': <String, Object?>{
                'threadStatus': <String, Object?>{'type': 'idle'},
              },
            },
          },
        });

        // Exact threadStatus=idle finalizes immediately without waiting for timer!
        await Future<void>.delayed(const Duration(milliseconds: 30));
        expect(controller.state.status, SessionStatus.idle);
        expect(controller.state.activeGoal?.status, GoalStatus.complete);
        expect(controller.state.activeGoal?.tokensUsed, 10588);
        expect(controller.state.activeGoal?.timeUsedSeconds, 8);
        final lastAssistant = controller.state.entries
            .whereType<AssistantMessageEntry>()
            .last;
        expect(lastAssistant.text, contains('Goal complete!'));
        expect(lastAssistant.isStreaming, isFalse);
      },
    );

    test(
      'Grok _x.ai/session/update surfaces planning subagent, live phase, and per-turn token usage',
      () async {
        final harness = _FakeCodexHarness();
        final eventBus = AgentStateEventBus();
        final controller = SessionController(
          id: 'sess-grok-goal',
          profile: AgentPresets.grok(),
          workspacePath: '/workspace',
          eventBus: eventBus,
          connectAgent: harness.connect,
        );
        addTearDown(() async {
          await controller.close();
          controller.dispose();
          await eventBus.dispose();
        });

        await controller.connect();
        // Grok should NOT receive Codex-only `_meta.jetbrains.air`.
        final initMeta =
            (harness.lastInitializeParams?['clientCapabilities']
                    as Map<Object?, Object?>?)?['_meta']
                as Map<Object?, Object?>?;
        expect(initMeta?.containsKey('jetbrains'), isFalse);

        await controller.sendPrompt('/goal Smoke test');
        harness.emitNotification('_x.ai/session/update', <String, Object?>{
          'sessionId': 'codex-sess-1',
          'update': <String, Object?>{
            'sessionUpdate': 'goal_updated',
            'objective': 'Smoke test',
            'status': 'active',
            'phase': 'executing',
            'planning': true,
            'tokens_used': 51311,
            'elapsed_ms': 58000,
          },
        });
        harness.emitNotification('_x.ai/session/update', <String, Object?>{
          'sessionId': 'codex-sess-1',
          'update': <String, Object?>{
            'sessionUpdate': 'subagent_spawned',
            'subagent_id': 'sub-plan',
            'description': 'goal plan writer',
          },
        });
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(controller.state.activeGoal?.phase, 'planning');
        expect(controller.state.activeGoal?.activeSubagent, 'goal plan writer');
        expect(controller.state.activeGoal?.tokensUsed, 51311);

        harness.emitNotification('_x.ai/session/update', <String, Object?>{
          'sessionId': 'codex-sess-1',
          'update': <String, Object?>{
            'sessionUpdate': 'subagent_finished',
            'subagent_id': 'sub-plan',
            'tokens_used': 52000,
          },
        });
        harness.emitNotification('session/update', <String, Object?>{
          'sessionId': 'codex-sess-1',
          'update': <String, Object?>{
            'sessionUpdate': 'agent_message_chunk',
            'content': <String, Object?>{
              'type': 'text',
              'text': 'The smoke test is complete.',
            },
          },
        });
        harness.emitNotification('_x.ai/session/update', <String, Object?>{
          'sessionId': 'codex-sess-1',
          'update': <String, Object?>{
            'sessionUpdate': 'turn_completed',
            'stop_reason': 'end_turn',
            'elapsed_ms': 108089,
            'usage': <String, Object?>{
              'inputTokens': 327602,
              'outputTokens': 2072,
              'cachedReadTokens': 280832,
              'reasoningTokens': 1264,
              'totalTokens': 329674,
            },
          },
        });
        harness.emitNotification('_x.ai/session/update', <String, Object?>{
          'sessionId': 'codex-sess-1',
          'update': <String, Object?>{
            'sessionUpdate': 'goal_updated',
            'status': 'completed',
            'tokens_used': 55772,
            'elapsed_ms': 108032,
          },
        });
        await Future<void>.delayed(const Duration(milliseconds: 30));

        expect(controller.state.activeGoal?.status, GoalStatus.complete);
        expect(controller.state.activeGoal?.activeSubagent, isNull);
        expect(controller.state.usage.lastTurnUsage?.inputTokens, 327602);
        expect(controller.state.usage.lastTurnUsage?.thoughtTokens, 1264);
        final assistant = controller.state.entries
            .whereType<AssistantMessageEntry>()
            .last;
        expect(assistant.turnUsage?.outputTokens, 2072);
        expect(assistant.turnDurationMs, 108089);
        expect(assistant.isStreaming, isFalse);
      },
    );
  });

  group('Phase 2 Widget Integration & 2x DPI Visual QA', () {
    testWidgets('ComposerBar renders grouped slash picker, Plan pill, and /browser switch banner', (
      tester,
    ) async {
      final tempDir = Directory.systemTemp.createTempSync('polyglot_m4_ui_');
      addTearDown(() {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      });
      final settings = SettingsService(
        store: JsonStore(filePath: p.join(tempDir.path, 'settings.json')),
      );
      final agentRegistry = AgentRegistry(
        processRunner: _StubRunner(),
        settingsService: settings,
      );
      final ctrl = MarkdownTextEditingController();
      final focus = FocusNode();
      addTearDown(() {
        ctrl.dispose();
        focus.dispose();
      });

      String? switchedTo;
      String? universalAction;
      String? submittedText;

      await tester.pumpWidget(
        MaterialApp(
          theme: buildPolyglotTheme(
            brightness: Brightness.light,
            accentId: 'supernova',
          ),
          home: Scaffold(
            body: Align(
              alignment: Alignment.bottomCenter,
              child: Padding(
                padding: const EdgeInsets.all(20),
                child: ComposerBar(
                  controller: ctrl,
                  focusNode: focus,
                  heroMode: false,
                  agentId: 'codex',
                  agentName: 'Codex',
                  providerKind: AgentProviderKind.codex,
                  agentRegistry: agentRegistry,
                  isAgentReady: true,
                  isBusy: false,
                  workspacePath: '/workspace',
                  recentWorkspaces: const [],
                  availableCommands: const [
                    AvailableCommand(
                      name: 'goal',
                      description: 'Autonomous goal loop',
                    ),
                    AvailableCommand(
                      name: 'plan',
                      description: 'Toggle Plan mode',
                    ),
                  ],
                  hubSkills: const [
                    PolyglotSkill(
                      slug: 'dart-run-static-analysis',
                      name: 'dart-run-static-analysis',
                      description: 'Run dart analyze and fix lints',
                      source: SkillSource.antigravity,
                      directoryPath: '/skills/dart-run-static-analysis',
                      skillFilePath: '/skills/dart-run-static-analysis/SKILL.md',
                      body: 'Run dart analyze.',
                      rawContent: 'Run dart analyze.',
                    ),
                  ],
                  onUniversalCommand: (id, _) => universalAction = id,
                  onSwitchProviderModel: (agentId, _) => switchedTo = agentId,
                  onSubmit: (text, _) => submittedText = text,
                  onStop: () {},
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 1. Typing `/` opens grouped popover with all 3 sections.
      ctrl.text = '/';
      ctrl.selection = const TextSelection.collapsed(offset: 1);
      await tester.pumpAndSettle();
      expect(find.text('BUILT-IN WORKFLOWS'), findsOneWidget);
      expect(find.text('POLYGLOT UNIVERSAL COMMANDS'), findsOneWidget);
      expect(find.text('SKILLS HUB · CROSS-PROVIDER'), findsOneWidget);
      expect(find.text('Hub · Compat'), findsOneWidget);

      // 2. Clicking `/usage` invokes universal action directly.
      await tester.tap(find.text('/usage'));
      await tester.pumpAndSettle();
      expect(universalAction, 'usage');

      // 3. Typing `/browser open docs` on Codex displays Switch to Antigravity banner.
      ctrl.text = '/browser open docs';
      ctrl.selection = TextSelection.collapsed(offset: ctrl.text.length);
      await tester.pumpAndSettle();
      expect(find.textContaining('Switch to Antigravity'), findsOneWidget);

      await tester.tap(find.textContaining('Switch to Antigravity'));
      await tester.pumpAndSettle();
      expect(switchedTo, 'agy');

      // 4. Typing `/plan ` promotes into Plan mode pill and submits `/plan <task>`.
      ctrl.text = '/plan ';
      ctrl.selection = TextSelection.collapsed(offset: ctrl.text.length);
      await tester.pumpAndSettle();
      expect(find.text('Plan mode'), findsOneWidget);
      ctrl.text = 'Audit preview hub';
      ctrl.selection = TextSelection.collapsed(offset: ctrl.text.length);
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.arrow_upward_rounded));
      await tester.pumpAndSettle();
      expect(submittedText, '/plan Audit preview hub');
    });

    testWidgets(
      'Phase 2 Visual QA capture: Grouped Slash Picker, Goal Strip, Switch Banner & Settings Skills',
      (tester) async {
        if (Platform.environment['POLYGLOT_CAPTURE_M4_QA'] != '1') return;

        final outDir =
            Platform.environment['POLYGLOT_QA_OUT_DIR'] ??
            p.join(Directory.systemTemp.path, 'polyglot_m4_qa');
        Directory(outDir).createSync(recursive: true);

        Future<void> loadFonts() async {
          Future<void> loadFamily(String family, List<String> files) async {
            final loader = FontLoader(family);
            for (final rel in files) {
              final f = File(rel);
              if (f.existsSync()) {
                final b = f.readAsBytesSync();
                loader.addFont(
                  Future.value(
                    ByteData.view(b.buffer, b.offsetInBytes, b.length),
                  ),
                );
              }
            }
            await loader.load();
          }

          await loadFamily('Inter', const [
            'assets/fonts/Inter-400.ttf',
            'assets/fonts/Inter-500.ttf',
            'assets/fonts/Inter-600.ttf',
          ]);
          await loadFamily('Newsreader', const [
            'assets/fonts/Newsreader-400.ttf',
            'assets/fonts/Newsreader-500.ttf',
            'assets/fonts/Newsreader-600.ttf',
          ]);
          await loadFamily('JetBrainsMono', const [
            'assets/fonts/JetBrainsMono-400.ttf',
            'assets/fonts/JetBrainsMono-500.ttf',
          ]);
          final flutterRoot =
              Platform.environment['FLUTTER_ROOT'] ??
              r'C:\Users\chen\develop\flutter';
          final matIcons = File(
            p.join(
              flutterRoot,
              'bin',
              'cache',
              'artifacts',
              'material_fonts',
              'materialicons-regular.otf',
            ),
          );
          if (matIcons.existsSync()) {
            await loadFamily('MaterialIcons', [matIcons.path]);
          }
        }

        await tester.runAsync(loadFonts);
        tester.view.physicalSize = const Size(2000, 1440);
        tester.view.devicePixelRatio = 2.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        Future<void> snap(GlobalKey key, String name) async {
          await tester.runAsync(() async {
            final boundary =
                key.currentContext!.findRenderObject()!
                    as RenderRepaintBoundary;
            final img = await boundary.toImage(pixelRatio: 2.0);
            final data = await img.toByteData(format: ui.ImageByteFormat.png);
            img.dispose();
            if (data != null) {
              File(p.join(outDir, name))
                  .writeAsBytesSync(data.buffer.asUint8List());
            }
          });
        }

        final tempHome = Directory.systemTemp.createTempSync('polyglot_qa2_');
        addTearDown(() {
          if (tempHome.existsSync()) tempHome.deleteSync(recursive: true);
        });
        for (final entry in [
          ('.polyglot/skills/polyglot-qa', 'polyglot-qa', 'Capture 2x DPI desktop visual QA snapshots across dark & light themes'),
          ('.gemini/antigravity/skills/dart-run-static-analysis', 'dart-run-static-analysis', 'Run dart analyze and apply safe mechanical lint fixes'),
          ('.gemini/antigravity/skills/figma-design-to-code', 'figma-design-to-code', 'Implement Figma nodes with verified token fidelity via Figma MCP'),
          ('.codex/skills/rust-perf-check', 'rust-perf-check', 'Profile hot loops and verify zero-allocation serialization paths'),
        ]) {
          final dir = Directory(p.join(tempHome.path, entry.$1))
            ..createSync(recursive: true);
          File(p.join(dir.path, 'SKILL.md')).writeAsStringSync(
            '---\nname: ${entry.$2}\ndescription: ${entry.$3}\n---\nInstructions.\n',
          );
        }
        final skillsRegistry = SkillsRegistry(
          homeDirectoryOverride: tempHome.path,
        );
        await tester.runAsync(() => skillsRegistry.refresh());

        final settings = SettingsService(
          store: JsonStore(filePath: p.join(tempHome.path, 'settings.json')),
        );
        final agentRegistry = AgentRegistry(
          processRunner: _StubRunner(),
          settingsService: settings,
        );

        // 1. Light Grouped Slash Picker (Codex + Polyglot + Skills Hub)
        final k1 = GlobalKey();
        final catalog = SlashCommandCatalog.build(
          query: '',
          providerKind: AgentProviderKind.codex,
          providerName: 'Codex',
          advertisedCommands: const [
            AvailableCommand(
              name: 'goal',
              description: 'Run autonomous goal loop (Agy · Codex · Grok)',
              inputHint: '<objective>',
            ),
            AvailableCommand(
              name: 'plan',
              description: 'Toggle Plan mode & draft checklist (cross-provider)',
              inputHint: '<task>',
            ),
            AvailableCommand(
              name: 'review',
              description: 'Review current workspace diff or PR changes',
              inputHint: '<scope>',
            ),
            AvailableCommand(
              name: 'status',
              description: 'Show active session, auth state, and quota',
            ),
            AvailableCommand(
              name: r'$rust-perf-check',
              description: 'Profile hot loops and verify zero-allocation paths',
            ),
          ],
          hubSkills: skillsRegistry.skills,
        );

        await tester.pumpWidget(
          MaterialApp(
            key: const ValueKey('qa2-slash'),
            debugShowCheckedModeBanner: false,
            theme: buildPolyglotTheme(
              brightness: Brightness.light,
              accentId: 'supernova',
            ),
            home: RepaintBoundary(
              key: k1,
              child: Scaffold(
                body: Center(
                  child: SlashCommandPopover(
                    catalog: catalog,
                    selectedIndex: 1,
                    providerKind: AgentProviderKind.codex,
                    providerName: 'Codex',
                    onSelect: (_) {},
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        await snap(k1, 'm4_phase2_01_grouped_slash_picker_light.png');

        // 2. Dark Active Goal Strip + Unsupported `/browser` Banner + Plan Pill Composer
        final k2 = GlobalKey();
        final compCtrl = MarkdownTextEditingController(
          text: '/browser inspect localhost:3000 dashboard',
        );
        final compFocus = FocusNode();
        addTearDown(() {
          compCtrl.dispose();
          compFocus.dispose();
        });
        await tester.pumpWidget(
          MaterialApp(
            key: const ValueKey('qa2-composer'),
            debugShowCheckedModeBanner: false,
            theme: buildPolyglotTheme(
              brightness: Brightness.dark,
              accentId: 'supernova',
            ),
            home: RepaintBoundary(
              key: k2,
              child: Scaffold(
                body: Center(
                  child: SizedBox(
                    width: 680,
                    child: ComposerBar(
                      controller: compCtrl,
                      focusNode: compFocus,
                      heroMode: false,
                      agentId: 'codex',
                      agentName: 'Codex',
                      providerKind: AgentProviderKind.codex,
                      agentRegistry: agentRegistry,
                      isAgentReady: true,
                      isBusy: false,
                      workspacePath: '/workspace',
                      recentWorkspaces: const [],
                      availableCommands: const [
                        AvailableCommand(
                          name: 'goal',
                          description: 'Autonomous goal',
                        ),
                      ],
                      activeGoal: const GoalSnapshot(
                        status: GoalStatus.active,
                        objective: 'Implement M4 Preview Plugin Hub & Skills Compat',
                        tokenBudget: 120000,
                        tokensUsed: 48200,
                      ),
                      onControlGoal: (_) {},
                      onSwitchProviderModel: (_, _) {},
                      onSubmit: (_, _) {},
                      onStop: () {},
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        // Trigger unsupported-command check for pre-filled `/browser` text.
        compCtrl.selection = TextSelection.collapsed(
          offset: compCtrl.text.length,
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        await snap(k2, 'm4_phase2_02_goal_strip_and_switch_banner_dark.png');

        // 3. Light Settings -> Skills Hub tab
        final k3 = GlobalKey();
        await tester.pumpWidget(
          MaterialApp(
            key: const ValueKey('qa2-skills'),
            debugShowCheckedModeBanner: false,
            theme: buildPolyglotTheme(
              brightness: Brightness.light,
              accentId: 'supernova',
            ),
            home: RepaintBoundary(
              key: k3,
              child: Scaffold(
                body: Center(
                  child: SettingsDialog(
                    settingsService: settings,
                    agentRegistry: agentRegistry,
                    skillsRegistry: skillsRegistry,
                    onPreviewSkill: (_) {},
                    workingDirectory: tempHome.path,
                    initialTab: SettingsTab.skills,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        await snap(k3, 'm4_phase2_03_settings_skills_hub_light.png');
      },
    );
  });
}

final class _FakeCodexHarness {
  final List<(String, String)> configCalls = [];
  final List<String> promptTexts = [];
  final List<String> goalControlActions = [];
  Map<String, Object?>? lastInitializeParams;
  _FakeCodexProcess? _activeProcess;

  void emitNotification(String method, Map<String, Object?> params) {
    _activeProcess?.emitNotification(method, params);
  }

  Future<AgentConnection> connect({
    required AgentProfile profile,
    required String workingDirectory,
    String? executableOverride,
    PermissionRequestHandler? onPermissionRequest,
  }) => AgentConnection.connect(
    profile: profile,
    workingDirectory: workingDirectory,
    processRunner: _FakeCodexRunner(
      configCalls: configCalls,
      promptTexts: promptTexts,
      goalControlActions: goalControlActions,
      onInitialize: (params) => lastInitializeParams = params,
      onProcessCreated: (proc) => _activeProcess = proc,
    ),
    onPermissionRequest: onPermissionRequest,
  );
}

final class _FakeCodexRunner implements ProcessRunner {
  _FakeCodexRunner({
    required this.configCalls,
    required this.promptTexts,
    required this.goalControlActions,
    this.onInitialize,
    this.onProcessCreated,
  });

  final List<(String, String)> configCalls;
  final List<String> promptTexts;
  final List<String> goalControlActions;
  final ValueChanged<Map<String, Object?>>? onInitialize;
  final ValueChanged<_FakeCodexProcess>? onProcessCreated;

  @override
  Future<String?> findExecutable(
    String command, {
    List<String> extraSearchPaths = const [],
  }) async => '/fake/$command';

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
  }) async {
    final proc = _FakeCodexProcess(
      configCalls: configCalls,
      promptTexts: promptTexts,
      goalControlActions: goalControlActions,
      onInitialize: onInitialize,
    );
    onProcessCreated?.call(proc);
    return proc;
  }
}

final class _FakeCodexProcess implements ManagedProcess {
  _FakeCodexProcess({
    required this.configCalls,
    required this.promptTexts,
    required this.goalControlActions,
    this.onInitialize,
  }) {
    _stdin.stream
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(_handleLine);
  }

  final List<(String, String)> configCalls;
  final List<String> promptTexts;
  final List<String> goalControlActions;
  final ValueChanged<Map<String, Object?>>? onInitialize;

  final _stdout = StreamController<List<int>>();
  final _stderr = StreamController<List<int>>();
  final _stdin = StreamController<List<int>>();
  final _exit = Completer<int>();

  void emitNotification(String method, Map<String, Object?> params) {
    if (_stdout.isClosed) return;
    _stdout.add(
      utf8.encode(
        '${jsonEncode(<String, Object?>{'jsonrpc': '2.0', 'method': method, 'params': params})}\n',
      ),
    );
  }

  @override
  int get pid => 9999;
  @override
  Stream<List<int>> get stdout => _stdout.stream;
  @override
  Stream<List<int>> get stderr => _stderr.stream;
  @override
  StreamSink<List<int>> get stdin => _stdin.sink;
  @override
  Future<int> get exitCode => _exit.future;

  void _handleLine(String line) {
    if (line.trim().isEmpty) return;
    final msg = jsonDecode(line) as Map<String, Object?>;
    final id = msg['id'];
    final method = msg['method'] as String?;
    final params = (msg['params'] as Map<Object?, Object?>?)
        ?.cast<String, Object?>();
    if (id == null || method == null) return;

    void reply(Map<String, Object?> result) {
      if (!_stdout.isClosed) {
        _stdout.add(
          utf8.encode(
            '${jsonEncode(<String, Object?>{'jsonrpc': '2.0', 'id': id, 'result': result})}\n',
          ),
        );
      }
    }

    switch (method) {
      case 'initialize':
        if (params != null) onInitialize?.call(params);
        reply(<String, Object?>{
          'protocolVersion': 1,
          'agentInfo': <String, Object?>{'name': 'codex-acp', 'version': '2.13.0'},
          'agentCapabilities': <String, Object?>{
            'promptCapabilities': <String, Object?>{'image': true},
          },
        });
      case 'session/new':
        reply(<String, Object?>{
          'sessionId': 'codex-sess-1',
          'configOptions': <Object?>[
            <String, Object?>{
              'id': 'collaboration_mode',
              'name': 'Collaboration Mode',
              'category': 'collaboration_mode',
              'type': 'select',
              'currentValue': 'default',
              'options': <Object?>[
                <String, Object?>{'value': 'default', 'name': 'Default'},
                <String, Object?>{'value': 'plan', 'name': 'Plan'},
              ],
            },
          ],
        });
      case 'session/set_config_option':
        final cfgId = params?['configId'] as String? ?? '';
        final val = params?['value'] as String? ?? '';
        configCalls.add((cfgId, val));
        reply(<String, Object?>{
          'configOptions': <Object?>[
            <String, Object?>{
              'id': 'collaboration_mode',
              'name': 'Collaboration Mode',
              'category': 'collaboration_mode',
              'type': 'select',
              'currentValue': val,
              'options': <Object?>[
                <String, Object?>{'value': 'default', 'name': 'Default'},
                <String, Object?>{'value': 'plan', 'name': 'Plan'},
              ],
            },
          ],
        });
      case 'session/prompt':
        final blocks = (params?['prompt'] as List<Object?>?) ?? const [];
        final text = blocks
            .whereType<Map<Object?, Object?>>()
            .where((b) => b['type'] == 'text')
            .map((b) => b['text'] as String? ?? '')
            .join('\n');
        promptTexts.add(text);
        reply(<String, Object?>{'stopReason': 'end_turn'});
      case '_session/goal':
        final action = params?['action'] as String? ?? '';
        goalControlActions.add(action);
        reply(<String, Object?>{
          'goal': <String, Object?>{
            'status': action == 'pause' ? 'paused' : 'active',
            'objective': 'Refactor preview hub',
            'tokensUsed': 12000,
            'tokenBudget': 100000,
          },
        });
      default:
        reply(const <String, Object?>{});
    }
  }

  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    if (!_exit.isCompleted) _exit.complete(0);
    unawaited(_stdout.close());
    unawaited(_stderr.close());
    unawaited(_stdin.close());
    return true;
  }
}

final class _StubRunner implements ProcessRunner {
  @override
  Future<String?> findExecutable(
    String command, {
    List<String> extraSearchPaths = const [],
  }) async => '/usr/bin/$command';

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
