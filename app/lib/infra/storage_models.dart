/// Shared storage read-model DTOs and FTS5 highlight constants.
///
/// Origin: ADR 0010 (Phase 1) — extracted from `PolyglotDatabase` so read-only
/// consumers in `agents/`, `session/`, `services/`, and `ui/` can handle search
/// hits and storage telemetry without importing SQLite persistence directly.
library;

/// Highlight delimiters used in [TranscriptSearchHit.snippet] returned by FTS5.
const String kSearchHighlightStart = '\uE000';
const String kSearchHighlightEnd = '\uE001';

/// Single cross-session full-text search hit returned by transcript search.
final class TranscriptSearchHit {
  const TranscriptSearchHit({
    required this.sessionId,
    required this.sessionTitle,
    required this.workspacePath,
    required this.activeAgentId,
    required this.entryKind,
    required this.snippet,
    required this.updatedAtMs,
    this.entryId,
    this.matchCount = 1,
  });

  final String sessionId;
  final String sessionTitle;
  final String workspacePath;
  final String activeAgentId;

  /// Matching entry ID, or `null` when the hit matched the session title.
  final String? entryId;

  /// `'title'`, `'user'`, or `'assistant'`.
  final String entryKind;

  /// Excerpt with matched tokens wrapped in [kSearchHighlightStart]..[kSearchHighlightEnd].
  final String snippet;
  final int updatedAtMs;
  final int matchCount;
}

/// Developer-only storage telemetry surfaced strictly when `Developer diagnostics` is ON.
final class PolyglotStorageStats {
  const PolyglotStorageStats({
    required this.agentCount,
    required this.cachedModelCount,
    required this.sessionCount,
    required this.databasePath,
    this.fileSizeBytes = 0,
  });

  final int agentCount;
  final int cachedModelCount;
  final int sessionCount;
  final String databasePath;
  final int fileSizeBytes;
}
