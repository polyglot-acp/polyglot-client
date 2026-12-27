import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:polyglot_core/polyglot_core.dart';
import 'package:sqlite3/sqlite3.dart';

import 'knowledge_fts_query.dart';
import 'knowledge_sqlite_schema.dart';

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
final class KnowledgeSqliteStore
    implements KnowledgeStore, KnowledgeCardIndexPort {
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
  static const String _metaStorageSchemaVersion = 'storage_schema_version';
  static const int _currentStorageSchemaVersion = 2;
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
      'id, folder_id, kind, title, summary, entities_json, topic_tags_json, '
      'anchors_json, scope, user_pinned, embedding_model, created_at_ms, '
      'updated_at_ms, deleted_at_ms';
  static const String _prefixedCardColumns =
      'c.id, c.folder_id, c.kind, c.title, c.summary, c.entities_json, '
      'c.topic_tags_json, c.anchors_json, c.scope, c.user_pinned, '
      'c.embedding_model, c.created_at_ms, c.updated_at_ms, c.deleted_at_ms';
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

    _db.execute(KnowledgeSqliteSchema.baseSchemaSql);
    _migrateStage2Schema();
  }

  /// Cohesive additive Stage 2 schema migration keeping Stage 1 DBs 100%
  /// backwards-compatible: adds missing `kb_cards` columns (`kind`,
  /// `entities_text`, `cjk_tokens`, `embedding_model`, `embedding_blob`),
  /// creates `kb_cards_fts` + atomic sync triggers, and backfills existing
  /// Stage 1 cards into `kb_card_anchors` & `kb_cards_fts`.
  void _migrateStage2Schema() {
    final existingColumns = _db
        .select('PRAGMA table_info(kb_cards);')
        .map((r) => (r['name'] as String?) ?? '')
        .toSet();
    var addedColumns = false;

    void ensureColumn(String name, String ddl) {
      if (existingColumns.contains(name)) return;
      _db.execute('ALTER TABLE kb_cards ADD COLUMN $ddl;');
      addedColumns = true;
    }

    ensureColumn('kind', "kind TEXT NOT NULL DEFAULT 'atomic'");
    ensureColumn('entities_text', "entities_text TEXT NOT NULL DEFAULT ''");
    ensureColumn('cjk_tokens', "cjk_tokens TEXT NOT NULL DEFAULT ''");
    ensureColumn('embedding_model', 'embedding_model TEXT');
    ensureColumn('embedding_blob', 'embedding_blob BLOB');

    _db.execute(KnowledgeSqliteSchema.stage2FtsAndTriggersSql);

    final storedStorageVer =
        int.tryParse(_readMeta(_metaStorageSchemaVersion) ?? '') ?? 1;
    if (storedStorageVer < _currentStorageSchemaVersion || addedColumns) {
      _backfillStage2Indexes();
      _writeMeta(_metaStorageSchemaVersion, '$_currentStorageSchemaVersion');
    }
  }

  void _backfillStage2Indexes() {
    _runInTransaction(() {
      final rows = _db.select(
        'SELECT rowid, id, title, summary, entities_json, anchors_json, deleted_at_ms '
        'FROM kb_cards',
      );
      _db.execute('DELETE FROM kb_card_anchors;');
      _db.execute('DELETE FROM kb_cards_fts;');
      for (final row in rows) {
        final cardId = (row['id'] as String?) ?? '';
        if (cardId.isEmpty) continue;
        final title = (row['title'] as String?) ?? '';
        final summary = (row['summary'] as String?) ?? '';
        final entities = _decodeStringList(row['entities_json'] as String?);
        final entitiesText = formatCardEntitiesForFts(entities);
        final cjkTokens = buildCjkIndexText(
          title: title,
          summary: summary,
          entities: entities,
        );
        // UPDATE triggers trg_kb_cards_fts_au to re-populate kb_cards_fts
        // atomically for every active card.
        _db.execute(
          'UPDATE kb_cards SET entities_text = ?, cjk_tokens = ? WHERE id = ?',
          <Object?>[entitiesText, cjkTokens, cardId],
        );
        final deletedAtMs = (row['deleted_at_ms'] as num?)?.toInt();
        if (deletedAtMs == null) {
          final anchors = _decodeList(row['anchors_json'] as String?)
              .whereType<Map<Object?, Object?>>()
              .map((m) => SourceAnchor.fromJson(m.cast<String, Object?>()))
              .toList(growable: false);
          _replaceCardAnchors(cardId, anchors);
        }
      }
    });
  }

  void _replaceCardAnchors(String cardId, List<SourceAnchor> anchors) {
    _db.execute('DELETE FROM kb_card_anchors WHERE card_id = ?', <Object?>[
      cardId,
    ]);
    for (final anchor in anchors) {
      if (anchor.sessionId.trim().isEmpty) continue;
      _db.execute(
        '''
INSERT OR REPLACE INTO kb_card_anchors (
  card_id, anchor_key, node_id, session_id, entry_id
) VALUES (?, ?, ?, ?, ?)
''',
        <Object?>[
          cardId,
          anchor.fullKey,
          anchor.nodeId,
          anchor.sessionId,
          anchor.entryId,
        ],
      );
    }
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
    _writeMeta(_metaStorageSchemaVersion, '$_currentStorageSchemaVersion');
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
      'kb_card_anchors',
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

  /// Counts active (non-deleted) knowledge cards without hydrating rows (`ADR 0015`).
  int countActiveCards() {
    _ensureOpen();
    final rows = _db.select(
      'SELECT COUNT(*) AS cnt FROM kb_cards WHERE deleted_at_ms IS NULL',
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
    final entitiesText = formatCardEntitiesForFts(card.entities);
    final cjkTokens = buildCjkIndexText(
      title: card.title,
      summary: card.summary,
      entities: card.entities,
    );
    _runInTransaction(() {
      _db.execute(
        '''
INSERT INTO kb_cards (
  id, folder_id, kind, title, summary, entities_json, entities_text, cjk_tokens,
  topic_tags_json, anchors_json, scope, user_pinned, embedding_model,
  embedding_blob, created_at_ms, updated_at_ms, deleted_at_ms
) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, NULL, ?, ?, ?)
ON CONFLICT(id) DO UPDATE SET
  folder_id = excluded.folder_id,
  kind = excluded.kind,
  title = excluded.title,
  summary = excluded.summary,
  entities_json = excluded.entities_json,
  entities_text = excluded.entities_text,
  cjk_tokens = excluded.cjk_tokens,
  topic_tags_json = excluded.topic_tags_json,
  anchors_json = excluded.anchors_json,
  scope = excluded.scope,
  user_pinned = excluded.user_pinned,
  embedding_model = excluded.embedding_model,
  embedding_blob = CASE
    WHEN excluded.embedding_model IS kb_cards.embedding_model
      AND excluded.title = kb_cards.title
      AND excluded.summary = kb_cards.summary
      AND excluded.entities_text = kb_cards.entities_text
    THEN kb_cards.embedding_blob
    ELSE NULL
  END,
  updated_at_ms = excluded.updated_at_ms,
  deleted_at_ms = excluded.deleted_at_ms
''',
        <Object?>[
          card.id,
          card.folderId,
          card.kind.wireValue,
          card.title,
          card.summary,
          jsonEncode(card.entities),
          entitiesText,
          cjkTokens,
          jsonEncode(card.topicTags),
          jsonEncode(
            card.anchors.map((a) => a.toJson()).toList(growable: false),
          ),
          card.scope,
          card.userPinned ? 1 : 0,
          card.embeddingModel,
          card.createdAtMs,
          card.updatedAtMs,
          card.deletedAtMs,
        ],
      );
      if (card.isDeleted) {
        _db.execute('DELETE FROM kb_card_anchors WHERE card_id = ?', <Object?>[
          card.id,
        ]);
      } else {
        _replaceCardAnchors(card.id, card.anchors);
      }
    });
  }

  /// Reads the optional local embedding vector blob for [cardId], or `null`
  /// when local-first FTS5-only mode is active (default).
  Uint8List? getCardEmbeddingBlob(String cardId) {
    _ensureOpen();
    final rows = _db.select(
      'SELECT embedding_blob FROM kb_cards WHERE id = ?',
      <Object?>[cardId],
    );
    if (rows.isEmpty) return null;
    final raw = rows.first['embedding_blob'];
    return raw is Uint8List ? raw : null;
  }

  /// Persists or clears the optional local embedding metadata/blob on [cardId].
  void setCardEmbedding(
    String cardId, {
    required String? modelId,
    required Uint8List? blob,
  }) {
    _ensureOpen();
    _db.execute(
      'UPDATE kb_cards SET embedding_model = ?, embedding_blob = ? WHERE id = ?',
      <Object?>[modelId, blob, cardId],
    );
  }

  @override
  List<KnowledgeCard> searchCards(
    String query, {
    String? folderId,
    KnowledgeCardKind? kind,
    String? tagId,
    String? scope,
    int limit = 20,
  }) {
    final normalizedTag = (tagId != null && tagId.trim().isNotEmpty)
        ? canonicalTagIdFor(tagId)
        : null;
    return searchCardsWithPolicy(
      query: query,
      folderId: folderId,
      kind: kind,
      requiredTags: (normalizedTag != null && normalizedTag.isNotEmpty)
          ? <String>[normalizedTag]
          : const <String>[],
      scope: scope,
      includeArchived: false,
      excludeIsolatedFolders: false,
      limit: limit,
    );
  }

  /// Bounded SQLite FTS5 + policy-aware card search pushing folder isolation,
  /// archived-folder/tombstone policy, and multi-tag `json_each` filters into
  /// SQL `WHERE` **before** `LIMIT` (zero full-table scans, zero post-`LIMIT`
  /// truncation).
  List<KnowledgeCard> searchCardsWithPolicy({
    String query = '',
    String? folderId,
    KnowledgeCardKind? kind,
    List<String> requiredTags = const <String>[],
    String? scope,
    bool includeArchived = false,
    bool excludeIsolatedFolders = false,
    int limit = 20,
  }) {
    _ensureOpen();
    if (limit <= 0) return const <KnowledgeCard>[];
    final clampedLimit = limit.clamp(1, 200);
    final trimmedQuery = query.trim();
    final normalizedScope = (scope != null && scope.trim().isNotEmpty)
        ? normalizeKnowledgeScope(scope).toLowerCase()
        : null;
    final cleanTags = requiredTags
        .map((t) => t.trim())
        .where((t) => t.isNotEmpty)
        .toSet()
        .toList(growable: false);

    if (trimmedQuery.isEmpty) {
      return _queryCardsWithoutFts(
        folderId: folderId,
        kind: kind,
        requiredTags: cleanTags,
        normalizedScope: normalizedScope,
        includeArchived: includeArchived,
        excludeIsolatedFolders: excludeIsolatedFolders,
        limit: clampedLimit,
      );
    }

    final plan = buildFts5QueryPlan(trimmedQuery);
    if (plan.isEmpty) {
      return const <KnowledgeCard>[];
    }

    final candidateCap = (clampedLimit * 4).clamp(64, 256);
    final candidates = <String, KnowledgeCard>{};

    void collectFts(String matchExpr, int fetchLimit) {
      final rows = _selectFtsCandidateRows(
        matchExpr: matchExpr,
        folderId: folderId,
        kind: kind,
        requiredTags: cleanTags,
        normalizedScope: normalizedScope,
        includeArchived: includeArchived,
        excludeIsolatedFolders: excludeIsolatedFolders,
        limit: fetchLimit,
      );
      for (final row in rows) {
        final card = _rowToCard(row);
        candidates.putIfAbsent(card.id, () => card);
      }
    }

    collectFts(plan.conjunctiveQuery, candidateCap);
    if (candidates.length < clampedLimit && plan.hasMultipleTerms) {
      collectFts(plan.disjunctiveQuery, candidateCap);
    }

    final queryTokens = tokenizeKnowledgeText(trimmedQuery);
    final queryLower = trimmedQuery.toLowerCase();

    if (includeArchived) {
      // Bounded partial-index scan over soft-deleted tombstones only
      // (`idx_kb_cards_deleted_updated`, never touching active rows).
      final deletedRows = _selectDeletedCandidateRows(
        folderId: folderId,
        kind: kind,
        requiredTags: cleanTags,
        normalizedScope: normalizedScope,
        excludeIsolatedFolders: excludeIsolatedFolders,
        limit: candidateCap,
      );
      for (final row in deletedRows) {
        final card = _rowToCard(row);
        if (candidates.containsKey(card.id)) continue;
        final s = scoreKnowledgeCard(
          card,
          queryRaw: trimmedQuery,
          queryLower: queryLower,
          queryTokens: queryTokens,
        );
        if (s > 0.0) {
          candidates[card.id] = card;
        }
      }
    }

    if (candidates.isEmpty) return const <KnowledgeCard>[];

    final scored = <({KnowledgeCard card, double score})>[];
    for (final card in candidates.values) {
      final baseScore = scoreKnowledgeCard(
        card,
        queryRaw: trimmedQuery,
        queryLower: queryLower,
        queryTokens: queryTokens,
      );
      // FTS5 prefix hits (e.g. "know" -> "knowledge" inside summary) still rank
      // cleanly below exact token/entity/title matches via a tiny positive floor.
      scored.add((card: card, score: baseScore > 0.0 ? baseScore : 0.1));
    }

    scored.sort((a, b) {
      final scoreCmp = b.score.compareTo(a.score);
      if (scoreCmp != 0) return scoreCmp;
      final timeCmp = b.card.updatedAtMs.compareTo(a.card.updatedAtMs);
      if (timeCmp != 0) return timeCmp;
      return a.card.id.compareTo(b.card.id);
    });

    return scored
        .take(clampedLimit)
        .map((e) => e.card)
        .toList(growable: false);
  }

  List<KnowledgeCard> _queryCardsWithoutFts({
    required String? folderId,
    required KnowledgeCardKind? kind,
    required List<String> requiredTags,
    required String? normalizedScope,
    required bool includeArchived,
    required bool excludeIsolatedFolders,
    required int limit,
  }) {
    final where = <String>[];
    final params = <Object?>[];
    KnowledgeSqliteSchema.appendCardFilterPredicates(
      where: where,
      params: params,
      columnPrefix: 'c.',
      folderId: folderId,
      kind: kind,
      requiredTags: requiredTags,
      normalizedScope: normalizedScope,
      includeArchived: includeArchived,
      excludeIsolatedFolders: excludeIsolatedFolders,
    );
    params.add(limit);
    final whereClause = where.isEmpty ? '' : 'WHERE ${where.join(' AND ')} ';
    final rows = _db.select(
      'SELECT $_prefixedCardColumns '
      'FROM kb_cards c '
      'LEFT JOIN kb_folders f ON f.id = c.folder_id '
      '$whereClause'
      'ORDER BY c.updated_at_ms DESC, c.id ASC LIMIT ?',
      params,
    );
    return rows.map(_rowToCard).toList(growable: false);
  }

  ResultSet _selectFtsCandidateRows({
    required String matchExpr,
    required String? folderId,
    required KnowledgeCardKind? kind,
    required List<String> requiredTags,
    required String? normalizedScope,
    required bool includeArchived,
    required bool excludeIsolatedFolders,
    required int limit,
  }) {
    final where = <String>['kb_cards_fts MATCH ?'];
    final params = <Object?>[matchExpr];
    KnowledgeSqliteSchema.appendCardFilterPredicates(
      where: where,
      params: params,
      columnPrefix: 'c.',
      folderId: folderId,
      kind: kind,
      requiredTags: requiredTags,
      normalizedScope: normalizedScope,
      includeArchived: includeArchived,
      excludeIsolatedFolders: excludeIsolatedFolders,
    );
    params.add(limit);
    return _db.select(
      'SELECT $_prefixedCardColumns '
      'FROM kb_cards_fts '
      'INNER JOIN kb_cards c ON c.rowid = kb_cards_fts.rowid '
      'LEFT JOIN kb_folders f ON f.id = c.folder_id '
      'WHERE ${where.join(' AND ')} '
      'ORDER BY bm25(kb_cards_fts) ASC, c.updated_at_ms DESC, c.id ASC '
      'LIMIT ?',
      params,
    );
  }

  ResultSet _selectDeletedCandidateRows({
    required String? folderId,
    required KnowledgeCardKind? kind,
    required List<String> requiredTags,
    required String? normalizedScope,
    required bool excludeIsolatedFolders,
    required int limit,
  }) {
    final where = <String>['c.deleted_at_ms IS NOT NULL'];
    final params = <Object?>[];
    KnowledgeSqliteSchema.appendCardFilterPredicates(
      where: where,
      params: params,
      columnPrefix: 'c.',
      folderId: folderId,
      kind: kind,
      requiredTags: requiredTags,
      normalizedScope: normalizedScope,
      includeArchived: true,
      excludeIsolatedFolders: excludeIsolatedFolders,
    );
    params.add(limit);
    return _db.select(
      'SELECT $_prefixedCardColumns '
      'FROM kb_cards c '
      'LEFT JOIN kb_folders f ON f.id = c.folder_id '
      'WHERE ${where.join(' AND ')} '
      'ORDER BY c.updated_at_ms DESC, c.id ASC LIMIT ?',
      params,
    );
  }

  @override
  List<KnowledgeCard> listCardsBySessionAnchor(
    String sessionId, {
    String? nodeId,
  }) {
    _ensureOpen();
    final trimmedSession = sessionId.trim();
    if (trimmedSession.isEmpty) return const <KnowledgeCard>[];
    final trimmedNode = nodeId?.trim();
    final hasNodeFilter = trimmedNode != null && trimmedNode.isNotEmpty;
    final params = <Object?>[trimmedSession];
    final nodeClause = hasNodeFilter ? 'AND a.node_id = ? ' : '';
    if (hasNodeFilter) {
      params.add(trimmedNode);
    }
    final rows = _db.select(
      'SELECT DISTINCT $_prefixedCardColumns '
      'FROM kb_card_anchors a '
      'INNER JOIN kb_cards c ON c.id = a.card_id '
      'WHERE a.session_id = ? $nodeClause'
      'AND c.deleted_at_ms IS NULL '
      'ORDER BY c.updated_at_ms DESC, c.id ASC',
      params,
    );
    return rows.map(_rowToCard).toList(growable: false);
  }

  @override
  List<KnowledgeEdge> listEdgesForCard(
    String cardId, {
    KnowledgeEdgeKind? kind,
    bool includeDeleted = false,
  }) {
    _ensureOpen();
    final trimmed = cardId.trim();
    if (trimmed.isEmpty) return const <KnowledgeEdge>[];
    final extra = <String>[];
    final extraParams = <Object?>[];
    if (kind != null) {
      extra.add('kind = ?');
      extraParams.add(kind.wireValue);
    }
    if (!includeDeleted) {
      extra.add('deleted_at_ms IS NULL');
    }
    final extraClause = extra.isEmpty ? '' : ' AND ${extra.join(' AND ')}';
    final rows = _db.select(
      'SELECT $_edgeColumns FROM kb_edges WHERE from_id = ?$extraClause '
      'UNION '
      'SELECT $_edgeColumns FROM kb_edges WHERE to_id = ?$extraClause '
      'ORDER BY id ASC',
      <Object?>[trimmed, ...extraParams, trimmed, ...extraParams],
    );
    return rows.map(_rowToEdge).toList(growable: false);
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
      _db.execute('DELETE FROM kb_card_anchors;');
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

  static TopicFolder _rowToFolder(Row row) =>
      KnowledgeSqliteSchema.rowToFolder(row);
  static TagEntry _rowToTag(Row row) => KnowledgeSqliteSchema.rowToTag(row);
  static TagAlias _rowToAlias(Row row) => KnowledgeSqliteSchema.rowToAlias(row);
  static SessionOverlay _rowToOverlay(Row row) =>
      KnowledgeSqliteSchema.rowToOverlay(row);
  static KnowledgeCard _rowToCard(Row row) =>
      KnowledgeSqliteSchema.rowToCard(row);
  static KnowledgeEdge _rowToEdge(Row row) =>
      KnowledgeSqliteSchema.rowToEdge(row);
  static CurationPatch _rowToPatch(Row row) =>
      KnowledgeSqliteSchema.rowToPatch(row);
  static List<Object?> _decodeList(String? raw) =>
      KnowledgeSqliteSchema.decodeList(raw);
  static List<String> _decodeStringList(String? raw) =>
      KnowledgeSqliteSchema.decodeStringList(raw);
}
