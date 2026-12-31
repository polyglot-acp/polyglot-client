import 'package:meta/meta.dart';

/// Immutable workspace/worktree root descriptor used by
/// [WorkspacePathCompactor] to shorten tool call paths and shell directory
/// prefixes without performing filesystem I/O during UI rendering.
///
/// Origin: PLG-37 / ADR 0011 — pure-Dart value object shared across Desktop,
/// Mobile, and future Remote Catalog root propagation.
@immutable
final class WorkspacePathRoot {
  const WorkspacePathRoot({
    required this.path,
    required this.projectId,
    required this.projectName,
    required this.workspaceLabel,
    this.isMainCheckout = true,
  });

  /// Absolute path to this workspace checkout or linked folder.
  final String path;

  /// Logical owning project identifier (shared across main checkout and all of
  /// its Git worktrees / linked folders).
  final String projectId;

  /// User-facing project name (e.g. `ProjectRecord.displayName`).
  final String projectName;

  /// Concise label for this concrete workspace (e.g. checked-out branch name
  /// from `GitWorktreeEntry.displayLabel`, or directory basename).
  final String workspaceLabel;

  /// `true` for the project's primary checkout, `false` for secondary Git
  /// worktrees or linked folders.
  final bool isMainCheckout;

  @override
  bool operator ==(Object other) =>
      other is WorkspacePathRoot &&
      other.path == path &&
      other.projectId == projectId &&
      other.projectName == projectName &&
      other.workspaceLabel == workspaceLabel &&
      other.isMainCheckout == isMainCheckout;

  @override
  int get hashCode =>
      Object.hash(path, projectId, projectName, workspaceLabel, isMainCheckout);
}

@immutable
final class _NormalizedWorkspaceRoot {
  const _NormalizedWorkspaceRoot({
    required this.root,
    required this.normalizedPath,
  });

  final WorkspacePathRoot root;
  final String normalizedPath;
}

/// Read-only snapshot of known logical projects, Git worktrees, and optional
/// user home directory passed into transcript presentation widgets (PLG-37).
///
/// Serves as the single deduplication and normalization point for roots, sorted
/// by descending path length so longest-prefix matching is deterministic and
/// zero-I/O during UI rendering.
@immutable
final class WorkspacePathCatalog {
  factory WorkspacePathCatalog({
    List<WorkspacePathRoot> roots = const <WorkspacePathRoot>[],
    String? homeDirectory,
  }) {
    final sorted = _buildSortedRoots(roots);
    return WorkspacePathCatalog._(
      sorted,
      roots: List<WorkspacePathRoot>.unmodifiable(sorted.map((e) => e.root)),
      homeDirectory: _cleanOptionalPath(homeDirectory),
    );
  }

  const WorkspacePathCatalog._(
    this._sortedRoots, {
    required this.roots,
    required this.homeDirectory,
  });

  const WorkspacePathCatalog._empty()
    : roots = const <WorkspacePathRoot>[],
      homeDirectory = null,
      _sortedRoots = const <_NormalizedWorkspaceRoot>[];

  /// Empty catalog (still supports session-relative stripping, `/C:/` cleanup,
  /// and `Set-Location` / `cd` prefix stripping).
  static const WorkspacePathCatalog empty = WorkspacePathCatalog._empty();

  /// Registered project checkouts, worktrees, and linked folders.
  final List<WorkspacePathRoot> roots;

  /// Normalized user home directory compressed to `~/`, or `null` when absent.
  final String? homeDirectory;

  final List<_NormalizedWorkspaceRoot> _sortedRoots;

  bool get isEmpty => _sortedRoots.isEmpty && homeDirectory == null;

  static String? _cleanOptionalPath(String? raw) {
    if (raw == null || raw.trim().isEmpty) return null;
    final norm = WorkspacePathCompactor.normalizePath(raw);
    return norm.isEmpty ? null : norm;
  }

  static List<_NormalizedWorkspaceRoot> _buildSortedRoots(
    List<WorkspacePathRoot> roots,
  ) {
    if (roots.isEmpty) return const <_NormalizedWorkspaceRoot>[];
    final deduped = <String, _NormalizedWorkspaceRoot>{};
    for (final root in roots) {
      final norm = WorkspacePathCompactor.normalizePath(root.path);
      if (norm.isEmpty) continue;
      final key = WorkspacePathCompactor.canonicalCompareKey(norm);
      final existing = deduped[key];
      if (existing == null ||
          (!existing.root.isMainCheckout && root.isMainCheckout)) {
        deduped[key] = _NormalizedWorkspaceRoot(
          root: root,
          normalizedPath: norm,
        );
      }
    }
    final list = deduped.values.toList(growable: false)
      ..sort(
        (a, b) => b.normalizedPath.length.compareTo(a.normalizedPath.length),
      );
    return List<_NormalizedWorkspaceRoot>.unmodifiable(list);
  }
}

/// Structured compaction result rendered by transcript tool call headers
/// (PLG-37 Layer 1 -> Layer 2 contract).
@immutable
final class CompactedToolTarget {
  const CompactedToolTarget({
    this.scopeLabel,
    required this.displayText,
    this.fullText,
    this.isPath = false,
    this.isWorktreeScope = false,
  });

  /// Optional compact project/worktree scope badge shown ahead of [displayText]
  /// (e.g. `host-turns`, `acme-core · host-turns`, or `acme-core`).
  final String? scopeLabel;

  /// Compacted relative path or shell command remainder.
  final String displayText;

  /// Full normalized path or full raw command for hover tooltips when
  /// [displayText] or [scopeLabel] shortened the original value.
  final String? fullText;

  /// Whether [displayText] represents a file/directory path eligible for
  /// tail-preserving middle-ellipsis rendering.
  final bool isPath;

  /// Whether [scopeLabel] refers to a secondary worktree / linked folder
  /// rather than a primary checkout.
  final bool isWorktreeScope;

  /// Whether compaction altered or scoped the original target.
  bool get isCompacted =>
      scopeLabel != null || (fullText != null && fullText != displayText);

  /// Plain-text rendering combining [scopeLabel] and [displayText].
  String get plainSummary {
    final scope = scopeLabel?.trim();
    if (scope == null || scope.isEmpty) return displayText;
    if (displayText.isEmpty) return '[$scope]';
    return '[$scope] $displayText';
  }

  @override
  bool operator ==(Object other) =>
      other is CompactedToolTarget &&
      other.scopeLabel == scopeLabel &&
      other.displayText == displayText &&
      other.fullText == fullText &&
      other.isPath == isPath &&
      other.isWorktreeScope == isWorktreeScope;

  @override
  int get hashCode => Object.hash(
    scopeLabel,
    displayText,
    fullText,
    isPath,
    isWorktreeScope,
  );
}

typedef _MatchedRoot = ({
  String? scopeLabel,
  String relativePath,
  bool isWorktreeScope,
  bool matchedHome,
});

/// Pure-Dart path and shell-command directory compactor driven by Polyglot's
/// logical Project + Git worktree catalog (PLG-37).
abstract final class WorkspacePathCompactor {
  static final RegExp _leadingDriveSlashRe = RegExp(r'^/[A-Za-z]:[/\\]');
  static final RegExp _windowsDriveRe = RegExp(r'^[A-Za-z]:/');
  static final RegExp _multiSlashRe = RegExp(r'/+');
  static final RegExp _uuidSegmentRe = RegExp(
    r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
  );
  static final RegExp _fileTitleVerbRe = RegExp(
    r'^(?:file|read)\s+',
    caseSensitive: false,
  );
  static final RegExp _trailingLineSuffixRe = RegExp(r':(\d+(?:-\d+)?)$');
  static final RegExp _absolutePathStartRe = RegExp(
    r'^(?:file://|/[A-Za-z]:[/\\]|[A-Za-z]:[/\\]|~[/\\]|/)',
    caseSensitive: false,
  );
  static final RegExp _shellCdPrefixRe = RegExp(
    r'^\s*(?:set-location|cd)\s+(?:(?:-path|/d)\s+)?(?:"([^"]+)"|'
    r"'([^']+)'"
    r'|([^\s;&|]+))\s*(?:&&|;|\r?\n)\s*(.+)$',
    caseSensitive: false,
    dotAll: true,
  );

  /// Normalizes a raw file/workspace path across Windows and POSIX without
  /// touching the filesystem or `dart:io`.
  static String normalizePath(String raw) {
    var cleaned = raw.trim();
    if (cleaned.isEmpty) return '';

    if (cleaned.startsWith('file://') || cleaned.startsWith('FILE://')) {
      cleaned = _decodeFileUri(cleaned);
    }

    if (_leadingDriveSlashRe.hasMatch(cleaned)) {
      cleaned = cleaned.substring(1);
    }

    cleaned = cleaned.replaceAll('\\', '/');

    if (cleaned.startsWith('//')) {
      cleaned = '//${cleaned.substring(2).replaceAll(_multiSlashRe, '/')}';
    } else {
      cleaned = cleaned.replaceAll(_multiSlashRe, '/');
    }

    while (cleaned.length > 1 &&
        cleaned.endsWith('/') &&
        !(cleaned.length == 3 && _windowsDriveRe.hasMatch(cleaned))) {
      cleaned = cleaned.substring(0, cleaned.length - 1);
    }
    return cleaned;
  }

  /// Canonical comparison key (lowercased for Windows drive/UNC paths so
  /// remote viewers on macOS/iOS still match Windows host paths accurately).
  static String canonicalCompareKey(String normalizedPath) =>
      _isCaseInsensitivePath(normalizedPath)
          ? normalizedPath.toLowerCase()
          : normalizedPath;

  /// Compacts a file path against [sessionWorkspacePath] and [catalog].
  static CompactedToolTarget compactFilePath(
    String rawPath, {
    required String sessionWorkspacePath,
    WorkspacePathCatalog catalog = WorkspacePathCatalog.empty,
    String? lineSuffix,
  }) {
    final normPath = normalizePath(rawPath);
    if (normPath.isEmpty) {
      return const CompactedToolTarget(displayText: '', isPath: true);
    }

    final suffix = (lineSuffix != null && lineSuffix.isNotEmpty)
        ? ':$lineSuffix'
        : '';
    final fullText = '$normPath$suffix';
    final match = _matchRoot(
      normPath,
      sessionWorkspacePath: sessionWorkspacePath,
      catalog: catalog,
    );

    if (match != null) {
      final compactRel = match.matchedHome
          ? (match.relativePath.isEmpty
                ? '~'
                : '~/${_compactUuidSegments(match.relativePath)}')
          : (match.relativePath.isEmpty
                ? '.'
                : _compactUuidSegments(match.relativePath));
      return CompactedToolTarget(
        scopeLabel: match.scopeLabel,
        displayText: '$compactRel$suffix',
        fullText: fullText,
        isPath: true,
        isWorktreeScope: match.isWorktreeScope,
      );
    }

    return CompactedToolTarget(
      displayText: '${_compactUuidSegments(normPath)}$suffix',
      fullText: fullText,
      isPath: true,
    );
  }

  /// Extracts an absolute/home/file-URI path (plus optional `:line` /
  /// `:start-end` suffix) from a tool title such as `File /C:/.../README.md` or
  /// `Read /workspace/lib/main.dart:42`.
  static ({String path, String? lineSuffix})? extractFileTitlePath(
    String rawTitle,
  ) {
    final trimmed = rawTitle.trim();
    if (trimmed.isEmpty || trimmed.contains('\n')) return null;

    var candidate = trimmed.replaceFirst(_fileTitleVerbRe, '').trim();
    if (candidate.isEmpty) return null;

    String? lineSuffix;
    final lineMatch = _trailingLineSuffixRe.firstMatch(candidate);
    if (lineMatch != null) {
      lineSuffix = lineMatch.group(1);
      candidate = candidate.substring(0, lineMatch.start);
    }

    if (!_absolutePathStartRe.hasMatch(candidate)) return null;
    return (path: candidate, lineSuffix: lineSuffix);
  }

  /// Strips a leading directory-change statement (`Set-Location "<dir>"; <cmd>`
  /// or `cd "<dir>" && <cmd>`) from a shell command, converting the target
  /// directory into a compact Project/Worktree scope label so the real command
  /// remains visible.
  static CompactedToolTarget? compactShellCommand(
    String rawCommand, {
    required String sessionWorkspacePath,
    WorkspacePathCatalog catalog = WorkspacePathCatalog.empty,
  }) {
    final trimmed = rawCommand.trim();
    if (trimmed.isEmpty) return null;

    final match = _shellCdPrefixRe.firstMatch(trimmed);
    if (match == null) return null;

    final dirToken = (match.group(1) ?? match.group(2) ?? match.group(3) ?? '')
        .trim();
    final remainder = (match.group(4) ?? '').trim();
    if (dirToken.isEmpty || remainder.isEmpty) return null;

    final scope = resolveDirectoryScope(
      dirToken,
      sessionWorkspacePath: sessionWorkspacePath,
      catalog: catalog,
    );

    return CompactedToolTarget(
      scopeLabel: scope.scopeLabel,
      displayText: _firstDisplayLine(remainder),
      fullText: trimmed,
      isPath: false,
      isWorktreeScope: scope.isWorktreeScope,
    );
  }

  /// Resolves a compact scope label for a target working directory (used by
  /// [compactShellCommand]). Returns `scopeLabel: null` when [rawDirectory]
  /// equals [sessionWorkspacePath] (redundant directory switch).
  static ({String? scopeLabel, bool isWorktreeScope}) resolveDirectoryScope(
    String rawDirectory, {
    required String sessionWorkspacePath,
    WorkspacePathCatalog catalog = WorkspacePathCatalog.empty,
  }) {
    final normDir = normalizePath(rawDirectory);
    if (normDir.isEmpty) {
      return (scopeLabel: null, isWorktreeScope: false);
    }

    final match = _matchRoot(
      normDir,
      sessionWorkspacePath: sessionWorkspacePath,
      catalog: catalog,
    );
    if (match == null) {
      return (scopeLabel: _tailSegment(normDir), isWorktreeScope: false);
    }
    if (match.matchedHome) {
      return (
        scopeLabel: match.relativePath.isEmpty
            ? '~'
            : '~/${_tailSegment(match.relativePath)}',
        isWorktreeScope: false,
      );
    }
    if (match.scopeLabel == null) {
      return (
        scopeLabel: match.relativePath.isEmpty ? null : match.relativePath,
        isWorktreeScope: false,
      );
    }
    final label = match.relativePath.isEmpty
        ? match.scopeLabel!
        : '${match.scopeLabel!}/${match.relativePath}';
    return (scopeLabel: label, isWorktreeScope: match.isWorktreeScope);
  }

  static _MatchedRoot? _matchRoot(
    String normPath, {
    required String sessionWorkspacePath,
    required WorkspacePathCatalog catalog,
  }) {
    final normSessionWs = normalizePath(sessionWorkspacePath);
    final sessionProjectId = _findContainingRoot(
      normSessionWs,
      catalog,
    )?.root.projectId;
    final pathRootMatch = _findContainingRoot(normPath, catalog);
    final sessionRel = normSessionWs.isNotEmpty
        ? _relativeToRoot(normPath, normSessionWs)
        : null;

    // Prefer a nested catalog root only when it is strictly deeper than
    // sessionWorkspacePath; otherwise stay relative to sessionWorkspacePath.
    final preferCatalogRoot =
        pathRootMatch != null &&
        (sessionRel == null ||
            pathRootMatch.normalizedPath.length > normSessionWs.length);

    if (preferCatalogRoot) {
      final rel = _relativeToRoot(normPath, pathRootMatch.normalizedPath) ?? '';
      return (
        scopeLabel: _formatScopeLabel(
          pathRootMatch.root,
          sessionProjectId: sessionProjectId,
        ),
        relativePath: rel,
        isWorktreeScope: !pathRootMatch.root.isMainCheckout,
        matchedHome: false,
      );
    }

    if (sessionRel != null) {
      return (
        scopeLabel: null,
        relativePath: sessionRel,
        isWorktreeScope: false,
        matchedHome: false,
      );
    }

    final home = catalog.homeDirectory;
    if (home != null) {
      final homeRel = _relativeToRoot(normPath, home);
      if (homeRel != null) {
        return (
          scopeLabel: null,
          relativePath: homeRel,
          isWorktreeScope: false,
          matchedHome: true,
        );
      }
    }

    return null;
  }

  static String _formatScopeLabel(
    WorkspacePathRoot root, {
    required String? sessionProjectId,
  }) {
    final wsLabel = root.workspaceLabel.trim();
    final projName = root.projectName.trim();
    if (sessionProjectId != null && root.projectId == sessionProjectId) {
      return wsLabel.isNotEmpty ? wsLabel : projName;
    }
    if (root.isMainCheckout ||
        wsLabel.isEmpty ||
        wsLabel.toLowerCase() == projName.toLowerCase()) {
      return projName.isNotEmpty ? projName : wsLabel;
    }
    if (projName.isEmpty) return wsLabel;
    return '$projName · $wsLabel';
  }

  static _NormalizedWorkspaceRoot? _findContainingRoot(
    String normalizedPath,
    WorkspacePathCatalog catalog,
  ) {
    if (normalizedPath.isEmpty || catalog._sortedRoots.isEmpty) return null;
    for (final entry in catalog._sortedRoots) {
      if (_relativeToRoot(normalizedPath, entry.normalizedPath) != null) {
        return entry;
      }
    }
    return null;
  }

  static bool _isCaseInsensitivePath(String normPath) =>
      _windowsDriveRe.hasMatch(normPath) || normPath.startsWith('//');

  static String? _relativeToRoot(String normPath, String normRoot) {
    if (normRoot.isEmpty) return null;
    final ignoreCase =
        _isCaseInsensitivePath(normPath) || _isCaseInsensitivePath(normRoot);
    final comparePath = ignoreCase ? normPath.toLowerCase() : normPath;
    final compareRoot = ignoreCase ? normRoot.toLowerCase() : normRoot;
    if (comparePath == compareRoot) return '';
    final prefix = compareRoot.endsWith('/') ? compareRoot : '$compareRoot/';
    return comparePath.startsWith(prefix)
        ? normPath.substring(prefix.length)
        : null;
  }

  static String _compactUuidSegments(String normalizedPath) {
    if (!normalizedPath.contains('-')) return normalizedPath;
    final segments = normalizedPath.split('/');
    var changed = false;
    for (var i = 0; i < segments.length; i++) {
      final seg = segments[i];
      if (seg.length == 36 && _uuidSegmentRe.hasMatch(seg)) {
        segments[i] = '${seg.substring(0, 4)}…${seg.substring(seg.length - 4)}';
        changed = true;
      }
    }
    return changed ? segments.join('/') : normalizedPath;
  }

  static String _decodeFileUri(String raw) {
    final uri = Uri.tryParse(raw);
    if (uri != null && uri.scheme.toLowerCase() == 'file') {
      try {
        return Uri.decodeComponent(uri.path);
      } catch (_) {
        return uri.path;
      }
    }
    return raw.substring('file://'.length);
  }

  static String _tailSegment(String normPath) {
    final idx = normPath.lastIndexOf('/');
    return (idx < 0 || idx == normPath.length - 1)
        ? normPath
        : normPath.substring(idx + 1);
  }

  static String _firstDisplayLine(String text) {
    final newline = text.indexOf('\n');
    return newline < 0 ? text : text.substring(0, newline).trimRight();
  }
}
