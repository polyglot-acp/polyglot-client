import 'dart:io';

import 'package:path/path.dart' as p;

import 'process_runner.dart';

/// Relationship of a concrete execution directory to its owning Project.
enum WorkspaceKind {
  main('main'),
  worktree('worktree'),
  linkedFolder('linked_folder');

  const WorkspaceKind(this.wireValue);
  final String wireValue;
}

/// Concrete workspace directory (main checkout, Git worktree, or linked folder)
/// associated with a logical Project.
final class GitWorktreeEntry {
  const GitWorktreeEntry({
    required this.path,
    required this.kind,
    this.branch,
    this.headCommit,
    this.isDetached = false,
    this.existsOnDisk = true,
  });

  final String path;
  final WorkspaceKind kind;
  final String? branch;
  final String? headCommit;
  final bool isDetached;
  final bool existsOnDisk;

  /// Short human label for UI badges: branch name if available, otherwise basename.
  String get displayLabel {
    final b = branch?.trim();
    if (b != null && b.isNotEmpty) return b;
    if (isDetached && headCommit != null && headCommit!.isNotEmpty) {
      final shortSha = headCommit!.length > 7
          ? headCommit!.substring(0, 7)
          : headCommit!;
      return 'detached@$shortSha';
    }
    final normalized = p.normalize(path);
    final base = p.basename(normalized);
    return base.isNotEmpty ? base : normalized;
  }

  Map<String, Object?> toJson({int? sessionCount}) => <String, Object?>{
    'path': path,
    'kind': kind.wireValue,
    'branch': branch,
    'displayLabel': displayLabel,
    'headCommit': headCommit,
    'isDetached': isDetached,
    'exists': existsOnDisk,
    'sessionCount': ?sessionCount,
  };
}

/// Exception thrown when creating or inspecting a Git worktree fails.
final class GitWorktreeException implements Exception {
  const GitWorktreeException(this.message, {this.statusCode = 400});

  final String message;
  final int statusCode;

  @override
  String toString() => 'GitWorktreeException($statusCode): $message';
}

/// Fast, ADR-0003-compliant Git worktree inspector & creator.
///
/// Uses direct `.git` file/directory inspection for `< 1 ms`, zero-subprocess
/// detection of `gitCommonDir` and current branch, and invokes `git worktree`
/// via [ProcessRunner] only when listing or creating worktrees for Git repos.
final class GitWorktreeInspector {
  const GitWorktreeInspector({ProcessRunner? processRunner})
    : _processRunner = processRunner ?? const IoProcessRunner();

  final ProcessRunner _processRunner;

  /// Resolves the canonical `.git` common directory for [dirPath] without
  /// spawning any subprocess. Returns `null` if [dirPath] is not a Git checkout.
  static String? resolveGitCommonDirSync(String dirPath) {
    final normalized = p.normalize(dirPath.trim());
    if (normalized.isEmpty) return null;
    final gitDir = _resolveDotGitDirSync(normalized);
    if (gitDir == null) return null;

    // Linked worktrees contain a `commondir` file pointing back to the main `.git`.
    final commonDirFile = File(p.join(gitDir, 'commondir'));
    try {
      if (commonDirFile.existsSync()) {
        final raw = commonDirFile.readAsStringSync().trim();
        if (raw.isNotEmpty) {
          final resolved = p.isAbsolute(raw)
              ? p.normalize(raw)
              : p.normalize(p.join(gitDir, raw));
          return resolved;
        }
      }
    } catch (_) {
      // Fall through to heuristic below.
    }

    // Fallback when `commondir` is absent: `.../.git/worktrees/<name>` -> `.../.git`.
    final parent = p.dirname(gitDir);
    if (p.basename(parent) == 'worktrees') {
      return p.normalize(p.dirname(parent));
    }
    return gitDir;
  }

  /// Resolves the checked-out branch name from `<gitdir>/HEAD` synchronously,
  /// or `null` when detached or not a Git directory.
  static String? resolveHeadBranchSync(String dirPath) {
    final normalized = p.normalize(dirPath.trim());
    if (normalized.isEmpty) return null;
    final gitDir = _resolveDotGitDirSync(normalized);
    if (gitDir == null) return null;
    final headFile = File(p.join(gitDir, 'HEAD'));
    try {
      if (!headFile.existsSync()) return null;
      final line = headFile.readAsStringSync().trim();
      const prefix = 'ref: refs/heads/';
      if (line.startsWith(prefix)) {
        final branch = line.substring(prefix.length).trim();
        return branch.isNotEmpty ? branch : null;
      }
    } catch (_) {
      return null;
    }
    return null;
  }

  /// Resolves the primary checkout root directory for any worktree or main repo
  /// when `gitCommonDir` is a standard `<repo>/.git` directory.
  static String? resolveMainCheckoutPathSync(String dirPath) {
    final commonDir = resolveGitCommonDirSync(dirPath);
    if (commonDir == null) return null;
    if (p.basename(commonDir) == '.git') {
      return p.normalize(p.dirname(commonDir));
    }
    return null;
  }

  static String? _resolveDotGitDirSync(String dirPath) {
    final dotGitPath = p.join(dirPath, '.git');
    try {
      final type = FileSystemEntity.typeSync(dotGitPath);
      if (type == FileSystemEntityType.directory) {
        return p.normalize(dotGitPath);
      }
      if (type == FileSystemEntityType.file) {
        final content = File(dotGitPath).readAsStringSync();
        for (final rawLine in content.split('\n')) {
          final line = rawLine.trim();
          if (line.startsWith('gitdir:')) {
            final target = line.substring('gitdir:'.length).trim();
            if (target.isEmpty) return null;
            return p.isAbsolute(target)
                ? p.normalize(target)
                : p.normalize(p.join(dirPath, target));
          }
        }
      }
    } catch (_) {
      return null;
    }
    return null;
  }

  /// Lists all Git worktrees belonging to [repoPath].
  ///
  /// When [repoPath] no longer exists on disk (e.g. a linked worktree that was
  /// removed) but [fallbackGitCommonDir] still exists, queries
  /// `git --git-dir <fallbackGitCommonDir> worktree list --porcelain` so
  /// surviving worktrees remain discoverable for auto-healing.
  ///
  /// Non-Git directories return a single [WorkspaceKind.main] entry without
  /// invoking `git`.
  Future<List<GitWorktreeEntry>> listWorktrees(
    String repoPath, {
    String? fallbackGitCommonDir,
  }) async {
    final normalized = p.normalize(repoPath.trim());
    if (normalized.isEmpty) return const <GitWorktreeEntry>[];

    final localCommonDir = resolveGitCommonDirSync(normalized);
    final normalizedFallback = fallbackGitCommonDir?.trim().isNotEmpty == true
        ? p.normalize(fallbackGitCommonDir!.trim())
        : null;
    final usableFallback =
        normalizedFallback != null && _directoryExistsSyncSafe(normalizedFallback)
        ? normalizedFallback
        : null;
    final commonDir = localCommonDir ?? usableFallback;

    if (commonDir == null) {
      return <GitWorktreeEntry>[
        GitWorktreeEntry(
          path: normalized,
          kind: WorkspaceKind.main,
          existsOnDisk: _directoryExistsSyncSafe(normalized),
        ),
      ];
    }

    final useRepoCwd =
        localCommonDir != null && _directoryExistsSyncSafe(normalized);
    final gitArgs = useRepoCwd
        ? <String>['-C', normalized, 'worktree', 'list', '--porcelain']
        : <String>['--git-dir', commonDir, 'worktree', 'list', '--porcelain'];

    try {
      final output = await _processRunner.run(
        'git',
        gitArgs,
        timeout: const Duration(seconds: 6),
      );
      if (output.succeeded && output.stdout.trim().isNotEmpty) {
        final parsed = parsePorcelainWorktreeList(output.stdout);
        if (parsed.isNotEmpty) {
          return parsed;
        }
      }
    } catch (_) {
      // Fall back to direct filesystem metadata when `git` is unavailable.
    }

    if (!useRepoCwd) {
      final mainCheckout = p.basename(commonDir) == '.git'
          ? p.normalize(p.dirname(commonDir))
          : null;
      if (mainCheckout != null && _directoryExistsSyncSafe(mainCheckout)) {
        return <GitWorktreeEntry>[
          GitWorktreeEntry(
            path: mainCheckout,
            kind: WorkspaceKind.main,
            branch: resolveHeadBranchSync(mainCheckout),
            existsOnDisk: true,
          ),
        ];
      }
    }

    return <GitWorktreeEntry>[
      GitWorktreeEntry(
        path: normalized,
        kind: WorkspaceKind.main,
        branch: resolveHeadBranchSync(normalized),
        existsOnDisk: _directoryExistsSyncSafe(normalized),
      ),
    ];
  }

  /// Selects the best surviving on-disk root path from [entries] when a
  /// project's recorded `rootPath` has been deleted:
  /// 1. The non-bare main working tree ([WorkspaceKind.main]), when present.
  /// 2. For bare-repo worktrees, a surviving `main` or `master` checkout.
  /// 3. Otherwise the first surviving worktree on disk.
  static String? resolveBestSurvivingRoot(List<GitWorktreeEntry> entries) {
    final surviving = entries.where((e) => e.existsOnDisk).toList();
    if (surviving.isEmpty) return null;
    for (final entry in surviving) {
      if (entry.kind == WorkspaceKind.main) return entry.path;
    }
    for (final entry in surviving) {
      final branch = entry.branch?.trim();
      if (branch == 'main' || branch == 'master') return entry.path;
    }
    return surviving.first.path;
  }

  /// Parses `git worktree list --porcelain` stdout into typed [GitWorktreeEntry]
  /// records (skipping bare-only sentinel stanzas).
  static List<GitWorktreeEntry> parsePorcelainWorktreeList(String stdout) {
    final entries = <GitWorktreeEntry>[];
    String? currentPath;
    String? headCommit;
    String? branch;
    var isDetached = false;
    var isBare = false;
    var sawBare = false;

    void flush() {
      final rawPath = currentPath;
      if (isBare) {
        sawBare = true;
      } else if (rawPath != null && rawPath.isNotEmpty) {
        final normalized = p.normalize(rawPath);
        entries.add(
          GitWorktreeEntry(
            path: normalized,
            kind: (!sawBare && entries.isEmpty)
                ? WorkspaceKind.main
                : WorkspaceKind.worktree,
            branch: branch,
            headCommit: headCommit,
            isDetached: isDetached,
            existsOnDisk: _directoryExistsSyncSafe(normalized),
          ),
        );
      }
      currentPath = null;
      headCommit = null;
      branch = null;
      isDetached = false;
      isBare = false;
    }

    for (final rawLine in stdout.split('\n')) {
      final line = rawLine.trimRight();
      if (line.isEmpty) {
        flush();
        continue;
      }
      if (line.startsWith('worktree ')) {
        if (currentPath != null) flush();
        currentPath = line.substring('worktree '.length).trim();
      } else if (line.startsWith('HEAD ')) {
        headCommit = line.substring('HEAD '.length).trim();
      } else if (line.startsWith('branch ')) {
        final ref = line.substring('branch '.length).trim();
        const headsPrefix = 'refs/heads/';
        branch = ref.startsWith(headsPrefix)
            ? ref.substring(headsPrefix.length)
            : ref;
      } else if (line == 'detached') {
        isDetached = true;
      } else if (line == 'bare') {
        isBare = true;
      }
    }
    flush();
    return List<GitWorktreeEntry>.unmodifiable(entries);
  }

  /// Creates a new Git worktree at [worktreePath] for [branch] from [repoPath].
  Future<GitWorktreeEntry> createWorktree({
    required String repoPath,
    required String worktreePath,
    required String branch,
    String? baseRef,
    bool createBranch = true,
  }) async {
    final normalizedRepo = p.normalize(repoPath.trim());
    final normalizedTarget = p.normalize(worktreePath.trim());
    final cleanBranch = branch.trim();
    if (cleanBranch.isEmpty) {
      throw const GitWorktreeException(
        'Branch name cannot be empty.',
        statusCode: 400,
      );
    }
    if (resolveGitCommonDirSync(normalizedRepo) == null) {
      throw GitWorktreeException(
        'Project root is not a Git repository: $normalizedRepo',
        statusCode: 400,
      );
    }
    if (Directory(normalizedTarget).existsSync()) {
      throw GitWorktreeException(
        'Target worktree directory already exists: $normalizedTarget',
        statusCode: 409,
      );
    }

    final parent = Directory(p.dirname(normalizedTarget));
    if (!parent.existsSync()) {
      await parent.create(recursive: true);
    }

    final args = <String>[
      '-C',
      normalizedRepo,
      'worktree',
      'add',
      if (createBranch) ...<String>['-b', cleanBranch, normalizedTarget]
      else ...<String>[normalizedTarget, cleanBranch],
      if (createBranch && baseRef != null && baseRef.trim().isNotEmpty)
        baseRef.trim(),
    ];

    final out = await _processRunner.run(
      'git',
      args,
      timeout: const Duration(seconds: 20),
    );
    if (!out.succeeded) {
      final err = out.stderr.trim().isNotEmpty
          ? out.stderr.trim()
          : 'git worktree add exited with code ${out.exitCode}';
      throw GitWorktreeException(err, statusCode: 400);
    }

    final resolvedBranch = resolveHeadBranchSync(normalizedTarget) ?? cleanBranch;
    return GitWorktreeEntry(
      path: normalizedTarget,
      kind: WorkspaceKind.worktree,
      branch: resolvedBranch,
      existsOnDisk: _directoryExistsSyncSafe(normalizedTarget),
    );
  }

  /// Safely probes whether [dirPath] exists on disk.
  ///
  /// On Windows, directories being removed by an external `git worktree remove`
  /// can enter `STATUS_DELETE_PENDING`, causing `Directory.existsSync()` to
  /// throw `FileSystemException` (`OS Error: Access is denied, errno = 5`).
  static bool _directoryExistsSyncSafe(String dirPath) {
    try {
      return Directory(dirPath).existsSync();
    } on FileSystemException {
      return false;
    }
  }
}
