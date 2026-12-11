import 'dart:io';
import 'dart:isolate';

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

/// Immutable parsed `SKILL.md` metadata and instructions managed by
/// [SkillsRegistry].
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
    final norm = _normalizeSlug(stripped);
    for (final cmd in advertisedCommands) {
      final cleaned = _normalizeSlug(_stripCommandPrefix(cmd.name));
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

  static String _normalizeSlug(String raw) => raw
      .trim()
      .toLowerCase()
      .replaceAll(RegExp(r'[^a-z0-9_-]+'), '-')
      .replaceAll(RegExp(r'-{2,}'), '-')
      .replaceAll(RegExp(r'^-|-$'), '');
}

/// Centralized Cross-Provider Skills Hub managing canonical `~/.polyglot/skills`,
/// workspace `.agents/skills`, and opt-in read-only federation across installed
/// Antigravity, Codex, Grok, and Claude skill directories.
final class SkillsRegistry extends ChangeNotifier {
  SkillsRegistry({String? homeDirectoryOverride})
    : homeDirectoryOverride = homeDirectoryOverride?.trim();

  final String? homeDirectoryOverride;

  List<PolyglotSkill> _skills = const [];
  bool _loading = false;
  DateTime? _lastRefreshed;
  String? _lastWorkspacePath;
  Set<String> _disabledSourceIds = const {};
  int _refreshEpoch = 0;
  Future<List<PolyglotSkill>>? _inFlightRefresh;
  String? _inFlightWorkspacePath;
  Set<String>? _inFlightDisabledSources;
  bool _disposed = false;

  List<PolyglotSkill> get skills => _skills;
  bool get isLoading => _loading;
  DateTime? get lastRefreshed => _lastRefreshed;
  Set<String> get disabledSourceIds => _disabledSourceIds;

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  /// Resolves the user's home directory across Windows, macOS, and Linux.
  String get homeDirectory {
    final override = homeDirectoryOverride;
    if (override != null && override.isNotEmpty) return override;
    return Platform.environment['USERPROFILE'] ??
        Platform.environment['HOME'] ??
        Directory.current.path;
  }

  /// Canonical Polyglot Skills Hub directory (`~/.polyglot/skills`).
  String get canonicalHubDir => p.join(homeDirectory, '.polyglot', 'skills');

  /// Shared Open Agent Skills directory (`~/.agents/skills`).
  String get sharedAgentsSkillsDir => p.join(homeDirectory, '.agents', 'skills');

  /// Marker file written inside copied (non-symlink) native skill projections
  /// so Polyglot can safely update/prune its own mirrors without ever
  /// clobbering user-authored native skills.
  static const String managedSyncMarkerFile = '.polyglot-managed';

  /// Looks up a skill by slug (case-insensitive, tolerant of leading `/`, `$`,
  /// or provider scope prefixes like `bundled:`).
  PolyglotSkill? bySlug(String rawSlug) {
    final cleaned = rawSlug
        .trim()
        .replaceFirst(RegExp(r'^/'), '')
        .replaceFirst(RegExp(r'^\$'), '')
        .toLowerCase();
    for (final s in _skills) {
      if (s.slug.toLowerCase() == cleaned) return s;
    }
    final colonIdx = cleaned.lastIndexOf(':');
    if (colonIdx >= 0 && colonIdx + 1 < cleaned.length) {
      final shortSlug = cleaned.substring(colonIdx + 1);
      for (final s in _skills) {
        if (s.slug.toLowerCase() == shortSlug) return s;
      }
    }
    return null;
  }

  /// Scans canonical hub, workspace skills, and enabled federated provider
  /// directories on a background isolate without blocking the UI thread.
  ///
  /// Concurrent calls with identical `(workspacePath, disabledSourceIds)` share
  /// the in-flight scan unless [force] is `true`; overlapping calls with newer
  /// inputs supersede older results via an epoch counter.
  Future<List<PolyglotSkill>> refresh({
    String? workspacePath,
    Set<String>? disabledSourceIds,
    bool force = false,
  }) {
    final effectiveWorkspace = workspacePath ?? _lastWorkspacePath;
    final effectiveDisabled = disabledSourceIds != null
        ? Set<String>.unmodifiable(disabledSourceIds)
        : _disabledSourceIds;

    final existing = _inFlightRefresh;
    if (!force &&
        existing != null &&
        _inFlightWorkspacePath == effectiveWorkspace &&
        _inFlightDisabledSources != null &&
        setEquals(_inFlightDisabledSources, effectiveDisabled)) {
      return existing;
    }

    final epoch = ++_refreshEpoch;
    _lastWorkspacePath = effectiveWorkspace;
    _disabledSourceIds = effectiveDisabled;
    _inFlightWorkspacePath = effectiveWorkspace;
    _inFlightDisabledSources = effectiveDisabled;
    if (!_loading) {
      _loading = true;
      if (!_disposed) notifyListeners();
    }

    final home = homeDirectory;
    final hubDir = canonicalHubDir;
    final sharedDir = sharedAgentsSkillsDir;
    final disabledCopy = Set<String>.of(effectiveDisabled);

    final future = () async {
      try {
        final scanned = await _scanInIsolate(
          homeDirectory: home,
          canonicalHubDir: hubDir,
          sharedAgentsSkillsDir: sharedDir,
          workspacePath: effectiveWorkspace,
          disabledSources: disabledCopy,
        );
        if (epoch == _refreshEpoch) {
          _skills = List<PolyglotSkill>.unmodifiable(scanned);
          _lastRefreshed = DateTime.now();
        }
        return _skills;
      } finally {
        if (epoch == _refreshEpoch) {
          _loading = false;
          _inFlightRefresh = null;
          _inFlightWorkspacePath = null;
          _inFlightDisabledSources = null;
          if (!_disposed) notifyListeners();
        }
      }
    }();

    _inFlightRefresh = future;
    return future;
  }

  /// Scans all skill roots for [workspacePath] in a background isolate without
  /// mutating this registry's active workspace selection (used by `node.skills.list`
  /// when a remote client queries skills for a specific project folder).
  Future<List<PolyglotSkill>> scanForWorkspace(String? workspacePath) =>
      _scanInIsolate(
        homeDirectory: homeDirectory,
        canonicalHubDir: canonicalHubDir,
        sharedAgentsSkillsDir: sharedAgentsSkillsDir,
        workspacePath: workspacePath,
        disabledSources: Set<String>.of(_disabledSourceIds),
      );

  /// Runs [_scanAllRootsSync] in a background isolate from a `static` scope so
  /// the spawned closure cannot transitively capture `this` (`ChangeNotifier`
  /// listeners holding unsendable Flutter UI/Completer references).
  static Future<List<PolyglotSkill>> _scanInIsolate({
    required String homeDirectory,
    required String canonicalHubDir,
    required String sharedAgentsSkillsDir,
    required String? workspacePath,
    required Set<String> disabledSources,
  }) => Isolate.run(
    () => _scanAllRootsSync(
      homeDirectory: homeDirectory,
      canonicalHubDir: canonicalHubDir,
      sharedAgentsSkillsDir: sharedAgentsSkillsDir,
      workspacePath: workspacePath,
      disabledSources: disabledSources,
    ),
  );

  /// Copies a read-only federated or workspace skill into `~/.polyglot/skills/`
  /// (and optionally mirrors it into `~/.agents/skills/` or all enabled native
  /// provider skill directories for Stage 1 progressive-disclosure discovery).
  Future<PolyglotSkill> promoteToHub(
    PolyglotSkill skill, {
    bool alsoProjectToAgents = true,
    bool syncToNativeProviders = false,
    Set<String>? disabledSourceIds,
  }) async {
    final destDir = Directory(p.join(canonicalHubDir, skill.slug));
    await _copyDirectory(Directory(skill.directoryPath), destDir);

    if (syncToNativeProviders) {
      await syncHubSkillsToNativeDirs(
        disabledSourceIds: disabledSourceIds ?? _disabledSourceIds,
        refreshAfter: false,
      );
    } else if (alsoProjectToAgents) {
      final sharedDest = Directory(p.join(sharedAgentsSkillsDir, skill.slug));
      if (FileSystemEntity.typeSync(sharedDest.path, followLinks: false) ==
          FileSystemEntityType.notFound) {
        try {
          await _projectSingleSkill(destDir.path, sharedDest.path);
        } catch (_) {
          // Best-effort Tier 2 mirror; canonical hub copy already succeeded.
        }
      }
    }

    await refresh(force: true);
    return bySlug(skill.slug) ?? skill;
  }

  /// Creates a new reusable `SKILL.md` inside `~/.polyglot/skills/<slug>/`
  /// (or `<workspace>/.agents/skills/<slug>/` when [workspaceScoped] is true).
  Future<PolyglotSkill> createSkill({
    required String rawSlug,
    required String description,
    required String instructions,
    bool workspaceScoped = false,
    String? workspacePath,
    bool alsoProjectToAgents = true,
    bool syncToNativeProviders = false,
    Set<String>? disabledSourceIds,
  }) async {
    final slug = SkillCompatibilityBridge._normalizeSlug(rawSlug);
    if (slug.isEmpty) {
      throw const FormatException('Skill slug must contain letters or digits.');
    }
    final root = workspaceScoped &&
            workspacePath != null &&
            workspacePath.trim().isNotEmpty
        ? p.join(workspacePath, '.agents', 'skills')
        : canonicalHubDir;
    final dir = Directory(p.join(root, slug));
    await dir.create(recursive: true);

    final safeDesc = description.trim().replaceAll('\n', ' ');
    final md = StringBuffer()
      ..writeln('---')
      ..writeln('name: $slug')
      ..writeln('description: $safeDesc')
      ..writeln('---')
      ..writeln()
      ..writeln('# $slug')
      ..writeln()
      ..writeln(instructions.trim());
    final file = File(p.join(dir.path, 'SKILL.md'));
    await file.writeAsString(md.toString(), flush: true);

    if (!workspaceScoped) {
      if (syncToNativeProviders) {
        await syncHubSkillsToNativeDirs(
          disabledSourceIds: disabledSourceIds ?? _disabledSourceIds,
          refreshAfter: false,
        );
      } else if (alsoProjectToAgents) {
        try {
          final sharedDest = p.join(sharedAgentsSkillsDir, slug);
          await _projectSingleSkill(dir.path, sharedDest);
        } catch (_) {}
      }
    }

    await refresh(
      workspacePath: workspacePath ?? _lastWorkspacePath,
      force: true,
    );
    return bySlug(slug)!;
  }

  /// Projects all skills in `~/.polyglot/skills` into `~/.agents/skills` and
  /// installed, enabled native provider skill directories (`~/.gemini/antigravity/skills`,
  /// `~/.codex/skills`, `~/.grok/skills`, `~/.claude/skills`) using symlinks
  /// where supported (falling back to managed copies marked with
  /// [managedSyncMarkerFile]).
  ///
  /// Pre-existing user-authored skills in target directories are never
  /// overwritten; only Polyglot-managed links/copies are updated or pruned.
  Future<SkillSyncReport> syncHubSkillsToNativeDirs({
    Set<String>? disabledSourceIds,
    bool pruneStale = true,
    bool refreshAfter = true,
  }) async {
    final disabled = disabledSourceIds ?? _disabledSourceIds;
    final hubRoot = Directory(canonicalHubDir);
    final hubSkillDirs = <String, String>{};
    if (hubRoot.existsSync()) {
      for (final entity in hubRoot.listSync(followLinks: false)) {
        if (!_isSkillDirectoryEntity(entity)) continue;
        final skillMd = File(p.join(entity.path, 'SKILL.md'));
        if (!skillMd.existsSync()) continue;
        final slug = p.basename(entity.path);
        hubSkillDirs[slug] = entity.path;
      }
    }

    final targets = _resolveNativeSyncTargetRoots(disabled);
    var syncedCount = 0;
    var symlinkCount = 0;
    var copiedCount = 0;
    var skippedExistingCount = 0;
    var removedStaleCount = 0;

    for (final targetRoot in targets) {
      final targetDir = Directory(targetRoot);
      if (hubSkillDirs.isNotEmpty && !targetDir.existsSync()) {
        try {
          await targetDir.create(recursive: true);
        } catch (_) {
          continue;
        }
      }
      if (!targetDir.existsSync()) continue;

      for (final entry in hubSkillDirs.entries) {
        final slug = entry.key;
        final sourcePath = entry.value;
        final destPath = p.join(targetRoot, slug);
        final outcome = await _syncSingleProjection(
          sourcePath: sourcePath,
          destPath: destPath,
          hubRootPath: canonicalHubDir,
        );
        switch (outcome) {
          case _ProjectionOutcome.symlinked:
            syncedCount++;
            symlinkCount++;
          case _ProjectionOutcome.copied:
            syncedCount++;
            copiedCount++;
          case _ProjectionOutcome.skippedExisting:
            skippedExistingCount++;
        }
      }

      if (pruneStale) {
        try {
          for (final entity in targetDir.listSync(followLinks: false)) {
            final name = p.basename(entity.path);
            if (hubSkillDirs.containsKey(name)) continue;
            if (await _deleteIfPolyglotManaged(entity.path, canonicalHubDir)) {
              removedStaleCount++;
            }
          }
        } catch (_) {}
      }
    }

    if (refreshAfter) {
      await refresh(force: true);
    }

    return SkillSyncReport(
      syncedCount: syncedCount,
      symlinkCount: symlinkCount,
      copiedCount: copiedCount,
      skippedExistingCount: skippedExistingCount,
      removedStaleCount: removedStaleCount,
      targetRoots: List<String>.unmodifiable(targets),
    );
  }

  /// Removes all Polyglot-managed projections (symlinks pointing into
  /// `~/.polyglot/skills` or copies containing [managedSyncMarkerFile]) from
  /// `~/.agents/skills` and native provider skill directories without touching
  /// `~/.polyglot/skills` or any user-authored native skills.
  Future<int> removeNativeSyncProjections({bool refreshAfter = true}) async {
    var removed = 0;
    for (final root in _allPossibleNativeSyncRoots()) {
      final dir = Directory(root);
      if (!dir.existsSync()) continue;
      try {
        for (final entity in dir.listSync(followLinks: false)) {
          if (await _deleteIfPolyglotManaged(entity.path, canonicalHubDir)) {
            removed++;
          }
        }
      } catch (_) {}
    }
    if (refreshAfter) {
      await refresh(force: true);
    }
    return removed;
  }

  /// Safely deletes a user-owned skill from `~/.polyglot/skills` or
  /// `<workspace>/.agents/skills` (plus any Polyglot-managed projections in
  /// `~/.agents/skills` and native provider directories when deleting from the
  /// canonical Polyglot Hub). Never deletes read-only federated provider
  /// directories.
  Future<bool> deleteEditableSkill(PolyglotSkill skill) async {
    if (!skill.source.editable) return false;
    final dir = Directory(skill.directoryPath);
    if (!await dir.exists()) return false;
    await dir.delete(recursive: true);

    if (skill.source == SkillSource.polyglotHub) {
      final folderSlug = p.basename(skill.directoryPath);
      final candidateSlugs = <String>{skill.slug, folderSlug};
      for (final root in _allPossibleNativeSyncRoots()) {
        for (final candidate in candidateSlugs) {
          final projectedPath = p.join(root, candidate);
          final deletedManaged = await _deleteIfPolyglotManaged(
            projectedPath,
            canonicalHubDir,
          );
          if (!deletedManaged &&
              _pathsEqual(root, sharedAgentsSkillsDir) &&
              FileSystemEntity.typeSync(projectedPath, followLinks: false) ==
                  FileSystemEntityType.directory) {
            try {
              await Directory(projectedPath).delete(recursive: true);
            } catch (_) {}
          }
        }
      }
    }
    await refresh(force: true);
    return true;
  }

  /// Parses a single `SKILL.md` file into a [PolyglotSkill] (exposed for unit
  /// testing and direct inspection).
  static PolyglotSkill? parseSkillFile(
    File skillFile, {
    required SkillSource source,
  }) {
    if (!skillFile.existsSync()) return null;
    final raw = skillFile.readAsStringSync();
    final dirPath = p.dirname(skillFile.path);
    final folderSlug = SkillCompatibilityBridge._normalizeSlug(
      p.basename(dirPath),
    );

    final parsed = _splitFrontmatter(raw);
    if (_parseFrontmatterBool(
          parsed.frontmatter['disable-slash-command'] ??
              parsed.frontmatter['disable_slash_command'],
        ) ==
        true) {
      return null;
    }
    if (_parseFrontmatterBool(
          parsed.frontmatter['user-invocable'] ??
              parsed.frontmatter['user_invocable'],
        ) ==
        false) {
      return null;
    }

    final fmName = parsed.frontmatter['name']?.trim();
    final slug = SkillCompatibilityBridge._normalizeSlug(
      (fmName != null && fmName.isNotEmpty) ? fmName : folderSlug,
    );
    if (slug.isEmpty) return null;

    final name = (fmName != null && fmName.isNotEmpty) ? fmName : slug;
    var desc = parsed.frontmatter['description']?.trim() ?? '';
    if (desc.isEmpty) {
      desc = _extractFirstSummaryLine(parsed.body);
    }
    if (desc.isEmpty) {
      desc = 'Reusable skill from ${source.label}';
    }

    final tags = <String>[];
    final rawTags = parsed.frontmatter['tags'];
    if (rawTags != null && rawTags.isNotEmpty) {
      for (final token in rawTags.replaceAll('[', '').replaceAll(']', '').split(',')) {
        final clean = token.trim().replaceAll('"', '').replaceAll("'", '');
        if (clean.isNotEmpty) tags.add(clean);
      }
    }

    final rawArgHint =
        (parsed.frontmatter['argument-hint'] ??
                parsed.frontmatter['argument_hint'])
            ?.trim();
    final argHint = (rawArgHint != null && rawArgHint.isNotEmpty)
        ? rawArgHint
        : null;

    final mcpHints = _detectMcpHints(parsed.body);

    return PolyglotSkill(
      slug: slug,
      name: name,
      description: desc,
      source: source,
      directoryPath: dirPath,
      skillFilePath: skillFile.path,
      body: parsed.body,
      rawContent: raw,
      argumentHint: argHint,
      requiredMcpHints: List<String>.unmodifiable(mcpHints),
      tags: List<String>.unmodifiable(tags),
    );
  }

  static List<PolyglotSkill> _scanAllRootsSync({
    required String homeDirectory,
    required String canonicalHubDir,
    required String sharedAgentsSkillsDir,
    required String? workspacePath,
    required Set<String> disabledSources,
  }) {
    final orderedRoots = <(SkillSource, List<String>)>[
      if (workspacePath != null && workspacePath.trim().isNotEmpty)
        (SkillSource.workspace, [p.join(workspacePath, '.agents', 'skills')]),
      (SkillSource.polyglotHub, [canonicalHubDir]),
      (SkillSource.agentsShared, [sharedAgentsSkillsDir]),
      (SkillSource.antigravity, [
        p.join(homeDirectory, '.gemini', 'antigravity', 'skills'),
        p.join(homeDirectory, '.gemini', 'antigravity', 'builtin', 'skills'),
        ..._antigravityPluginSkillRoots(homeDirectory),
      ]),
      (SkillSource.codex, [
        p.join(homeDirectory, '.codex', 'skills'),
        p.join(homeDirectory, '.codex', 'skills', '.system'),
      ]),
      (SkillSource.grok, [
        p.join(homeDirectory, '.grok', 'skills'),
        p.join(homeDirectory, '.grok', 'bundled', 'skills'),
      ]),
      (SkillSource.claude, [p.join(homeDirectory, '.claude', 'skills')]),
    ];

    final bySlug = <String, PolyglotSkill>{};

    for (final (source, roots) in orderedRoots) {
      if (disabledSources.contains(source.id)) continue;
      for (final rootPath in roots) {
        final rootDir = Directory(rootPath);
        if (!rootDir.existsSync()) continue;
        try {
          for (final entity in rootDir.listSync(followLinks: false)) {
            if (!_isSkillDirectoryEntity(entity)) continue;
            final skillMd = File(p.join(entity.path, 'SKILL.md'));
            if (!skillMd.existsSync()) continue;
            final parsed = parseSkillFile(skillMd, source: source);
            if (parsed == null) continue;
            final existing = bySlug[parsed.slug];
            if (existing == null) {
              bySlug[parsed.slug] = parsed;
            } else if (existing.source != source &&
                !existing.alsoFoundIn.contains(source)) {
              bySlug[parsed.slug] = existing.copyWith(
                alsoFoundIn: List<SkillSource>.unmodifiable([
                  ...existing.alsoFoundIn,
                  source,
                ]),
              );
            }
          }
        } catch (_) {
          // Ignore unreadable or permission-restricted directories.
        }
      }
    }

    final result = bySlug.values.toList(growable: false)
      ..sort((a, b) {
        final srcCmp = a.source.index.compareTo(b.source.index);
        if (srcCmp != 0) return srcCmp;
        return a.slug.compareTo(b.slug);
      });
    return result;
  }

  static List<String> _antigravityPluginSkillRoots(String homeDirectory) {
    final pluginsRoot = Directory(
      p.join(homeDirectory, '.gemini', 'config', 'plugins'),
    );
    if (!pluginsRoot.existsSync()) return const [];
    final dirs = <String>[];
    try {
      for (final entity in pluginsRoot.listSync(followLinks: false)) {
        if (entity is Directory) {
          final skillsDir = p.join(entity.path, 'skills');
          if (Directory(skillsDir).existsSync()) {
            dirs.add(skillsDir);
          }
        }
      }
    } catch (_) {}
    return dirs;
  }

  static bool? _parseFrontmatterBool(String? raw) {
    if (raw == null) return null;
    final cleaned = raw.split('#').first.trim().toLowerCase();
    return switch (cleaned) {
      'true' || 'yes' => true,
      'false' || 'no' => false,
      _ => null,
    };
  }

  static bool _isSkillDirectoryEntity(FileSystemEntity entity) {
    if (entity is Directory) return true;
    if (entity is Link) {
      return FileSystemEntity.typeSync(entity.path) ==
          FileSystemEntityType.directory;
    }
    return false;
  }

  List<String> _allPossibleNativeSyncRoots() => <String>[
    sharedAgentsSkillsDir,
    p.join(homeDirectory, '.gemini', 'antigravity', 'skills'),
    p.join(homeDirectory, '.codex', 'skills'),
    p.join(homeDirectory, '.grok', 'skills'),
    p.join(homeDirectory, '.claude', 'skills'),
  ];

  List<String> _resolveNativeSyncTargetRoots(Set<String> disabledSources) {
    final roots = <String>[
      if (!disabledSources.contains(SkillSource.agentsShared.id))
        sharedAgentsSkillsDir,
    ];
    final providerCandidates = <(SkillSource, String, String)>[
      (
        SkillSource.antigravity,
        p.join(homeDirectory, '.gemini'),
        p.join(homeDirectory, '.gemini', 'antigravity', 'skills'),
      ),
      (
        SkillSource.codex,
        p.join(homeDirectory, '.codex'),
        p.join(homeDirectory, '.codex', 'skills'),
      ),
      (
        SkillSource.grok,
        p.join(homeDirectory, '.grok'),
        p.join(homeDirectory, '.grok', 'skills'),
      ),
      (
        SkillSource.claude,
        p.join(homeDirectory, '.claude'),
        p.join(homeDirectory, '.claude', 'skills'),
      ),
    ];
    for (final (source, parentConfigDir, skillsDir) in providerCandidates) {
      if (disabledSources.contains(source.id)) continue;
      if (Directory(parentConfigDir).existsSync()) {
        roots.add(skillsDir);
      }
    }
    return roots;
  }

  static String _normalizeFsPath(String rawPath) {
    final normalized = p.normalize(p.absolute(rawPath));
    return Platform.isWindows ? normalized.toLowerCase() : normalized;
  }

  static bool _pathsEqual(String a, String b) =>
      _normalizeFsPath(a) == _normalizeFsPath(b);

  static bool _isPathInsideDir(String targetPath, String parentDir) {
    final normTarget = _normalizeFsPath(targetPath);
    final normParent = _normalizeFsPath(parentDir);
    if (normTarget == normParent) return true;
    final prefix = normParent.endsWith(p.separator)
        ? normParent
        : '$normParent${p.separator}';
    return normTarget.startsWith(prefix);
  }

  static String? _resolveLinkTargetAbsolute(String linkPath) {
    try {
      final rawTarget = Link(linkPath).targetSync();
      return p.isAbsolute(rawTarget)
          ? p.normalize(rawTarget)
          : p.normalize(p.join(p.dirname(linkPath), rawTarget));
    } catch (_) {
      return null;
    }
  }

  static Future<_ProjectionOutcome> _projectSingleSkill(
    String sourcePath,
    String destPath,
  ) async {
    try {
      await Directory(p.dirname(destPath)).create(recursive: true);
      await Link(destPath).create(sourcePath);
      return _ProjectionOutcome.symlinked;
    } on FileSystemException {
      await _copyManagedDirectory(sourcePath, destPath);
      return _ProjectionOutcome.copied;
    }
  }

  static Future<void> _copyManagedDirectory(
    String sourcePath,
    String destPath,
  ) async {
    final destDir = Directory(destPath);
    if (await destDir.exists()) {
      await destDir.delete(recursive: true);
    }
    await _copyDirectory(Directory(sourcePath), destDir);
    await File(p.join(destPath, managedSyncMarkerFile))
        .writeAsString('$sourcePath\n', flush: true);
  }

  static Future<_ProjectionOutcome> _syncSingleProjection({
    required String sourcePath,
    required String destPath,
    required String hubRootPath,
  }) async {
    final existingType = FileSystemEntity.typeSync(destPath, followLinks: false);
    if (existingType == FileSystemEntityType.notFound) {
      return _projectSingleSkill(sourcePath, destPath);
    }
    if (existingType == FileSystemEntityType.link) {
      final resolvedTarget = _resolveLinkTargetAbsolute(destPath);
      if (resolvedTarget != null && _pathsEqual(resolvedTarget, sourcePath)) {
        return _ProjectionOutcome.symlinked;
      }
      if (resolvedTarget != null &&
          _isPathInsideDir(resolvedTarget, hubRootPath)) {
        try {
          await Link(destPath).delete();
        } catch (_) {}
        return _projectSingleSkill(sourcePath, destPath);
      }
      return _ProjectionOutcome.skippedExisting;
    }
    if (existingType == FileSystemEntityType.directory) {
      final marker = File(p.join(destPath, managedSyncMarkerFile));
      if (marker.existsSync()) {
        await _copyManagedDirectory(sourcePath, destPath);
        return _ProjectionOutcome.copied;
      }
      return _ProjectionOutcome.skippedExisting;
    }
    return _ProjectionOutcome.skippedExisting;
  }

  static Future<bool> _deleteIfPolyglotManaged(
    String entityPath,
    String hubRootPath,
  ) async {
    final type = FileSystemEntity.typeSync(entityPath, followLinks: false);
    if (type == FileSystemEntityType.link) {
      final resolvedTarget = _resolveLinkTargetAbsolute(entityPath);
      if (resolvedTarget != null &&
          _isPathInsideDir(resolvedTarget, hubRootPath)) {
        try {
          await Link(entityPath).delete();
          return true;
        } catch (_) {
          return false;
        }
      }
      return false;
    }
    if (type == FileSystemEntityType.directory) {
      final marker = File(p.join(entityPath, managedSyncMarkerFile));
      if (marker.existsSync()) {
        try {
          await Directory(entityPath).delete(recursive: true);
          return true;
        } catch (_) {
          return false;
        }
      }
    }
    return false;
  }

  static Future<void> _copyDirectory(Directory source, Directory dest) async {
    if (!await source.exists()) return;
    await dest.create(recursive: true);
    await for (final entity in source.list(followLinks: false)) {
      final name = p.basename(entity.path);
      if (name == managedSyncMarkerFile) continue;
      if (entity is File) {
        await entity.copy(p.join(dest.path, name));
      } else if (entity is Directory) {
        await _copyDirectory(entity, Directory(p.join(dest.path, name)));
      }
    }
  }

  static ({Map<String, String> frontmatter, String body}) _splitFrontmatter(
    String raw,
  ) {
    final normalized = raw.replaceAll('\r\n', '\n');
    if (!normalized.startsWith('---\n')) {
      return (frontmatter: const {}, body: normalized);
    }
    final closeIdx = normalized.indexOf('\n---', 4);
    if (closeIdx < 0) {
      return (frontmatter: const {}, body: normalized);
    }
    final fmBlock = normalized.substring(4, closeIdx);
    var bodyStart = closeIdx + 4;
    if (bodyStart < normalized.length && normalized[bodyStart] == '\n') {
      bodyStart++;
    }
    final body = normalized.substring(bodyStart).trimLeft();

    final map = <String, String>{};
    String? currentKey;
    final currentVal = StringBuffer();

    void flushKey() {
      if (currentKey != null) {
        map[currentKey!] = currentVal
            .toString()
            .trim()
            .replaceAll(RegExp(r'^["\x27]|["\x27]$'), '');
        currentKey = null;
        currentVal.clear();
      }
    }

    for (final line in fmBlock.split('\n')) {
      final kv = RegExp(r'^([A-Za-z0-9_-]+):\s*(.*)$').firstMatch(line);
      if (kv != null) {
        flushKey();
        currentKey = kv.group(1)!.toLowerCase();
        final v = kv.group(2)!.trim();
        if (v != '|' && v != '>' && v != '|-' && v != '>-') {
          currentVal.write(v);
        }
      } else if (currentKey != null &&
          (line.startsWith('  ') || line.startsWith('\t'))) {
        if (currentVal.isNotEmpty) currentVal.write(' ');
        currentVal.write(line.trim());
      }
    }
    flushKey();
    return (frontmatter: map, body: body);
  }

  static String _extractFirstSummaryLine(String body) {
    for (final line in body.split('\n')) {
      final trimmed = line.trim();
      if (trimmed.isEmpty ||
          trimmed.startsWith('#') ||
          trimmed.startsWith('```') ||
          trimmed.startsWith('---')) {
        continue;
      }
      return trimmed.length > 140 ? '${trimmed.substring(0, 137)}…' : trimmed;
    }
    return '';
  }

  static List<String> _detectMcpHints(String body) {
    final hints = <String>{};
    for (final m in RegExp(r'\b(mcp_[a-z0-9_-]+)\b', caseSensitive: false)
        .allMatches(body)) {
      hints.add(m.group(1)!);
    }
    final lower = body.toLowerCase();
    if (lower.contains('chrome devtools mcp') ||
        lower.contains('chrome-devtools')) {
      hints.add('chrome-devtools MCP');
    }
    if (lower.contains('figma mcp') || lower.contains('use_figma')) {
      hints.add('Figma MCP');
    }
    if (lower.contains('dart mcp') || lower.contains('flutter_driver_command')) {
      hints.add('Dart/Flutter MCP');
    }
    return hints.take(4).toList(growable: false);
  }
}

enum _ProjectionOutcome { symlinked, copied, skippedExisting }
