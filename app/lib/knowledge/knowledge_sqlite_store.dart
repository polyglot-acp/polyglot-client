import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:polyglot_core/polyglot_core.dart';
import 'package:sqlite3/sqlite3.dart';

/// Persisted counter state driving zero-polling compaction triggers (`ADR 0016`).
final class CompactionCounters {
  const CompactionCounters({
    this.newlyTaggedSessions = 0,
    this.newTags = 0,
  });

  final int newlyTaggedSessions;
  final int newTags;
}

/// Dedicated sibling SQLite implementation of [KnowledgeStore] backed by
/// `polyglot_knowledge.db` (`ADR 0016`).
///
/// Storage & isolation invariants:
/// - Completely decoupled from `polyglot.db` (zero lines added to
///   `app/lib/session/polyglot_db.dart` and zero WAL contention with chat
///   transcripts).
/// - Partitioned by `(hubServerId, userId)` via [resolveTenantDatabasePath] so
///   switching accounts or Hubs never mixes folders, tags, or Radar digests.
/// - Enforces `UNIQUE(client_op_id)` at the SQLite schema level in
///   `kb_patch_log` and `kb_sync_outbox`.
/// - Implements explicit idempotent [close] / [dispose] lifecycle matching
///   `ADR 0015` host memory governance.
final class KnowledgeSqliteStore implements KnowledgeStore {
  KnowledgeSqliteStore._(
    this._db, {
    required this.path,
    required this.hubServerId,
    required this.userId,
    required String defaultAuthorityNodeId,
  }) : _authorityNodeId = defaultAuthorityNodeId.trim().isEmpty
           ? 'local-primary'
           : defaultAuthorityNodeId.trim() {
    _configureAndMigrate();
    _loadMeta();
  }

  /// Opens (or creates) a persistent `polyglot_knowledge.db` at [filePath].
  factory KnowledgeSqliteStore.open(
    String filePath, {
    String authorityNodeId = 'local-primary',
    String hubServerId = 'local',
    String userId = '',
  }) {
    final parent = Directory(p.dirname(filePath));
    if (!parent.existsSync()) {
      parent.createSync(recursive: true);
    }
    final db = sqlite3.open(filePath);
    return KnowledgeSqliteStore._(
      db,
      path: filePath,
      hubServerId: _normalizeTenantSegment(hubServerId, fallback: 'local'),
      userId: userId.trim(),
      defaultAuthorityNodeId: authorityNodeId,
    );
  }

  /// Opens (or creates) a tenant-partitioned `polyglot_knowledge.db` under
  /// [baseDir] keyed by `(hubServerId, userId)` (`ADR 0016 §3.2`).
  factory KnowledgeSqliteStore.openForTenant({
    required String baseDir,
    String hubServerId = 'local',
    String userId = '',
    String authorityNodeId = 'local-primary',
  }) {
    final filePath = resolveTenantDatabasePath(
      baseDir: baseDir,
      hubServerId: hubServerId,
      userId: userId,
    );
    return KnowledgeSqliteStore.open(
      filePath,
      authorityNodeId: authorityNodeId,
      hubServerId: hubServerId,
      userId: userId,
    );
  }

  /// Opens an isolated in-memory SQLite knowledge store for deterministic tests.
  factory KnowledgeSqliteStore.inMemory({
    String authorityNodeId = 'local-primary',
    String hubServerId = 'local',
    String userId = '',
  }) {
    return KnowledgeSqliteStore._(
      sqlite3.openInMemory(),
      path: ':memory:',
      hubServerId: _normalizeTenantSegment(hubServerId, fallback: 'local'),
      userId: userId.trim(),
      defaultAuthorityNodeId: authorityNodeId,
    );
  }

  /// Canonical file basename for the sibling knowledge SQLite database.
  static const String databaseFileName = 'polyglot_knowledge.db';

  static const String _metaSchemaVersion = 'schema_version';
  static const String _metaAuthorityNodeId = 'authority_node_id';
  static const String _metaCurrentRev = 'current_rev';
  static const String _metaHubServerId = 'hub_server_id';
  static const String _metaUserId = 'user_id';
  static const String _metaCompactionSessions = 'compaction_sessions_since';
  static const String _metaCompactionTags = 'compaction_tags_since';

  static const String _folderColumns =
      'id, name, icon, color_token, scope, retention, auto_file, '
      'radar_eligible, anchor_tags_json, user_pinned, sort_order, '
      'created_at_ms, updated_at_ms, archived_at_ms';
  static const String _tagColumns =
      'id, canonical_name, usage_count, last_used_at_ms, status';
  static const String _aliasColumns =
      'alias_normalized, canonical_tag_id, created_at_ms, reason';
  static const String _overlayColumns =
      'session_key, node_id, session_id, entry_id, folder_id, '
      'topic_tags_json, digest_summary, user_pinned, updated_by, updated_at_ms';
  static const String _cardColumns =
      'id, folder_id, title, summary, entities_json, topic_tags_json, '
      'anchors_json, scope, user_pinned, created_at_ms, updated_at_ms, '
      'deleted_at_ms';
  static const String _edgeColumns =
      'id, from_id, to_id, kind, scope, created_by, created_at_ms, '
      'deleted_at_ms';
  static const String _patchColumns =
      'rev, patch_id, client_op_id, base_rev, expected_rev, actor, device_id, '
      'ops_json, reason, reverts_patch_id, created_at_ms';

  final Database _db;

  /// Resolved SQLite database path (`':memory:'` for in-memory instances).
  final String path;

  /// Normalized Hub server partition key (`'local'` when unpaired).
  final String hubServerId;

  /// Tenant user ID partition key (`''` for single-owner local profile).
  final String userId;

  String _authorityNodeId;
  int _currentRev = 0;
  int _transactionDepth = 0;
  bool _closed = false;

  /// Whether the underlying SQLite connection has been closed.
  bool get isClosed => _closed;

  /// Resolves the deterministic tenant-partitioned file path for
  /// `(hubServerId, userId)` under [baseDir].
  ///
  /// The default single-tenant local profile (`hubServerId` empty/`'local'` and
  /// empty `userId`) maps to `<baseDir>/polyglot_knowledge.db`. Any remote Hub
  /// or user-scoped profile maps to
  /// `<baseDir>/knowledge/<hubSlug>__<userSlug>/polyglot_knowledge.db`.
  static String resolveTenantDatabasePath({
    required String baseDir,
    String hubServerId = '',
    String userId = '',
  }) {
    final normHub = _normalizeTenantSegment(hubServerId, fallback: 'local');
    final normUser = _normalizeTenantSegment(userId, fallback: '');
    if (normHub == 'local' && normUser.isEmpty) {
      return p.join(baseDir, databaseFileName);
    }
    final tenantDir = normUser.isEmpty ? normHub : '${normHub}__$normUser';
    return p.join(baseDir, 'knowledge', tenantDir, databaseFileName);
  }

  static String _normalizeTenantSegment(String raw, {required String fallback}) {
    final trimmed = raw.trim().toLowerCase();
    if (trimmed.isEmpty) return fallback;
    final collapsed = trimmed
        .replaceAll(RegExp(r'[^a-z0-9._-]+'), '_')
        .replaceAll(RegExp(r'_+'), '_')
        .replaceAll(RegExp(r'^_+|_+$'), '');
    if (collapsed.isEmpty || collapsed == '.' || collapsed == '..') {
      return fallback;
    }
    return collapsed.length > 64 ? collapsed.substring(0, 64) : collapsed;
  }

  void _ensureOpen() {
    if (_closed) {
      throw StateError('KnowledgeSqliteStore($path) has already been closed.');
    }
  }

  void _configureAndMigrate() {
    if (path != ':memory:') {
      _db.execute('PRAGMA journal_mode = WAL;');
      _db.execute('PRAGMA synchronous = NORMAL;');
    }
    _db.execute('PRAGMA busy_timeout = 5000;');
    _db.execute('PRAGMA foreign_keys = ON;');

    _db.execute('''
CREATE TABLE IF NOT EXISTS kb_meta (
  key TEXT PRIMARY KEY,
  value TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS kb_folders (
  id TEXT PRIMARY KEY,
  name TEXT NOT NULL,
  icon TEXT,
  color_token TEXT,
  scope TEXT NOT NULL,
  retention TEXT NOT NULL,
  auto_file INTEGER NOT NULL DEFAULT 1,
  radar_eligible INTEGER NOT NULL DEFAULT 0,
  anchor_tags_json TEXT NOT NULL DEFAULT '[]',
  user_pinned INTEGER NOT NULL DEFAULT 0,
  sort_order INTEGER NOT NULL DEFAULT 0,
  created_at_ms INTEGER NOT NULL,
  updated_at_ms INTEGER NOT NULL,
  archived_at_ms INTEGER
);

CREATE TABLE IF NOT EXISTS kb_tags (
  id TEXT PRIMARY KEY,
  canonical_name TEXT NOT NULL,
  usage_count INTEGER NOT NULL DEFAULT 0,
  last_used_at_ms INTEGER NOT NULL DEFAULT 0,
  status TEXT NOT NULL DEFAULT 'active'
);

CREATE TABLE IF NOT EXISTS kb_tag_aliases (
  alias_normalized TEXT PRIMARY KEY,
  canonical_tag_id TEXT NOT NULL,
  created_at_ms INTEGER NOT NULL,
  reason TEXT
);

CREATE TABLE IF NOT EXISTS kb_session_overlays (
  session_key TEXT PRIMARY KEY,
  node_id TEXT NOT NULL,
  session_id TEXT NOT NULL,
  entry_id TEXT,
  folder_id TEXT,
  topic_tags_json TEXT NOT NULL DEFAULT '[]',
  digest_summary TEXT,
  user_pinned INTEGER NOT NULL DEFAULT 0,
  updated_by TEXT NOT NULL DEFAULT 'agent',
  updated_at_ms INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_kb_overlays_folder
  ON kb_session_overlays(folder_id);
CREATE INDEX IF NOT EXISTS idx_kb_overlays_session_id
  ON kb_session_overlays(session_id);
CREATE INDEX IF NOT EXISTS idx_kb_overlays_updated
  ON kb_session_overlays(updated_at_ms DESC);

CREATE TABLE IF NOT EXISTS kb_cards (
  id TEXT PRIMARY KEY,
  folder_id TEXT,
  title TEXT NOT NULL,
  summary TEXT NOT NULL,
  entities_json TEXT NOT NULL DEFAULT '[]',
  topic_tags_json TEXT NOT NULL DEFAULT '[]',
  anchors_json TEXT NOT NULL DEFAULT '[]',
  scope TEXT,
  user_pinned INTEGER NOT NULL DEFAULT 0,
  created_at_ms INTEGER NOT NULL,
  updated_at_ms INTEGER NOT NULL,
  deleted_at_ms INTEGER
);
CREATE INDEX IF NOT EXISTS idx_kb_cards_folder
  ON kb_cards(folder_id);

CREATE TABLE IF NOT EXISTS kb_edges (
  id TEXT PRIMARY KEY,
  from_id TEXT NOT NULL,
  to_id TEXT NOT NULL,
  kind TEXT NOT NULL,
  scope TEXT,
  created_by TEXT NOT NULL DEFAULT 'agent',
  created_at_ms INTEGER NOT NULL,
  deleted_at_ms INTEGER
);
CREATE INDEX IF NOT EXISTS idx_kb_edges_from_to
  ON kb_edges(from_id, to_id);

CREATE TABLE IF NOT EXISTS kb_patch_log (
  rev INTEGER PRIMARY KEY,
  patch_id TEXT NOT NULL UNIQUE,
  client_op_id TEXT NOT NULL UNIQUE,
  base_rev INTEGER NOT NULL,
  expected_rev INTEGER,
  actor TEXT NOT NULL,
  device_id TEXT NOT NULL,
  ops_json TEXT NOT NULL DEFAULT '[]',
  reason TEXT,
  reverts_patch_id TEXT,
  created_at_ms INTEGER NOT NULL
);

CREATE TABLE IF NOT EXISTS kb_undo_snapshots (
  patch_id TEXT PRIMARY KEY,
  snapshot_json TEXT NOT NULL,
  created_at_ms INTEGER NOT NULL
);

CREATE TABLE IF NOT EXISTS kb_sync_outbox (
  seq INTEGER PRIMARY KEY AUTOINCREMENT,
  client_op_id TEXT NOT NULL UNIQUE,
  patch_json TEXT NOT NULL,
  created_at_ms INTEGER NOT NULL
);
''');
  }

  void _loadMeta() {
    final storedAuthority = _readMeta(_metaAuthorityNodeId);
    if (storedAuthority != null && storedAuthority.trim().isNotEmpty) {
      _authorityNodeId = storedAuthority.trim();
    } else {
      _writeMeta(_metaAuthorityNodeId, _authorityNodeId);
    }

    final storedRev = int.tryParse(_readMeta(_metaCurrentRev) ?? '');
    if (storedRev != null && storedRev >= 0) {
      _currentRev = storedRev;
    } else {
      _currentRev = 0;
      _writeMeta(_metaCurrentRev, '0');
    }

    _writeMeta(_metaSchemaVersion, '$knowledgeSchemaVersion');
    _writeMeta(_metaHubServerId, hubServerId);
    _writeMeta(_metaUserId, userId);
  }

  String? _readMeta(String key) {
    final rows = _db.select('SELECT value FROM kb_meta WHERE key = ?', <Object?>[
      key,
    ]);
    if (rows.isEmpty) return null;
    return rows.first['value'] as String?;
  }

  void _writeMeta(String key, String value) {
    _db.execute(
      'INSERT INTO kb_meta(key, value) VALUES (?, ?) '
      'ON CONFLICT(key) DO UPDATE SET value = excluded.value',
      <Object?>[key, value],
    );
  }

  /// Updates the persisted Primary Knowledge Authority node ID (e.g., once Hub
  /// registration assigns this desktop's live node ID).
  void setAuthorityNodeId(String nodeId) {
    _ensureOpen();
    final trimmed = nodeId.trim();
    if (trimmed.isEmpty || trimmed == _authorityNodeId) return;
    _authorityNodeId = trimmed;
    _writeMeta(_metaAuthorityNodeId, trimmed);
  }

  /// Reads persisted event-driven compaction counters from `kb_meta`.
  CompactionCounters readCompactionCounters() {
    _ensureOpen();
    return CompactionCounters(
      newlyTaggedSessions:
          int.tryParse(_readMeta(_metaCompactionSessions) ?? '') ?? 0,
      newTags: int.tryParse(_readMeta(_metaCompactionTags) ?? '') ?? 0,
    );
  }

  /// Persists event-driven compaction counters to `kb_meta`.
  void writeCompactionCounters(CompactionCounters counters) {
    _ensureOpen();
    _writeMeta(_metaCompactionSessions, '${counters.newlyTaggedSessions}');
    _writeMeta(_metaCompactionTags, '${counters.newTags}');
  }

  /// Counts rows in a specific `kb_*` table for ADR 0015 telemetry.
  int tableRowCount(String tableName) {
    _ensureOpen();
    const allowed = <String>{
      'kb_folders',
      'kb_tags',
      'kb_tag_aliases',
      'kb_session_overlays',
      'kb_cards',
      'kb_edges',
      'kb_patch_log',
      'kb_undo_snapshots',
      'kb_sync_outbox',
    };
    if (!allowed.contains(tableName)) {
      throw ArgumentError.value(tableName, 'tableName', 'Unknown kb_* table');
    }
    final rows = _db.select('SELECT COUNT(*) AS cnt FROM $tableName');
    return (rows.first['cnt'] as num?)?.toInt() ?? 0;
  }

  /// Counts non-archived topic folders without hydrating rows (`ADR 0015`).
  int countActiveFolders() {
    _ensureOpen();
    final rows = _db.select(
      'SELECT COUNT(*) AS cnt FROM kb_folders '
      "WHERE archived_at_ms IS NULL AND retention != 'archived'",
    );
    return (rows.first['cnt'] as num?)?.toInt() ?? 0;
  }

  /// Counts active canonical tags without hydrating rows (`ADR 0015`).
  int countActiveTags() {
    _ensureOpen();
    final rows = _db.select(
      "SELECT COUNT(*) AS cnt FROM kb_tags WHERE status = 'active'",
    );
    return (rows.first['cnt'] as num?)?.toInt() ?? 0;
  }

  @override
  T runInTransaction<T>(T Function() action) {
    _ensureOpen();
    return _runInTransaction(action);
  }

  @override
  String get authorityNodeId => _authorityNodeId;

  @override
  int get currentRev => _currentRev;

  @override
  List<TopicFolder> listFolders({bool includeArchived = false}) {
    _ensureOpen();
    final sql = includeArchived
        ? 'SELECT $_folderColumns FROM kb_folders ORDER BY sort_order ASC, id ASC'
        : 'SELECT $_folderColumns FROM kb_folders '
              "WHERE archived_at_ms IS NULL AND retention != 'archived' "
              'ORDER BY sort_order ASC, id ASC';
    final rows = _db.select(sql);
    return rows.map(_rowToFolder).toList(growable: false);
  }

  @override
  TopicFolder? getFolder(String folderId) {
    _ensureOpen();
    final rows = _db.select(
      'SELECT $_folderColumns FROM kb_folders WHERE id = ?',
      <Object?>[folderId],
    );
    if (rows.isEmpty) return null;
    return _rowToFolder(rows.first);
  }

  @override
  void upsertFolder(TopicFolder folder) {
    _ensureOpen();
    _db.execute(
      '''
INSERT INTO kb_folders (
  id, name, icon, color_token, scope, retention, auto_file, radar_eligible,
  anchor_tags_json, user_pinned, sort_order, created_at_ms, updated_at_ms, archived_at_ms
) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
ON CONFLICT(id) DO UPDATE SET
  name = excluded.name,
  icon = excluded.icon,
  color_token = excluded.color_token,
  scope = excluded.scope,
  retention = excluded.retention,
  auto_file = excluded.auto_file,
  radar_eligible = excluded.radar_eligible,
  anchor_tags_json = excluded.anchor_tags_json,
  user_pinned = excluded.user_pinned,
  sort_order = excluded.sort_order,
  updated_at_ms = excluded.updated_at_ms,
  archived_at_ms = excluded.archived_at_ms
''',
      <Object?>[
        folder.id,
        folder.name,
        folder.icon,
        folder.colorToken,
        folder.policy.scope.wireValue,
        folder.policy.retention.wireValue,
        folder.policy.autoFile ? 1 : 0,
        folder.policy.radarEligible ? 1 : 0,
        jsonEncode(folder.anchorTags),
        folder.userPinned ? 1 : 0,
        folder.sortOrder,
        folder.createdAtMs,
        folder.updatedAtMs,
        folder.archivedAtMs,
      ],
    );
  }

  @override
  List<TagEntry> listTags({bool includePruned = false}) {
    _ensureOpen();
    final sql = includePruned
        ? 'SELECT $_tagColumns FROM kb_tags ORDER BY canonical_name ASC'
        : "SELECT $_tagColumns FROM kb_tags WHERE status = 'active' ORDER BY canonical_name ASC";
    final rows = _db.select(sql);
    return rows.map(_rowToTag).toList(growable: false);
  }

  @override
  TagEntry? getTag(String tagId) {
    _ensureOpen();
    final rows = _db.select(
      'SELECT $_tagColumns FROM kb_tags WHERE id = ?',
      <Object?>[tagId],
    );
    if (rows.isEmpty) return null;
    return _rowToTag(rows.first);
  }

  @override
  void upsertTag(TagEntry tag) {
    _ensureOpen();
    _db.execute(
      '''
INSERT INTO kb_tags (id, canonical_name, usage_count, last_used_at_ms, status)
VALUES (?, ?, ?, ?, ?)
ON CONFLICT(id) DO UPDATE SET
  canonical_name = excluded.canonical_name,
  usage_count = excluded.usage_count,
  last_used_at_ms = excluded.last_used_at_ms,
  status = excluded.status
''',
      <Object?>[
        tag.id,
        tag.canonicalName,
        tag.usageCount,
        tag.lastUsedAtMs,
        tag.status.wireValue,
      ],
    );
  }

  @override
  List<TagAlias> listAliases() {
    _ensureOpen();
    final rows = _db.select(
      'SELECT $_aliasColumns FROM kb_tag_aliases ORDER BY alias_normalized ASC',
    );
    return rows.map(_rowToAlias).toList(growable: false);
  }

  @override
  TagAlias? getAlias(String aliasNormalized) {
    _ensureOpen();
    final rows = _db.select(
      'SELECT $_aliasColumns FROM kb_tag_aliases WHERE alias_normalized = ?',
      <Object?>[aliasNormalized],
    );
    if (rows.isEmpty) return null;
    return _rowToAlias(rows.first);
  }

  @override
  void upsertAlias(TagAlias alias) {
    _ensureOpen();
    _db.execute(
      '''
INSERT INTO kb_tag_aliases (alias_normalized, canonical_tag_id, created_at_ms, reason)
VALUES (?, ?, ?, ?)
ON CONFLICT(alias_normalized) DO UPDATE SET
  canonical_tag_id = excluded.canonical_tag_id,
  created_at_ms = excluded.created_at_ms,
  reason = excluded.reason
''',
      <Object?>[
        alias.aliasNormalized,
        alias.canonicalTagId,
        alias.createdAtMs,
        alias.reason,
      ],
    );
  }

  @override
  List<SessionOverlay> listOverlays() {
    _ensureOpen();
    final rows = _db.select(
      'SELECT $_overlayColumns FROM kb_session_overlays '
      'ORDER BY updated_at_ms DESC, session_key ASC',
    );
    return rows.map(_rowToOverlay).toList(growable: false);
  }

  @override
  SessionOverlay? getOverlay(String sessionKey) {
    _ensureOpen();
    final rows = _db.select(
      'SELECT $_overlayColumns FROM kb_session_overlays WHERE session_key = ?',
      <Object?>[sessionKey],
    );
    if (rows.isEmpty) return null;
    return _rowToOverlay(rows.first);
  }

  @override
  SessionOverlay? getOverlayBySessionId(String sessionId) {
    _ensureOpen();
    final trimmed = sessionId.trim();
    if (trimmed.isEmpty) return null;
    final rows = _db.select(
      'SELECT $_overlayColumns FROM kb_session_overlays '
      'WHERE session_id = ? ORDER BY updated_at_ms DESC, session_key ASC LIMIT 1',
      <Object?>[trimmed],
    );
    if (rows.isEmpty) return null;
    return _rowToOverlay(rows.first);
  }

  @override
  List<SessionOverlay> queryOverlaysFiltered({
    String? folderId,
    int? sinceMs,
    int? limit,
  }) {
    _ensureOpen();
    final where = <String>[];
    final params = <Object?>[];
    if (folderId != null) {
      if (folderId == '__inbox__') {
        where.add("(folder_id IS NULL OR folder_id = '')");
      } else {
        where.add('folder_id = ?');
        params.add(folderId);
      }
    }
    if (sinceMs != null) {
      where.add('updated_at_ms >= ?');
      params.add(sinceMs);
    }
    final whereClause = where.isEmpty ? '' : 'WHERE ${where.join(' AND ')} ';
    final limitClause = limit != null ? 'LIMIT ? ' : '';
    if (limit != null) {
      params.add(limit.clamp(1, 500));
    }
    final rows = _db.select(
      'SELECT $_overlayColumns FROM kb_session_overlays '
      '${whereClause}ORDER BY updated_at_ms DESC, session_key ASC $limitClause',
      params,
    );
    return rows.map(_rowToOverlay).toList(growable: false);
  }

  @override
  List<SessionOverlay> listRadarOverlays({
    required Set<String> eligibleFolderIds,
    String? excludeSessionKey,
    int limit = 64,
  }) {
    _ensureOpen();
    if (eligibleFolderIds.isEmpty || limit <= 0) {
      return const <SessionOverlay>[];
    }
    final folderList = eligibleFolderIds.toList(growable: false);
    final placeholders = List<String>.filled(folderList.length, '?').join(', ');
    final params = <Object?>[...folderList];
    final excludeClause =
        excludeSessionKey != null && excludeSessionKey.isNotEmpty
        ? 'AND session_key != ? '
        : '';
    if (excludeSessionKey != null && excludeSessionKey.isNotEmpty) {
      params.add(excludeSessionKey);
    }
    params.add(limit.clamp(1, 200));
    final rows = _db.select(
      'SELECT $_overlayColumns FROM kb_session_overlays '
      'WHERE folder_id IN ($placeholders) '
      "AND digest_summary IS NOT NULL AND TRIM(digest_summary) != '' "
      '${excludeClause}ORDER BY updated_at_ms DESC, session_key ASC LIMIT ?',
      params,
    );
    return rows.map(_rowToOverlay).toList(growable: false);
  }

  @override
  void upsertOverlay(SessionOverlay overlay) {
    _ensureOpen();
    _db.execute(
      '''
INSERT INTO kb_session_overlays (
  session_key, node_id, session_id, entry_id, folder_id,
  topic_tags_json, digest_summary, user_pinned, updated_by, updated_at_ms
) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
ON CONFLICT(session_key) DO UPDATE SET
  node_id = excluded.node_id,
  session_id = excluded.session_id,
  entry_id = excluded.entry_id,
  folder_id = excluded.folder_id,
  topic_tags_json = excluded.topic_tags_json,
  digest_summary = excluded.digest_summary,
  user_pinned = excluded.user_pinned,
  updated_by = excluded.updated_by,
  updated_at_ms = excluded.updated_at_ms
''',
      <Object?>[
        overlay.anchor.sessionKey,
        overlay.anchor.nodeId,
        overlay.anchor.sessionId,
        overlay.anchor.entryId,
        overlay.folderId,
        jsonEncode(overlay.topicTags),
        overlay.digestSummary,
        overlay.userPinned ? 1 : 0,
        overlay.updatedBy.wireValue,
        overlay.updatedAtMs,
      ],
    );
  }

  @override
  bool hasActiveCards() {
    _ensureOpen();
    final rows = _db.select(
      'SELECT 1 FROM kb_cards WHERE deleted_at_ms IS NULL LIMIT 1',
    );
    return rows.isNotEmpty;
  }

  @override
  List<KnowledgeCard> listCards({bool includeDeleted = false}) {
    _ensureOpen();
    final sql = includeDeleted
        ? 'SELECT $_cardColumns FROM kb_cards ORDER BY updated_at_ms DESC, id ASC'
        : 'SELECT $_cardColumns FROM kb_cards WHERE deleted_at_ms IS NULL '
              'ORDER BY updated_at_ms DESC, id ASC';
    final rows = _db.select(sql);
    return rows.map(_rowToCard).toList(growable: false);
  }

  @override
  KnowledgeCard? getCard(String cardId) {
    _ensureOpen();
    final rows = _db.select(
      'SELECT $_cardColumns FROM kb_cards WHERE id = ?',
      <Object?>[cardId],
    );
    if (rows.isEmpty) return null;
    return _rowToCard(rows.first);
  }

  @override
  void upsertCard(KnowledgeCard card) {
    _ensureOpen();
    _db.execute(
      '''
INSERT INTO kb_cards (
  id, folder_id, title, summary, entities_json, topic_tags_json, anchors_json,
  scope, user_pinned, created_at_ms, updated_at_ms, deleted_at_ms
) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
ON CONFLICT(id) DO UPDATE SET
  folder_id = excluded.folder_id,
  title = excluded.title,
  summary = excluded.summary,
  entities_json = excluded.entities_json,
  topic_tags_json = excluded.topic_tags_json,
  anchors_json = excluded.anchors_json,
  scope = excluded.scope,
  user_pinned = excluded.user_pinned,
  updated_at_ms = excluded.updated_at_ms,
  deleted_at_ms = excluded.deleted_at_ms
''',
      <Object?>[
        card.id,
        card.folderId,
        card.title,
        card.summary,
        jsonEncode(card.entities),
        jsonEncode(card.topicTags),
        jsonEncode(card.anchors.map((a) => a.toJson()).toList(growable: false)),
        card.scope,
        card.userPinned ? 1 : 0,
        card.createdAtMs,
        card.updatedAtMs,
        card.deletedAtMs,
      ],
    );
  }

  @override
  List<KnowledgeEdge> listEdges({bool includeDeleted = false}) {
    _ensureOpen();
    final sql = includeDeleted
        ? 'SELECT $_edgeColumns FROM kb_edges ORDER BY id ASC'
        : 'SELECT $_edgeColumns FROM kb_edges WHERE deleted_at_ms IS NULL '
              'ORDER BY id ASC';
    final rows = _db.select(sql);
    return rows.map(_rowToEdge).toList(growable: false);
  }

  @override
  KnowledgeEdge? getEdge(String edgeId) {
    _ensureOpen();
    final rows = _db.select(
      'SELECT $_edgeColumns FROM kb_edges WHERE id = ?',
      <Object?>[edgeId],
    );
    if (rows.isEmpty) return null;
    return _rowToEdge(rows.first);
  }

  @override
  void upsertEdge(KnowledgeEdge edge) {
    _ensureOpen();
    _db.execute(
      '''
INSERT INTO kb_edges (
  id, from_id, to_id, kind, scope, created_by, created_at_ms, deleted_at_ms
) VALUES (?, ?, ?, ?, ?, ?, ?, ?)
ON CONFLICT(id) DO UPDATE SET
  from_id = excluded.from_id,
  to_id = excluded.to_id,
  kind = excluded.kind,
  scope = excluded.scope,
  created_by = excluded.created_by,
  created_at_ms = excluded.created_at_ms,
  deleted_at_ms = excluded.deleted_at_ms
''',
      <Object?>[
        edge.id,
        edge.fromId,
        edge.toId,
        edge.kind.wireValue,
        edge.scope,
        edge.createdBy.wireValue,
        edge.createdAtMs,
        edge.deletedAtMs,
      ],
    );
  }

  @override
  CurationPatch? findPatchByClientOpId(String clientOpId) {
    _ensureOpen();
    final rows = _db.select(
      'SELECT $_patchColumns FROM kb_patch_log WHERE client_op_id = ?',
      <Object?>[clientOpId],
    );
    if (rows.isEmpty) return null;
    return _rowToPatch(rows.first);
  }

  @override
  CurationPatch? findPatchById(String patchId) {
    _ensureOpen();
    final rows = _db.select(
      'SELECT $_patchColumns FROM kb_patch_log WHERE patch_id = ?',
      <Object?>[patchId],
    );
    if (rows.isEmpty) return null;
    return _rowToPatch(rows.first);
  }

  @override
  List<CurationPatch> listPatchesAfter(int afterRev, {int limit = 200}) {
    _ensureOpen();
    final clampedLimit = limit.clamp(1, 500);
    final rows = _db.select(
      'SELECT $_patchColumns FROM kb_patch_log WHERE rev > ? '
      'ORDER BY rev ASC LIMIT ?',
      <Object?>[afterRev, clampedLimit],
    );
    return rows.map(_rowToPatch).toList(growable: false);
  }

  @override
  void recordCommittedPatch(
    CurationPatch patch, {
    required KnowledgeSnapshot undoBeforeSnapshot,
  }) {
    _ensureOpen();
    final assignedRev = patch.rev ?? (_currentRev + 1);
    final stored = patch.copyWith(rev: assignedRev);

    _runInTransaction(() {
      _db.execute(
        '''
INSERT INTO kb_patch_log (
  rev, patch_id, client_op_id, base_rev, expected_rev,
  actor, device_id, ops_json, reason, reverts_patch_id, created_at_ms
) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
''',
        <Object?>[
          assignedRev,
          stored.patchId,
          stored.clientOpId,
          stored.baseRev,
          stored.expectedRev,
          stored.actor.wireValue,
          stored.deviceId,
          jsonEncode(stored.ops.map((o) => o.toJson()).toList(growable: false)),
          stored.reason,
          stored.revertsPatchId,
          stored.createdAtMs,
        ],
      );
      _db.execute(
        '''
INSERT INTO kb_undo_snapshots (patch_id, snapshot_json, created_at_ms)
VALUES (?, ?, ?)
ON CONFLICT(patch_id) DO UPDATE SET
  snapshot_json = excluded.snapshot_json,
  created_at_ms = excluded.created_at_ms
''',
        <Object?>[
          stored.patchId,
          jsonEncode(undoBeforeSnapshot.toJson()),
          stored.createdAtMs,
        ],
      );
      _writeMeta(_metaCurrentRev, '$assignedRev');
    });
    _currentRev = assignedRev;
  }

  @override
  KnowledgeSnapshot? getUndoSnapshot(String patchId) {
    _ensureOpen();
    final rows = _db.select(
      'SELECT snapshot_json FROM kb_undo_snapshots WHERE patch_id = ?',
      <Object?>[patchId],
    );
    if (rows.isEmpty) return null;
    final raw = rows.first['snapshot_json'] as String?;
    if (raw == null || raw.isEmpty) return null;
    final decoded = jsonDecode(raw);
    if (decoded is! Map<Object?, Object?>) return null;
    return KnowledgeSnapshot.fromJson(decoded.cast<String, Object?>());
  }

  @override
  KnowledgeSnapshot exportSnapshot({required int generatedAtMs}) {
    _ensureOpen();
    return KnowledgeSnapshot(
      rev: _currentRev,
      authorityNodeId: _authorityNodeId,
      folders: listFolders(includeArchived: true),
      tags: listTags(includePruned: true),
      aliases: listAliases(),
      overlays: listOverlays(),
      cards: listCards(includeDeleted: true),
      edges: listEdges(includeDeleted: true),
      generatedAtMs: generatedAtMs,
    );
  }

  @override
  void replaceFromSnapshot(KnowledgeSnapshot snapshot) {
    _ensureOpen();
    final nextAuthority = snapshot.authorityNodeId.trim().isNotEmpty
        ? snapshot.authorityNodeId.trim()
        : _authorityNodeId;
    _runInTransaction(() {
      _db.execute('DELETE FROM kb_folders;');
      _db.execute('DELETE FROM kb_tags;');
      _db.execute('DELETE FROM kb_tag_aliases;');
      _db.execute('DELETE FROM kb_session_overlays;');
      _db.execute('DELETE FROM kb_cards;');
      _db.execute('DELETE FROM kb_edges;');

      for (final folder in snapshot.folders) {
        upsertFolder(folder);
      }
      for (final tag in snapshot.tags) {
        upsertTag(tag);
      }
      for (final alias in snapshot.aliases) {
        upsertAlias(alias);
      }
      for (final overlay in snapshot.overlays) {
        upsertOverlay(overlay);
      }
      for (final card in snapshot.cards) {
        upsertCard(card);
      }
      for (final edge in snapshot.edges) {
        upsertEdge(edge);
      }
      _writeMeta(_metaAuthorityNodeId, nextAuthority);
      _writeMeta(_metaCurrentRev, '${snapshot.rev}');
    });
    _authorityNodeId = nextAuthority;
    _currentRev = snapshot.rev;
  }

  @override
  void enqueueOutbox(CurationPatch patch) {
    _ensureOpen();
    _db.execute(
      '''
INSERT OR IGNORE INTO kb_sync_outbox (client_op_id, patch_json, created_at_ms)
VALUES (?, ?, ?)
''',
      <Object?>[
        patch.clientOpId,
        jsonEncode(patch.toJson()),
        patch.createdAtMs,
      ],
    );
  }

  @override
  List<CurationPatch> peekOutbox() {
    _ensureOpen();
    final rows = _db.select(
      'SELECT patch_json FROM kb_sync_outbox ORDER BY seq ASC',
    );
    final result = <CurationPatch>[];
    for (final row in rows) {
      final raw = row['patch_json'] as String?;
      if (raw == null || raw.isEmpty) continue;
      final decoded = jsonDecode(raw);
      if (decoded is Map<Object?, Object?>) {
        result.add(CurationPatch.fromJson(decoded.cast<String, Object?>()));
      }
    }
    return List<CurationPatch>.unmodifiable(result);
  }

  @override
  void ackOutbox(String clientOpId) {
    _ensureOpen();
    _db.execute(
      'DELETE FROM kb_sync_outbox WHERE client_op_id = ?',
      <Object?>[clientOpId],
    );
  }

  /// Releases the SQLite connection cleanly (idempotent).
  void close() {
    if (_closed) return;
    _closed = true;
    _db.close();
  }

  /// Lifecycle alias matching `ADR 0015` disposable host resource conventions.
  void dispose() => close();

  T _runInTransaction<T>(T Function() body) {
    final prevRev = _currentRev;
    final prevAuthority = _authorityNodeId;
    if (_transactionDepth == 0) {
      _db.execute('BEGIN IMMEDIATE;');
      _transactionDepth++;
      try {
        final result = body();
        _db.execute('COMMIT;');
        return result;
      } catch (_) {
        _currentRev = prevRev;
        _authorityNodeId = prevAuthority;
        try {
          _db.execute('ROLLBACK;');
        } catch (_) {
          // Best-effort rollback if the connection already aborted.
        }
        rethrow;
      } finally {
        _transactionDepth--;
      }
    }

    final savepoint = 'kb_sp_$_transactionDepth';
    _db.execute('SAVEPOINT $savepoint;');
    _transactionDepth++;
    try {
      final result = body();
      _db.execute('RELEASE SAVEPOINT $savepoint;');
      return result;
    } catch (_) {
      _currentRev = prevRev;
      _authorityNodeId = prevAuthority;
      try {
        _db.execute('ROLLBACK TO SAVEPOINT $savepoint;');
        _db.execute('RELEASE SAVEPOINT $savepoint;');
      } catch (_) {
        // Best-effort savepoint rollback.
      }
      rethrow;
    } finally {
      _transactionDepth--;
    }
  }

  static TopicFolder _rowToFolder(Row row) {
    return TopicFolder(
      id: (row['id'] as String?) ?? '',
      name: (row['name'] as String?) ?? '',
      icon: row['icon'] as String?,
      colorToken: row['color_token'] as String?,
      policy: FolderPolicy(
        scope: FolderScope.fromWire(row['scope'] as String?),
        retention: RetentionState.fromWire(row['retention'] as String?),
        autoFile: ((row['auto_file'] as num?)?.toInt() ?? 1) != 0,
        radarEligible: ((row['radar_eligible'] as num?)?.toInt() ?? 0) != 0,
      ),
      anchorTags: _decodeStringList(row['anchor_tags_json'] as String?),
      userPinned: ((row['user_pinned'] as num?)?.toInt() ?? 0) != 0,
      sortOrder: (row['sort_order'] as num?)?.toInt() ?? 0,
      createdAtMs: (row['created_at_ms'] as num?)?.toInt() ?? 0,
      updatedAtMs: (row['updated_at_ms'] as num?)?.toInt() ?? 0,
      archivedAtMs: (row['archived_at_ms'] as num?)?.toInt(),
    );
  }

  static TagEntry _rowToTag(Row row) {
    return TagEntry(
      id: (row['id'] as String?) ?? '',
      canonicalName: (row['canonical_name'] as String?) ?? '',
      usageCount: (row['usage_count'] as num?)?.toInt() ?? 0,
      lastUsedAtMs: (row['last_used_at_ms'] as num?)?.toInt() ?? 0,
      status: TagStatus.fromWire(row['status'] as String?),
    );
  }

  static TagAlias _rowToAlias(Row row) {
    return TagAlias(
      aliasNormalized: (row['alias_normalized'] as String?) ?? '',
      canonicalTagId: (row['canonical_tag_id'] as String?) ?? '',
      createdAtMs: (row['created_at_ms'] as num?)?.toInt() ?? 0,
      reason: row['reason'] as String?,
    );
  }

  static SessionOverlay _rowToOverlay(Row row) {
    return SessionOverlay(
      anchor: SourceAnchor(
        nodeId: (row['node_id'] as String?) ?? '',
        sessionId: (row['session_id'] as String?) ?? '',
        entryId: row['entry_id'] as String?,
      ),
      folderId: row['folder_id'] as String?,
      topicTags: _decodeStringList(row['topic_tags_json'] as String?),
      digestSummary: row['digest_summary'] as String?,
      userPinned: ((row['user_pinned'] as num?)?.toInt() ?? 0) != 0,
      updatedBy: CurationActor.fromWire(row['updated_by'] as String?),
      updatedAtMs: (row['updated_at_ms'] as num?)?.toInt() ?? 0,
    );
  }

  static KnowledgeCard _rowToCard(Row row) {
    final rawAnchors = _decodeList(row['anchors_json'] as String?);
    final anchors = rawAnchors
        .whereType<Map<Object?, Object?>>()
        .map((m) => SourceAnchor.fromJson(m.cast<String, Object?>()))
        .toList(growable: false);
    return KnowledgeCard(
      id: (row['id'] as String?) ?? '',
      folderId: row['folder_id'] as String?,
      title: (row['title'] as String?) ?? '',
      summary: (row['summary'] as String?) ?? '',
      entities: _decodeStringList(row['entities_json'] as String?),
      topicTags: _decodeStringList(row['topic_tags_json'] as String?),
      anchors: anchors,
      scope: row['scope'] as String?,
      userPinned: ((row['user_pinned'] as num?)?.toInt() ?? 0) != 0,
      createdAtMs: (row['created_at_ms'] as num?)?.toInt() ?? 0,
      updatedAtMs: (row['updated_at_ms'] as num?)?.toInt() ?? 0,
      deletedAtMs: (row['deleted_at_ms'] as num?)?.toInt(),
    );
  }

  static KnowledgeEdge _rowToEdge(Row row) {
    return KnowledgeEdge(
      id: (row['id'] as String?) ?? '',
      fromId: (row['from_id'] as String?) ?? '',
      toId: (row['to_id'] as String?) ?? '',
      kind: KnowledgeEdgeKind.fromWire(row['kind'] as String?),
      scope: row['scope'] as String?,
      createdBy: CurationActor.fromWire(row['created_by'] as String?),
      createdAtMs: (row['created_at_ms'] as num?)?.toInt() ?? 0,
      deletedAtMs: (row['deleted_at_ms'] as num?)?.toInt(),
    );
  }

  static CurationPatch _rowToPatch(Row row) {
    final ops = _decodeList(row['ops_json'] as String?)
        .whereType<Map<Object?, Object?>>()
        .map((m) => CurationOp.fromJson(m.cast<String, Object?>()))
        .toList(growable: false);
    return CurationPatch(
      patchId: (row['patch_id'] as String?) ?? '',
      clientOpId: (row['client_op_id'] as String?) ?? '',
      rev: (row['rev'] as num?)?.toInt(),
      baseRev: (row['base_rev'] as num?)?.toInt() ?? 0,
      expectedRev: (row['expected_rev'] as num?)?.toInt(),
      actor: CurationActor.fromWire(row['actor'] as String?),
      deviceId: (row['device_id'] as String?) ?? '',
      ops: ops,
      reason: row['reason'] as String?,
      revertsPatchId: row['reverts_patch_id'] as String?,
      createdAtMs: (row['created_at_ms'] as num?)?.toInt() ?? 0,
    );
  }

  static List<Object?> _decodeList(String? raw) {
    if (raw == null || raw.isEmpty) return const <Object?>[];
    try {
      final decoded = jsonDecode(raw);
      return decoded is List<Object?> ? decoded : const <Object?>[];
    } catch (_) {
      return const <Object?>[];
    }
  }

  static List<String> _decodeStringList(String? raw) {
    return _decodeList(raw).whereType<String>().toList(growable: false);
  }
}
