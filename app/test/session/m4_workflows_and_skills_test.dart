import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:acp/acp.dart';
import 'package:flutter/foundation.dart' show ValueChanged;
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot/agents/agent_connection.dart';
import 'package:polyglot/agents/agent_profile.dart';
import 'package:polyglot/infra/process_runner.dart';
import 'package:polyglot/services/app_settings.dart';
import 'package:polyglot/services/skills_registry.dart';
import 'package:polyglot/session/agent_state_event.dart';
import 'package:polyglot/session/session_controller.dart';
import 'package:polyglot/session/slash_command_catalog.dart';
import 'package:polyglot/session/transcript_models.dart';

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
        .listen(
          _handleLine,
          onDone: () {
            if (!_exit.isCompleted) _exit.complete(0);
          },
        );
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
