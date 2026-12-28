import 'dart:convert';
import 'dart:io';

import 'package:acp/acp.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import '../agents/agent_adapter.dart';
import '../agents/agent_ports.dart';
import '../agents/agent_profile.dart';
import '../agents/agent_quota.dart';
import '../infra/storage_models.dart';
import 'agent_state_event.dart';
import 'transcript_models.dart';

export '../infra/storage_models.dart';

/// Indexed reverse-chronological page of persisted transcript entries returned
/// by [PolyglotDatabase.loadSessionEntriesPage].
final class TranscriptEntryPage {
  const TranscriptEntryPage({
    required this.entries,
    required this.seqs,
    required this.totalEntryCount,
    required this.hasMoreBefore,
    this.oldestSeq,
  });

  final List<TranscriptEntry> entries;
  final List<int> seqs;
  final int totalEntryCount;
  final bool hasMoreBefore;
  final int? oldestSeq;
}

/// WAL-mode SQLite persistence layer for Polyglot (`polyglot.db`).
///
/// Stores sessions, cross-provider transcript turns, diffs, plans, custom ACP
/// agent profiles, and per-agent cached capability schemas (`configOptions`,
/// tier labels, slash commands) while keeping `settings.json` small and
/// human-editable for UI preferences.
final class PolyglotDatabase implements AgentCatalogStore {
  PolyglotDatabase._(this._db, this.path) {
    _configureAndMigrate();
  }

  /// Opens (or creates) the persistent SQLite database at [filePath].
  factory PolyglotDatabase.open(String filePath) {
    final parent = Directory(p.dirname(filePath));
    if (!parent.existsSync()) {
      parent.createSync(recursive: true);
    }
    final db = sqlite3.open(filePath);
    return PolyglotDatabase._(db, filePath);
  }

  /// Opens an isolated in-memory database for unit/widget tests.
  factory PolyglotDatabase.inMemory() =>
      PolyglotDatabase._(sqlite3.openInMemory(), ':memory:');

  final Database _db;
  final String path;
  bool _closed = false;
  bool _fts5Available = false;
  final Map<String, _PersistedSessionTrack> _persistedTracks =
      <String, _PersistedSessionTrack>{};

  /// Number of `transcript_entries` rows written by the most recent [saveSession]
  /// call (used by performance benchmarks to verify incremental `O(Δ)` writes).
  int lastSaveWrittenEntryCount = 0;

  /// Number of `transcript_search_fts` rows written by the most recent
  /// [saveSession] call.
  int lastSaveWrittenFtsCount = 0;

  /// Whether SQLite FTS5 full-text search is active on this database.
  bool get isFts5Available => _fts5Available;

  void _configureAndMigrate() {
    if (path != ':memory:') {
      _db.execute('PRAGMA journal_mode = WAL;');
      _db.execute('PRAGMA synchronous = NORMAL;');
    }
    _db.execute('PRAGMA busy_timeout = 5000;');
    _db.execute('PRAGMA foreign_keys = ON;');

    _db.execute('''
CREATE TABLE IF NOT EXISTS sessions (
  id TEXT PRIMARY KEY,
  workspace_path TEXT NOT NULL,
  title TEXT,
  active_agent_id TEXT NOT NULL,
  acp_session_id TEXT,
  pinned INTEGER NOT NULL DEFAULT 0,
  parent_session_id TEXT,
  participating_agents_json TEXT NOT NULL DEFAULT '[]',
  plan_json TEXT NOT NULL DEFAULT '[]',
  config_options_json TEXT NOT NULL DEFAULT '[]',
  commands_json TEXT NOT NULL DEFAULT '[]',
  usage_json TEXT NOT NULL DEFAULT '{}',
  active_tier_label TEXT,
  active_goal_json TEXT,
  queued_prompts_json TEXT,
  bypass_permissions INTEGER NOT NULL DEFAULT 0,
  mainline_epoch INTEGER NOT NULL DEFAULT 0,
  side_branches_json TEXT NOT NULL DEFAULT '[]',
  branch_handles_json TEXT NOT NULL DEFAULT '[]',
  created_at_ms INTEGER NOT NULL,
  updated_at_ms INTEGER NOT NULL
);

CREATE TABLE IF NOT EXISTS transcript_entries (
  id TEXT NOT NULL,
  session_id TEXT NOT NULL,
  seq INTEGER NOT NULL,
  kind TEXT NOT NULL,
  agent_id TEXT,
  model_id TEXT,
  model_label TEXT,
  branch_id TEXT,
  detached INTEGER NOT NULL DEFAULT 0,
  detached_at_epoch INTEGER,
  payload_json TEXT NOT NULL,
  timestamp_ms INTEGER NOT NULL,
  PRIMARY KEY (session_id, seq),
  FOREIGN KEY (session_id) REFERENCES sessions(id) ON DELETE CASCADE
);

CREATE INDEX IF NOT EXISTS idx_sessions_updated
  ON sessions(pinned DESC, updated_at_ms DESC);

CREATE TABLE IF NOT EXISTS agent_profiles (
  id TEXT PRIMARY KEY,
  name TEXT NOT NULL,
  command TEXT NOT NULL,
  args_json TEXT NOT NULL DEFAULT '[]',
  env_json TEXT NOT NULL DEFAULT '{}',
  login_hint TEXT,
  provider_kind TEXT NOT NULL DEFAULT 'custom',
  created_at_ms INTEGER NOT NULL
);

CREATE TABLE IF NOT EXISTS agent_capabilities_cache (
  agent_id TEXT PRIMARY KEY,
  payload_json TEXT NOT NULL,
  updated_at_ms INTEGER NOT NULL
);

CREATE TABLE IF NOT EXISTS agent_quota_cache (
  agent_id TEXT PRIMARY KEY,
  payload_json TEXT NOT NULL,
  updated_at_ms INTEGER NOT NULL
);

CREATE TABLE IF NOT EXISTS session_provider_sessions (
  session_id TEXT NOT NULL,
  agent_id TEXT NOT NULL,
  acp_session_id TEXT NOT NULL,
  synced_entry_count INTEGER NOT NULL DEFAULT 0,
  branch_id TEXT,
  mainline_epoch INTEGER NOT NULL DEFAULT 0,
  synced_up_to_entry_id TEXT,
  invalidated INTEGER NOT NULL DEFAULT 0,
  PRIMARY KEY (session_id, agent_id),
  FOREIGN KEY (session_id) REFERENCES sessions(id) ON DELETE CASCADE
);
''');

    // Idempotent schema migrations for databases created prior to
    // `active_goal_json` and `queued_prompts_json`.
    try {
      final cols = _db.select('PRAGMA table_info(sessions);');
      if (!cols.any((row) => row['name'] == 'active_goal_json')) {
        _db.execute('ALTER TABLE sessions ADD COLUMN active_goal_json TEXT;');
      }
      if (!cols.any((row) => row['name'] == 'queued_prompts_json')) {
        _db.execute(
          'ALTER TABLE sessions ADD COLUMN queued_prompts_json TEXT;',
        );
      }
      if (!cols.any((row) => row['name'] == 'bypass_permissions')) {
        _db.execute(
          'ALTER TABLE sessions ADD COLUMN bypass_permissions INTEGER NOT NULL DEFAULT 0;',
        );
      }
      if (!cols.any((row) => row['name'] == 'mainline_epoch')) {
        _db.execute(
          'ALTER TABLE sessions ADD COLUMN mainline_epoch INTEGER NOT NULL DEFAULT 0;',
        );
      }
      if (!cols.any((row) => row['name'] == 'side_branches_json')) {
        _db.execute(
          "ALTER TABLE sessions ADD COLUMN side_branches_json TEXT NOT NULL DEFAULT '[]';",
        );
      }
      if (!cols.any((row) => row['name'] == 'branch_handles_json')) {
        _db.execute(
          "ALTER TABLE sessions ADD COLUMN branch_handles_json TEXT NOT NULL DEFAULT '[]';",
        );
      }
      final entryCols = _db.select('PRAGMA table_info(transcript_entries);');
      if (!entryCols.any((row) => row['name'] == 'branch_id')) {
        _db.execute(
          'ALTER TABLE transcript_entries ADD COLUMN branch_id TEXT;',
        );
      }
      if (!entryCols.any((row) => row['name'] == 'detached')) {
        _db.execute(
          'ALTER TABLE transcript_entries ADD COLUMN detached INTEGER NOT NULL DEFAULT 0;',
        );
      }
      if (!entryCols.any((row) => row['name'] == 'detached_at_epoch')) {
        _db.execute(
          'ALTER TABLE transcript_entries ADD COLUMN detached_at_epoch INTEGER;',
        );
      }
      final affCols = _db.select(
        'PRAGMA table_info(session_provider_sessions);',
      );
      if (!affCols.any((row) => row['name'] == 'branch_id')) {
        _db.execute(
          'ALTER TABLE session_provider_sessions ADD COLUMN branch_id TEXT;',
        );
      }
      if (!affCols.any((row) => row['name'] == 'mainline_epoch')) {
        _db.execute(
          'ALTER TABLE session_provider_sessions ADD COLUMN mainline_epoch INTEGER NOT NULL DEFAULT 0;',
        );
      }
      if (!affCols.any((row) => row['name'] == 'synced_up_to_entry_id')) {
        _db.execute(
          'ALTER TABLE session_provider_sessions ADD COLUMN synced_up_to_entry_id TEXT;',
        );
      }
      if (!affCols.any((row) => row['name'] == 'invalidated')) {
        _db.execute(
          'ALTER TABLE session_provider_sessions ADD COLUMN invalidated INTEGER NOT NULL DEFAULT 0;',
        );
      }
    } catch (_) {
      // Columns already exist.
    }

    try {
      _db.execute(
        'CREATE INDEX IF NOT EXISTS idx_transcript_entries_session_branch '
        'ON transcript_entries(session_id, branch_id, detached, seq);',
      );
    } catch (_) {
      // Index creation best-effort on legacy SQLite builds.
    }

    // M4-D: FTS5 full-text search virtual table indexing session titles and
    // user/assistant transcript text, with one-time backfill for existing DBs.
    try {
      _db.execute('''
CREATE VIRTUAL TABLE IF NOT EXISTS transcript_search_fts USING fts5(
  session_id UNINDEXED,
  entry_id UNINDEXED,
  entry_kind UNINDEXED,
  content,
  tokenize = 'unicode61 remove_diacritics 2'
);
''');
      _fts5Available = true;
      _backfillFtsIfNeeded();
    } catch (_) {
      _fts5Available = false;
    }
  }

  void _backfillFtsIfNeeded() {
    if (!_fts5Available || _closed) return;
    final sessionCount =
        (_db.select('SELECT COUNT(*) AS c FROM sessions;').first['c']
            as int?) ??
        0;
    if (sessionCount == 0) return;
    final ftsCount =
        (_db
                .select('SELECT COUNT(*) AS c FROM transcript_search_fts;')
                .first['c']
            as int?) ??
        0;
    if (ftsCount > 0) return;

    _db.execute('BEGIN IMMEDIATE;');
    try {
      final insertFts = _db.prepare(
        'INSERT INTO transcript_search_fts (session_id, entry_id, entry_kind, content) '
        'VALUES (?, ?, ?, ?);',
      );
      try {
        final sessRows = _db.select('SELECT id, title FROM sessions;');
        for (final row in sessRows) {
          final sid = row['id'] as String;
          final title = (row['title'] as String?)?.trim();
          if (title != null && title.isNotEmpty) {
            insertFts.execute([sid, '', 'title', title]);
          }
        }
        final entryRows = _db.select(
          'SELECT id, session_id, kind, payload_json FROM transcript_entries '
          "WHERE kind IN ('user', 'assistant', 'compaction', 'child_completion') AND detached = 0 AND branch_id IS NULL;",
        );
        for (final row in entryRows) {
          final text = _extractSearchableText(
            row['kind'] as String,
            row['payload_json'] as String,
          );
          if (text != null && text.isNotEmpty) {
            insertFts.execute([
              row['session_id'] as String,
              row['id'] as String,
              row['kind'] as String,
              text,
            ]);
          }
        }
      } finally {
        insertFts.close();
      }
      _db.execute('COMMIT;');
    } catch (_) {
      _db.execute('ROLLBACK;');
    }
  }

  static String? _extractSearchableText(String kind, String payloadJson) {
    if (kind != 'user' &&
        kind != 'assistant' &&
        kind != 'compaction' &&
        kind != 'child_completion') {
      return null;
    }
    try {
      final decoded = jsonDecode(payloadJson);
      if (decoded is Map<Object?, Object?>) {
        if (kind == 'compaction') {
          final summary = (decoded['summary'] as String?)?.trim() ?? '';
          final error = (decoded['error'] as String?)?.trim() ?? '';
          final combined = '$summary $error'.trim();
          return combined.isNotEmpty ? combined : null;
        }
        if (kind == 'child_completion') {
          final title = (decoded['childTitle'] as String?)?.trim() ?? '';
          final summary = (decoded['summary'] as String?)?.trim() ?? '';
          final error = (decoded['error'] as String?)?.trim() ?? '';
          final combined = '$title $summary $error'.trim();
          return combined.isNotEmpty ? combined : null;
        }
        final text = decoded['text'];
        if (text is String) {
          final trimmed = text.trim();
          if (trimmed.isNotEmpty) return trimmed;
        }
      }
    } catch (_) {}
    return null;
  }

  /// Persists [snapshot] and its transcript entries atomically.
  ///
  /// When [persistQueue] is `true`, staged [SessionSnapshot.queuedPrompts] are
  /// stored in `queued_prompts_json` so they restore cleanly (paused) across
  /// restarts; otherwise queued prompts remain strictly ephemeral in memory.
  void saveSession(SessionSnapshot snapshot, {bool persistQueue = false}) {
    if (_closed) return;
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final createdMs = snapshot.createdAt?.millisecondsSinceEpoch ?? nowMs;
    final updatedMs = snapshot.updatedAt?.millisecondsSinceEpoch ?? nowMs;

    final planJson = jsonEncode(
      snapshot.plan.map((e) => e.toJson()).toList(growable: false),
    );
    final cfgJson = jsonEncode(
      snapshot.configOptions.map((c) => c.toJson()).toList(growable: false),
    );
    final cmdJson = jsonEncode(
      snapshot.availableCommands.map((c) => c.toJson()).toList(growable: false),
    );
    final usageJson = jsonEncode(snapshot.usage.toJson());
    final activeGoalJson =
        snapshot.activeGoal != null &&
            snapshot.activeGoal!.status != GoalStatus.idle
        ? jsonEncode(snapshot.activeGoal!.toJson())
        : null;
    final queuedPromptsJson = persistQueue && snapshot.queuedPrompts.isNotEmpty
        ? jsonEncode(
            snapshot.queuedPrompts
                .map((q) => q.toJson())
                .toList(growable: false),
          )
        : null;

    final sideBranchesJson = jsonEncode(
      snapshot.sideBranches.map((b) => b.toJson()).toList(growable: false),
    );
    final branchHandlesJson = jsonEncode(
      snapshot.branchHandles.map((h) => h.toJson()).toList(growable: false),
    );

    _db.execute('BEGIN IMMEDIATE;');
    try {
      _db.execute(
        '''
INSERT INTO sessions (
  id, workspace_path, title, active_agent_id, acp_session_id, pinned,
  parent_session_id, participating_agents_json, plan_json, config_options_json,
  commands_json, usage_json, active_tier_label, active_goal_json,
  queued_prompts_json, bypass_permissions, mainline_epoch, side_branches_json,
  branch_handles_json, created_at_ms, updated_at_ms
) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
ON CONFLICT(id) DO UPDATE SET
  workspace_path = excluded.workspace_path,
  title = excluded.title,
  active_agent_id = excluded.active_agent_id,
  acp_session_id = excluded.acp_session_id,
  pinned = excluded.pinned,
  parent_session_id = excluded.parent_session_id,
  participating_agents_json = excluded.participating_agents_json,
  plan_json = excluded.plan_json,
  config_options_json = excluded.config_options_json,
  commands_json = excluded.commands_json,
  usage_json = excluded.usage_json,
  active_tier_label = excluded.active_tier_label,
  active_goal_json = excluded.active_goal_json,
  queued_prompts_json = excluded.queued_prompts_json,
  bypass_permissions = excluded.bypass_permissions,
  mainline_epoch = excluded.mainline_epoch,
  side_branches_json = excluded.side_branches_json,
  branch_handles_json = excluded.branch_handles_json,
  updated_at_ms = excluded.updated_at_ms;
''',
        [
          snapshot.id,
          snapshot.workspacePath,
          snapshot.title,
          snapshot.agentProfileId,
          snapshot.acpSessionId,
          snapshot.pinned ? 1 : 0,
          snapshot.parentSessionId,
          jsonEncode(snapshot.effectiveParticipatingAgentIds),
          planJson,
          cfgJson,
          cmdJson,
          usageJson,
          snapshot.activeTierLabel,
          activeGoalJson,
          queuedPromptsJson,
          snapshot.bypassPermissions ? 1 : 0,
          snapshot.mainlineEpoch,
          sideBranchesJson,
          branchHandlesJson,
          createdMs,
          updatedMs,
        ],
      );

      var writtenEntries = 0;
      var writtenFts = 0;
      final track = _persistedTracks[snapshot.id];

      final providerMap = Map<String, ProviderSessionAffinity>.of(
        snapshot.providerSessions,
      );
      final activeAcp = snapshot.acpSessionId;
      if (activeAcp != null &&
          activeAcp.isNotEmpty &&
          !providerMap.containsKey(snapshot.agentProfileId)) {
        providerMap[snapshot.agentProfileId] = ProviderSessionAffinity(
          acpSessionId: activeAcp,
          syncedEntryCount: (snapshot.entriesLoaded && !snapshot.hasMoreBefore)
              ? snapshot.entries.length
              : (snapshot.totalEntryCount ?? snapshot.persistedEntryCount),
        );
      }
      final providerKey = _providerSessionsFingerprint(providerMap);

      // Guard against truncating earlier persisted entries when a session is
      // currently viewing a paginated tail window (`hasMoreBefore == true`).
      if (snapshot.entriesLoaded && !snapshot.hasMoreBefore) {
        final currEntries = snapshot.entries;
        if (track == null) {
          _db.execute('DELETE FROM transcript_entries WHERE session_id = ?;', [
            snapshot.id,
          ]);
          if (currEntries.isNotEmpty) {
            final insertEntry = _db.prepare('''
INSERT OR REPLACE INTO transcript_entries (
  id, session_id, seq, kind, agent_id, model_id, model_label,
  branch_id, detached, detached_at_epoch, payload_json, timestamp_ms
) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
''');
            try {
              for (var i = 0; i < currEntries.length; i++) {
                final entry = currEntries[i];
                final serialized = _serializeEntry(entry);
                insertEntry.execute([
                  entry.id,
                  snapshot.id,
                  i,
                  serialized.kind,
                  serialized.agentId,
                  serialized.modelId,
                  serialized.modelLabel,
                  entry.branchId,
                  entry.detached ? 1 : 0,
                  entry.detachedAtEpoch,
                  jsonEncode(serialized.payload),
                  entry.timestamp.millisecondsSinceEpoch,
                ]);
                writtenEntries++;
              }
            } finally {
              insertEntry.close();
            }
          }

          if (_fts5Available) {
            _db.execute(
              'DELETE FROM transcript_search_fts WHERE session_id = ?;',
              [snapshot.id],
            );
            final insertFts = _db.prepare(
              'INSERT INTO transcript_search_fts (session_id, entry_id, entry_kind, content) '
              'VALUES (?, ?, ?, ?);',
            );
            try {
              final title = snapshot.displayTitle.trim();
              if (title.isNotEmpty) {
                insertFts.execute([snapshot.id, '', 'title', title]);
                writtenFts++;
              }
              for (final entry in currEntries) {
                final ftsRow = _ftsRowForEntry(entry);
                if (ftsRow != null) {
                  insertFts.execute([
                    snapshot.id,
                    entry.id,
                    ftsRow.kind,
                    ftsRow.text,
                  ]);
                  writtenFts++;
                }
              }
            } finally {
              insertFts.close();
            }
          }
        } else {
          // Incremental O(Δ) sync: only write entries whose immutable object
          // reference changed or were newly appended, and trim any shortened tail.
          final prevEntries = track.entries;
          final changedIndices = <int>[];
          final removedFtsIds = <String>[];

          final minLen = prevEntries.length < currEntries.length
              ? prevEntries.length
              : currEntries.length;
          for (var i = 0; i < minLen; i++) {
            final prev = prevEntries[i];
            final curr = currEntries[i];
            if (!identical(prev, curr)) {
              changedIndices.add(i);
              if (_ftsRowForEntry(prev) != null) {
                removedFtsIds.add(prev.id);
              }
              if (prev.id != curr.id && _ftsRowForEntry(curr) != null) {
                removedFtsIds.add(curr.id);
              }
            }
          }
          for (var i = minLen; i < currEntries.length; i++) {
            changedIndices.add(i);
          }
          if (currEntries.length < prevEntries.length) {
            _db.execute(
              'DELETE FROM transcript_entries WHERE session_id = ? AND seq >= ?;',
              [snapshot.id, currEntries.length],
            );
            for (var i = currEntries.length; i < prevEntries.length; i++) {
              if (_ftsRowForEntry(prevEntries[i]) != null) {
                removedFtsIds.add(prevEntries[i].id);
              }
            }
          }

          if (changedIndices.isNotEmpty) {
            final upsertEntry = _db.prepare('''
INSERT OR REPLACE INTO transcript_entries (
  id, session_id, seq, kind, agent_id, model_id, model_label,
  branch_id, detached, detached_at_epoch, payload_json, timestamp_ms
) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
''');
            try {
              for (final i in changedIndices) {
                final entry = currEntries[i];
                final serialized = _serializeEntry(entry);
                upsertEntry.execute([
                  entry.id,
                  snapshot.id,
                  i,
                  serialized.kind,
                  serialized.agentId,
                  serialized.modelId,
                  serialized.modelLabel,
                  entry.branchId,
                  entry.detached ? 1 : 0,
                  entry.detachedAtEpoch,
                  jsonEncode(serialized.payload),
                  entry.timestamp.millisecondsSinceEpoch,
                ]);
                writtenEntries++;
              }
            } finally {
              upsertEntry.close();
            }
          }

          if (_fts5Available) {
            final currTitle = snapshot.displayTitle.trim();
            if (currTitle != track.title) {
              _db.execute(
                "DELETE FROM transcript_search_fts WHERE session_id = ? AND entry_kind = 'title';",
                [snapshot.id],
              );
              if (currTitle.isNotEmpty) {
                _db.execute(
                  'INSERT INTO transcript_search_fts (session_id, entry_id, entry_kind, content) '
                  'VALUES (?, ?, ?, ?);',
                  [snapshot.id, '', 'title', currTitle],
                );
                writtenFts++;
              }
            }

            if (removedFtsIds.isNotEmpty) {
              final deleteFts = _db.prepare(
                'DELETE FROM transcript_search_fts WHERE session_id = ? AND entry_id = ?;',
              );
              try {
                for (final eid in removedFtsIds.toSet()) {
                  deleteFts.execute([snapshot.id, eid]);
                }
              } finally {
                deleteFts.close();
              }
            }

            if (changedIndices.isNotEmpty) {
              final ftsUpdates = <(String, String, String)>[];
              for (final i in changedIndices) {
                final entry = currEntries[i];
                final ftsRow = _ftsRowForEntry(entry);
                if (ftsRow != null) {
                  ftsUpdates.add((entry.id, ftsRow.kind, ftsRow.text));
                }
              }
              if (ftsUpdates.isNotEmpty) {
                final insertFts = _db.prepare(
                  'INSERT INTO transcript_search_fts (session_id, entry_id, entry_kind, content) '
                  'VALUES (?, ?, ?, ?);',
                );
                try {
                  for (final (eid, kind, text) in ftsUpdates) {
                    insertFts.execute([snapshot.id, eid, kind, text]);
                    writtenFts++;
                  }
                } finally {
                  insertFts.close();
                }
              }
            }
          }
        }
      } else if (snapshot.entriesLoaded &&
          snapshot.hasMoreBefore &&
          snapshot.entries.isNotEmpty) {
        // Paginated tail window: upsert loaded/newly-appended entries in place
        // without truncating earlier persisted rows (`seq < oldestLoadedSeq`).
        final existingSeqRows = _db.select(
          'SELECT id, seq FROM transcript_entries WHERE session_id = ?;',
          [snapshot.id],
        );
        final seqById = <String, int>{};
        var maxSeq = -1;
        for (final r in existingSeqRows) {
          final id = r['id'] as String?;
          final seq = (r['seq'] as int?) ?? 0;
          if (id != null && id.isNotEmpty) {
            seqById[id] = seq;
          }
          if (seq > maxSeq) maxSeq = seq;
        }
        final upsertEntry = _db.prepare('''
INSERT OR REPLACE INTO transcript_entries (
  id, session_id, seq, kind, agent_id, model_id, model_label,
  branch_id, detached, detached_at_epoch, payload_json, timestamp_ms
) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
''');
        try {
          for (final entry in snapshot.entries) {
            final seq = seqById[entry.id] ?? (++maxSeq);
            seqById[entry.id] = seq;
            final serialized = _serializeEntry(entry);
            upsertEntry.execute([
              entry.id,
              snapshot.id,
              seq,
              serialized.kind,
              serialized.agentId,
              serialized.modelId,
              serialized.modelLabel,
              entry.branchId,
              entry.detached ? 1 : 0,
              entry.detachedAtEpoch,
              jsonEncode(serialized.payload),
              entry.timestamp.millisecondsSinceEpoch,
            ]);
            writtenEntries++;
          }
        } finally {
          upsertEntry.close();
        }
        if (_fts5Available) {
          final currTitle = snapshot.displayTitle.trim();
          if (track == null || currTitle != track.title) {
            _db.execute(
              "DELETE FROM transcript_search_fts WHERE session_id = ? AND entry_kind = 'title';",
              [snapshot.id],
            );
            if (currTitle.isNotEmpty) {
              _db.execute(
                'INSERT INTO transcript_search_fts (session_id, entry_id, entry_kind, content) '
                'VALUES (?, ?, ?, ?);',
                [snapshot.id, '', 'title', currTitle],
              );
              writtenFts++;
            }
          }
          final deleteFts = _db.prepare(
            'DELETE FROM transcript_search_fts WHERE session_id = ? AND entry_id = ?;',
          );
          final insertFts = _db.prepare(
            'INSERT INTO transcript_search_fts (session_id, entry_id, entry_kind, content) '
            'VALUES (?, ?, ?, ?);',
          );
          try {
            for (final entry in snapshot.entries) {
              deleteFts.execute([snapshot.id, entry.id]);
              final ftsRow = _ftsRowForEntry(entry);
              if (ftsRow != null) {
                insertFts.execute([
                  snapshot.id,
                  entry.id,
                  ftsRow.kind,
                  ftsRow.text,
                ]);
                writtenFts++;
              }
            }
          } finally {
            deleteFts.close();
            insertFts.close();
          }
        }
      } else if (_fts5Available) {
        final currTitle = snapshot.displayTitle.trim();
        if (track == null || currTitle != track.title) {
          _db.execute(
            "DELETE FROM transcript_search_fts WHERE session_id = ? AND entry_kind = 'title';",
            [snapshot.id],
          );
          if (currTitle.isNotEmpty) {
            _db.execute(
              'INSERT INTO transcript_search_fts (session_id, entry_id, entry_kind, content) '
              'VALUES (?, ?, ?, ?);',
              [snapshot.id, '', 'title', currTitle],
            );
            writtenFts++;
          }
        }
      }

      if (track == null || track.providerSessionsKey != providerKey) {
        _db.execute(
          'DELETE FROM session_provider_sessions WHERE session_id = ?;',
          [snapshot.id],
        );
        if (providerMap.isNotEmpty) {
          final insertAff = _db.prepare('''
INSERT INTO session_provider_sessions (
  session_id, agent_id, acp_session_id, synced_entry_count,
  branch_id, mainline_epoch, synced_up_to_entry_id, invalidated
) VALUES (?, ?, ?, ?, ?, ?, ?, ?);
''');
          try {
            for (final entry in providerMap.entries) {
              insertAff.execute([
                snapshot.id,
                entry.key,
                entry.value.acpSessionId,
                entry.value.syncedEntryCount,
                entry.value.branchId,
                entry.value.mainlineEpoch,
                entry.value.syncedUpToEntryId,
                entry.value.invalidated ? 1 : 0,
              ]);
            }
          } finally {
            insertAff.close();
          }
        }
      }

      _db.execute('COMMIT;');
      lastSaveWrittenEntryCount = writtenEntries;
      lastSaveWrittenFtsCount = writtenFts;
      if (snapshot.entriesLoaded && !snapshot.hasMoreBefore) {
        _persistedTracks[snapshot.id] = _PersistedSessionTrack(
          entries: List<TranscriptEntry>.of(snapshot.entries, growable: false),
          title: snapshot.displayTitle.trim(),
          providerSessionsKey: providerKey,
        );
      } else if (track != null) {
        track.title = snapshot.displayTitle.trim();
        track.providerSessionsKey = providerKey;
      }
    } catch (_) {
      _db.execute('ROLLBACK;');
      rethrow;
    }
  }

  static ({String kind, String text})? _ftsRowForEntry(TranscriptEntry entry) {
    if (entry.detached || entry.branchId != null) return null;
    if (entry is UserPromptEntry) {
      final t = entry.text.trim();
      return t.isNotEmpty ? (kind: 'user', text: t) : null;
    }
    if (entry is AssistantMessageEntry) {
      final t = entry.text.trim();
      return t.isNotEmpty ? (kind: 'assistant', text: t) : null;
    }
    if (entry is CompactionEntry) {
      final summary = entry.summary?.trim() ?? '';
      final error = entry.error?.trim() ?? '';
      final combined = '$summary $error'.trim();
      return combined.isNotEmpty ? (kind: 'compaction', text: combined) : null;
    }
    if (entry is ChildCompletionEntry) {
      final title = entry.childTitle?.trim() ?? '';
      final summary = entry.summary?.trim() ?? '';
      final error = entry.error?.trim() ?? '';
      final combined = '$title $summary $error'.trim();
      return combined.isNotEmpty
          ? (kind: 'child_completion', text: combined)
          : null;
    }
    return null;
  }

  static int _providerSessionsFingerprint(
    Map<String, ProviderSessionAffinity> map,
  ) {
    if (map.isEmpty) return 0;
    final keys = map.keys.toList()..sort();
    return Object.hashAll([
      for (final k in keys)
        Object.hash(
          k,
          map[k]!.acpSessionId,
          map[k]!.syncedEntryCount,
          map[k]!.branchId,
          map[k]!.mainlineEpoch,
          map[k]!.syncedUpToEntryId,
          map[k]!.invalidated,
        ),
    ]);
  }

  Map<String, Map<String, ProviderSessionAffinity>> _loadAllProviderSessions() {
    final affRows = _db.select(
      'SELECT session_id, agent_id, acp_session_id, synced_entry_count, '
      'branch_id, mainline_epoch, synced_up_to_entry_id, invalidated '
      'FROM session_provider_sessions;',
    );
    final bySession = <String, Map<String, ProviderSessionAffinity>>{};
    for (final ar in affRows) {
      final sid = ar['session_id'] as String?;
      final aid = ar['agent_id'] as String?;
      final acpId = ar['acp_session_id'] as String?;
      if (sid != null &&
          sid.isNotEmpty &&
          aid != null &&
          aid.isNotEmpty &&
          acpId != null &&
          acpId.isNotEmpty) {
        bySession.putIfAbsent(
          sid,
          () => <String, ProviderSessionAffinity>{},
        )[aid] = ProviderSessionAffinity(
          acpSessionId: acpId,
          syncedEntryCount: ar['synced_entry_count'] as int? ?? 0,
          branchId: ar['branch_id'] as String?,
          mainlineEpoch: ar['mainline_epoch'] as int? ?? 0,
          syncedUpToEntryId: ar['synced_up_to_entry_id'] as String?,
          invalidated: (ar['invalidated'] as int? ?? 0) != 0,
        );
      }
    }
    return bySession;
  }

  /// Fast startup loader: restores session headers (`title`, timestamps,
  /// provider affinity, plan, usage, entry counts) in 2 queries WITHOUT decoding
  /// historical `transcript_entries` JSON until a session is actually opened.
  List<SessionSnapshot> loadSessionHeaders() {
    if (_closed) return const [];
    final rows = _db.select('''
SELECT
  s.*,
  COALESCE(c.cnt, 0) AS entry_count
FROM sessions s
LEFT JOIN (
  SELECT session_id, COUNT(*) AS cnt
  FROM transcript_entries
  GROUP BY session_id
) c ON c.session_id = s.id
ORDER BY s.pinned DESC, s.updated_at_ms DESC;
''');
    if (rows.isEmpty) return const [];

    final affinitiesBySession = _loadAllProviderSessions();

    // Only derive fallback titles for untitled sessions in one tiny query.
    final untitledIds = <String>[];
    for (final row in rows) {
      final rawTitle = (row['title'] as String?)?.trim();
      if (rawTitle == null || rawTitle.isEmpty) {
        untitledIds.add(row['id'] as String);
      }
    }
    final derivedTitles = <String, String>{};
    if (untitledIds.isNotEmpty) {
      const batchSize = 500;
      for (var offset = 0; offset < untitledIds.length; offset += batchSize) {
        final end = offset + batchSize > untitledIds.length
            ? untitledIds.length
            : offset + batchSize;
        final batch = untitledIds.sublist(offset, end);
        final placeholders = List<String>.filled(batch.length, '?').join(',');
        final firstUserRows = _db.select('''
SELECT te.session_id, te.payload_json
FROM transcript_entries te
INNER JOIN (
  SELECT session_id, MIN(seq) AS min_seq
  FROM transcript_entries
  WHERE kind = 'user' AND detached = 0 AND branch_id IS NULL AND session_id IN ($placeholders)
  GROUP BY session_id
) firsts ON te.session_id = firsts.session_id AND te.seq = firsts.min_seq;
''', batch);
        for (final r in firstUserRows) {
          final sid = r['session_id'] as String;
          final text = _extractSearchableText(
            'user',
            r['payload_json'] as String,
          );
          if (text != null && text.isNotEmpty) {
            final firstLine = text.split(RegExp(r'\r?\n')).first.trim();
            if (firstLine.isNotEmpty) {
              derivedTitles[sid] = firstLine.length <= 72
                  ? firstLine
                  : '${firstLine.substring(0, 72)}…';
            }
          }
        }
      }
    }

    final result = <SessionSnapshot>[];
    for (final row in rows) {
      final sessionId = row['id'] as String;
      final entryCount = row['entry_count'] as int? ?? 0;
      final snap = _buildSessionSnapshotFromRow(
        row,
        entries: const [],
        entriesLoaded: entryCount == 0,
        persistedEntryCount: entryCount,
        affinities: affinitiesBySession[sessionId],
        fallbackTitle: derivedTitles[sessionId],
      );
      result.add(snap);
    }
    return List<SessionSnapshot>.unmodifiable(result);
  }

  /// Bounded workspace-scoped recent-session header query (`ADR 0008`).
  List<SessionSnapshot> loadRecentSessionHeadersForWorkspace({
    required String excludeSessionId,
    required String normalizedWorkspaceKey,
    required bool caseInsensitive,
    int limit = 8,
  }) {
    if (_closed || limit <= 0) return const [];
    final ws = caseInsensitive
        ? "LOWER(RTRIM(REPLACE(TRIM(s.workspace_path), '\\', '/'), '/'))"
        : "RTRIM(REPLACE(TRIM(s.workspace_path), '\\', '/'), '/')";
    final rows = _db.select(
      'SELECT s.* FROM sessions s WHERE s.id != ? '
      "AND (CASE WHEN $ws = '' AND TRIM(s.workspace_path) IN ('/', '\\') THEN '/' ELSE $ws END) = ? "
      'AND EXISTS (SELECT 1 FROM transcript_entries te WHERE te.session_id = s.id AND te.detached = 0 AND te.branch_id IS NULL) '
      'ORDER BY s.updated_at_ms DESC LIMIT ?;',
      [excludeSessionId, normalizedWorkspaceKey, limit],
    );
    return List<SessionSnapshot>.unmodifiable([
      for (final row in rows)
        _buildSessionSnapshotFromRow(row, entries: const [], entriesLoaded: false, persistedEntryCount: 1),
    ]);
  }

  /// Loads and deserializes `transcript_entries` for a single [sessionId],
  /// seeding incremental persistence tracking so future saves remain `O(Δ)`.
  List<TranscriptEntry> loadSessionEntries(String sessionId) {
    if (_closed) return const [];
    final entryRows = _db.select(
      'SELECT * FROM transcript_entries WHERE session_id = ? ORDER BY seq ASC;',
      [sessionId],
    );
    final entries = <TranscriptEntry>[];
    for (final er in entryRows) {
      final parsed = _deserializeEntry(er);
      if (parsed != null) entries.add(parsed);
    }
    final unmodifiable = List<TranscriptEntry>.unmodifiable(entries);

    final metaRows = _db.select(
      'SELECT title, active_agent_id, acp_session_id FROM sessions WHERE id = ?;',
      [sessionId],
    );
    final affRows = _db.select(
      'SELECT agent_id, acp_session_id, synced_entry_count, '
      'branch_id, mainline_epoch, synced_up_to_entry_id, invalidated '
      'FROM session_provider_sessions WHERE session_id = ?;',
      [sessionId],
    );
    final providerMap = <String, ProviderSessionAffinity>{};
    for (final ar in affRows) {
      final aid = ar['agent_id'] as String?;
      final acpId = ar['acp_session_id'] as String?;
      if (aid != null && aid.isNotEmpty && acpId != null && acpId.isNotEmpty) {
        providerMap[aid] = ProviderSessionAffinity(
          acpSessionId: acpId,
          syncedEntryCount: ar['synced_entry_count'] as int? ?? 0,
          branchId: ar['branch_id'] as String?,
          mainlineEpoch: ar['mainline_epoch'] as int? ?? 0,
          syncedUpToEntryId: ar['synced_up_to_entry_id'] as String?,
          invalidated: (ar['invalidated'] as int? ?? 0) != 0,
        );
      }
    }
    String trackTitle = '';
    if (metaRows.isNotEmpty) {
      final rawTitle = (metaRows.first['title'] as String?)?.trim();
      if (rawTitle != null && rawTitle.isNotEmpty) {
        trackTitle = rawTitle;
      } else {
        for (final e in unmodifiable) {
          if (e is UserPromptEntry && !e.detached && e.branchId == null) {
            final line = e.text.trim().split(RegExp(r'\r?\n')).first.trim();
            if (line.isNotEmpty) {
              trackTitle = line.length <= 72
                  ? line
                  : '${line.substring(0, 72)}…';
              break;
            }
          }
        }
      }
      if (trackTitle.isEmpty) trackTitle = 'Untitled session';
    }
    _persistedTracks[sessionId] = _PersistedSessionTrack(
      entries: List<TranscriptEntry>.of(unmodifiable, growable: false),
      title: trackTitle,
      providerSessionsKey: _providerSessionsFingerprint(providerMap),
    );
    return unmodifiable;
  }

  /// Reads a bounded reverse-chronological page of `transcript_entries` for
  /// [sessionId] using the `PRIMARY KEY (session_id, seq)` index without
  /// loading the entire session history into memory.
  TranscriptEntryPage loadSessionEntriesPage(
    String sessionId, {
    int limit = 50,
    int? beforeSeq,
  }) {
    if (_closed) {
      return const TranscriptEntryPage(
        entries: <TranscriptEntry>[],
        seqs: <int>[],
        totalEntryCount: 0,
        hasMoreBefore: false,
      );
    }
    final safeLimit = limit.clamp(1, 500);
    final fetchLimit = safeLimit + 1;

    final totalRows = _db.select(
      'SELECT COUNT(*) AS c FROM transcript_entries WHERE session_id = ?;',
      [sessionId],
    );
    final totalCount =
        (totalRows.isNotEmpty ? totalRows.first['c'] as int? : null) ?? 0;

    final rows = beforeSeq != null
        ? _db.select(
            'SELECT * FROM transcript_entries '
            'WHERE session_id = ? AND seq < ? '
            'ORDER BY seq DESC LIMIT ?;',
            [sessionId, beforeSeq, fetchLimit],
          )
        : _db.select(
            'SELECT * FROM transcript_entries '
            'WHERE session_id = ? '
            'ORDER BY seq DESC LIMIT ?;',
            [sessionId, fetchLimit],
          );

    final desc = <({int seq, TranscriptEntry entry})>[];
    for (final er in rows) {
      final parsed = _deserializeEntry(er);
      if (parsed != null) {
        desc.add((seq: (er['seq'] as int?) ?? 0, entry: parsed));
      }
    }

    var hasMoreBefore = false;
    if (desc.length > safeLimit) {
      hasMoreBefore = true;
      desc.removeRange(safeLimit, desc.length);
    }

    final reversed = desc.reversed.toList(growable: false);
    final entries = List<TranscriptEntry>.unmodifiable(
      reversed.map((e) => e.entry),
    );
    final seqs = List<int>.unmodifiable(reversed.map((e) => e.seq));
    return TranscriptEntryPage(
      entries: entries,
      seqs: seqs,
      totalEntryCount: totalCount,
      hasMoreBefore: hasMoreBefore,
      oldestSeq: seqs.isNotEmpty ? seqs.first : null,
    );
  }

  /// Restores all saved sessions in cold state (`isColdRestored: true`, 0% CPU).
  List<SessionSnapshot> loadAllSessions() {
    if (_closed) return const [];
    final rows = _db.select(
      'SELECT * FROM sessions ORDER BY pinned DESC, updated_at_ms DESC;',
    );
    if (rows.isEmpty) return const [];

    final affinitiesBySession = _loadAllProviderSessions();
    final result = <SessionSnapshot>[];
    for (final row in rows) {
      final sessionId = row['id'] as String;
      final entryRows = _db.select(
        'SELECT * FROM transcript_entries WHERE session_id = ? ORDER BY seq ASC;',
        [sessionId],
      );
      final entries = <TranscriptEntry>[];
      for (final er in entryRows) {
        final parsed = _deserializeEntry(er);
        if (parsed != null) entries.add(parsed);
      }
      final snap = _buildSessionSnapshotFromRow(
        row,
        entries: List<TranscriptEntry>.unmodifiable(entries),
        entriesLoaded: true,
        persistedEntryCount: entries.length,
        affinities: affinitiesBySession[sessionId],
      );
      _persistedTracks[sessionId] = _PersistedSessionTrack(
        entries: List<TranscriptEntry>.of(snap.entries, growable: false),
        title: snap.displayTitle.trim(),
        providerSessionsKey: _providerSessionsFingerprint(
          snap.providerSessions,
        ),
      );
      result.add(snap);
    }
    return List<SessionSnapshot>.unmodifiable(result);
  }

  SessionSnapshot _buildSessionSnapshotFromRow(
    Row row, {
    required List<TranscriptEntry> entries,
    required bool entriesLoaded,
    required int persistedEntryCount,
    Map<String, ProviderSessionAffinity>? affinities,
    String? fallbackTitle,
  }) {
    final sessionId = row['id'] as String;
    final participating = _decodeStringList(
      row['participating_agents_json'] as String?,
    );
    final plan = _decodeList(
      row['plan_json'] as String?,
      (m) => PlanEntry.fromJson(m),
    );
    final configOptions = _decodeList(
      row['config_options_json'] as String?,
      (m) => ConfigOption.fromJson(m),
    );
    final commands = _decodeList(
      row['commands_json'] as String?,
      (m) => AvailableCommand.fromJson(m),
    );
    final usage = _decodeUsage(row['usage_json'] as String?);
    final activeGoal = _decodeGoal(row['active_goal_json'] as String?);
    final queuedPrompts = _decodeList(
      row['queued_prompts_json'] as String?,
      (m) => QueuedPromptItem.fromJson(m),
    );
    final mainlineEpoch = row['mainline_epoch'] as int? ?? 0;
    final sideBranches = _decodeList(row['side_branches_json'] as String?, (m) {
      final branch = SideBranch.fromJson(m);
      // Cold-restored sessions have no live branch turn processes after
      // restart; normalize orphaned `running` turns back to `idle`.
      return branch.turnStatus == BranchTurnStatus.running
          ? branch.copyWith(turnStatus: BranchTurnStatus.idle)
          : branch;
    });
    final branchHandles = _decodeList(
      row['branch_handles_json'] as String?,
      (m) => BranchHandle.fromJson(m),
    );
    final createdMs = row['created_at_ms'] as int? ?? 0;
    final updatedMs = row['updated_at_ms'] as int? ?? createdMs;
    final activeAgentId = row['active_agent_id'] as String;
    final activeAcpSessionId = row['acp_session_id'] as String?;

    final providerSessions = <String, ProviderSessionAffinity>{...?affinities};
    if (activeAcpSessionId != null &&
        activeAcpSessionId.isNotEmpty &&
        !providerSessions.containsKey(activeAgentId)) {
      providerSessions[activeAgentId] = ProviderSessionAffinity(
        acpSessionId: activeAcpSessionId,
        syncedEntryCount: persistedEntryCount,
      );
    }

    final rawTitle = row['title'] as String?;
    return SessionSnapshot(
      id: sessionId,
      agentProfileId: activeAgentId,
      workspacePath: row['workspace_path'] as String,
      acpSessionId: activeAcpSessionId,
      providerSessions: Map<String, ProviderSessionAffinity>.unmodifiable(
        providerSessions,
      ),
      mainlineEpoch: mainlineEpoch,
      sideBranches: List<SideBranch>.unmodifiable(sideBranches),
      branchHandles: List<BranchHandle>.unmodifiable(branchHandles),
      title: (rawTitle != null && rawTitle.trim().isNotEmpty)
          ? rawTitle
          : fallbackTitle,
      status: SessionStatus.idle,
      activityState: AgentActivityState.idle,
      entries: entries,
      configOptions: List<ConfigOption>.unmodifiable(configOptions),
      availableCommands: List<AvailableCommand>.unmodifiable(commands),
      plan: List<PlanEntry>.unmodifiable(plan),
      activeGoal: activeGoal,
      usage: usage,
      isColdRestored: true,
      entriesLoaded: entriesLoaded,
      persistedEntryCount: persistedEntryCount,
      pinned: (row['pinned'] as int? ?? 0) != 0,
      bypassPermissions: (row['bypass_permissions'] as int? ?? 0) != 0,
      parentSessionId: row['parent_session_id'] as String?,
      participatingAgentIds: List<String>.unmodifiable(participating),
      activeTierLabel: row['active_tier_label'] as String?,
      queuedPrompts: List<QueuedPromptItem>.unmodifiable(queuedPrompts),
      isQueuePaused: queuedPrompts.isNotEmpty,
      queuePauseReason: queuedPrompts.isNotEmpty
          ? PromptQueuePauseReason.restored
          : PromptQueuePauseReason.none,
      createdAt: DateTime.fromMillisecondsSinceEpoch(createdMs),
      updatedAt: DateTime.fromMillisecondsSinceEpoch(updatedMs),
    );
  }

  /// Updates the pinned flag for [sessionId].
  void setSessionPinned(String sessionId, bool pinned) {
    if (_closed) return;
    _db.execute('UPDATE sessions SET pinned = ? WHERE id = ?;', [
      pinned ? 1 : 0,
      sessionId,
    ]);
  }

  /// Updates the display title for [sessionId] and refreshes its FTS5 title row.
  void setSessionTitle(String sessionId, String title, {int? updatedAtMs}) {
    if (_closed) return;
    final trimmed = title.trim();
    final nowMs = updatedAtMs ?? DateTime.now().millisecondsSinceEpoch;
    _db.execute(
      'UPDATE sessions SET title = ?, updated_at_ms = ? WHERE id = ?;',
      [trimmed.isEmpty ? null : trimmed, nowMs, sessionId],
    );
    if (_fts5Available) {
      _db.execute(
        "DELETE FROM transcript_search_fts WHERE session_id = ? AND entry_kind = 'title';",
        [sessionId],
      );
      if (trimmed.isNotEmpty) {
        _db.execute(
          "INSERT INTO transcript_search_fts (session_id, entry_id, entry_kind, content) VALUES (?, '', 'title', ?);",
          [sessionId, trimmed],
        );
      }
    }
  }

  /// Updates the workspace directory path for [sessionId].
  void setSessionWorkspacePath(
    String sessionId,
    String workspacePath, {
    int? updatedAtMs,
  }) {
    if (_closed) return;
    final nowMs = updatedAtMs ?? DateTime.now().millisecondsSinceEpoch;
    _db.execute(
      'UPDATE sessions SET workspace_path = ?, updated_at_ms = ? WHERE id = ?;',
      [workspacePath, nowMs, sessionId],
    );
  }

  /// Releases the in-memory diff-sync entry cache for [sessionId] (`ADR 0015`).
  void releaseSessionTrack(String sessionId) => _persistedTracks.remove(sessionId);

  /// Whether [sessionId] currently retains an in-memory persisted track cache.
  bool hasPersistedTrack(String sessionId) => _persistedTracks.containsKey(sessionId);
  int get persistedTrackCount => _persistedTracks.length;

  /// Returns exact persisted transcript entry count for [sessionId] in SQLite.
  int countSessionEntries(String sessionId) => _closed
      ? 0
      : (_db.select('SELECT COUNT(*) AS c FROM transcript_entries WHERE session_id = ?;', [sessionId]).first['c'] as int? ?? 0);

  /// Permanently removes [sessionId] and its cascaded transcript entries.
  void deleteSession(String sessionId) {
    if (_closed) return;
    _persistedTracks.remove(sessionId);
    _db.execute('DELETE FROM sessions WHERE id = ?;', [sessionId]);
    if (_fts5Available) {
      _db.execute('DELETE FROM transcript_search_fts WHERE session_id = ?;', [
        sessionId,
      ]);
    }
  }

  /// Full-text search across saved session titles and user/assistant messages,
  /// returning one top-ranked [TranscriptSearchHit] per matching session with
  /// highlighted excerpt snippets and per-session match counts.
  List<TranscriptSearchHit> searchTranscripts(
    String rawQuery, {
    int limit = 40,
    bool includeDetached = false,
    String scope = 'mainline',
    String? branchId,
  }) {
    if (_closed) return const [];
    final trimmed = rawQuery.trim();
    if (trimmed.isEmpty) return const [];
    final normalizedScope = scope.trim().toLowerCase();
    final cleanBranchId = branchId?.trim();

    if (normalizedScope == 'branch' || normalizedScope == 'all_active') {
      final likePattern =
          '%${trimmed.replaceAll('%', r'\%').replaceAll('_', r'\_')}%';
      final whereParts = <String>[
        "e.kind IN ('user', 'assistant', 'compaction', 'child_completion')",
        if (!includeDetached) 'e.detached = 0',
        if (normalizedScope == 'branch' &&
            cleanBranchId != null &&
            cleanBranchId.isNotEmpty)
          'e.branch_id = ?'
        else if (normalizedScope == 'branch')
          'e.branch_id IS NOT NULL',
        "e.payload_json LIKE ? ESCAPE '\\'",
      ];
      final sqlArgs = <Object?>[
        if (normalizedScope == 'branch' &&
            cleanBranchId != null &&
            cleanBranchId.isNotEmpty)
          cleanBranchId,
        likePattern,
        limit * 3,
      ];
      final scopedRows = _db.select('''
SELECT
  e.session_id,
  e.id AS entry_id,
  e.kind AS entry_kind,
  e.payload_json,
  s.title,
  s.workspace_path,
  s.active_agent_id,
  s.updated_at_ms
FROM transcript_entries e
JOIN sessions s ON s.id = e.session_id
WHERE ${whereParts.join(' AND ')}
ORDER BY s.updated_at_ms DESC, e.seq DESC
LIMIT ?;
''', sqlArgs);
      final merged = <String, TranscriptSearchHit>{};
      for (final row in scopedRows) {
        final sid = row['session_id'] as String;
        if (merged.containsKey(sid)) continue;
        final text =
            _extractSearchableText(
              (row['entry_kind'] as String?) ?? 'assistant',
              (row['payload_json'] as String?) ?? '{}',
            ) ??
            '';
        if (!text.toLowerCase().contains(trimmed.toLowerCase())) continue;
        final rawTitle = (row['title'] as String?)?.trim();
        merged[sid] = TranscriptSearchHit(
          sessionId: sid,
          sessionTitle: (rawTitle != null && rawTitle.isNotEmpty)
              ? rawTitle
              : 'Session',
          workspacePath: (row['workspace_path'] as String?) ?? '',
          activeAgentId: (row['active_agent_id'] as String?) ?? '',
          entryId: row['entry_id'] as String?,
          entryKind: (row['entry_kind'] as String?) ?? 'assistant',
          snippet: text.length <= 160 ? text : '${text.substring(0, 160)}…',
          updatedAtMs: (row['updated_at_ms'] as int?) ?? 0,
        );
        if (merged.length >= limit) break;
      }
      return List<TranscriptSearchHit>.unmodifiable(merged.values);
    }

    List<TranscriptSearchHit> primaryHits = const [];
    if (_fts5Available) {
      final ftsExpr = _buildSafeFts5Query(trimmed);
      if (ftsExpr.isEmpty) return const [];
      try {
        final rows = _db.select(
          '''
SELECT
  f.session_id,
  f.entry_id,
  f.entry_kind,
  snippet(transcript_search_fts, 3, '$kSearchHighlightStart', '$kSearchHighlightEnd', '…', 14) AS excerpt,
  s.title,
  s.workspace_path,
  s.active_agent_id,
  s.updated_at_ms
FROM transcript_search_fts f
JOIN sessions s ON s.id = f.session_id
WHERE transcript_search_fts MATCH ?
ORDER BY bm25(transcript_search_fts) ASC, s.updated_at_ms DESC
LIMIT ?;
''',
          [ftsExpr, limit * 4],
        );
        primaryHits = _dedupeSearchHits(rows, limit: limit);
        if (!includeDetached) return primaryHits;
      } catch (_) {
        // Fall through to LIKE search if an exotic token fails FTS5 parsing.
      }
    }

    if (includeDetached) {
      final likePattern =
          '%${trimmed.replaceAll('%', r'\%').replaceAll('_', r'\_')}%';
      final detachedRows = _db.select(
        '''
SELECT
  e.session_id,
  e.id AS entry_id,
  e.kind AS entry_kind,
  e.payload_json,
  s.title,
  s.workspace_path,
  s.active_agent_id,
  s.updated_at_ms
FROM transcript_entries e
JOIN sessions s ON s.id = e.session_id
WHERE e.detached = 1 AND e.kind IN ('user', 'assistant', 'compaction', 'child_completion')
  AND e.payload_json LIKE ? ESCAPE '\\'
ORDER BY s.updated_at_ms DESC
LIMIT ?;
''',
        [likePattern, limit * 2],
      );
      if (detachedRows.isEmpty) return primaryHits;
      final merged = <String, TranscriptSearchHit>{
        for (final h in primaryHits) h.sessionId: h,
      };
      for (final row in detachedRows) {
        final sid = row['session_id'] as String;
        if (merged.containsKey(sid)) continue;
        final text =
            _extractSearchableText(
              (row['entry_kind'] as String?) ?? 'assistant',
              (row['payload_json'] as String?) ?? '{}',
            ) ??
            '';
        if (!text.toLowerCase().contains(trimmed.toLowerCase())) continue;
        final rawTitle = (row['title'] as String?)?.trim();
        merged[sid] = TranscriptSearchHit(
          sessionId: sid,
          sessionTitle: (rawTitle != null && rawTitle.isNotEmpty)
              ? rawTitle
              : 'Session',
          workspacePath: (row['workspace_path'] as String?) ?? '',
          activeAgentId: (row['active_agent_id'] as String?) ?? '',
          entryId: row['entry_id'] as String?,
          entryKind: (row['entry_kind'] as String?) ?? 'assistant',
          snippet: text.length <= 160 ? text : '${text.substring(0, 160)}…',
          updatedAtMs: (row['updated_at_ms'] as int?) ?? 0,
        );
        if (merged.length >= limit) break;
      }
      return merged.values.toList(growable: false);
    }

    final likePattern =
        '%${trimmed.replaceAll('%', r'\%').replaceAll('_', r'\_')}%';
    final rows = _db.select(
      '''
SELECT
  s.id AS session_id,
  '' AS entry_id,
  'title' AS entry_kind,
  COALESCE(s.title, 'New session') AS excerpt,
  s.title,
  s.workspace_path,
  s.active_agent_id,
  s.updated_at_ms
FROM sessions s
WHERE s.title LIKE ? ESCAPE '\\'
ORDER BY s.updated_at_ms DESC
LIMIT ?;
''',
      [likePattern, limit],
    );
    return _dedupeSearchHits(rows, limit: limit);
  }

  static String _buildSafeFts5Query(String raw) {
    final tokens = raw
        .split(RegExp(r'\s+'))
        .map((t) => t.replaceAll('"', '').trim())
        .where((t) => t.isNotEmpty)
        .toList(growable: false);
    if (tokens.isEmpty) return '';
    return tokens.map((t) => '"$t"*').join(' ');
  }

  static List<TranscriptSearchHit> _dedupeSearchHits(
    ResultSet rows, {
    required int limit,
  }) {
    final bestBySession = <String, TranscriptSearchHit>{};
    final counts = <String, int>{};

    for (final row in rows) {
      final sid = row['session_id'] as String;
      counts[sid] = (counts[sid] ?? 0) + 1;
      if (bestBySession.containsKey(sid)) continue;
      final rawEntryId = (row['entry_id'] as String?) ?? '';
      final rawTitle = (row['title'] as String?)?.trim();
      final excerpt = ((row['excerpt'] as String?) ?? '')
          .replaceAll(RegExp(r'\s+'), ' ')
          .trim();
      bestBySession[sid] = TranscriptSearchHit(
        sessionId: sid,
        sessionTitle: (rawTitle != null && rawTitle.isNotEmpty)
            ? rawTitle
            : 'Session',
        workspacePath: (row['workspace_path'] as String?) ?? '',
        activeAgentId: (row['active_agent_id'] as String?) ?? 'agy',
        entryId: rawEntryId.isEmpty ? null : rawEntryId,
        entryKind: (row['entry_kind'] as String?) ?? 'assistant',
        snippet: excerpt,
        updatedAtMs: (row['updated_at_ms'] as int?) ?? 0,
      );
    }

    final result = <TranscriptSearchHit>[];
    for (final entry in bestBySession.entries) {
      final hit = entry.value;
      result.add(
        TranscriptSearchHit(
          sessionId: hit.sessionId,
          sessionTitle: hit.sessionTitle,
          workspacePath: hit.workspacePath,
          activeAgentId: hit.activeAgentId,
          entryId: hit.entryId,
          entryKind: hit.entryKind,
          snippet: hit.snippet,
          updatedAtMs: hit.updatedAtMs,
          matchCount: counts[entry.key] ?? 1,
        ),
      );
      if (result.length >= limit) break;
    }
    return List<TranscriptSearchHit>.unmodifiable(result);
  }

  /// Saves or updates a user-added custom ACP [AgentProfile].
  @override
  void saveCustomAgentProfile(AgentProfile profile) {
    if (_closed) return;
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    _db.execute(
      '''
INSERT INTO agent_profiles (
  id, name, command, args_json, env_json, login_hint, provider_kind, created_at_ms
) VALUES (?, ?, ?, ?, ?, ?, ?, ?)
ON CONFLICT(id) DO UPDATE SET
  name = excluded.name,
  command = excluded.command,
  args_json = excluded.args_json,
  env_json = excluded.env_json,
  login_hint = excluded.login_hint,
  provider_kind = excluded.provider_kind;
''',
      [
        profile.id,
        profile.name,
        profile.command,
        jsonEncode(profile.args),
        jsonEncode(profile.env),
        profile.loginCommandHint,
        profile.providerKind.wireValue,
        nowMs,
      ],
    );
  }

  /// Removes a custom ACP agent profile and its capability cache entry.
  @override
  void deleteCustomAgentProfile(String id) {
    if (_closed) return;
    _db.execute('DELETE FROM agent_profiles WHERE id = ?;', [id]);
    _db.execute('DELETE FROM agent_capabilities_cache WHERE agent_id = ?;', [
      id,
    ]);
    _db.execute('DELETE FROM agent_quota_cache WHERE agent_id = ?;', [id]);
  }

  /// Loads all custom ACP profiles stored in SQLite.
  @override
  List<AgentProfile> loadCustomAgentProfiles() {
    if (_closed) return const [];
    final rows = _db.select(
      'SELECT * FROM agent_profiles ORDER BY created_at_ms ASC;',
    );
    final out = <AgentProfile>[];
    for (final row in rows) {
      final args = _decodeStringList(row['args_json'] as String?);
      final env = _decodeStringMap(row['env_json'] as String?);
      out.add(
        AgentProfile(
          id: row['id'] as String,
          name: row['name'] as String,
          command: row['command'] as String,
          args: args,
          env: env,
          loginCommandHint: row['login_hint'] as String?,
          isBuiltIn: false,
          providerKind: AgentProviderKind.fromWire(
            row['provider_kind'] as String?,
          ),
        ),
      );
    }
    return List<AgentProfile>.unmodifiable(out);
  }

  /// Saves a per-agent cached capability schema for instant startup pickers.
  @override
  void saveCapabilityProfile(AgentCapabilityProfile profile) {
    if (_closed) return;
    final nowMs =
        profile.updatedAt?.millisecondsSinceEpoch ??
        DateTime.now().millisecondsSinceEpoch;
    _db.execute(
      '''
INSERT INTO agent_capabilities_cache (agent_id, payload_json, updated_at_ms)
VALUES (?, ?, ?)
ON CONFLICT(agent_id) DO UPDATE SET
  payload_json = excluded.payload_json,
  updated_at_ms = excluded.updated_at_ms;
''',
      [profile.agentId, jsonEncode(profile.toJson()), nowMs],
    );
  }

  /// Loads all cached capability schemas keyed by agent ID.
  @override
  Map<String, AgentCapabilityProfile> loadAllCapabilityProfiles() {
    if (_closed) return const {};
    final rows = _db.select('SELECT * FROM agent_capabilities_cache;');
    final map = <String, AgentCapabilityProfile>{};
    for (final row in rows) {
      final agentId = row['agent_id'] as String;
      final raw = row['payload_json'] as String?;
      if (raw == null || raw.isEmpty) continue;
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map<Object?, Object?>) {
          map[agentId] = AgentCapabilityProfile.fromJson(
            decoded.cast<String, Object?>(),
          );
        }
      } catch (_) {
        // Ignore corrupt cache row; refreshed on next live connect.
      }
    }
    return Map<String, AgentCapabilityProfile>.unmodifiable(map);
  }

  /// Persists the latest subscription quota snapshot for one provider.
  @override
  void saveQuotaSnapshot(AgentQuotaSnapshot snapshot) {
    if (_closed) return;
    _db.execute(
      '''
INSERT INTO agent_quota_cache (agent_id, payload_json, updated_at_ms)
VALUES (?, ?, ?)
ON CONFLICT(agent_id) DO UPDATE SET
  payload_json = excluded.payload_json,
  updated_at_ms = excluded.updated_at_ms;
''',
      [
        snapshot.agentId,
        jsonEncode(snapshot.toJson()),
        snapshot.fetchedAt.millisecondsSinceEpoch,
      ],
    );
  }

  /// Loads all cached subscription quota snapshots keyed by agent ID.
  @override
  Map<String, AgentQuotaSnapshot> loadAllQuotaSnapshots() {
    if (_closed) return const {};
    final rows = _db.select('SELECT * FROM agent_quota_cache;');
    final map = <String, AgentQuotaSnapshot>{};
    for (final row in rows) {
      final agentId = row['agent_id'] as String;
      final raw = row['payload_json'] as String?;
      if (raw == null || raw.isEmpty) continue;
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map<Object?, Object?>) {
          map[agentId] = AgentQuotaSnapshot.fromJson(
            decoded.cast<String, Object?>(),
          );
        }
      } catch (_) {
        // Ignore corrupt quota cache row; refreshed lazily on demand.
      }
    }
    return Map<String, AgentQuotaSnapshot>.unmodifiable(map);
  }

  /// Reads storage statistics (surfaced strictly when Developer diagnostics is ON).
  @override
  PolyglotStorageStats readStorageStats({required int totalAgentCount}) {
    if (_closed) {
      return PolyglotStorageStats(
        agentCount: totalAgentCount,
        cachedModelCount: 0,
        sessionCount: 0,
        databasePath: path,
      );
    }
    final sessionRow = _db.select('SELECT COUNT(*) AS cnt FROM sessions;');
    final sessionCount = sessionRow.isNotEmpty
        ? (sessionRow.first['cnt'] as int? ?? 0)
        : 0;
    final caps = loadAllCapabilityProfiles();
    var modelCount = 0;
    for (final cap in caps.values) {
      modelCount += cap.modelCount;
    }
    var fileSize = 0;
    if (path != ':memory:') {
      try {
        final f = File(path);
        if (f.existsSync()) fileSize = f.lengthSync();
      } catch (_) {}
    }
    return PolyglotStorageStats(
      agentCount: totalAgentCount,
      cachedModelCount: modelCount,
      sessionCount: sessionCount,
      databasePath: path,
      fileSizeBytes: fileSize,
    );
  }

  /// Closes the underlying SQLite connection.
  void close() {
    if (_closed) return;
    _closed = true;
    _db.close();
  }

  static _SerializedEntry _serializeEntry(TranscriptEntry entry) =>
      switch (entry) {
        UserPromptEntry(
          :final text,
          :final attachments,
          :final invokedSkillLabel,
          :final compatNotice,
          :final isSteered,
          :final sourceSessionId,
          :final sourceSessionTitle,
          :final delegationDepth,
          :final senderDeviceName,
        ) =>
          _SerializedEntry(
            kind: 'user',
            payload: <String, Object?>{
              'text': text,
              if (attachments.isNotEmpty)
                'attachments': attachments
                    .map((a) => a.toJson())
                    .toList(growable: false),
              'invokedSkillLabel': ?invokedSkillLabel,
              'compatNotice': ?compatNotice,
              if (isSteered) 'isSteered': true,
              'sourceSessionId': ?sourceSessionId,
              'sourceSessionTitle': ?sourceSessionTitle,
              'delegationDepth': ?delegationDepth,
              'senderDeviceName': ?senderDeviceName,
            },
          ),
        ThoughtEntry(
          :final text,
          :final startedAt,
          :final completedAt,
          :final agentId,
          :final modelId,
          :final modelLabel,
        ) =>
          _SerializedEntry(
            kind: 'thought',
            agentId: agentId,
            modelId: modelId,
            modelLabel: modelLabel,
            payload: <String, Object?>{
              'text': text,
              'startedAtMs': startedAt.millisecondsSinceEpoch,
              if (completedAt != null)
                'completedAtMs': completedAt.millisecondsSinceEpoch,
            },
          ),
        AssistantMessageEntry(
          :final text,
          :final messageId,
          :final agentId,
          :final modelId,
          :final modelLabel,
          :final turnUsage,
          :final turnDurationMs,
          :final summaryOfBranchId,
          :final landedBy,
          :final mergeGroupId,
          :final landedTrace,
        ) =>
          _SerializedEntry(
            kind: 'assistant',
            agentId: agentId,
            modelId: modelId,
            modelLabel: modelLabel,
            payload: <String, Object?>{
              'text': text,
              'messageId': ?messageId,
              if (turnUsage != null) 'turnUsage': turnUsage.toJson(),
              'turnDurationMs': ?turnDurationMs,
              'summaryOfBranchId': ?summaryOfBranchId,
              if (landedBy != null) 'landedBy': landedBy.wireValue,
              if (mergeGroupId != null && mergeGroupId.isNotEmpty)
                'mergeGroupId': mergeGroupId,
              if (landedTrace.isNotEmpty)
                'landedTrace': _serializeLandedTrace(landedTrace),
            },
          ),
        ToolCallEntry(
          :final toolCallId,
          :final title,
          :final kind,
          :final status,
          :final locations,
          :final content,
          :final rawInput,
          :final rawOutput,
          :final agentId,
        ) =>
          _SerializedEntry(
            kind: 'tool_call',
            agentId: agentId,
            payload: <String, Object?>{
              'toolCallId': toolCallId,
              'title': title,
              'kind': ?kind,
              'status': status.wireValue,
              'locations': locations
                  .map((l) => l.toJson())
                  .toList(growable: false),
              'content': content.map((c) => c.toJson()).toList(growable: false),
              if (_isJsonSafe(rawInput)) 'rawInput': rawInput,
              if (_isJsonSafe(rawOutput)) 'rawOutput': rawOutput,
            },
          ),
        ProviderHandoffEntry(
          :final fromAgentId,
          :final toAgentId,
          :final toAgentName,
          :final toModelLabel,
          :final summaryNote,
        ) =>
          _SerializedEntry(
            kind: 'handoff',
            agentId: toAgentId,
            modelLabel: toModelLabel,
            payload: <String, Object?>{
              'fromAgentId': fromAgentId,
              'toAgentId': toAgentId,
              'toAgentName': toAgentName,
              'toModelLabel': ?toModelLabel,
              'summaryNote': ?summaryNote,
            },
          ),
        LocalShellEntry(
          :final command,
          :final workingDirectory,
          :final stdout,
          :final stderr,
          :final exitCode,
          :final isRunning,
          :final sharedWithAgent,
          :final contextDelivered,
          :final durationMs,
        ) =>
          _SerializedEntry(
            kind: 'local_shell',
            payload: <String, Object?>{
              'command': command,
              'workingDirectory': workingDirectory,
              'stdout': stdout,
              'stderr': stderr,
              'exitCode': ?exitCode,
              'isRunning': isRunning,
              'sharedWithAgent': sharedWithAgent,
              'contextDelivered': contextDelivered,
              'durationMs': ?durationMs,
            },
          ),
        CompactionEntry(
          :final status,
          :final trigger,
          :final summary,
          :final tokensBefore,
          :final tokensAfter,
          :final error,
        ) =>
          _SerializedEntry(
            kind: 'compaction',
            payload: <String, Object?>{
              'status': status.wireValue,
              'trigger': trigger.wireValue,
              'summary': ?summary,
              'tokensBefore': ?tokensBefore,
              'tokensAfter': ?tokensAfter,
              'error': ?error,
            },
          ),
        ChildCompletionEntry(
          :final childSessionId,
          :final childTitle,
          :final sourceNodeId,
          :final status,
          :final summary,
          :final error,
        ) =>
          _SerializedEntry(
            kind: 'child_completion',
            payload: <String, Object?>{
              'childSessionId': childSessionId,
              'childTitle': ?childTitle,
              'sourceNodeId': sourceNodeId,
              'status': status.wireValue,
              'summary': ?summary,
              'error': ?error,
            },
          ),
      };

  static TranscriptEntry? _deserializeEntry(Row row) {
    final id = row['id'] as String;
    final kind = row['kind'] as String;
    final tsMs = row['timestamp_ms'] as int? ?? 0;
    final ts = DateTime.fromMillisecondsSinceEpoch(tsMs);
    final agentId = row['agent_id'] as String?;
    final modelId = row['model_id'] as String?;
    final modelLabel = row['model_label'] as String?;
    final branchId = row['branch_id'] as String?;
    final detached = (row['detached'] as int? ?? 0) != 0;
    final detachedAtEpoch = row['detached_at_epoch'] as int?;
    final rawPayload = row['payload_json'] as String? ?? '{}';
    final Map<String, Object?> payload;
    try {
      final decoded = jsonDecode(rawPayload);
      if (decoded is! Map<Object?, Object?>) return null;
      payload = decoded.cast<String, Object?>();
    } catch (_) {
      return null;
    }

    return switch (kind) {
      'user' => UserPromptEntry(
        id: id,
        timestamp: ts,
        text: (payload['text'] as String?) ?? '',
        attachments: (payload['attachments'] is List<Object?>)
            ? (payload['attachments']! as List<Object?>)
                  .whereType<Map<Object?, Object?>>()
                  .map(
                    (m) => PromptAttachmentSummary.fromJson(
                      m.cast<String, Object?>(),
                    ),
                  )
                  .toList(growable: false)
            : const [],
        invokedSkillLabel: payload['invokedSkillLabel'] as String?,
        compatNotice: payload['compatNotice'] as String?,
        isSteered: payload['isSteered'] == true,
        sourceSessionId: payload['sourceSessionId'] as String?,
        sourceSessionTitle: payload['sourceSessionTitle'] as String?,
        delegationDepth: payload['delegationDepth'] is num
            ? (payload['delegationDepth']! as num).toInt()
            : null,
        senderDeviceName: payload['senderDeviceName'] as String?,
        branchId: branchId,
        detached: detached,
        detachedAtEpoch: detachedAtEpoch,
      ),
      'thought' => ThoughtEntry(
        id: id,
        timestamp: ts,
        text: (payload['text'] as String?) ?? '',
        startedAt: DateTime.fromMillisecondsSinceEpoch(
          (payload['startedAtMs'] as int?) ?? tsMs,
        ),
        completedAt: payload['completedAtMs'] is int
            ? DateTime.fromMillisecondsSinceEpoch(
                payload['completedAtMs']! as int,
              )
            : ts,
        agentId: agentId,
        modelId: modelId,
        modelLabel: modelLabel,
        branchId: branchId,
        detached: detached,
        detachedAtEpoch: detachedAtEpoch,
      ),
      'assistant' => AssistantMessageEntry(
        id: id,
        timestamp: ts,
        text: (payload['text'] as String?) ?? '',
        isStreaming: false,
        messageId: payload['messageId'] as String?,
        agentId: agentId,
        modelId: modelId,
        modelLabel: modelLabel,
        turnUsage: payload['turnUsage'] is Map<Object?, Object?>
            ? TokenUsage.fromJson(
                (payload['turnUsage']! as Map<Object?, Object?>)
                    .cast<String, Object?>(),
              )
            : null,
        turnDurationMs: payload['turnDurationMs'] is int
            ? payload['turnDurationMs']! as int
            : (payload['turnDurationMs'] is num
                  ? (payload['turnDurationMs']! as num).toInt()
                  : null),
        summaryOfBranchId: payload['summaryOfBranchId'] as String?,
        landedBy: BranchLandedBy.tryFromWire(payload['landedBy'] as String?),
        mergeGroupId:
            (payload['mergeGroupId'] as String?)?.trim().isNotEmpty == true
            ? (payload['mergeGroupId']! as String).trim()
            : null,
        landedTrace: _deserializeLandedTrace(
          payload['landedTrace'],
          fallbackAgentId: agentId,
        ),
        branchId: branchId,
        detached: detached,
        detachedAtEpoch: detachedAtEpoch,
      ),
      'tool_call' => ToolCallEntry(
        id: id,
        timestamp: ts,
        toolCallId: (payload['toolCallId'] as String?) ?? id,
        title: (payload['title'] as String?) ?? 'Tool call',
        kind: payload['kind'] as String?,
        status:
            ToolCallStatus.tryFromWire(payload['status'] as String?) ??
            ToolCallStatus.completed,
        locations: (payload['locations'] is List<Object?>)
            ? (payload['locations']! as List<Object?>)
                  .whereType<Map<Object?, Object?>>()
                  .map(
                    (m) => ToolCallLocation.fromJson(m.cast<String, Object?>()),
                  )
                  .toList(growable: false)
            : const [],
        content: (payload['content'] is List<Object?>)
            ? (payload['content']! as List<Object?>)
                  .whereType<Map<Object?, Object?>>()
                  .map(
                    (m) => ToolCallContent.fromJson(m.cast<String, Object?>()),
                  )
                  .toList(growable: false)
            : const [],
        rawInput: payload['rawInput'],
        rawOutput: payload['rawOutput'],
        agentId: agentId,
        branchId: branchId,
        detached: detached,
        detachedAtEpoch: detachedAtEpoch,
      ),
      'handoff' => ProviderHandoffEntry(
        id: id,
        timestamp: ts,
        fromAgentId: (payload['fromAgentId'] as String?) ?? '',
        toAgentId: (payload['toAgentId'] as String?) ?? (agentId ?? ''),
        toAgentName: (payload['toAgentName'] as String?) ?? 'Agent',
        toModelLabel: (payload['toModelLabel'] as String?) ?? modelLabel,
        summaryNote: payload['summaryNote'] as String?,
        branchId: branchId,
        detached: detached,
        detachedAtEpoch: detachedAtEpoch,
      ),
      'local_shell' => LocalShellEntry(
        id: id,
        timestamp: ts,
        command: (payload['command'] as String?) ?? '',
        workingDirectory: (payload['workingDirectory'] as String?) ?? '',
        stdout: (payload['stdout'] as String?) ?? '',
        stderr: (payload['stderr'] as String?) ?? '',
        exitCode: (payload['exitCode'] as num?)?.toInt(),
        isRunning: false,
        sharedWithAgent: (payload['sharedWithAgent'] as bool?) ?? true,
        contextDelivered: (payload['contextDelivered'] as bool?) ?? false,
        durationMs: (payload['durationMs'] as num?)?.toInt(),
        branchId: branchId,
        detached: detached,
        detachedAtEpoch: detachedAtEpoch,
      ),
      'compaction' => CompactionEntry(
        id: id,
        timestamp: ts,
        // Cold-restored sessions are never actively compacting; settle any
        // orphaned `in_progress` row so it does not spin forever after restart.
        status: switch (CompactionStatus.fromWire(
          payload['status'] as String?,
        )) {
          CompactionStatus.inProgress => CompactionStatus.cancelled,
          final other => other,
        },
        trigger: CompactionTrigger.fromWire(payload['trigger'] as String?),
        summary: payload['summary'] as String?,
        tokensBefore: (payload['tokensBefore'] as num?)?.toInt(),
        tokensAfter: (payload['tokensAfter'] as num?)?.toInt(),
        error: payload['error'] as String?,
        branchId: branchId,
        detached: detached,
        detachedAtEpoch: detachedAtEpoch,
      ),
      'child_completion' => ChildCompletionEntry(
        id: id,
        timestamp: ts,
        childSessionId: (payload['childSessionId'] as String?) ?? '',
        childTitle: payload['childTitle'] as String?,
        sourceNodeId: (payload['sourceNodeId'] as String?) ?? '',
        status: ChildCompletionStatus.fromWire(payload['status'] as String?),
        summary: payload['summary'] as String?,
        error: payload['error'] as String?,
        branchId: branchId,
        detached: detached,
        detachedAtEpoch: detachedAtEpoch,
      ),
      _ => null,
    };
  }

  static List<Map<String, Object?>> _serializeLandedTrace(
    List<TranscriptEntry> entries,
  ) {
    final out = <Map<String, Object?>>[];
    for (final e in entries) {
      if (e is ThoughtEntry) {
        out.add(<String, Object?>{
          'kind': 'thought',
          'id': e.id,
          'timestampMs': e.timestamp.millisecondsSinceEpoch,
          'text': e.text,
          'startedAtMs': e.startedAt.millisecondsSinceEpoch,
          if (e.completedAt != null)
            'completedAtMs': e.completedAt!.millisecondsSinceEpoch,
          'agentId': ?e.agentId,
          'modelId': ?e.modelId,
          'modelLabel': ?e.modelLabel,
        });
      } else if (e is ToolCallEntry) {
        out.add(<String, Object?>{
          'kind': 'tool_call',
          'id': e.id,
          'timestampMs': e.timestamp.millisecondsSinceEpoch,
          'toolCallId': e.toolCallId,
          'title': e.title,
          'toolKind': ?e.kind,
          'status': e.status.wireValue,
          'locations': e.locations
              .map((l) => l.toJson())
              .toList(growable: false),
          'content': e.content.map((c) => c.toJson()).toList(growable: false),
          if (_isJsonSafe(e.rawInput)) 'rawInput': e.rawInput,
          if (_isJsonSafe(e.rawOutput)) 'rawOutput': e.rawOutput,
          'agentId': ?e.agentId,
        });
      }
    }
    return out;
  }

  static List<TranscriptEntry> _deserializeLandedTrace(
    Object? raw, {
    String? fallbackAgentId,
  }) {
    if (raw is! List<Object?> || raw.isEmpty) {
      return const <TranscriptEntry>[];
    }
    final out = <TranscriptEntry>[];
    for (final item in raw) {
      if (item is! Map<Object?, Object?>) continue;
      final m = item.cast<String, Object?>();
      final kind = m['kind'] as String?;
      final id = (m['id'] as String?) ?? '';
      final tsMs = (m['timestampMs'] as num?)?.toInt() ?? 0;
      final ts = DateTime.fromMillisecondsSinceEpoch(tsMs);
      final agentId = (m['agentId'] as String?) ?? fallbackAgentId;
      if (kind == 'thought') {
        out.add(
          ThoughtEntry(
            id: id,
            timestamp: ts,
            text: (m['text'] as String?) ?? '',
            startedAt: DateTime.fromMillisecondsSinceEpoch(
              (m['startedAtMs'] as num?)?.toInt() ?? tsMs,
            ),
            completedAt: m['completedAtMs'] is num
                ? DateTime.fromMillisecondsSinceEpoch(
                    (m['completedAtMs']! as num).toInt(),
                  )
                : ts,
            agentId: agentId,
            modelId: m['modelId'] as String?,
            modelLabel: m['modelLabel'] as String?,
          ),
        );
      } else if (kind == 'tool_call') {
        out.add(
          ToolCallEntry(
            id: id,
            timestamp: ts,
            toolCallId: (m['toolCallId'] as String?) ?? id,
            title: (m['title'] as String?) ?? 'Tool call',
            kind: m['toolKind'] as String?,
            status:
                ToolCallStatus.tryFromWire(m['status'] as String?) ??
                ToolCallStatus.completed,
            locations: (m['locations'] is List<Object?>)
                ? (m['locations']! as List<Object?>)
                      .whereType<Map<Object?, Object?>>()
                      .map(
                        (l) => ToolCallLocation.fromJson(
                          l.cast<String, Object?>(),
                        ),
                      )
                      .toList(growable: false)
                : const [],
            content: (m['content'] is List<Object?>)
                ? (m['content']! as List<Object?>)
                      .whereType<Map<Object?, Object?>>()
                      .map(
                        (c) =>
                            ToolCallContent.fromJson(c.cast<String, Object?>()),
                      )
                      .toList(growable: false)
                : const [],
            rawInput: m['rawInput'],
            rawOutput: m['rawOutput'],
            agentId: agentId,
          ),
        );
      }
    }
    return out.isEmpty
        ? const <TranscriptEntry>[]
        : List<TranscriptEntry>.unmodifiable(out);
  }

  static bool _isJsonSafe(Object? value) {
    if (value == null || value is num || value is bool || value is String) {
      return true;
    }
    if (value is List || value is Map) {
      try {
        jsonEncode(value);
        return true;
      } catch (_) {
        return false;
      }
    }
    return false;
  }

  static List<String> _decodeStringList(String? raw) {
    if (raw == null || raw.isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is List<Object?>) {
        return decoded.whereType<String>().toList(growable: false);
      }
    } catch (_) {}
    return const [];
  }

  static Map<String, String> _decodeStringMap(String? raw) {
    if (raw == null || raw.isEmpty) return const {};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map<Object?, Object?>) {
        final out = <String, String>{};
        for (final MapEntry(:key, :value) in decoded.entries) {
          if (key is String && value is String) out[key] = value;
        }
        return Map<String, String>.unmodifiable(out);
      }
    } catch (_) {}
    return const {};
  }

  static List<T> _decodeList<T>(
    String? raw,
    T Function(Map<String, Object?>) parse,
  ) {
    if (raw == null || raw.isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is List<Object?>) {
        final out = <T>[];
        for (final item in decoded) {
          if (item is Map<Object?, Object?>) {
            try {
              out.add(parse(item.cast<String, Object?>()));
            } catch (_) {}
          }
        }
        return List<T>.unmodifiable(out);
      }
    } catch (_) {}
    return const [];
  }

  static GoalSnapshot? _decodeGoal(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map<Object?, Object?>) {
        final goal = GoalSnapshot.fromJson(decoded.cast<String, Object?>());
        return goal.status == GoalStatus.idle ? null : goal;
      }
    } catch (_) {}
    return null;
  }

  static SessionUsage _decodeUsage(String? raw) {
    if (raw == null || raw.isEmpty) return const SessionUsage();
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map<Object?, Object?>) {
        final usage = SessionUsage.fromJson(decoded.cast<String, Object?>());
        // Cold-restored sessions are never mid-compaction, mid-stream, or pending
        // a transient post-compaction refresh from a prior process lifecycle.
        return usage.copyWith(
          compactionInProgress: false,
          contextUsagePendingRefresh: false,
          clearLiveTps: true,
        );
      }
    } catch (_) {}
    return const SessionUsage();
  }
}

final class _PersistedSessionTrack {
  _PersistedSessionTrack({
    required this.entries,
    required this.title,
    required this.providerSessionsKey,
  });

  List<TranscriptEntry> entries;
  String title;
  int providerSessionsKey;
}

final class _SerializedEntry {
  const _SerializedEntry({
    required this.kind,
    required this.payload,
    this.agentId,
    this.modelId,
    this.modelLabel,
  });

  final String kind;
  final Map<String, Object?> payload;
  final String? agentId;
  final String? modelId;
  final String? modelLabel;
}
