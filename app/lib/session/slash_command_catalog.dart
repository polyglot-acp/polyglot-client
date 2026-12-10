import 'package:acp/acp.dart';
import 'package:flutter/foundation.dart';

import '../agents/agent_profile.dart';
import '../services/skills_registry.dart';
import 'goal_format.dart';

/// Visual sections in the grouped `/` slash command popover (Figma `05B`).
enum SlashCommandSection {
  workflows('BUILT-IN WORKFLOWS'),
  universal('POLYGLOT UNIVERSAL COMMANDS'),
  skills('SKILLS HUB · CROSS-PROVIDER');

  const SlashCommandSection(this.headerLabel);
  final String headerLabel;
}

/// First-class composer workflow mode pills (Figma `06A`).
///
/// Selecting any of these commands from the `/` picker (or typing `/goal `,
/// `/plan `, etc.) activates a calm borderless tonal pill above the text area,
/// preventing empty/malformed invocations and adapting cross-provider behavior.
enum ComposerWorkflowMode {
  goal(
    slashName: 'goal',
    label: 'Goal mode',
    subtitle: 'Runs autonomously',
    hintText: 'Describe the autonomous goal to run until complete…',
    requiresArgument: true,
    crossProvider: true,
  ),
  plan(
    slashName: 'plan',
    label: 'Plan mode',
    subtitle: 'Drafts checklist',
    hintText: 'Describe the task to plan before making edits…',
    requiresArgument: false,
    crossProvider: true,
  ),
  browser(
    slashName: 'browser',
    label: 'Browser',
    subtitle: 'Web session',
    hintText: 'Describe the web page or live UI task to automate…',
    requiresArgument: true,
    crossProvider: false,
  ),
  schedule(
    slashName: 'schedule',
    label: 'Schedule',
    subtitle: 'Recurring task',
    hintText: 'Specify cadence & task (e.g. every weekday at 9am…)…',
    requiresArgument: true,
    crossProvider: false,
  ),
  teamwork(
    slashName: 'teamwork',
    label: 'Teamwork',
    subtitle: 'Multi-agent',
    hintText: 'Describe the project to coordinate across agents…',
    requiresArgument: true,
    crossProvider: false,
  ),
  boost(
    slashName: 'boost',
    label: 'Boost',
    subtitle: 'Deep reasoning',
    hintText: 'Describe the complex problem for deep multi-angle analysis…',
    requiresArgument: true,
    crossProvider: false,
  );

  const ComposerWorkflowMode({
    required this.slashName,
    required this.label,
    required this.subtitle,
    required this.hintText,
    required this.requiresArgument,
    required this.crossProvider,
  });

  final String slashName;
  final String label;
  final String subtitle;
  final String hintText;
  final bool requiresArgument;
  final bool crossProvider;

  static ComposerWorkflowMode? fromCommandName(String name) {
    final norm = name.trim().toLowerCase();
    for (final mode in values) {
      if (mode.slashName == norm) return mode;
    }
    return null;
  }
}

/// Origin & execution behavior for a [SlashCommandEntry].
enum SlashCommandOrigin {
  providerNative,
  polyglotUniversal,
  skillNative,
  skillCompat,
}

/// One selectable command item inside the grouped `/` picker.
@immutable
final class SlashCommandEntry {
  const SlashCommandEntry({
    required this.name,
    required this.section,
    required this.origin,
    required this.description,
    required this.footerHint,
    this.argHint,
    this.badgeLabel,
    this.workflowMode,
    this.universalActionId,
    this.skill,
    this.advertisedCommand,
    this.keywords = const [],
  });

  final String name;
  final SlashCommandSection section;
  final SlashCommandOrigin origin;
  final String description;
  final String footerHint;
  final String? argHint;
  final String? badgeLabel;
  final ComposerWorkflowMode? workflowMode;

  /// Non-null for Polyglot built-in client commands (`fork`, `usage`, `changes`,
  /// `switch`, `new`).
  final String? universalActionId;

  /// Non-null when this row invokes a skill from [SkillsRegistry].
  final PolyglotSkill? skill;
  final AvailableCommand? advertisedCommand;
  final List<String> keywords;
}

/// Grouped result returned by [SlashCommandCatalog.build].
@immutable
final class SlashCommandCatalogResult {
  const SlashCommandCatalogResult({
    required this.entries,
    required this.sections,
  });

  /// Flat ordered list of selectable entries (aligned with `selectedIndex`).
  final List<SlashCommandEntry> entries;

  /// Grouped sections in display order, each referencing slice indices in [entries].
  final List<SlashCommandSectionGroup> sections;

  bool get isEmpty => entries.isEmpty;
}

@immutable
final class SlashCommandSectionGroup {
  const SlashCommandSectionGroup({
    required this.section,
    required this.entries,
    required this.startIndex,
  });

  final SlashCommandSection section;
  final List<SlashCommandEntry> entries;
  final int startIndex;
}

/// Non-blocking inline suggestion shown when the user types a provider-specific
/// slash command that the active provider does not advertise (Figma `06A`).
@immutable
final class UnsupportedCommandNotice {
  const UnsupportedCommandNotice({
    required this.commandName,
    required this.currentProviderName,
    required this.suggestedAgentId,
    required this.suggestedProviderName,
    required this.message,
  });

  final String commandName;
  final String currentProviderName;
  final String suggestedAgentId;
  final String suggestedProviderName;
  final String message;
}

/// Pure-Dart grouped slash command catalog, fuzzy ranker, and unsupported-command
/// detector unifying provider-advertised commands, Polyglot universal commands,
/// and cross-provider Skills Hub entries.
abstract final class SlashCommandCatalog {
  static const Set<String> _builtinWorkflowNames = <String>{
    'goal',
    'plan',
    'review',
    'review-branch',
    'review-commit',
    'compact',
    'status',
    'mcp',
    'skills',
    'rename',
    'logout',
    'browser',
    'schedule',
    'teamwork',
    'boost',
    'swarm',
    'grill-me',
    'learn',
    'loop',
    'deep-research',
    'design',
    'execute-plan',
    'workflow',
    'code-review',
    // Grok built-in workflows
    'always-approve',
    'session-info',
    'context',
    'memory',
    'flush',
    'dream',
    'feedback',
  };

  /// Provider-specific commands known to require Antigravity when absent on
  /// another provider (note: `/goal` is natively supported across Antigravity,
  /// Codex, and Grok — never treated as Antigravity-only!).
  static const Map<String, String> _antigravityOnlyCommands = <String, String>{
    'browser': 'run a live web browser workflow',
    'schedule': 'create a recurring background automation',
    'teamwork': 'coordinate a multi-agent team workflow',
    'swarm': 'launch a coordinated agent swarm',
    'grill-me': 'run an interactive design interview',
    'boost': 'run deep multi-perspective analysis',
    'learn': 'save a reusable behavior memory',
  };

  static const List<SlashCommandEntry> _universalCommands = <SlashCommandEntry>[
    SlashCommandEntry(
      name: 'fork',
      section: SlashCommandSection.universal,
      origin: SlashCommandOrigin.polyglotUniversal,
      description: 'Open Fork & Review dialog on another model',
      badgeLabel: 'Polyglot',
      universalActionId: 'fork',
      footerHint:
          'Forks this thread onto another model or provider for an independent review.',
      keywords: ['review', 'branch', 'second opinion', 'handoff'],
    ),
    SlashCommandEntry(
      name: 'export',
      section: SlashCommandSection.universal,
      origin: SlashCommandOrigin.polyglotUniversal,
      description: 'Export this thread to Markdown (.md)',
      badgeLabel: 'Polyglot',
      universalActionId: 'export',
      footerHint:
          'Opens Export Transcript dialog to save as .md or copy GitHub-Flavored Markdown.',
      keywords: ['markdown', 'save', 'download', 'share', 'copy'],
    ),
    SlashCommandEntry(
      name: 'usage',
      section: SlashCommandSection.universal,
      origin: SlashCommandOrigin.polyglotUniversal,
      description: 'Open Usage & Quotas panel (Ctrl+4)',
      badgeLabel: 'Polyglot',
      universalActionId: 'usage',
      footerHint:
          'Opens live context window usage and per-provider rate-limit quotas.',
      keywords: ['quota', 'tokens', 'limits', 'cost'],
    ),
    SlashCommandEntry(
      name: 'changes',
      section: SlashCommandSection.universal,
      origin: SlashCommandOrigin.polyglotUniversal,
      description: 'Open Changes & File Preview panel (Ctrl+3)',
      badgeLabel: 'Polyglot',
      universalActionId: 'changes',
      footerHint:
          'Opens modified workspace files for side-by-side Diff and Preview inspection.',
      keywords: ['diff', 'files', 'preview', 'git'],
    ),
    SlashCommandEntry(
      name: 'switch',
      section: SlashCommandSection.universal,
      origin: SlashCommandOrigin.polyglotUniversal,
      argHint: '<model>',
      description: 'Switch model or provider mid-thread',
      badgeLabel: 'Polyglot',
      universalActionId: 'switch',
      footerHint:
          'Switches the active model or provider mid-thread while carrying context over.',
      keywords: ['model', 'provider', 'agent', 'relay', 'codex', 'antigravity'],
    ),
    SlashCommandEntry(
      name: 'new',
      section: SlashCommandSection.universal,
      origin: SlashCommandOrigin.polyglotUniversal,
      description: 'Start a fresh session in this workspace',
      badgeLabel: 'Polyglot',
      universalActionId: 'new',
      footerHint:
          'Starts a clean thread in the current workspace while keeping previous sessions saved.',
      keywords: ['clear', 'reset', 'fresh', 'session'],
    ),
  ];

  /// Builds the grouped, fuzzy-ranked slash command list for [query] (without
  /// leading `/`).
  static SlashCommandCatalogResult build({
    required String query,
    required AgentProviderKind providerKind,
    required String providerName,
    required List<AvailableCommand> advertisedCommands,
    List<PolyglotSkill> hubSkills = const [],
    bool hasActiveSession = true,
    int maxTotal = 150,
  }) {
    final workflowEntries = <SlashCommandEntry>[];
    final skillEntries = <SlashCommandEntry>[];
    final seenWorkflows = <String>{};
    final seenSkillSlugs = <String>{};

    // Index Skills Hub by slug so provider-advertised skills merge cleanly
    // without duplicates.
    final hubBySlug = <String, PolyglotSkill>{
      for (final s in hubSkills) s.slug.toLowerCase(): s,
    };

    // 1. Classify advertised provider commands into Built-in Workflows vs Skills.
    for (final cmd in advertisedCommands) {
      final rawName = cmd.name.trim();
      if (rawName.isEmpty) continue;
      final isCodexDollarSkill = rawName.startsWith(r'$');
      final displayName = isCodexDollarSkill ? rawName.substring(1) : rawName;
      final norm = displayName.toLowerCase();

      // Check built-in workflow names BEFORE Skills Hub matching so core
      // workflows like `/swarm`, `/plan`, `/review`, `/always-approve` are
      // never hijacked into Skills or duplicated.
      final isBuiltinWorkflow =
          !isCodexDollarSkill && _builtinWorkflowNames.contains(norm);
      final hasSkillMeta =
          cmd.meta?['scope'] != null ||
          (cmd.meta?['path']?.toString().toLowerCase().endsWith('skill.md') ??
              false);
      final colonIdx = norm.lastIndexOf(':');
      final shortNorm = (colonIdx >= 0 && colonIdx + 1 < norm.length)
          ? norm.substring(colonIdx + 1)
          : norm;
      final matchingHubSkill =
          hubBySlug[norm] ?? (colonIdx >= 0 ? hubBySlug[shortNorm] : null);
      final looksLikeSkill =
          !isBuiltinWorkflow &&
          (isCodexDollarSkill ||
              hasSkillMeta ||
              matchingHubSkill != null ||
              (norm.contains('-') && norm.length > 10));

      if (looksLikeSkill) {
        final effectiveDisplayName =
            (colonIdx >= 0 &&
                    colonIdx + 1 < displayName.length &&
                    (hasSkillMeta || matchingHubSkill != null))
                ? displayName.substring(displayName.lastIndexOf(':') + 1)
                : displayName;
        final dedupeKey = effectiveDisplayName.toLowerCase();
        if (seenSkillSlugs.add(dedupeKey)) {
          seenSkillSlugs.add(norm);
          if (matchingHubSkill != null) {
            seenSkillSlugs.add(matchingHubSkill.slug.toLowerCase());
          }
          final showSourceNote =
              matchingHubSkill != null &&
              !matchingHubSkill.source.isNativeToProvider(providerKind);
          skillEntries.add(
            SlashCommandEntry(
              name: effectiveDisplayName,
              section: SlashCommandSection.skills,
              origin: SlashCommandOrigin.skillNative,
              description: cmd.description.isNotEmpty
                  ? cmd.description
                  : (matchingHubSkill?.description ?? 'Provider skill'),
              argHint: GoalPromptFormat.slashCommandHint(
                effectiveDisplayName,
                advertisedHint: cmd.inputHint ?? matchingHubSkill?.argumentHint,
              ),
              badgeLabel: matchingHubSkill != null
                  ? matchingHubSkill.source.badgeLabel
                  : 'Skill',
              skill: matchingHubSkill,
              advertisedCommand: cmd,
              footerHint:
                  'Runs /$rawName natively on $providerName'
                  '${showSourceNote ? ' (${matchingHubSkill.source.label})' : ''}.',
              keywords: [
                if (matchingHubSkill != null) matchingHubSkill.source.label,
                if (colonIdx >= 0) rawName,
                ...?matchingHubSkill?.tags,
              ],
            ),
          );
        }
        continue;
      }

      if (!seenWorkflows.add(norm)) continue;
      final wfMode = ComposerWorkflowMode.fromCommandName(norm);
      workflowEntries.add(
        SlashCommandEntry(
          name: displayName,
          section: SlashCommandSection.workflows,
          origin: SlashCommandOrigin.providerNative,
          description: _polishedWorkflowDescription(norm, cmd.description),
          argHint: GoalPromptFormat.slashCommandHint(
            norm,
            advertisedHint: cmd.inputHint,
          ),
          badgeLabel: wfMode != null ? 'Mode pill' : null,
          workflowMode: wfMode,
          advertisedCommand: cmd,
          footerHint: _workflowFooterHint(norm, providerName, wfMode),
        ),
      );
    }

    // 2. Ensure cross-provider `/plan` and `/goal` are always surfaced in
    // Built-in Workflows even on cold/empty command lists or custom ACP agents.
    if (!seenWorkflows.contains('plan')) {
      seenWorkflows.add('plan');
      workflowEntries.insert(
        0,
        SlashCommandEntry(
          name: 'plan',
          section: SlashCommandSection.workflows,
          origin: SlashCommandOrigin.polyglotUniversal,
          argHint: '<task>',
          description: 'Toggle Plan mode & draft checklist (cross-provider)',
          badgeLabel: 'Mode pill',
          workflowMode: ComposerWorkflowMode.plan,
          footerHint:
              'Activates Plan mode pill across Antigravity & Codex, enabling live Plan checklist streaming.',
          keywords: const ['checklist', 'steps', 'architecture'],
        ),
      );
    }
    if (!seenWorkflows.contains('goal') &&
        (providerKind == AgentProviderKind.antigravity ||
            providerKind == AgentProviderKind.codex ||
            providerKind == AgentProviderKind.grok)) {
      seenWorkflows.add('goal');
      workflowEntries.insert(
        0,
        SlashCommandEntry(
          name: 'goal',
          section: SlashCommandSection.workflows,
          origin: SlashCommandOrigin.providerNative,
          argHint: '<task>',
          description: 'Run an autonomous goal loop until complete',
          badgeLabel: 'Mode pill',
          workflowMode: ComposerWorkflowMode.goal,
          footerHint:
              'Activates Goal mode pill with live autonomous progress & Pause/Resume controls.',
          keywords: const ['autonomous', 'overnight', 'loop'],
        ),
      );
    }

    // Prioritize high-value workflows at the top when query is empty.
    workflowEntries.sort((a, b) {
      final pa = _workflowSortRank(a.name);
      final pb = _workflowSortRank(b.name);
      if (pa != pb) return pa.compareTo(pb);
      return a.name.compareTo(b.name);
    });

    // 3. Add Skills Hub entries not already natively advertised or claimed by
    // a built-in workflow. Skills whose source/mirror already belongs to
    // `providerKind` remain native (e.g. cold hero state before ACP
    // `available_commands_update`); genuinely cross-provider skills run via
    // Polyglot's Compat Layer.
    for (final skill in hubSkills) {
      final norm = skill.slug.toLowerCase();
      if (seenWorkflows.contains(norm) || !seenSkillSlugs.add(norm)) continue;
      final nativeToProvider = skill.isNativeToProvider(providerKind);
      skillEntries.add(
        SlashCommandEntry(
          name: skill.slug,
          section: SlashCommandSection.skills,
          origin: nativeToProvider
              ? SlashCommandOrigin.skillNative
              : SlashCommandOrigin.skillCompat,
          description: skill.description,
          argHint: skill.argumentHint ?? '<task>',
          badgeLabel: skill.source.badgeLabel,
          skill: skill,
          footerHint: nativeToProvider
              ? 'Runs /${skill.slug} natively on $providerName.'
              : 'Runs ${skill.source.label} skill on $providerName (cross-provider).',
          keywords: [skill.source.label, ...skill.tags],
        ),
      );
    }

    // Sort Hub/user skills ahead of Codex auto-generated `$app-<uuid>:` skills
    // so Polyglot Hub skills are always immediately discoverable.
    skillEntries.sort((a, b) {
      final ra = _skillSortRank(a);
      final rb = _skillSortRank(b);
      if (ra != rb) return ra.compareTo(rb);
      if (a.origin != b.origin) {
        return a.origin == SlashCommandOrigin.skillNative ? -1 : 1;
      }
      return a.name.toLowerCase().compareTo(b.name.toLowerCase());
    });

    // Omit session-bound `/fork` and `/export` when no active session exists yet (hero state).
    final availableUniversal = hasActiveSession
        ? _universalCommands
        : _universalCommands
              .where(
                (c) =>
                    c.universalActionId != 'fork' &&
                    c.universalActionId != 'export',
              )
              .toList(growable: false);

    // 4. Filter & fuzzy-rank within each section so grouping remains crisp.
    final q = query.trim().toLowerCase();
    final filteredWorkflows = _rankEntries(workflowEntries, q);
    final filteredUniversal = _rankEntries(availableUniversal, q);
    final filteredSkills = _rankEntries(skillEntries, q);

    // Reserve Universal Commands unconditionally and protect priority Hub/user
    // skills so oversized workflow lists or Codex `$app-*` connectors never
    // starve them when enforcing `maxTotal`.
    final universalCap = filteredUniversal.length.clamp(0, maxTotal);
    final nonUniversalBudget = maxTotal - universalCap;
    final prioritySkillsCount = filteredSkills
        .where((s) => !_isCodexAutoAppSkill(s))
        .length;

    final int workflowCap;
    final int skillCap;
    if (filteredWorkflows.length + filteredSkills.length <=
        nonUniversalBudget) {
      workflowCap = filteredWorkflows.length;
      skillCap = filteredSkills.length;
    } else {
      final minSkillReserve = prioritySkillsCount.clamp(
        0,
        nonUniversalBudget ~/ 2,
      );
      workflowCap = filteredWorkflows.length.clamp(
        0,
        nonUniversalBudget - minSkillReserve,
      );
      skillCap = (nonUniversalBudget - workflowCap).clamp(
        0,
        filteredSkills.length,
      );
    }

    final sections = <SlashCommandSectionGroup>[];
    final flat = <SlashCommandEntry>[];

    void addSection(
      SlashCommandSection section,
      List<SlashCommandEntry> items,
      int cap,
    ) {
      if (items.isEmpty || cap <= 0) return;
      final capped = items.length > cap ? items.sublist(0, cap) : items;
      sections.add(
        SlashCommandSectionGroup(
          section: section,
          entries: List<SlashCommandEntry>.unmodifiable(capped),
          startIndex: flat.length,
        ),
      );
      flat.addAll(capped);
    }

    addSection(SlashCommandSection.workflows, filteredWorkflows, workflowCap);
    addSection(SlashCommandSection.universal, filteredUniversal, universalCap);
    addSection(SlashCommandSection.skills, filteredSkills, skillCap);

    return SlashCommandCatalogResult(
      entries: List<SlashCommandEntry>.unmodifiable(flat),
      sections: List<SlashCommandSectionGroup>.unmodifiable(sections),
    );
  }

  /// Detects when the user has typed a provider-specific slash command (such as
  /// `/browser` while on Codex) that isn't supported by the active provider and
  /// recommends switching to a capable provider in-thread (Figma `06A`).
  static UnsupportedCommandNotice? detectUnsupportedCommand({
    required String rawInput,
    required AgentProviderKind providerKind,
    required String currentProviderName,
    required List<AvailableCommand> advertisedCommands,
    required List<AgentProfile> availableProfiles,
    List<PolyglotSkill> hubSkills = const [],
  }) {
    final trimmed = rawInput.trimLeft();
    if (!trimmed.startsWith('/')) return null;
    final match = RegExp(r'^/([a-zA-Z0-9_:-]+)(?:\s|$)').firstMatch(trimmed);
    if (match == null) return null;
    final cmd = match.group(1)!.toLowerCase();

    // If natively advertised (including Codex `$slug` or Grok `bundled:slug`),
    // universal, or provided by a skill in Skills Hub, it IS supported.
    if (SkillCompatibilityBridge.findNativeCommandName(
          cmd,
          advertisedCommands,
        ) !=
        null) {
      return null;
    }
    if (_universalCommands.any((c) => c.name == cmd)) return null;
    if (hubSkills.any((s) => s.slug.toLowerCase() == cmd)) return null;

    if (providerKind != AgentProviderKind.antigravity &&
        _antigravityOnlyCommands.containsKey(cmd)) {
      AgentProfile? agy;
      for (final profile in availableProfiles) {
        if (profile.providerKind == AgentProviderKind.antigravity) {
          agy = profile;
          break;
        }
      }
      if (agy == null) return null;
      final capability = _antigravityOnlyCommands[cmd]!;
      return UnsupportedCommandNotice(
        commandName: cmd,
        currentProviderName: currentProviderName,
        suggestedAgentId: agy.id,
        suggestedProviderName: agy.name,
        message:
            '$currentProviderName doesn\'t advertise /$cmd. Switch this thread to ${agy.name} to $capability?',
      );
    }
    return null;
  }

  /// Parses a leading `/command <args>` invocation from submitted text.
  static ({String command, String args})? parseLeadingSlash(String rawText) {
    final trimmed = rawText.trim();
    final m = RegExp(r'^/(\$?[a-zA-Z0-9_:-]+)(?:\s+([\s\S]*))?$').firstMatch(
      trimmed,
    );
    if (m == null) return null;
    return (command: m.group(1)!, args: (m.group(2) ?? '').trim());
  }

  static bool _isCodexAutoAppSkill(SlashCommandEntry entry) {
    final lower = entry.name.toLowerCase();
    return lower.startsWith('app-') ||
        (entry.advertisedCommand?.name.toLowerCase().startsWith(r'$app-') ??
            false);
  }

  static int _skillSortRank(SlashCommandEntry entry) {
    if (_isCodexAutoAppSkill(entry)) return 2;
    if (entry.skill != null) return 0;
    return 1;
  }

  static List<SlashCommandEntry> _rankEntries(
    List<SlashCommandEntry> items,
    String query,
  ) {
    if (query.isEmpty) return items;
    final scored = <(SlashCommandEntry, int, int)>[];
    for (var i = 0; i < items.length; i++) {
      final item = items[i];
      final score = _fuzzyScore(item, query);
      if (score > 0) scored.add((item, score, i));
    }
    scored.sort((a, b) {
      final cmp = b.$2.compareTo(a.$2);
      if (cmp != 0) return cmp;
      return a.$3.compareTo(b.$3);
    });
    return scored.map((triple) => triple.$1).toList(growable: false);
  }

  static int _fuzzyScore(SlashCommandEntry item, String q) {
    final name = item.name.toLowerCase();
    final desc = item.description.toLowerCase();
    if (name == q) return 1000;
    if (name.startsWith(q)) return 800 - (name.length - q.length).clamp(0, 100);
    if (name.contains('-$q') || name.contains('_$q')) return 650;
    if (name.contains(q)) return 520;
    if (_isSubsequence(q, name)) return 360;
    for (final kw in item.keywords) {
      final kl = kw.toLowerCase();
      if (kl.startsWith(q)) return 300;
      if (kl.contains(q)) return 240;
    }
    if (desc.contains(q)) return 180;
    return 0;
  }

  static bool _isSubsequence(String needle, String haystack) {
    var ni = 0;
    for (var hi = 0; hi < haystack.length && ni < needle.length; hi++) {
      if (haystack.codeUnitAt(hi) == needle.codeUnitAt(ni)) ni++;
    }
    return ni == needle.length;
  }

  static int _workflowSortRank(String name) => switch (name.toLowerCase()) {
    'goal' => 0,
    'plan' => 1,
    'review' => 2,
    'browser' => 3,
    'compact' => 4,
    'status' => 5,
    'mcp' => 6,
    'schedule' => 7,
    'teamwork' => 8,
    'boost' => 9,
    'grill-me' => 10,
    _ => 50,
  };

  static String _polishedWorkflowDescription(String norm, String advertised) {
    if (norm == 'plan') {
      return 'Toggle Plan mode & draft checklist (cross-provider)';
    }
    if (norm == 'goal' && advertised.trim().isEmpty) {
      return 'Run an autonomous goal loop until complete';
    }
    return advertised.trim().isNotEmpty ? advertised.trim() : 'Run /$norm';
  }

  static String _workflowFooterHint(
    String norm,
    String providerName,
    ComposerWorkflowMode? wfMode,
  ) => switch (norm) {
    'goal' =>
      'Activates Goal mode pill with autonomous loop tracking & Pause/Resume controls.',
    'plan' =>
      'Activates Plan mode pill across Antigravity & Codex, enabling live Plan checklist streaming.',
    'review' =>
      'Runs code review on current workspace changes or launches Fork & Review.',
    'compact' =>
      'Compacts the conversation history to free up context window capacity.',
    'status' =>
      'Inspects active session status, authentication, and remaining usage quota.',
    'mcp' => 'Lists or reconnects configured MCP servers on $providerName.',
    _ => wfMode != null
        ? 'Activates ${wfMode.label} pill (${wfMode.subtitle}) on $providerName.'
        : 'Runs /$norm on $providerName.',
  };
}
