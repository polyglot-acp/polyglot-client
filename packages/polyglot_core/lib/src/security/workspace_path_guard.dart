import 'dart:io';

import 'package:path/path.dart' as p;

/// Pure workspace path confinement helper shared across Polyglot clients and
/// relay host bridges (ADR 0012).
///
/// Defends against:
/// - Null-byte injection (`\u0000`)
/// - Lexical traversal (`../secrets`)
/// - Symlink escape to files or directories outside allowed roots
/// - Non-existent targets created beneath a symlinked ancestor pointing outside
///   allowed roots
final class WorkspacePathGuard {
  const WorkspacePathGuard._();

  /// Resolves [rawPath] (relative to [workspacePath] or the first entry in
  /// [allowedRoots]) and returns its canonicalized path if and only if it stays
  /// strictly inside one of [allowedRoots]. Returns `null` on any escape or
  /// invalid path.
  static String? resolveSafePath({
    required List<String> allowedRoots,
    required String rawPath,
    String? workspacePath,
  }) {
    if (rawPath.isEmpty || rawPath.contains('\u0000')) {
      return null;
    }
    if (workspacePath != null && workspacePath.contains('\u0000')) {
      return null;
    }

    final lexicalRoots = <String>[];
    for (final rawRoot in allowedRoots) {
      final trimmed = rawRoot.trim();
      if (trimmed.isEmpty || trimmed.contains('\u0000')) continue;
      lexicalRoots.add(p.normalize(trimmed));
    }
    if (lexicalRoots.isEmpty) {
      return null;
    }

    final cleanWorkspace = workspacePath?.trim() ?? '';
    final baseDir = cleanWorkspace.isNotEmpty
        ? p.normalize(cleanWorkspace)
        : lexicalRoots.first;
    final trimmedRaw = rawPath.trim();
    if (trimmedRaw.isEmpty) {
      return null;
    }

    final lexicalCandidate = p.normalize(
      p.isAbsolute(trimmedRaw) ? trimmedRaw : p.join(baseDir, trimmedRaw),
    );

    // Reject obvious lexical escapes before touching the filesystem.
    final lexicallyContained = lexicalRoots.any(
      (root) =>
          p.equals(lexicalCandidate, root) ||
          p.isWithin(root, lexicalCandidate),
    );
    if (!lexicallyContained) {
      return null;
    }

    final canonicalRoots = <String>[
      for (final root in lexicalRoots) _canonicalizeRoot(root),
    ];

    final canonicalTarget = _canonicalizeCandidate(lexicalCandidate);
    if (canonicalTarget == null) {
      return null;
    }

    for (final canonicalRoot in canonicalRoots) {
      if (p.equals(canonicalTarget, canonicalRoot) ||
          p.isWithin(canonicalRoot, canonicalTarget)) {
        return canonicalTarget;
      }
    }
    return null;
  }

  static String _canonicalizeRoot(String normalizedRoot) {
    final resolved = _canonicalizeCandidate(normalizedRoot);
    return resolved ?? normalizedRoot;
  }

  static String? _canonicalizeCandidate(String normalizedPath) {
    final entityType = FileSystemEntity.typeSync(
      normalizedPath,
      followLinks: false,
    );
    if (entityType != FileSystemEntityType.notFound) {
      try {
        return p.normalize(File(normalizedPath).resolveSymbolicLinksSync());
      } on FileSystemException {
        // Broken symlink or unreadable target: fail closed.
        return null;
      }
    }

    // Target does not exist yet: walk up to the nearest existing ancestor,
    // canonicalize it, and re-join remaining relative segments safely.
    final trailingSegments = <String>[];
    var current = normalizedPath;
    while (FileSystemEntity.typeSync(current, followLinks: false) ==
        FileSystemEntityType.notFound) {
      final parent = p.dirname(current);
      if (p.equals(parent, current)) {
        return null;
      }
      final segment = p.basename(current);
      if (segment.isEmpty ||
          segment == '.' ||
          segment == '..' ||
          segment.contains('\u0000')) {
        return null;
      }
      trailingSegments.add(segment);
      current = parent;
    }

    final String canonicalAncestor;
    try {
      canonicalAncestor = p.normalize(
        Directory(current).resolveSymbolicLinksSync(),
      );
    } on FileSystemException {
      return null;
    }

    final rejoined = p.normalize(
      p.joinAll(<String>[canonicalAncestor, ...trailingSegments.reversed]),
    );
    if (!p.equals(rejoined, canonicalAncestor) &&
        !p.isWithin(canonicalAncestor, rejoined)) {
      return null;
    }
    return rejoined;
  }
}
