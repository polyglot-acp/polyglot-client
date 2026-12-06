import 'dart:convert';
import 'dart:io';

import 'package:acp/acp.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import '../agents/agent_adapter.dart';
import '../agents/agent_profile.dart';
import '../agents/agent_quota.dart';
import '../session/agent_state_event.dart';
import '../session/transcript_models.dart';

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

/// WAL-mode SQLite persistence layer for Polyglot (`polyglot.db`).
///
/// Stores sessions, cross-provider transcript turns, diffs, plans, custom ACP
/// agent profiles, and per-agent cached capability schemas (`configOptions`,
/// tier labels, slash commands) while keeping `settings.json` small and
/// human-editable for UI preferences.
final class PolyglotDatabase {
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

  void _configureAndMigrate() {
    if (path != ':memory:') {
      _db.execute('PRAGMA journal_mode = WAL;');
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
  PRIMARY KEY (session_id, agent_id),
  FOREIGN KEY (session_id) REFERENCES sessions(id) ON DELETE CASCADE
);
''');

    // Idempotent schema migration for databases created prior to `active_goal_json`.
    try {
      final cols = _db.select('PRAGMA table_info(sessions);');
      if (!cols.any((row) => row['name'] == 'active_goal_json')) {
        _db.execute('ALTER TABLE sessions ADD COLUMN active_goal_json TEXT;');
      }
    } catch (_) {
      // Column already exists.
    }
  }

  /// Persists [snapshot] and its transcript entries atomically.
  void saveSession(SessionSnapshot snapshot) {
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
    final usageJson = jsonEncode(<String, Object?>{
      'contextUsed': snapshot.usage.contextUsed,
      'contextSize': snapshot.usage.contextSize,
      if (snapshot.usage.lastTurnUsage != null)
        'lastTurnUsage': snapshot.usage.lastTurnUsage!.toJson(),
    });
    final activeGoalJson =
        snapshot.activeGoal != null &&
            snapshot.activeGoal!.status != GoalStatus.idle
        ? jsonEncode(snapshot.activeGoal!.toJson())
        : null;

    _db.execute('BEGIN IMMEDIATE;');
    try {
      _db.execute(
        '''
INSERT INTO sessions (
  id, workspace_path, title, active_agent_id, acp_session_id, pinned,
  parent_session_id, participating_agents_json, plan_json, config_options_json,
  commands_json, usage_json, active_tier_label, active_goal_json,
  created_at_ms, updated_at_ms
) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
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
          createdMs,
          updatedMs,
        ],
      );

      _db.execute(
        'DELETE FROM transcript_entries WHERE session_id = ?;',
        [snapshot.id],
      );

      final insertEntry = _db.prepare('''
INSERT INTO transcript_entries (
  id, session_id, seq, kind, agent_id, model_id, model_label, payload_json, timestamp_ms
) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?);
''');
      try {
        for (var i = 0; i < snapshot.entries.length; i++) {
          final entry = snapshot.entries[i];
          final serialized = _serializeEntry(entry);
          insertEntry.execute([
            entry.id,
            snapshot.id,
            i,
            serialized.kind,
            serialized.agentId,
            serialized.modelId,
            serialized.modelLabel,
            jsonEncode(serialized.payload),
            entry.timestamp.millisecondsSinceEpoch,
          ]);
        }
      } finally {
        insertEntry.close();
      }

      _db.execute(
        'DELETE FROM session_provider_sessions WHERE session_id = ?;',
        [snapshot.id],
      );
      final providerMap = Map<String, ProviderSessionAffinity>.of(
        snapshot.providerSessions,
      );
      final activeAcp = snapshot.acpSessionId;
      if (activeAcp != null &&
          activeAcp.isNotEmpty &&
          !providerMap.containsKey(snapshot.agentProfileId)) {
        providerMap[snapshot.agentProfileId] = ProviderSessionAffinity(
          acpSessionId: activeAcp,
          syncedEntryCount: snapshot.entries.length,
        );
      }
      if (providerMap.isNotEmpty) {
        final insertAff = _db.prepare('''
INSERT INTO session_provider_sessions (
  session_id, agent_id, acp_session_id, synced_entry_count
) VALUES (?, ?, ?, ?);
''');
        try {
          for (final entry in providerMap.entries) {
            insertAff.execute([
              snapshot.id,
              entry.key,
              entry.value.acpSessionId,
              entry.value.syncedEntryCount,
            ]);
          }
        } finally {
          insertAff.close();
        }
      }

      _db.execute('COMMIT;');
    } catch (_) {
      _db.execute('ROLLBACK;');
      rethrow;
    }
  }

  /// Restores all saved sessions in cold state (`isColdRestored: true`, 0% CPU).
  List<SessionSnapshot> loadAllSessions() {
    if (_closed) return const [];
    final rows = _db.select(
      'SELECT * FROM sessions ORDER BY pinned DESC, updated_at_ms DESC;',
    );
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
      final createdMs = row['created_at_ms'] as int? ?? 0;
      final updatedMs = row['updated_at_ms'] as int? ?? createdMs;
      final activeAgentId = row['active_agent_id'] as String;
      final activeAcpSessionId = row['acp_session_id'] as String?;

      final affRows = _db.select(
        'SELECT agent_id, acp_session_id, synced_entry_count '
        'FROM session_provider_sessions WHERE session_id = ?;',
        [sessionId],
      );
      final providerSessions = <String, ProviderSessionAffinity>{};
      for (final ar in affRows) {
        final aid = ar['agent_id'] as String?;
        final acpId = ar['acp_session_id'] as String?;
        if (aid != null && aid.isNotEmpty && acpId != null && acpId.isNotEmpty) {
          providerSessions[aid] = ProviderSessionAffinity(
            acpSessionId: acpId,
            syncedEntryCount: ar['synced_entry_count'] as int? ?? 0,
          );
        }
      }
      if (activeAcpSessionId != null &&
          activeAcpSessionId.isNotEmpty &&
          !providerSessions.containsKey(activeAgentId)) {
        providerSessions[activeAgentId] = ProviderSessionAffinity(
          acpSessionId: activeAcpSessionId,
          syncedEntryCount: entries.length,
        );
      }

      result.add(
        SessionSnapshot(
          id: sessionId,
          agentProfileId: activeAgentId,
          workspacePath: row['workspace_path'] as String,
          acpSessionId: activeAcpSessionId,
          providerSessions: Map<String, ProviderSessionAffinity>.unmodifiable(
            providerSessions,
          ),
          title: row['title'] as String?,
          status: SessionStatus.idle,
          activityState: AgentActivityState.idle,
          entries: List<TranscriptEntry>.unmodifiable(entries),
          configOptions: List<ConfigOption>.unmodifiable(configOptions),
          availableCommands: List<AvailableCommand>.unmodifiable(commands),
          plan: List<PlanEntry>.unmodifiable(plan),
          activeGoal: activeGoal,
          usage: usage,
          isColdRestored: true,
          pinned: (row['pinned'] as int? ?? 0) != 0,
          parentSessionId: row['parent_session_id'] as String?,
          participatingAgentIds: List<String>.unmodifiable(participating),
          activeTierLabel: row['active_tier_label'] as String?,
          createdAt: DateTime.fromMillisecondsSinceEpoch(createdMs),
          updatedAt: DateTime.fromMillisecondsSinceEpoch(updatedMs),
        ),
      );
    }
    return List<SessionSnapshot>.unmodifiable(result);
  }

  /// Updates the pinned flag for [sessionId].
  void setSessionPinned(String sessionId, bool pinned) {
    if (_closed) return;
    _db.execute(
      'UPDATE sessions SET pinned = ? WHERE id = ?;',
      [pinned ? 1 : 0, sessionId],
    );
  }

  /// Permanently removes [sessionId] and its cascaded transcript entries.
  void deleteSession(String sessionId) {
    if (_closed) return;
    _db.execute('DELETE FROM sessions WHERE id = ?;', [sessionId]);
  }

  /// Saves or updates a user-added custom ACP [AgentProfile].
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
  void deleteCustomAgentProfile(String id) {
    if (_closed) return;
    _db.execute('DELETE FROM agent_profiles WHERE id = ?;', [id]);
    _db.execute('DELETE FROM agent_capabilities_cache WHERE agent_id = ?;', [id]);
    _db.execute('DELETE FROM agent_quota_cache WHERE agent_id = ?;', [id]);
  }

  /// Loads all custom ACP profiles stored in SQLite.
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
              'locations': locations.map((l) => l.toJson()).toList(growable: false),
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
      };

  static TranscriptEntry? _deserializeEntry(Row row) {
    final id = row['id'] as String;
    final kind = row['kind'] as String;
    final tsMs = row['timestamp_ms'] as int? ?? 0;
    final ts = DateTime.fromMillisecondsSinceEpoch(tsMs);
    final agentId = row['agent_id'] as String?;
    final modelId = row['model_id'] as String?;
    final modelLabel = row['model_label'] as String?;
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
                  .map((m) => ToolCallLocation.fromJson(m.cast<String, Object?>()))
                  .toList(growable: false)
            : const [],
        content: (payload['content'] is List<Object?>)
            ? (payload['content']! as List<Object?>)
                  .whereType<Map<Object?, Object?>>()
                  .map((m) => ToolCallContent.fromJson(m.cast<String, Object?>()))
                  .toList(growable: false)
            : const [],
        rawInput: payload['rawInput'],
        rawOutput: payload['rawOutput'],
        agentId: agentId,
      ),
      'handoff' => ProviderHandoffEntry(
        id: id,
        timestamp: ts,
        fromAgentId: (payload['fromAgentId'] as String?) ?? '',
        toAgentId: (payload['toAgentId'] as String?) ?? (agentId ?? ''),
        toAgentName: (payload['toAgentName'] as String?) ?? 'Agent',
        toModelLabel: (payload['toModelLabel'] as String?) ?? modelLabel,
        summaryNote: payload['summaryNote'] as String?,
      ),
      _ => null,
    };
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
        final lastRaw = decoded['lastTurnUsage'];
        return SessionUsage(
          contextUsed: (decoded['contextUsed'] as int?) ?? 0,
          contextSize: (decoded['contextSize'] as int?) ?? 0,
          lastTurnUsage: lastRaw is Map<Object?, Object?>
              ? TokenUsage.fromJson(lastRaw.cast<String, Object?>())
              : null,
        );
      }
    } catch (_) {}
    return const SessionUsage();
  }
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
