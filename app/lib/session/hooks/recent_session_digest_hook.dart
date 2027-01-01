import 'dart:io';

import '../polyglot_db.dart';
import '../transcript_models.dart';
import 'hook_models.dart';

/// Lightweight recent-session summary record consumed by
/// [RecentSessionDigestHookPlugin] without coupling tests to SQLite.
final class RecentSessionDigestRecord {
  const RecentSessionDigestRecord({
    required this.sessionId,
    required this.title,
    required this.agentId,
    required this.workspacePath,
    required this.updatedAt,
    this.lastUserPrompt,
    this.lastAssistantSnippet,
  });

  final String sessionId;
  final String title;
  final String agentId;
  final String workspacePath;
  final DateTime updatedAt;
  final String? lastUserPrompt;
  final String? lastAssistantSnippet;
}

/// Callback supplying candidate recent sessions for the current workspace scope.
typedef RecentSessionsLoader =
    List<RecentSessionDigestRecord> Function({
      required String excludeSessionId,
      required String workspacePath,
      required int maxSessions,
    });

/// Built-in `SessionStart` hook plugin that reads scoped recent sessions from
/// `polyglot.db` and injects a bounded Markdown digest into new sessions
/// (`ADR 0008 M1`).
///
/// Privacy & scoping invariants:
/// - Mainline only (`branchScope == HookBranchScope.mainline`).
/// - Strictly scoped to the same normalized `workspacePath` (or folderless
///   general threads when `workspacePath` is empty); never crosses repository
///   boundaries.
/// - Excludes the active `sessionId` and empty sessions.
final class RecentSessionDigestHookPlugin extends BaseLifecycleHookRunner {
  RecentSessionDigestHookPlugin({
    required this.loader,
    this.isEnabled,
    this.maxSessions = defaultMaxSessions,
    this.maxDigestChars = defaultMaxDigestChars,
  });

  /// Creates a production plugin backed directly by [PolyglotDatabase].
  factory RecentSessionDigestHookPlugin.fromDatabase(
    PolyglotDatabase database, {
    bool Function()? isEnabled,
    int maxSessions = defaultMaxSessions,
    int maxDigestChars = defaultMaxDigestChars,
  }) {
    return RecentSessionDigestHookPlugin(
      loader: ({
        required String excludeSessionId,
        required String workspacePath,
        required int maxSessions,
      }) => loadRecentSessionsFromDatabase(
        database,
        excludeSessionId: excludeSessionId,
        workspacePath: workspacePath,
        maxSessions: maxSessions,
      ),
      isEnabled: isEnabled,
      maxSessions: maxSessions,
      maxDigestChars: maxDigestChars,
    );
  }

  /// Stable plugin ID (`ADR 0008 §4`).
  static const String pluginId = 'recent-session-digest';

  /// Maximum number of prior sessions summarized into one digest.
  static const int defaultMaxSessions = 4;

  /// Default per-plugin character budget (well within the 8 KB pipeline cap).
  static const int defaultMaxDigestChars = 3072;

  static const int _maxPromptSnippetChars = 160;
  static const int _maxAssistantSnippetChars = 240;

  final RecentSessionsLoader loader;
  final bool Function()? isEnabled;
  final int maxSessions;
  final int maxDigestChars;

  @override
  String get id => pluginId;

  @override
  bool get enabled => isEnabled?.call() ?? true;

  @override
  Future<SessionLifecycleHookResult?> onSessionStart(
    SessionLifecycleContext context,
  ) async {
    if (!enabled || context.branchScope != HookBranchScope.mainline) {
      return null;
    }
    final records = loader(
      excludeSessionId: context.sessionId,
      workspacePath: context.workspacePath,
      maxSessions: maxSessions,
    );
    if (records.isEmpty) return null;

    final digest = formatDigest(
      records,
      workspacePath: context.workspacePath,
      maxChars: maxDigestChars,
    );
    if (digest.isEmpty) return null;
    return SessionLifecycleHookResult(systemPromptBlocks: <String>[digest]);
  }

  /// Normalizes a workspace path for strict same-workspace scoping.
  static String normalizeWorkspaceKey(String raw) {
    var normalized = raw.trim().replaceAll('\\', '/');
    while (normalized.length > 1 && normalized.endsWith('/')) {
      normalized = normalized.substring(0, normalized.length - 1);
    }
    return Platform.isWindows ? normalized.toLowerCase() : normalized;
  }

  /// Reads up to [maxSessions] recent non-empty sessions matching
  /// [workspacePath] from [database] in `< 5 ms`.
  static List<RecentSessionDigestRecord> loadRecentSessionsFromDatabase(
    PolyglotDatabase database, {
    required String excludeSessionId,
    required String workspacePath,
    int maxSessions = defaultMaxSessions,
  }) {
    final targetKey = normalizeWorkspaceKey(workspacePath);
    final matching = database.loadRecentSessionHeadersForWorkspace(
      excludeSessionId: excludeSessionId,
      normalizedWorkspaceKey: targetKey,
      caseInsensitive: Platform.isWindows,
      limit: maxSessions * 2,
    );

    final results = <RecentSessionDigestRecord>[];
    for (final header in matching) {
      if (results.length >= maxSessions) break;
      final page = database.loadSessionEntriesPage(header.id, limit: 16);
      final entries = page.entries;
      String? lastUser;
      String? lastAssistant;
      for (var i = entries.length - 1; i >= 0; i--) {
        final entry = entries[i];
        if (entry.detached ||
            (entry.branchId != null && entry.branchId!.isNotEmpty) ||
            (entry.subagentId != null && entry.subagentId!.isNotEmpty)) {
          continue;
        }
        if (lastAssistant == null && entry is AssistantMessageEntry) {
          final text = _compactSnippet(entry.text, _maxAssistantSnippetChars);
          if (text.isNotEmpty) lastAssistant = text;
        } else if (lastUser == null && entry is UserPromptEntry) {
          final text = _compactSnippet(entry.text, _maxPromptSnippetChars);
          if (text.isNotEmpty) lastUser = text;
        }
        if (lastUser != null && lastAssistant != null) break;
      }
      if (lastUser == null && lastAssistant == null) continue;
      results.add(
        RecentSessionDigestRecord(
          sessionId: header.id,
          title: header.displayTitle,
          agentId: header.agentProfileId,
          workspacePath: header.workspacePath,
          updatedAt:
              header.updatedAt ??
              header.createdAt ??
              DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
          lastUserPrompt: lastUser,
          lastAssistantSnippet: lastAssistant,
        ),
      );
    }
    return results;
  }

  /// Formats [records] into a concise, bounded Markdown context block.
  static String formatDigest(
    List<RecentSessionDigestRecord> records, {
    required String workspacePath,
    int maxChars = defaultMaxDigestChars,
  }) {
    if (records.isEmpty || maxChars <= 0) return '';
    final scopeLabel = workspacePath.trim().isEmpty
        ? 'General (no workspace)'
        : workspacePath.trim();
    final buf = StringBuffer()
      ..writeln('Recent Polyglot sessions in this scope ($scopeLabel):')
      ..writeln(
        'Use this only as background continuity if relevant to the current request.',
      );

    var addedAny = false;
    for (final rec in records) {
      final entryBuf = StringBuffer()
        ..writeln(
          '- [${rec.updatedAt.toUtc().toIso8601String().substring(0, 16)}Z · ${rec.agentId}] ${rec.title}',
        );
      if (rec.lastUserPrompt != null && rec.lastUserPrompt!.isNotEmpty) {
        entryBuf.writeln('  Last request: ${rec.lastUserPrompt}');
      }
      if (rec.lastAssistantSnippet != null &&
          rec.lastAssistantSnippet!.isNotEmpty) {
        entryBuf.writeln('  Last outcome: ${rec.lastAssistantSnippet}');
      }
      final chunk = entryBuf.toString();
      if (buf.length + chunk.length > maxChars) {
        if (!addedAny) {
          final remain = maxChars - buf.length;
          if (remain > 24) {
            buf.write(chunk.substring(0, remain));
            addedAny = true;
          }
        }
        break;
      }
      buf.write(chunk);
      addedAny = true;
    }

    return addedAny ? buf.toString().trim() : '';
  }

  static String _compactSnippet(String raw, int maxLen) {
    final collapsed = raw.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (collapsed.isEmpty) return '';
    if (collapsed.length <= maxLen) return collapsed;
    return '${collapsed.substring(0, maxLen - 1)}…';
  }
}
