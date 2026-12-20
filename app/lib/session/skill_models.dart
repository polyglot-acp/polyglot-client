import 'package:acp/acp.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../agents/agent_profile.dart';

/// Origin source where a [PolyglotSkill] was discovered.
enum SkillSource {
  workspace(
    'workspace',
    'Workspace',
    'Workspace',
    '.agents/skills',
    editable: true,
  ),
  polyglotHub(
    'polyglot',
    'Polyglot Hub',
    'Hub',
    '~/.polyglot/skills',
    editable: true,
  ),
  agentsShared(
    'agents',
    'Shared (.agents)',
    'Shared',
    '~/.agents/skills',
    editable: false,
  ),
  antigravity(
    'antigravity',
    'Antigravity',
    'Antigravity',
    '~/.gemini/.../skills',
    editable: false,
  ),
  codex('codex', 'Codex', 'Codex', '~/.codex/skills', editable: false),
  grok('grok', 'Grok', 'Grok', '~/.grok/skills', editable: false),
  claude('claude', 'Claude', 'Claude', '~/.claude/skills', editable: false);

  const SkillSource(
    this.id,
    this.label,
    this.badgeLabel,
    this.pathHint, {
    required this.editable,
  });

  final String id;
  final String label;
  final String badgeLabel;
  final String pathHint;
  final bool editable;

  /// Whether a skill discovered in this source is natively discoverable by
  /// [providerKind] without cross-provider Compat injection.
  bool isNativeToProvider(AgentProviderKind providerKind) => switch (this) {
    SkillSource.antigravity => providerKind == AgentProviderKind.antigravity,
    SkillSource.codex => providerKind == AgentProviderKind.codex,
    SkillSource.grok => providerKind == AgentProviderKind.grok,
    SkillSource.workspace || SkillSource.agentsShared =>
      providerKind == AgentProviderKind.antigravity ||
          providerKind == AgentProviderKind.codex ||
          providerKind == AgentProviderKind.grok,
    SkillSource.polyglotHub || SkillSource.claude => false,
  };

  static SkillSource? fromId(String id) {
    for (final s in values) {
      if (s.id == id) return s;
    }
    return null;
  }
}

/// Execution tier selected by [SkillCompatibilityBridge] when invoking a skill
/// on a target ACP provider.
enum SkillCompatTier {
  /// Provider natively advertises `/<slug>` or `/$<slug>` — pass through as-is.
  nativePassThrough,

  /// Projected into `.agents/skills` (Tier 2) and natively discoverable.
  workspaceProjected,

  /// Provider does not natively advertise the skill — Polyglot injects the
  /// parsed `SKILL.md` with rewritten absolute asset paths + MCP notice.
  embeddedCompat,
}

/// Immutable parsed `SKILL.md` metadata and instructions.
///
/// Origin: Cross-Provider Skills Hub / ADR 0010 (Phase 1 — located in `session/`
/// so slash-command cataloging and session prompt dispatch stay free of upward
/// imports into `services/`).
@immutable
final class PolyglotSkill {
  const PolyglotSkill({
    required this.slug,
    required this.name,
    required this.description,
    required this.source,
    required this.directoryPath,
    required this.skillFilePath,
    required this.body,
    required this.rawContent,
    this.argumentHint,
    this.requiredMcpHints = const [],
    this.tags = const [],
    this.alsoFoundIn = const [],
  });

  final String slug;
  final String name;
  final String description;
  final SkillSource source;
  final String directoryPath;
  final String skillFilePath;
  final String body;
  final String rawContent;
  final String? argumentHint;
  final List<String> requiredMcpHints;
  final List<String> tags;
  final List<SkillSource> alsoFoundIn;

  bool get isInCanonicalHub =>
      source == SkillSource.polyglotHub ||
      alsoFoundIn.contains(SkillSource.polyglotHub);

  bool get isWorkspaceSkill => source == SkillSource.workspace;

  /// Whether this skill already lives in a directory natively discovered by
  /// [providerKind] (either as its primary [source] or in [alsoFoundIn]).
  bool isNativeToProvider(AgentProviderKind providerKind) =>
      source.isNativeToProvider(providerKind) ||
      alsoFoundIn.any((s) => s.isNativeToProvider(providerKind));

  PolyglotSkill copyWith({List<SkillSource>? alsoFoundIn}) => PolyglotSkill(
    slug: slug,
    name: name,
    description: description,
    source: source,
    directoryPath: directoryPath,
    skillFilePath: skillFilePath,
    body: body,
    rawContent: rawContent,
    argumentHint: argumentHint,
    requiredMcpHints: requiredMcpHints,
    tags: tags,
    alsoFoundIn: alsoFoundIn ?? this.alsoFoundIn,
  );
}

/// Narrow skill lookup port consumed by `SessionController` and `SessionManager`.
///
/// Origin: ADR 0010 (Phase 1).
/// Callers: `session/session_controller.dart`.
/// Callees (implementations): `SkillsRegistry` in `services/skills_registry.dart`.
abstract interface class SkillCatalogPort {
  List<PolyglotSkill> get skills;
  PolyglotSkill? bySlug(String slug);
}

/// Summary of projecting `~/.polyglot/skills` into native provider directories
/// for Stage 1 progressive-disclosure auto-discovery.
@immutable
final class SkillSyncReport {
  const SkillSyncReport({
    required this.syncedCount,
    required this.symlinkCount,
    required this.copiedCount,
    required this.skippedExistingCount,
    required this.removedStaleCount,
    required this.targetRoots,
  });

  final int syncedCount;
  final int symlinkCount;
  final int copiedCount;
  final int skippedExistingCount;
  final int removedStaleCount;
  final List<String> targetRoots;
}

/// Concrete routing plan produced by [SkillCompatibilityBridge] for running a
/// [PolyglotSkill] on the active provider.
@immutable
final class SkillInvocationPlan {
  const SkillInvocationPlan({
    required this.tier,
    required this.skill,
    required this.wirePrompt,
    required this.displayPrompt,
    this.compatNotice,
  });

  final SkillCompatTier tier;
  final PolyglotSkill skill;
  final String wirePrompt;
  final String displayPrompt;
  final String? compatNotice;
}

/// Pure-Dart 3-tier cross-provider skill compatibility layer.
///
/// - **Tier 1 (Native Pass-Through):** If the active provider advertises the
///   skill natively (`/<slug>` on Antigravity/Grok, `/$<slug>` on Codex),
///   forwards the native slash token verbatim.
/// - **Tier 2 (Canonical Projection):** Skills promoted into `~/.polyglot/skills`
///   and `~/.agents/skills` are automatically discovered by Open Agent Skills
///   compatible runtimes.
/// - **Tier 3 (Universal Embedded Injection):** When the active provider does
///   not advertise the skill natively, rewrites relative `references/` /
///   `scripts/` / `assets/` paths inside `SKILL.md` to absolute on-disk paths,
///   surfaces a gentle non-blocking notice if provider-specific MCP servers are
///   referenced, and injects structured `<polyglot_skill>` instructions ahead of
///   the user's task.
abstract final class SkillCompatibilityBridge {
  static final RegExp _argumentsPlaceholderPattern = RegExp(
    r'\$\{?ARGUMENTS\}?',
  );

  static String _stripCommandPrefix(String raw) {
    var s = raw.trim().toLowerCase();
    if (s.startsWith('/')) s = s.substring(1);
    if (s.startsWith(r'$')) s = s.substring(1);
    final colonIdx = s.lastIndexOf(':');
    if (colonIdx >= 0 && colonIdx + 1 < s.length) {
      s = s.substring(colonIdx + 1);
    }
    return s;
  }

  /// Finds the exact advertised command name if [advertisedCommands] already
  /// includes [slug] natively (matching `slug`, `$slug`, or `<scope>:slug`
  /// such as Grok's `bundled:build-with-ai`).
  static String? findNativeCommandName(
    String slug,
    List<AvailableCommand> advertisedCommands,
  ) {
    final trimmed = slug.trim().toLowerCase().replaceFirst(RegExp(r'^/'), '');
    final stripped = _stripCommandPrefix(trimmed);

    // 1. Exact command name match (ignoring leading `$`).
    final withoutDollar = trimmed.startsWith(r'$')
        ? trimmed.substring(1)
        : trimmed;
    for (final cmd in advertisedCommands) {
      final lowerCmd = cmd.name.trim().toLowerCase();
      final strippedDollar = lowerCmd.startsWith(r'$')
          ? lowerCmd.substring(1)
          : lowerCmd;
      if (strippedDollar == withoutDollar) return cmd.name;
    }

    // 2. Scoped suffix match (e.g. `build-with-ai` -> `bundled:build-with-ai`).
    for (final cmd in advertisedCommands) {
      if (_stripCommandPrefix(cmd.name) == stripped) return cmd.name;
    }

    // 3. Normalized slug match on stripped suffix.
    final norm = normalizeSlug(stripped);
    for (final cmd in advertisedCommands) {
      final cleaned = normalizeSlug(_stripCommandPrefix(cmd.name));
      if (cleaned == norm) return cmd.name;
    }
    return null;
  }

  /// Resolves how to invoke [skill] with optional [userArgs] on the current
  /// provider (`providerKind` + `advertisedCommands`).
  static SkillInvocationPlan buildInvocation({
    required PolyglotSkill skill,
    required String userArgs,
    required AgentProviderKind providerKind,
    required List<AvailableCommand> advertisedCommands,
  }) {
    final trimmedArgs = userArgs.trim();
    final display = trimmedArgs.isEmpty
        ? '/${skill.slug}'
        : '/${skill.slug} $trimmedArgs';

    // Tier 1: Native pass-through if the active provider advertises this skill.
    final nativeCmd = findNativeCommandName(skill.slug, advertisedCommands);
    if (nativeCmd != null) {
      final wire = trimmedArgs.isEmpty ? '/$nativeCmd' : '/$nativeCmd $trimmedArgs';
      return SkillInvocationPlan(
        tier: SkillCompatTier.nativePassThrough,
        skill: skill,
        wirePrompt: wire,
        displayPrompt: display,
      );
    }

    // Tier 3: Universal embedded SKILL.md injection with rewritten local paths
    // and `$ARGUMENTS` substitution.
    final rewrittenBody = rewriteRelativeSkillPaths(
      skill.body,
      skill.directoryPath,
    );
    final hasArgumentsPlaceholder = _argumentsPlaceholderPattern.hasMatch(
      rewrittenBody,
    );
    final effectiveBody = hasArgumentsPlaceholder
        ? rewrittenBody.replaceAllMapped(
            _argumentsPlaceholderPattern,
            (_) => trimmedArgs,
          )
        : rewrittenBody;

    final noticeParts = <String>[
      if (skill.isNativeToProvider(providerKind))
        'Running ${skill.source.label} skill "${skill.name}".'
      else
        'Running ${skill.source.label} skill "${skill.name}" via Polyglot Compat Layer.',
    ];
    if (skill.requiredMcpHints.isNotEmpty) {
      noticeParts.add(
        'Note: this skill references external tools/MCP (${skill.requiredMcpHints.join(', ')}); '
        'if unavailable on this provider, adapt using local shell/file tools.',
      );
    }
    final compatNotice = noticeParts.join(' ');

    final wireBuf = StringBuffer()
      ..writeln(
        '<polyglot_skill name="${skill.slug}" source="${skill.source.id}" '
        'directory="${skill.directoryPath.replaceAll('\\', '/')}">',
      )
      ..writeln(
        'Apply the following reusable skill instructions accurately to the user request below.',
      );
    if (skill.requiredMcpHints.isNotEmpty) {
      wireBuf.writeln(
        'Compatibility note: if referenced MCP tools (${skill.requiredMcpHints.join(', ')}) '
        'are not connected in this runtime, fall back gracefully to available workspace tools '
        'and mention any skipped capability concisely.',
      );
    }
    wireBuf
      ..writeln()
      ..writeln(effectiveBody.trim())
      ..writeln('</polyglot_skill>')
      ..writeln();

    if (hasArgumentsPlaceholder && trimmedArgs.isNotEmpty) {
      wireBuf.write(
        'Execute the "${skill.name}" skill instructions above.',
      );
    } else if (trimmedArgs.isNotEmpty) {
      wireBuf.write(trimmedArgs);
    } else {
      wireBuf.write(
        'Follow the "${skill.name}" skill instructions for the current workspace context.',
      );
    }

    return SkillInvocationPlan(
      tier: SkillCompatTier.embeddedCompat,
      skill: skill,
      wirePrompt: wireBuf.toString().trim(),
      displayPrompt: display,
      compatNotice: compatNotice,
    );
  }

  static final RegExp _uriSchemePattern = RegExp(
    r'^[a-zA-Z][a-zA-Z0-9+.-]*:',
  );
  static final RegExp _relativeSkillPathPattern = RegExp(
    r'^(?:\.\.?/|(?:references|scripts|assets|templates|examples|docs)/)',
    caseSensitive: false,
  );

  /// Rewrites relative Markdown & inline references (`../<sibling>/...`,
  /// `./docs/...`, `./<file>`, and `references/|scripts/|assets/|templates/|
  /// examples/|docs/` with either `/` or Windows `\` separators) inside a
  /// `SKILL.md` body to normalized absolute paths so any provider can locate
  /// sibling skill files regardless of `cwd`. Preserves `#anchor` fragments and
  /// leaves URI schemes (`http:`, `https:`, `sidecar:`, `customization:`,
  /// `data:`, etc.) untouched.
  static String rewriteRelativeSkillPaths(String body, String skillDir) {
    // 1. Markdown links: [label](references/foo.md#sec) or [label](..\sibling\doc.md)
    var out = body.replaceAllMapped(
      RegExp(r'\]\(\s*([^)\s]+)(\s+[^)]*)?\)'),
      (m) {
        final rawTarget = m.group(1)!;
        final trailing = m.group(2) ?? '';
        final resolved = _resolveRelativeSkillPath(rawTarget, skillDir);
        if (resolved == null) return m.group(0)!;
        return ']($resolved$trailing)';
      },
    );
    // 2. Inline backtick code paths: `scripts/check.sh`, `.\docs\guide.md#api`,
    //    `../sibling/SKILL.md` (strictly single-backtick tokens, never fences).
    out = out.replaceAllMapped(
      RegExp(r'(?<!`)`([^`\s\r\n]+)`(?!`)'),
      (m) {
        final rawTarget = m.group(1)!;
        final resolved = _resolveRelativeSkillPath(rawTarget, skillDir);
        if (resolved == null) return m.group(0)!;
        return '`$resolved`';
      },
    );
    return out;
  }

  static String? _resolveRelativeSkillPath(String rawTarget, String skillDir) {
    if (rawTarget.isEmpty) return null;
    final hashIdx = rawTarget.indexOf('#');
    final pathPart = hashIdx >= 0 ? rawTarget.substring(0, hashIdx) : rawTarget;
    final fragment = hashIdx >= 0 ? rawTarget.substring(hashIdx) : '';
    if (pathPart.isEmpty) return null;
    if (pathPart.startsWith('/') ||
        pathPart.startsWith(r'\') ||
        pathPart.startsWith('~/') ||
        pathPart.startsWith(r'~\') ||
        _uriSchemePattern.hasMatch(pathPart)) {
      return null;
    }
    final slashPath = pathPart.replaceAll('\\', '/');
    if (!_relativeSkillPathPattern.hasMatch(slashPath)) {
      return null;
    }
    if (slashPath == './' || slashPath == '../') return null;
    final normalizedBase = skillDir.replaceAll('\\', '/');
    final resolved = p.posix.normalize(p.posix.join(normalizedBase, slashPath));
    return '$resolved$fragment';
  }

  static String normalizeSlug(String raw) => raw
      .trim()
      .toLowerCase()
      .replaceAll(RegExp(r'[^a-z0-9_-]+'), '-')
      .replaceAll(RegExp(r'-{2,}'), '-')
      .replaceAll(RegExp(r'^-|-$'), '');
}
