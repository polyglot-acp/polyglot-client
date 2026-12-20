import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../session/skill_models.dart';

export '../session/skill_models.dart';

/// Centralized Cross-Provider Skills Hub managing canonical `~/.polyglot/skills`,
/// workspace `.agents/skills`, and opt-in read-only federation across installed
/// Antigravity, Codex, Grok, and Claude skill directories.
final class SkillsRegistry extends ChangeNotifier implements SkillCatalogPort {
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

  @override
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
  @override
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
    final slug = SkillCompatibilityBridge.normalizeSlug(rawSlug);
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
    final folderSlug = SkillCompatibilityBridge.normalizeSlug(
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
    final slug = SkillCompatibilityBridge.normalizeSlug(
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
