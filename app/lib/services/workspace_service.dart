import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../infra/app_paths.dart';
import 'app_settings.dart';

/// Error thrown when validating or mutating a workspace/project folder fails.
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
  });

  final ProjectFolder folder;
  final bool createdOnDisk;
  final bool alreadyRegistered;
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

/// Manages active workspace selection, persistent project folders, and recent
/// workspace history.
final class WorkspaceService extends ChangeNotifier {
  WorkspaceService({
    required this._settingsService,
    this.maxRecentCount = 10,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now,
       _activeWorkspacePath = _settingsService.settings.defaultWorkspace {
    _settingsService.addListener(_syncFromSettings);
  }

  final SettingsService _settingsService;
  final int maxRecentCount;
  final DateTime Function() _clock;
  String? _activeWorkspacePath;
  bool _explicitlyCleared = false;
  int _idCounter = 0;

  /// Currently selected workspace directory path, or `null` for folderless chat.
  String? get activeWorkspacePath => _explicitlyCleared
      ? null
      : (_activeWorkspacePath ?? _settingsService.settings.defaultWorkspace);

  /// Persistent project folders shown in the sidebar `Projects` list
  /// (pinned folders first, preserving relative order within each group).
  List<ProjectFolder> get projectFolders {
    final raw = _settingsService.settings.projectFolders;
    if (raw.isEmpty) return const <ProjectFolder>[];
    final pinned = <ProjectFolder>[];
    final regular = <ProjectFolder>[];
    for (final folder in raw) {
      if (folder.pinned) {
        pinned.add(folder);
      } else {
        regular.add(folder);
      }
    }
    return List<ProjectFolder>.unmodifiable(<ProjectFolder>[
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

  /// Looks up a registered project folder by its [id].
  ProjectFolder? findProjectById(String id) {
    final trimmed = id.trim();
    if (trimmed.isEmpty) return null;
    for (final folder in _settingsService.settings.projectFolders) {
      if (folder.id == trimmed) return folder;
    }
    return null;
  }

  /// Looks up a registered project folder by its normalized disk [rawPath].
  ProjectFolder? findProjectByPath(String rawPath) {
    final normalized = normalizePath(rawPath);
    if (normalized.isEmpty) return null;
    for (final folder in _settingsService.settings.projectFolders) {
      if (_samePath(folder.path, normalized)) return folder;
    }
    return null;
  }

  /// Clears the active workspace selection so the next session runs without a folder.
  void clearActiveWorkspace() {
    if (_activeWorkspacePath == null && _explicitlyCleared) return;
    _activeWorkspacePath = null;
    _explicitlyCleared = true;
    notifyListeners();
  }

  /// Most recently used workspaces, capped to [limit] (default 3 for M1 empty state).
  /// Registered project folders are included first with their custom display names.
  List<WorkspaceEntry> recentWorkspaces({int limit = 3}) {
    final out = <WorkspaceEntry>[];
    bool alreadyAdded(String path) =>
        out.any((entry) => _samePath(entry.path, path));

    for (final folder in projectFolders) {
      if (out.length >= limit) break;
      if (!alreadyAdded(folder.path)) {
        out.add(
          WorkspaceEntry(path: folder.path, displayName: folder.displayName),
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
  /// parent directories) on disk if it does not already exist. When `false`,
  /// throws a [WorkspaceFolderException] if the directory does not exist.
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

    final existing = findProjectByPath(normalized);
    late ProjectFolder resultFolder;
    final alreadyRegistered = existing != null;

    if (existing != null) {
      resultFolder = existing.copyWith(
        name: effectiveName ?? existing.name,
        pinned: pinned ? true : existing.pinned,
      );
      await _settingsService.update((current) {
        final updatedProjects = current.projectFolders
            .map(
              (f) => _samePath(f.path, normalized) ? resultFolder : f,
            )
            .toList(growable: false);
        final updatedRecents = <String>[
          normalized,
          ...current.recentWorkspaces.where((r) => !_samePath(r, normalized)),
        ].take(maxRecentCount).toList(growable: false);
        return current.copyWith(
          projectFolders: List<ProjectFolder>.unmodifiable(updatedProjects),
          recentWorkspaces: List<String>.unmodifiable(updatedRecents),
        );
      });
    } else {
      final nowMs = _clock().millisecondsSinceEpoch;
      resultFolder = ProjectFolder(
        id: 'proj-$nowMs-${++_idCounter}',
        path: normalized,
        name: effectiveName,
        pinned: pinned,
        createdAtMs: nowMs,
      );
      await _settingsService.update((current) {
        final updatedProjects = <ProjectFolder>[
          ...current.projectFolders,
          resultFolder,
        ];
        final updatedRecents = <String>[
          normalized,
          ...current.recentWorkspaces.where((r) => !_samePath(r, normalized)),
        ].take(maxRecentCount).toList(growable: false);
        return current.copyWith(
          projectFolders: List<ProjectFolder>.unmodifiable(updatedProjects),
          recentWorkspaces: List<String>.unmodifiable(updatedRecents),
        );
      });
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
    );
  }

  /// Updates a registered project folder's custom [name] or [pinned] state.
  /// Returns `null` if no matching folder is registered.
  Future<ProjectFolder?> updateProjectFolder(
    String idOrPath, {
    String? name,
    bool clearName = false,
    bool? pinned,
  }) async {
    final target = findProjectById(idOrPath) ?? findProjectByPath(idOrPath);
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
        projectFolders: List<ProjectFolder>.unmodifiable(list),
      );
    });
    return updated;
  }

  /// Removes a project folder from Polyglot's `Projects` list (without deleting
  /// anything on disk). Returns `true` if a matching folder was removed.
  Future<bool> removeProjectFolder(String idOrPath) async {
    final target = findProjectById(idOrPath) ?? findProjectByPath(idOrPath);
    if (target == null) return false;

    await _settingsService.update((current) {
      final remaining = current.projectFolders
          .where((f) => f.id != target.id)
          .toList(growable: false);
      return current.copyWith(
        projectFolders: List<ProjectFolder>.unmodifiable(remaining),
      );
    });
    if (_activeWorkspacePath != null &&
        _samePath(_activeWorkspacePath!, target.path)) {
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
