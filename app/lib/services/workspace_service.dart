import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../infra/app_paths.dart';
import '../infra/git_worktree_inspector.dart';
import 'app_settings.dart';

/// Error thrown when validating or mutating a project or workspace fails.
final class WorkspaceFolderException implements Exception {
  const WorkspaceFolderException(this.message, {this.statusCode = 400});

  final String message;
  final int statusCode;

  @override
  String toString() => 'WorkspaceFolderException($statusCode): $message';
}

/// Result returned by [WorkspaceService.addProjectFolder].
final class ProjectFolderMutationResult {
  const ProjectFolderMutationResult({
    required this.folder,
    required this.createdOnDisk,
    required this.alreadyRegistered,
    this.linkedToExistingProject = false,
  });

  final ProjectRecord folder;
  final bool createdOnDisk;
  final bool alreadyRegistered;

  /// `true` when the supplied path was recognized as a Git worktree of an
  /// already-registered [ProjectRecord] and linked under it instead of
  /// creating a duplicate top-level project.
  final bool linkedToExistingProject;
}

/// Display metadata for a workspace directory.
final class WorkspaceEntry {
  const WorkspaceEntry({required this.path, required this.displayName});

  factory WorkspaceEntry.fromPath(String rawPath) {
    final normalized = p.normalize(rawPath);
    final base = p.basename(normalized);
    return WorkspaceEntry(
      path: normalized,
      displayName: base.isNotEmpty ? base : normalized,
    );
  }

  final String path;
  final String displayName;
}

/// Manages active workspace selection, decoupled logical [ProjectRecord]s,
/// live Git worktree discovery, and recent workspace history.
final class WorkspaceService extends ChangeNotifier {
  WorkspaceService({
    required this._settingsService,
    this.maxRecentCount = 10,
    GitWorktreeInspector? worktreeInspector,
    DateTime Function()? clock,
  }) : _worktreeInspector = worktreeInspector ?? const GitWorktreeInspector(),
       _clock = clock ?? DateTime.now,
       _activeWorkspacePath = _settingsService.settings.defaultWorkspace {
    _settingsService.addListener(_syncFromSettings);
  }

  final SettingsService _settingsService;
  final int maxRecentCount;
  final GitWorktreeInspector _worktreeInspector;
  final DateTime Function() _clock;
  String? _activeWorkspacePath;
  bool _explicitlyCleared = false;
  int _idCounter = 0;

  /// Cached live Git worktree listings keyed by [ProjectRecord.id].
  final Map<String, List<GitWorktreeEntry>> _worktreeCache =
      <String, List<GitWorktreeEntry>>{};

  /// Currently selected workspace directory path, or `null` for folderless chat.
  String? get activeWorkspacePath => _explicitlyCleared
      ? null
      : (_activeWorkspacePath ?? _settingsService.settings.defaultWorkspace);

  /// Canonical list of logical projects (pinned first, preserving order).
  List<ProjectRecord> get projects => projectFolders;

  /// Persistent project list shown in the sidebar `Projects` section
  /// (pinned projects first, preserving relative order within each group).
  List<ProjectRecord> get projectFolders {
    final raw = _settingsService.settings.projectFolders;
    if (raw.isEmpty) return const <ProjectRecord>[];
    final pinned = <ProjectRecord>[];
    final regular = <ProjectRecord>[];
    for (final folder in raw) {
      if (folder.pinned) {
        pinned.add(folder);
      } else {
        regular.add(folder);
      }
    }
    return List<ProjectRecord>.unmodifiable(<ProjectRecord>[
      ...pinned,
      ...regular,
    ]);
  }

  /// Normalizes a user- or API-supplied directory path, expanding a leading `~`.
  static String normalizePath(
    String rawPath, {
    Map<String, String>? environment,
  }) {
    final trimmed = rawPath.trim();
    if (trimmed.isEmpty) return '';
    if (trimmed == '~' || trimmed.startsWith('~/') || trimmed.startsWith(r'~\')) {
      final home = AppPaths.userHomeDir(environment: environment);
      if (home != null && home.isNotEmpty) {
        final suffix = trimmed.length > 1 ? trimmed.substring(2) : '';
        return suffix.isEmpty ? p.normalize(home) : p.normalize(p.join(home, suffix));
      }
    }
    return p.normalize(trimmed);
  }

  /// Returns whether two directory paths refer to the same location.
  static bool samePath(String a, String b) => _samePath(a, b);

  /// Looks up a registered project by its [id].
  ProjectRecord? findProjectById(String id) {
    final trimmed = id.trim();
    if (trimmed.isEmpty) return null;
    for (final project in _settingsService.settings.projectFolders) {
      if (project.id == trimmed) return project;
    }
    return null;
  }

  /// Looks up a registered project whose primary [ProjectRecord.rootPath]
  /// matches [rawPath].
  ProjectRecord? findProjectByPath(String rawPath) {
    final normalized = normalizePath(rawPath);
    if (normalized.isEmpty) return null;
    for (final project in _settingsService.settings.projectFolders) {
      if (_samePath(project.rootPath, normalized)) return project;
    }
    return null;
  }

  /// Resolves the owning logical [ProjectRecord] for any concrete workspace
  /// directory (primary root, explicitly linked folder, discovered Git
  /// worktree, or any worktree sharing the same Git `commonDir`).
  ProjectRecord? resolveProjectForWorkspace(String rawWorkspacePath) {
    final normalized = normalizePath(rawWorkspacePath);
    if (normalized.isEmpty) return null;

    final all = _settingsService.settings.projectFolders;
    if (all.isEmpty) return null;

    // 1. Exact match against project rootPath or explicit extraWorkspacePaths.
    for (final project in all) {
      if (_samePath(project.rootPath, normalized)) return project;
      for (final extra in project.extraWorkspacePaths) {
        if (_samePath(extra, normalized)) return project;
      }
    }

    // 2. Exact match against cached discovered Git worktrees.
    for (final project in all) {
      final cached = _worktreeCache[project.id];
      if (cached == null) continue;
      for (final wt in cached) {
        if (_samePath(wt.path, normalized)) return project;
      }
    }

    // 3. Fast synchronous `.git` common-dir resolution (zero subprocess spawn).
    final targetCommonDir = GitWorktreeInspector.resolveGitCommonDirSync(
      normalized,
    );
    if (targetCommonDir != null) {
      for (final project in all) {
        final projectCommon =
            project.gitCommonDir ??
            GitWorktreeInspector.resolveGitCommonDirSync(project.rootPath);
        if (projectCommon != null && _samePath(projectCommon, targetCommonDir)) {
          return project;
        }
      }
    }
    return null;
  }

  /// Returns cached workspace/worktree metadata for [rawWorkspacePath],
  /// falling back to fast synchronous `.git/HEAD` inspection when uncached.
  GitWorktreeEntry? resolveWorkspaceInfo(String rawWorkspacePath) {
    final normalized = normalizePath(rawWorkspacePath);
    if (normalized.isEmpty) return null;

    for (final list in _worktreeCache.values) {
      for (final entry in list) {
        if (_samePath(entry.path, normalized)) return entry;
      }
    }

    final project = resolveProjectForWorkspace(normalized);
    final isMain = project != null && _samePath(project.rootPath, normalized);
    final commonDir = GitWorktreeInspector.resolveGitCommonDirSync(normalized);
    final branch = commonDir != null
        ? GitWorktreeInspector.resolveHeadBranchSync(normalized)
        : null;
    if (commonDir != null) {
      return GitWorktreeEntry(
        path: normalized,
        kind: isMain ? WorkspaceKind.main : WorkspaceKind.worktree,
        branch: branch,
        existsOnDisk: Directory(normalized).existsSync(),
      );
    }
    if (project != null) {
      return GitWorktreeEntry(
        path: normalized,
        kind: isMain ? WorkspaceKind.main : WorkspaceKind.linkedFolder,
        existsOnDisk: Directory(normalized).existsSync(),
      );
    }
    return null;
  }

  /// Returns the known concrete workspaces (primary checkout, discovered Git
  /// worktrees, and explicitly linked folders) for [projectId].
  List<GitWorktreeEntry> workspacesForProject(String projectId) {
    final project = findProjectById(projectId);
    if (project == null) return const <GitWorktreeEntry>[];

    final out = <GitWorktreeEntry>[];
    bool hasPath(String path) => out.any((e) => _samePath(e.path, path));

    final cached = _worktreeCache[project.id];
    if (cached != null && cached.isNotEmpty) {
      for (final entry in cached) {
        if (!hasPath(entry.path)) out.add(entry);
      }
    } else {
      out.add(
        GitWorktreeEntry(
          path: project.rootPath,
          kind: WorkspaceKind.main,
          branch: GitWorktreeInspector.resolveHeadBranchSync(project.rootPath),
          existsOnDisk: Directory(project.rootPath).existsSync(),
        ),
      );
    }

    for (final extra in project.extraWorkspacePaths) {
      if (hasPath(extra)) continue;
      final extraCommon = GitWorktreeInspector.resolveGitCommonDirSync(extra);
      final projectCommon =
          project.gitCommonDir ??
          GitWorktreeInspector.resolveGitCommonDirSync(project.rootPath);
      final isWorktree =
          extraCommon != null &&
          projectCommon != null &&
          _samePath(extraCommon, projectCommon);
      out.add(
        GitWorktreeEntry(
          path: extra,
          kind: isWorktree ? WorkspaceKind.worktree : WorkspaceKind.linkedFolder,
          branch: isWorktree
              ? GitWorktreeInspector.resolveHeadBranchSync(extra)
              : null,
          existsOnDisk: Directory(extra).existsSync(),
        ),
      );
    }

    return List<GitWorktreeEntry>.unmodifiable(out);
  }

  /// Refreshes live Git worktrees for [idOrPath], backfilling `gitCommonDir`
  /// when newly discovered, and returns the combined workspace list.
  Future<List<GitWorktreeEntry>> refreshProjectWorktrees(
    String idOrPath,
  ) async {
    final project =
        findProjectById(idOrPath) ?? resolveProjectForWorkspace(idOrPath);
    if (project == null) return const <GitWorktreeEntry>[];

    final discovered = await _worktreeInspector.listWorktrees(project.rootPath);
    _worktreeCache[project.id] = discovered;

    final detectedCommon = GitWorktreeInspector.resolveGitCommonDirSync(
      project.rootPath,
    );
    if (detectedCommon != null &&
        (project.gitCommonDir == null ||
            !_samePath(project.gitCommonDir!, detectedCommon))) {
      await _settingsService.update((current) {
        final updated = current.projectFolders
            .map(
              (f) => f.id == project.id
                  ? f.copyWith(gitCommonDir: detectedCommon)
                  : f,
            )
            .toList(growable: false);
        return current.copyWith(
          projectFolders: List<ProjectRecord>.unmodifiable(updated),
        );
      });
    } else {
      notifyListeners();
    }

    return workspacesForProject(project.id);
  }

  /// Refreshes live Git worktrees for all registered projects.
  Future<void> refreshAllProjectWorktrees() async {
    final snapshot = List<ProjectRecord>.of(
      _settingsService.settings.projectFolders,
    );
    for (final project in snapshot) {
      await refreshProjectWorktrees(project.id);
    }
  }

  /// Clears the active workspace selection so the next session runs without a folder.
  void clearActiveWorkspace() {
    if (_activeWorkspacePath == null && _explicitlyCleared) return;
    _activeWorkspacePath = null;
    _explicitlyCleared = true;
    notifyListeners();
  }

  /// Most recently used workspaces, capped to [limit] (default 3 for M1 empty state).
  /// Registered projects are included first with their custom display names.
  List<WorkspaceEntry> recentWorkspaces({int limit = 3}) {
    final out = <WorkspaceEntry>[];
    bool alreadyAdded(String path) =>
        out.any((entry) => _samePath(entry.path, path));

    for (final folder in projectFolders) {
      if (out.length >= limit) break;
      if (!alreadyAdded(folder.rootPath)) {
        out.add(
          WorkspaceEntry(path: folder.rootPath, displayName: folder.displayName),
        );
      }
    }
    for (final raw in _settingsService.settings.recentWorkspaces) {
      if (out.length >= limit) break;
      if (!alreadyAdded(raw)) {
        out.add(WorkspaceEntry.fromPath(raw));
      }
    }
    return List<WorkspaceEntry>.unmodifiable(out);
  }

  /// Checks whether [path] refers to an existing directory on disk.
  Future<bool> exists(String path) => Directory(normalizePath(path)).exists();

  /// Registers [rawPath] in Polyglot's persistent `Projects` list.
  ///
  /// When [createIfMissing] is `true`, creates the directory (and any missing
  /// parent directories) on disk if it does not already exist. When [rawPath]
  /// is a Git worktree belonging to an already-registered project, attaches it
  /// to that project instead of duplicating the project entry.
  Future<ProjectFolderMutationResult> addProjectFolder(
    String rawPath, {
    String? name,
    bool createIfMissing = false,
    bool selectActive = false,
    bool pinned = false,
  }) async {
    final normalized = normalizePath(rawPath);
    if (normalized.isEmpty) {
      throw const WorkspaceFolderException(
        'Project folder path cannot be empty.',
        statusCode: 400,
      );
    }
    if (!p.isAbsolute(normalized)) {
      throw WorkspaceFolderException(
        'Project folder path must be an absolute path: $rawPath',
        statusCode: 400,
      );
    }

    final fileType = await FileSystemEntity.type(normalized);
    if (fileType != FileSystemEntityType.notFound &&
        fileType != FileSystemEntityType.directory) {
      throw WorkspaceFolderException(
        'Path exists and is not a directory: $normalized',
        statusCode: 400,
      );
    }

    var createdOnDisk = false;
    if (fileType == FileSystemEntityType.notFound) {
      if (!createIfMissing) {
        throw WorkspaceFolderException(
          'Directory does not exist: $normalized. Pass createIfMissing=true to create it.',
          statusCode: 404,
        );
      }
      try {
        await Directory(normalized).create(recursive: true);
        createdOnDisk = true;
      } on FileSystemException catch (error) {
        throw WorkspaceFolderException(
          'Failed to create directory $normalized: ${error.message}',
          statusCode: 400,
        );
      }
    }

    final cleanName = name?.trim();
    final effectiveName =
        (cleanName != null && cleanName.isNotEmpty) ? cleanName : null;
    final detectedCommonDir = GitWorktreeInspector.resolveGitCommonDirSync(
      normalized,
    );

    final exactExisting = findProjectByPath(normalized);
    final worktreeParent = exactExisting == null
        ? resolveProjectForWorkspace(normalized)
        : null;
    final existing = exactExisting ?? worktreeParent;
    final linkedToExistingProject = worktreeParent != null;

    late ProjectRecord resultFolder;
    final alreadyRegistered = existing != null;

    if (existing != null) {
      final updatedExtras = <String>[
        ...existing.extraWorkspacePaths,
        if (linkedToExistingProject &&
            !_samePath(existing.rootPath, normalized) &&
            !existing.extraWorkspacePaths.any((e) => _samePath(e, normalized)))
          normalized,
      ];
      resultFolder = existing.copyWith(
        name: effectiveName ?? existing.name,
        gitCommonDir: existing.gitCommonDir ?? detectedCommonDir,
        extraWorkspacePaths: List<String>.unmodifiable(updatedExtras),
        pinned: pinned ? true : existing.pinned,
      );
      await _settingsService.update((current) {
        final updatedProjects = current.projectFolders
            .map((f) => f.id == existing.id ? resultFolder : f)
            .toList(growable: false);
        final updatedRecents = <String>[
          normalized,
          ...current.recentWorkspaces.where((r) => !_samePath(r, normalized)),
        ].take(maxRecentCount).toList(growable: false);
        return current.copyWith(
          projectFolders: List<ProjectRecord>.unmodifiable(updatedProjects),
          recentWorkspaces: List<String>.unmodifiable(updatedRecents),
        );
      });
    } else {
      final nowMs = _clock().millisecondsSinceEpoch;
      resultFolder = ProjectRecord(
        id: 'proj-$nowMs-${++_idCounter}',
        path: normalized,
        name: effectiveName,
        gitCommonDir: detectedCommonDir,
        pinned: pinned,
        createdAtMs: nowMs,
      );
      await _settingsService.update((current) {
        final updatedProjects = <ProjectRecord>[
          ...current.projectFolders,
          resultFolder,
        ];
        final updatedRecents = <String>[
          normalized,
          ...current.recentWorkspaces.where((r) => !_samePath(r, normalized)),
        ].take(maxRecentCount).toList(growable: false);
        return current.copyWith(
          projectFolders: List<ProjectRecord>.unmodifiable(updatedProjects),
          recentWorkspaces: List<String>.unmodifiable(updatedRecents),
        );
      });
    }

    if (detectedCommonDir != null) {
      await refreshProjectWorktrees(resultFolder.id);
    }

    if (selectActive) {
      _activeWorkspacePath = normalized;
      _explicitlyCleared = false;
      notifyListeners();
    }

    return ProjectFolderMutationResult(
      folder: resultFolder,
      createdOnDisk: createdOnDisk,
      alreadyRegistered: alreadyRegistered,
      linkedToExistingProject: linkedToExistingProject,
    );
  }

  /// Creates a new Git worktree under [projectIdOrPath] for [branch].
  ///
  /// When [worktreePath] is omitted, defaults to a sibling directory
  /// `<parent>/<repoName>-<sanitizedBranch>`.
  Future<GitWorktreeEntry> createProjectWorktree({
    required String projectIdOrPath,
    required String branch,
    String? worktreePath,
    String? baseRef,
    bool createBranch = true,
    bool selectActive = false,
  }) async {
    final project =
        findProjectById(projectIdOrPath) ??
        resolveProjectForWorkspace(projectIdOrPath);
    if (project == null) {
      throw WorkspaceFolderException(
        'Project not found: $projectIdOrPath',
        statusCode: 404,
      );
    }
    final cleanBranch = branch.trim();
    if (cleanBranch.isEmpty) {
      throw const WorkspaceFolderException(
        'Worktree branch name cannot be empty.',
        statusCode: 400,
      );
    }

    final resolvedTarget = (worktreePath != null && worktreePath.trim().isNotEmpty)
        ? normalizePath(worktreePath)
        : _defaultWorktreePath(project.rootPath, cleanBranch);
    if (!p.isAbsolute(resolvedTarget)) {
      throw WorkspaceFolderException(
        'Worktree path must be an absolute path: $resolvedTarget',
        statusCode: 400,
      );
    }

    late final GitWorktreeEntry created;
    try {
      created = await _worktreeInspector.createWorktree(
        repoPath: project.rootPath,
        worktreePath: resolvedTarget,
        branch: cleanBranch,
        baseRef: baseRef,
        createBranch: createBranch,
      );
    } on GitWorktreeException catch (err) {
      throw WorkspaceFolderException(err.message, statusCode: err.statusCode);
    }

    await refreshProjectWorktrees(project.id);
    if (selectActive) {
      await selectWorkspace(created.path);
    }
    return created;
  }

  /// Explicitly attaches an additional workspace directory [rawPath] to
  /// [projectIdOrPath] (works for non-Git multi-folder projects as well).
  Future<ProjectRecord?> attachWorkspaceFolder(
    String projectIdOrPath,
    String rawPath, {
    bool createIfMissing = false,
  }) async {
    final project =
        findProjectById(projectIdOrPath) ??
        resolveProjectForWorkspace(projectIdOrPath);
    if (project == null) return null;

    final normalized = normalizePath(rawPath);
    if (normalized.isEmpty || !p.isAbsolute(normalized)) {
      throw WorkspaceFolderException(
        'Workspace path must be an absolute path: $rawPath',
        statusCode: 400,
      );
    }
    final type = await FileSystemEntity.type(normalized);
    if (type == FileSystemEntityType.notFound) {
      if (!createIfMissing) {
        throw WorkspaceFolderException(
          'Directory does not exist: $normalized',
          statusCode: 404,
        );
      }
      await Directory(normalized).create(recursive: true);
    } else if (type != FileSystemEntityType.directory) {
      throw WorkspaceFolderException(
        'Path exists and is not a directory: $normalized',
        statusCode: 400,
      );
    }

    if (_samePath(project.rootPath, normalized) ||
        project.extraWorkspacePaths.any((e) => _samePath(e, normalized))) {
      return project;
    }

    final updated = project.copyWith(
      extraWorkspacePaths: List<String>.unmodifiable(<String>[
        ...project.extraWorkspacePaths,
        normalized,
      ]),
    );
    await _settingsService.update((current) {
      final list = current.projectFolders
          .map((f) => f.id == project.id ? updated : f)
          .toList(growable: false);
      return current.copyWith(
        projectFolders: List<ProjectRecord>.unmodifiable(list),
      );
    });
    return updated;
  }

  /// Detaches an explicitly linked secondary workspace from [projectIdOrPath].
  Future<ProjectRecord?> detachWorkspaceFolder(
    String projectIdOrPath,
    String rawPath,
  ) async {
    final project =
        findProjectById(projectIdOrPath) ??
        resolveProjectForWorkspace(projectIdOrPath);
    if (project == null) return null;

    final normalized = normalizePath(rawPath);
    final remaining = project.extraWorkspacePaths
        .where((e) => !_samePath(e, normalized))
        .toList(growable: false);
    final updated = project.copyWith(
      extraWorkspacePaths: List<String>.unmodifiable(remaining),
    );
    await _settingsService.update((current) {
      final list = current.projectFolders
          .map((f) => f.id == project.id ? updated : f)
          .toList(growable: false);
      return current.copyWith(
        projectFolders: List<ProjectRecord>.unmodifiable(list),
      );
    });
    return updated;
  }

  /// Updates a registered project's custom [name] or [pinned] state.
  /// Returns `null` if no matching project is registered.
  Future<ProjectRecord?> updateProjectFolder(
    String idOrPath, {
    String? name,
    bool clearName = false,
    bool? pinned,
  }) async {
    final target =
        findProjectById(idOrPath) ?? resolveProjectForWorkspace(idOrPath);
    if (target == null) return null;

    final cleanName = name?.trim();
    final updated = target.copyWith(
      name: (cleanName != null && cleanName.isNotEmpty) ? cleanName : null,
      clearName: clearName || (name != null && (cleanName == null || cleanName.isEmpty)),
      pinned: pinned ?? target.pinned,
    );

    await _settingsService.update((current) {
      final list = current.projectFolders
          .map((f) => f.id == target.id ? updated : f)
          .toList(growable: false);
      return current.copyWith(
        projectFolders: List<ProjectRecord>.unmodifiable(list),
      );
    });
    return updated;
  }

  /// Removes a project from Polyglot's `Projects` list (without deleting
  /// anything on disk). Returns `true` if a matching project was removed.
  Future<bool> removeProjectFolder(String idOrPath) async {
    final target =
        findProjectById(idOrPath) ?? resolveProjectForWorkspace(idOrPath);
    if (target == null) return false;

    _worktreeCache.remove(target.id);
    await _settingsService.update((current) {
      final remaining = current.projectFolders
          .where((f) => f.id != target.id)
          .toList(growable: false);
      return current.copyWith(
        projectFolders: List<ProjectRecord>.unmodifiable(remaining),
      );
    });
    if (_activeWorkspacePath != null &&
        _samePath(_activeWorkspacePath!, target.rootPath)) {
      clearActiveWorkspace();
    }
    return true;
  }

  /// Selects [path] as the active workspace and promotes it in recent history.
  Future<void> selectWorkspace(String path) async {
    final normalized = normalizePath(path);
    if (normalized.isEmpty) {
      clearActiveWorkspace();
      return;
    }

    _activeWorkspacePath = normalized;
    _explicitlyCleared = false;
    notifyListeners();

    await _settingsService.update((current) {
      final updated = <String>[
        normalized,
        ...current.recentWorkspaces.where(
          (existing) => !_samePath(existing, normalized),
        ),
      ].take(maxRecentCount).toList(growable: false);
      return current.copyWith(
        recentWorkspaces: List<String>.unmodifiable(updated),
      );
    });
  }

  /// Removes [path] from recent workspaces (e.g., if a folder was deleted).
  Future<void> removeRecentWorkspace(String path) {
    final normalized = normalizePath(path);
    return _settingsService.update((current) {
      final remaining = current.recentWorkspaces
          .where((existing) => !_samePath(existing, normalized))
          .toList(growable: false);
      return current.copyWith(
        recentWorkspaces: List<String>.unmodifiable(remaining),
      );
    });
  }

  static String _defaultWorktreePath(String repoRoot, String branch) {
    final normalizedRoot = p.normalize(repoRoot);
    final repoName = p.basename(normalizedRoot);
    final slug = branch
        .replaceAll(RegExp(r'[^A-Za-z0-9._-]+'), '-')
        .replaceAll(RegExp(r'^-+|-+$'), '');
    final suffix = slug.isEmpty ? 'worktree' : slug;
    return p.normalize(p.join(p.dirname(normalizedRoot), '$repoName-$suffix'));
  }

  void _syncFromSettings() {
    _activeWorkspacePath ??= _settingsService.settings.defaultWorkspace;
    notifyListeners();
  }

  static bool _samePath(String a, String b) {
    final normA = p.normalize(a);
    final normB = p.normalize(b);
    return Platform.isWindows
        ? normA.toLowerCase() == normB.toLowerCase()
        : normA == normB;
  }

  @override
  void dispose() {
    _settingsService.removeListener(_syncFromSettings);
    super.dispose();
  }
}
