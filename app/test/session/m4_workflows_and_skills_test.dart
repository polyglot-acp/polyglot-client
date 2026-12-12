import 'dart:async';
import 'dart:io';

import 'package:acp/acp.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot/agents/agent_adapter.dart';
import 'package:polyglot/agents/agent_profile.dart';
import 'package:polyglot/services/app_settings.dart';
import 'package:polyglot/services/skills_registry.dart';
import 'package:polyglot/session/agent_state_event.dart';
import 'package:polyglot/session/session_controller.dart';
import 'package:polyglot/session/slash_command_catalog.dart';
import 'package:polyglot/session/transcript_models.dart';

import '../helpers/fake_acpd_engine_bridge.dart';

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
      // surface Antigravity's skill as cross-provider compat with origin badge.
      final skills = result.sections[2].entries;
      expect(skills.length, 2);
      final nativeSkill = skills.firstWhere(
        (s) => s.name == 'codex-native-skill',
      );
      expect(nativeSkill.origin, SlashCommandOrigin.skillNative);
      expect(nativeSkill.badgeLabel, 'Codex');

      final compatSkill = skills.firstWhere(
        (s) => s.name == 'dart-run-static-analysis',
      );
      expect(compatSkill.origin, SlashCommandOrigin.skillCompat);
      expect(compatSkill.badgeLabel, 'Antigravity');
    });

    test('matches Grok scoped bundled: commands natively and respects cold-hero provenance', () {
      const grokSkill = PolyglotSkill(
        slug: 'build-with-ai',
        name: 'build-with-ai',
        description: 'Default to SpaceXAI when building AI/LLM features',
        source: SkillSource.grok,
        directoryPath: '/home/.grok/bundled/skills/build-with-ai',
        skillFilePath: '/home/.grok/bundled/skills/build-with-ai/SKILL.md',
        body: 'Use Grok API.',
        rawContent: 'Use Grok API.',
      );
      const claudeSkill = PolyglotSkill(
        slug: 'grill-me',
        name: 'grill-me',
        description: 'Relentless design interview',
        source: SkillSource.claude,
        directoryPath: '/home/.claude/skills/grill-me',
        skillFilePath: '/home/.claude/skills/grill-me/SKILL.md',
        body: 'Ask hard questions about \$ARGUMENTS.',
        rawContent: 'Ask hard questions about \$ARGUMENTS.',
        argumentHint: '<topic>',
      );

      // 1. Live Grok session advertising `bundled:build-with-ai`.
      const grokAdvertised = <AvailableCommand>[
        AvailableCommand(
          name: 'bundled:build-with-ai',
          description: 'Default to SpaceXAI when building AI/LLM features',
          meta: {'scope': 'bundled', 'path': '/home/.grok/bundled/skills/build-with-ai/SKILL.md'},
        ),
      ];
      final liveCatalog = SlashCommandCatalog.build(
        query: '',
        providerKind: AgentProviderKind.grok,
        providerName: 'Grok',
        advertisedCommands: grokAdvertised,
        hubSkills: const [grokSkill, claudeSkill],
      );
      final liveSkills = liveCatalog.sections
          .firstWhere((s) => s.section == SlashCommandSection.skills)
          .entries;
      expect(liveSkills.length, 2);

      final liveGrok = liveSkills.firstWhere((e) => e.name == 'build-with-ai');
      expect(liveGrok.origin, SlashCommandOrigin.skillNative);
      expect(liveGrok.badgeLabel, 'Grok');
      expect(liveGrok.footerHint, contains('natively on Grok'));
      expect(liveGrok.footerHint, isNot(contains('Compat Layer')));

      // Tier 1 pass-through forwards `/bundled:build-with-ai` verbatim.
      final nativePlan = SkillCompatibilityBridge.buildInvocation(
        skill: grokSkill,
        userArgs: 'add voice chat',
        providerKind: AgentProviderKind.grok,
        advertisedCommands: grokAdvertised,
      );
      expect(nativePlan.tier, SkillCompatTier.nativePassThrough);
      expect(nativePlan.wirePrompt, '/bundled:build-with-ai add voice chat');
      expect(nativePlan.displayPrompt, '/build-with-ai add voice chat');
      expect(nativePlan.compatNotice, isNull);

      // 2. Cold hero state (empty `advertisedCommands`): Grok's own skill is
      // STILL labeled native, never `Injects Grok skill via Polyglot Compat Layer for Grok`.
      final heroCatalog = SlashCommandCatalog.build(
        query: '',
        providerKind: AgentProviderKind.grok,
        providerName: 'Grok',
        advertisedCommands: const [],
        hubSkills: const [grokSkill, claudeSkill],
      );
      final heroSkills = heroCatalog.sections
          .firstWhere((s) => s.section == SlashCommandSection.skills)
          .entries;
      final heroGrok = heroSkills.firstWhere((e) => e.name == 'build-with-ai');
      expect(heroGrok.origin, SlashCommandOrigin.skillNative);
      expect(heroGrok.badgeLabel, 'Grok');
      expect(heroGrok.footerHint, 'Runs /build-with-ai natively on Grok.');

      final heroClaude = heroSkills.firstWhere((e) => e.name == 'grill-me');
      expect(heroClaude.origin, SlashCommandOrigin.skillCompat);
      expect(heroClaude.badgeLabel, 'Claude');
      expect(heroClaude.argHint, '<topic>');
      expect(heroClaude.footerHint, contains('cross-provider'));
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

      // `/grill-me` on Grok shows suggestion ONLY when no matching Hub skill exists.
      final grillWithoutSkill = SlashCommandCatalog.detectUnsupportedCommand(
        rawInput: '/grill-me auth architecture',
        providerKind: AgentProviderKind.grok,
        currentProviderName: 'Grok',
        advertisedCommands: const [],
        availableProfiles: profiles,
      );
      expect(grillWithoutSkill, isNotNull);
      expect(grillWithoutSkill!.commandName, 'grill-me');

      final grillWithHubSkill = SlashCommandCatalog.detectUnsupportedCommand(
        rawInput: '/grill-me auth architecture',
        providerKind: AgentProviderKind.grok,
        currentProviderName: 'Grok',
        advertisedCommands: const [],
        availableProfiles: profiles,
        hubSkills: const [
          PolyglotSkill(
            slug: 'grill-me',
            name: 'grill-me',
            description: 'Interactive interview skill',
            source: SkillSource.claude,
            directoryPath: '/home/.claude/skills/grill-me',
            skillFilePath: '/home/.claude/skills/grill-me/SKILL.md',
            body: 'Interview the user.',
            rawContent: 'Interview the user.',
          ),
        ],
      );
      expect(grillWithHubSkill, isNull);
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

      // Cross-platform `../` & Windows backslash normalization (CI regression guard).
      final rewritten = SkillCompatibilityBridge.rewriteRelativeSkillPaths(
        r'Read [ref](../figma-use/SKILL.md), [doc](./docs/rules.md), and `scripts\check.ps1`.',
        r'C:\Users\chen\.polyglot\skills\my-skill',
      );
      expect(rewritten, contains('C:/Users/chen/.polyglot/skills/figma-use/SKILL.md'));
      expect(rewritten, contains('C:/Users/chen/.polyglot/skills/my-skill/docs/rules.md'));
      expect(rewritten, contains('C:/Users/chen/.polyglot/skills/my-skill/scripts/check.ps1'));
    });

    test('refresh succeeds in isolate even when listener holds unsendable Completer', () async {
      final tempHome = Directory.systemTemp.createTempSync('polyglot_sk_iso_');
      addTearDown(() {
        if (tempHome.existsSync()) tempHome.deleteSync(recursive: true);
      });

      final registry = SkillsRegistry(homeDirectoryOverride: tempHome.path);
      addTearDown(registry.dispose);

      // Simulate a Flutter widget listener holding an unsendable _AsyncCompleter.
      final unsendable = Completer<void>();
      var notifications = 0;
      void listener() {
        if (!unsendable.isCompleted) notifications++;
      }

      registry.addListener(listener);
      addTearDown(() => registry.removeListener(listener));

      final skills = await registry.refresh(
        disabledSourceIds: const {'codex'},
        force: true,
      );
      expect(skills, isEmpty);
      expect(notifications, greaterThan(0));
    });

    test('Tier 3 substitutes \$ARGUMENTS and \${ARGUMENTS} safely and parses argument-hint', () {
      final skillDir = Directory(
        p.join(tempHome.path, '.claude', 'skills', 'pr-check'),
      )..createSync(recursive: true);
      final skillFile = File(p.join(skillDir.path, 'SKILL.md'))
        ..writeAsStringSync('''
---
name: pr-check
description: Inspect PR changes
argument-hint: <pr-or-issue>
---

Inspect target: \$ARGUMENTS
Double-check scope: \${ARGUMENTS}
''');

      final parsed = SkillsRegistry.parseSkillFile(
        skillFile,
        source: SkillSource.claude,
      )!;
      expect(parsed.argumentHint, '<pr-or-issue>');

      // Includes literal `$1` in args to guard against regex backreference corruption.
      final withArgs = SkillCompatibilityBridge.buildInvocation(
        skill: parsed,
        userArgs: r'PR #42 ($100 fix)',
        providerKind: AgentProviderKind.grok,
        advertisedCommands: const [],
      );
      expect(withArgs.tier, SkillCompatTier.embeddedCompat);
      expect(withArgs.wirePrompt, contains(r'Inspect target: PR #42 ($100 fix)'));
      expect(withArgs.wirePrompt, contains(r'Double-check scope: PR #42 ($100 fix)'));
      expect(withArgs.wirePrompt, isNot(contains(r'$ARGUMENTS')));
      expect(withArgs.wirePrompt, isNot(contains(r'${ARGUMENTS}')));
      expect(
        withArgs.wirePrompt,
        contains('Execute the "pr-check" skill instructions above.'),
      );

      final withoutArgs = SkillCompatibilityBridge.buildInvocation(
        skill: parsed,
        userArgs: '',
        providerKind: AgentProviderKind.grok,
        advertisedCommands: const [],
      );
      expect(withoutArgs.wirePrompt, isNot(contains(r'$ARGUMENTS')));
      expect(
        withoutArgs.wirePrompt,
        contains('Follow the "pr-check" skill instructions for the current workspace context.'),
      );
    });

    test('opt-in native sync projects Hub skills safely, preserves user skills, and prunes stale mirrors', () async {
      // Simulate installed Grok, Codex, and Antigravity home folders (leave Claude absent).
      Directory(p.join(tempHome.path, '.grok')).createSync(recursive: true);
      Directory(p.join(tempHome.path, '.codex')).createSync(recursive: true);
      Directory(p.join(tempHome.path, '.gemini')).createSync(recursive: true);

      // Seed a user-authored native Grok skill that must NEVER be overwritten.
      final existingGrokDir = Directory(
        p.join(tempHome.path, '.grok', 'skills', 'grill-me'),
      )..createSync(recursive: true);
      final existingGrokSkillMd = File(p.join(existingGrokDir.path, 'SKILL.md'))
        ..writeAsStringSync('''
---
name: grill-me
description: My custom Grok grill-me
---
User-owned Grok instructions.
''');

      // Seed two skills in `~/.polyglot/skills`.
      final registry = SkillsRegistry(homeDirectoryOverride: tempHome.path);
      addTearDown(registry.dispose);

      await registry.createSkill(
        rawSlug: 'grill-me',
        description: 'Hub grill-me',
        instructions: 'Hub grill-me instructions.',
        alsoProjectToAgents: false,
      );
      await registry.createSkill(
        rawSlug: 'hub-arch-review',
        description: 'Shared architecture review',
        instructions: 'Review module boundaries.',
        alsoProjectToAgents: false,
      );

      final report = await registry.syncHubSkillsToNativeDirs();
      // Targets: ~/.agents/skills, ~/.gemini/antigravity/skills, ~/.codex/skills, ~/.grok/skills
      expect(report.targetRoots.length, 4);
      expect(
        Directory(p.join(tempHome.path, '.claude', 'skills')).existsSync(),
        isFalse,
      );
      // 7 synced (2*4 - 1 skipped existing user skill in ~/.grok/skills/grill-me).
      expect(report.syncedCount, 7);
      expect(report.skippedExistingCount, 1);

      // User-owned `~/.grok/skills/grill-me/SKILL.md` is untouched!
      expect(
        existingGrokSkillMd.readAsStringSync(),
        contains('User-owned Grok instructions.'),
      );

      // Projected Hub skill is discovered across native providers (even via symlinks).
      final syncedSkill = registry.bySlug('hub-arch-review')!;
      expect(syncedSkill.alsoFoundIn, containsAll([
        SkillSource.agentsShared,
        SkillSource.antigravity,
        SkillSource.codex,
        SkillSource.grok,
      ]));
      expect(syncedSkill.isNativeToProvider(AgentProviderKind.grok), isTrue);
      expect(syncedSkill.isNativeToProvider(AgentProviderKind.codex), isTrue);
      expect(syncedSkill.isNativeToProvider(AgentProviderKind.antigravity), isTrue);

      // Removing a Hub skill + re-syncing prunes stale managed projections only.
      Directory(p.join(registry.canonicalHubDir, 'hub-arch-review'))
          .deleteSync(recursive: true);
      final pruneReport = await registry.syncHubSkillsToNativeDirs();
      expect(pruneReport.removedStaleCount, 4);
      expect(
        FileSystemEntity.typeSync(
          p.join(tempHome.path, '.grok', 'skills', 'hub-arch-review'),
          followLinks: false,
        ),
        FileSystemEntityType.notFound,
      );
      expect(existingGrokSkillMd.existsSync(), isTrue);

      // Disabling native sync cleans up all remaining managed projections
      // while leaving `~/.polyglot/skills/grill-me` and user `~/.grok/skills/grill-me` intact.
      final removed = await registry.removeNativeSyncProjections();
      expect(removed, 3);
      expect(
        File(p.join(registry.canonicalHubDir, 'grill-me', 'SKILL.md')).existsSync(),
        isTrue,
      );
      expect(existingGrokSkillMd.existsSync(), isTrue);

      // AppSettings defaults opt-in to false and round-trips cleanly.
      const defaultSettings = AppSettings();
      expect(defaultSettings.syncHubSkillsToProviders, isFalse);
      final enabled = defaultSettings.copyWith(syncHubSkillsToProviders: true);
      final roundTripped = AppSettings.fromJson(enabled.toJson());
      expect(roundTripped.syncHubSkillsToProviders, isTrue);
    });
  });

  group('SessionController — Codex /plan bridge, compat skill & goal RPC', () {
    const codexCachedCaps = AgentCapabilityProfile(
      agentId: 'codex',
      configOptions: [
        ConfigOption(
          id: 'collaboration_mode',
          name: 'Collaboration Mode',
          category: 'collaboration_mode',
          type: 'select',
          currentValue: 'default',
          options: [
            ConfigOptionChoice(value: 'default', name: 'Default'),
            ConfigOptionChoice(value: 'plan', name: 'Plan'),
          ],
        ),
      ],
    );

    test('bridges /plan <task> on Codex via collaboration_mode before prompting', () async {
      final configCalls = <(String, String)>[];
      final promptBlockTexts = <String>[];
      final goalActions = <String>[];
      final fakeEngine = FakeAcpdEngineBridge(
        onConfigSet: (engine, sess, configId, value) async {
          configCalls.add((configId, value));
          return null;
        },
        onGoalControl: (engine, sess, payload) async {
          final action = payload['action'] as String? ?? '';
          goalActions.add(action);
          sess.activeGoal = {'status': action == 'pause' ? 'paused' : 'active'};
          engine.emitDelta(sess.id, [
            {'op': 'goal_update', 'goal': sess.activeGoal},
          ]);
        },
      );
      final eventBus = AgentStateEventBus();
      final controller = SessionController(
        id: 'sess-codex-plan',
        profile: AgentPresets.codex(),
        workspacePath: '/workspace',
        eventBus: eventBus,
        acpdEngine: fakeEngine.bridge,
        cachedCapabilities: codexCachedCaps,
      );
      addTearDown(() async {
        await controller.close();
        controller.dispose();
        fakeEngine.dispose();
        await eventBus.dispose();
      });

      await controller.connect();
      await controller.sendPrompt('/plan Refactor the preview hub');

      for (final env in fakeEngine.sentEnvelopes) {
        if (env['type'] == 'prompt.send') {
          final payload = env['payload']! as Map<String, Object?>;
          final blocks = (payload['blocks'] as List?) ?? const [];
          for (final b in blocks.whereType<Map<Object?, Object?>>()) {
            if (b['text'] is String) promptBlockTexts.add(b['text']! as String);
          }
        }
      }
      expect(configCalls, contains(('collaboration_mode', 'plan')));
      expect(promptBlockTexts.single, equals('Refactor the preview hub'));

      await controller.controlGoal('pause');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(goalActions, contains('pause'));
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

      final fakeEngine = FakeAcpdEngineBridge();
      final eventBus = AgentStateEventBus();
      final controller = SessionController(
        id: 'sess-codex-skill',
        profile: AgentPresets.codex(),
        workspacePath: '/workspace',
        eventBus: eventBus,
        acpdEngine: fakeEngine.bridge,
      );
      addTearDown(() async {
        await controller.close();
        controller.dispose();
        fakeEngine.dispose();
        await eventBus.dispose();
      });

      await controller.connect();
      await controller.sendPrompt(
        '/code-check inspect app/lib',
        skillsRegistry: registry,
      );

      final sentPrompt = fakeEngine.sentEnvelopes.lastWhere(
        (e) => e['type'] == 'prompt.send',
      );
      final payload = sentPrompt['payload']! as Map<String, Object?>;
      final wireText =
          ((payload['blocks']! as List).first as Map)['text']! as String;
      expect(wireText, contains('<polyglot_skill name="code-check"'));
      expect(wireText, contains('inspect app/lib'));

      final promptEntry =
          controller.state.entries.whereType<UserPromptEntry>().single;
      expect(promptEntry.text, '/code-check inspect app/lib');
      expect(promptEntry.invokedSkillLabel, 'code-check');
      expect(promptEntry.compatNotice, isNotNull);
    });

    test(
      'applies Hub Protocol v1 autonomous goal completion, usage, and finalize deltas cleanly',
      () async {
        final fakeEngine = FakeAcpdEngineBridge();
        final eventBus = AgentStateEventBus();
        final controller = SessionController(
          id: 'sess-codex-goal-multi',
          profile: AgentPresets.codex(),
          workspacePath: '/workspace',
          eventBus: eventBus,
          acpdEngine: fakeEngine.bridge,
        );
        addTearDown(() async {
          await controller.close();
          controller.dispose();
          fakeEngine.dispose();
          await eventBus.dispose();
        });

        await controller.connect();
        await controller.sendPrompt('/goal Finish on turn 2');
        expect(controller.state.status, SessionStatus.idle);

        fakeEngine.emitDelta('sess-codex-goal-multi', [
          {
            'op': 'goal_update',
            'goal': {
              'status': 'active',
              'objective': 'Finish on turn 2',
              'phase': 'planning',
              'activeSubagent': 'goal plan writer',
              'tokensUsed': 51311,
            },
          },
          {
            'op': 'status_update',
            'status': 'running',
            'activityState': 'working',
          },
        ]);
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(controller.state.status, SessionStatus.running);
        expect(controller.state.activeGoal?.phase, 'planning');
        expect(controller.state.activeGoal?.activeSubagent, 'goal plan writer');
        expect(controller.state.activeGoal?.tokensUsed, 51311);

        fakeEngine.emitDelta('sess-codex-goal-multi', [
          {
            'op': 'entry_append',
            'entry': {
              'id': 'a-goal-final',
              'type': 'assistant_message',
              'timestamp': DateTime.now().toUtc().toIso8601String(),
              'text': 'Goal complete! Elapsed time: 8 seconds.',
              'isStreaming': true,
            },
          },
          {
            'op': 'usage_update',
            'usage': {
              'contextUsed': 10588,
              'contextSize': 200000,
              'lastTurnUsage': {
                'inputTokens': 327602,
                'outputTokens': 2072,
                'thoughtTokens': 1264,
                'totalTokens': 329674,
              },
            },
          },
          {
            'op': 'entry_finalize',
            'entryId': 'a-goal-final',
            'isStreaming': false,
            'turnDurationMs': 108089,
            'turnUsage': {
              'inputTokens': 327602,
              'outputTokens': 2072,
              'thoughtTokens': 1264,
              'totalTokens': 329674,
            },
          },
          {
            'op': 'goal_update',
            'goal': {
              'status': 'complete',
              'objective': 'Finish on turn 2',
              'tokensUsed': 55772,
              'timeUsedSeconds': 8,
            },
          },
          {
            'op': 'status_update',
            'status': 'idle',
            'activityState': 'done',
            'lastStopReason': 'end_turn',
          },
        ]);
        await Future<void>.delayed(const Duration(milliseconds: 20));

        expect(controller.state.status, SessionStatus.idle);
        expect(controller.state.activeGoal?.status, GoalStatus.complete);
        expect(controller.state.activeGoal?.activeSubagent, isNull);
        expect(controller.state.activeGoal?.timeUsedSeconds, 8);
        expect(controller.state.usage.lastTurnUsage?.inputTokens, 327602);
        expect(controller.state.usage.lastTurnUsage?.thoughtTokens, 1264);
        final assistant =
            controller.state.entries.whereType<AssistantMessageEntry>().last;
        expect(assistant.text, contains('Goal complete!'));
        expect(assistant.turnUsage?.outputTokens, 2072);
        expect(assistant.turnDurationMs, 108089);
        expect(assistant.isStreaming, isFalse);
      },
    );
  });
}
