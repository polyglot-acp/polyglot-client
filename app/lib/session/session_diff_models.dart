import 'dart:io';

import 'package:acp/acp.dart';
import 'package:path/path.dart' as p;

final RegExp _leadingDriveSlashRe = RegExp(r'^/[A-Za-z]:[/\\]');
final RegExp _trailingSlashRe = RegExp(r'/$');

/// Normalizes ACP file paths across platforms (strips leading `/C:/` drive
/// prefixes emitted by some Windows agents and normalizes separators).
///
/// Origin: ADR 0003 / ADR 0010 — shared leaf utility decoupled from
/// `transcript_models.dart` so `remote_catalog_state.dart` stays acyclic.
String normalizeAcpPath(String raw) {
  var cleaned = raw.trim();
  if (cleaned.startsWith('file://')) {
    cleaned = Uri.tryParse(cleaned)?.toFilePath() ?? cleaned;
  }
  if (_leadingDriveSlashRe.hasMatch(cleaned)) {
    cleaned = cleaned.substring(1);
  }
  return cleaned.replaceAll('\\', '/');
}

/// Returns a canonical lookup key for [rawPath] normalized via
/// [normalizeAcpPath] and lowercased on Windows.
String canonicalFileKey(String rawPath) {
  final norm = normalizeAcpPath(rawPath);
  return Platform.isWindows ? norm.toLowerCase() : norm;
}

/// Computes a display path relative to [workspacePath] when possible.
String displayRelativePath(String rawPath, String workspacePath) {
  final normPath = normalizeAcpPath(rawPath);
  final normWs = normalizeAcpPath(workspacePath)
      .replaceFirst(_trailingSlashRe, '');
  final comparePath = Platform.isWindows ? normPath.toLowerCase() : normPath;
  final compareWs = Platform.isWindows ? normWs.toLowerCase() : normWs;
  if (compareWs.isNotEmpty && comparePath.startsWith('$compareWs/')) {
    return normPath.substring(normWs.length + 1);
  }
  return normPath;
}

/// Counts added and removed lines in a single-hunk diff replacement.
(int added, int removed) countDiffLineDelta(String? oldText, String newText) {
  final oldLines = (oldText == null || oldText.isEmpty)
      ? const <String>[]
      : oldText.split('\n');
  final newLines = newText.isEmpty ? const <String>[] : newText.split('\n');
  if (oldLines.isEmpty) return (newLines.length, 0);
  if (newLines.isEmpty) return (0, oldLines.length);

  var prefix = 0;
  while (prefix < oldLines.length &&
      prefix < newLines.length &&
      oldLines[prefix] == newLines[prefix]) {
    prefix++;
  }
  var suffix = 0;
  while (suffix < oldLines.length - prefix &&
      suffix < newLines.length - prefix &&
      oldLines[oldLines.length - 1 - suffix] ==
          newLines[newLines.length - 1 - suffix]) {
    suffix++;
  }
  final removed = (oldLines.length - prefix - suffix).clamp(0, oldLines.length);
  final added = (newLines.length - prefix - suffix).clamp(0, newLines.length);
  return (added, removed);
}

/// Immutable diff entry surfaced in the Review tab and expandable tool rows.
///
/// Origin: ADR 0003 / ADR 0010 — pure leaf session diff model shared by
/// `SessionSnapshot` and `RemoteSessionCatalogOverlay`.
final class SessionDiffEntry {
  const SessionDiffEntry({
    required this.id,
    required this.toolCallId,
    required this.path,
    required this.displayPath,
    required this.newText,
    required this.status,
    required this.addedLines,
    required this.removedLines,
    this.oldText,
    this.isDeleted = false,
    this.editCount = 1,
  });

  final String id;
  final String toolCallId;
  final String path;
  final String displayPath;
  final String? oldText;
  final String newText;
  final ToolCallStatus status;
  final int addedLines;
  final int removedLines;
  final bool isDeleted;
  final int editCount;

  bool get isPending =>
      status == ToolCallStatus.pending || status == ToolCallStatus.inProgress;

  String get fileName {
    final base = p.posix.basename(normalizeAcpPath(path));
    return base.isNotEmpty ? base : displayPath;
  }
}

/// Immutable deduplicated file touched during a session (surfaced in the
/// Changes tab).
///
/// Origin: ADR 0003 / ADR 0010 — pure leaf session file-change model shared by
/// `SessionSnapshot` and `RemoteSessionCatalogOverlay`.
final class SessionFileChange {
  const SessionFileChange({
    required this.path,
    required this.displayPath,
    required this.status,
    required this.kind,
    required this.addedLines,
    required this.removedLines,
    required this.hasDiff,
    this.latestToolCallId,
    this.isDeleted = false,
  });

  final String path;
  final String displayPath;
  final ToolCallStatus status;
  final String kind;
  final int addedLines;
  final int removedLines;
  final bool hasDiff;
  final String? latestToolCallId;
  final bool isDeleted;

  bool get isPending =>
      status == ToolCallStatus.pending || status == ToolCallStatus.inProgress;

  String get fileName {
    final base = p.posix.basename(normalizeAcpPath(path));
    return base.isNotEmpty ? base : displayPath;
  }
}
