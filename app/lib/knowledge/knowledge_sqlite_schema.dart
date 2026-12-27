import 'dart:convert';

import 'package:polyglot_core/polyglot_core.dart';
import 'package:sqlite3/sqlite3.dart';

/// SQLite DDL scripts and row decoders for `polyglot_knowledge.db` (`ADR 0016`).
///
/// Kept separate from `KnowledgeSqliteStore` to preserve single-responsibility
/// modularity under ADR 0010 (`<= 1,500` LOC per file).
abstract final class KnowledgeSqliteSchema {
  /// Base schema DDL shared across Stage 1 and Stage 2 databases.
  static const String baseSchemaSql = '''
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
  kind TEXT NOT NULL DEFAULT 'atomic',
  title TEXT NOT NULL,
  summary TEXT NOT NULL,
  entities_json TEXT NOT NULL DEFAULT '[]',
  entities_text TEXT NOT NULL DEFAULT '',
  cjk_tokens TEXT NOT NULL DEFAULT '',
  topic_tags_json TEXT NOT NULL DEFAULT '[]',
  anchors_json TEXT NOT NULL DEFAULT '[]',
  scope TEXT,
  user_pinned INTEGER NOT NULL DEFAULT 0,
  embedding_model TEXT,
  embedding_blob BLOB,
  created_at_ms INTEGER NOT NULL,
  updated_at_ms INTEGER NOT NULL,
  deleted_at_ms INTEGER
);
CREATE INDEX IF NOT EXISTS idx_kb_cards_folder
  ON kb_cards(folder_id);

CREATE TABLE IF NOT EXISTS kb_card_anchors (
  card_id TEXT NOT NULL,
  anchor_key TEXT NOT NULL,
  node_id TEXT NOT NULL,
  session_id TEXT NOT NULL,
  entry_id TEXT,
  PRIMARY KEY (card_id, anchor_key)
);
-- card_id lookups are covered by PRIMARY KEY (card_id, anchor_key).
CREATE INDEX IF NOT EXISTS idx_kb_card_anchors_session_node
  ON kb_card_anchors(session_id, node_id);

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
-- from_id lookups are covered by the leftmost prefix of idx_kb_edges_from_to.
CREATE INDEX IF NOT EXISTS idx_kb_edges_from_to
  ON kb_edges(from_id, to_id);
CREATE INDEX IF NOT EXISTS idx_kb_edges_to
  ON kb_edges(to_id);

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
''';

  /// Stage 2 FTS5 virtual table and atomic sync triggers (`kb_cards_fts`).
  static const String stage2FtsAndTriggersSql = '''
CREATE INDEX IF NOT EXISTS idx_kb_cards_kind_updated
  ON kb_cards(kind, updated_at_ms DESC);
CREATE INDEX IF NOT EXISTS idx_kb_cards_deleted_updated
  ON kb_cards(updated_at_ms DESC)
  WHERE deleted_at_ms IS NOT NULL;

CREATE VIRTUAL TABLE IF NOT EXISTS kb_cards_fts USING fts5(
  card_id UNINDEXED,
  title,
  summary,
  entities,
  cjk_tokens,
  tokenize='unicode61'
);

CREATE TRIGGER IF NOT EXISTS trg_kb_cards_fts_ai
AFTER INSERT ON kb_cards
WHEN new.deleted_at_ms IS NULL
BEGIN
  INSERT INTO kb_cards_fts(rowid, card_id, title, summary, entities, cjk_tokens)
  VALUES (new.rowid, new.id, new.title, new.summary, new.entities_text, new.cjk_tokens);
END;

CREATE TRIGGER IF NOT EXISTS trg_kb_cards_fts_ad
AFTER DELETE ON kb_cards
BEGIN
  DELETE FROM kb_cards_fts WHERE rowid = old.rowid;
END;

CREATE TRIGGER IF NOT EXISTS trg_kb_cards_fts_au
AFTER UPDATE ON kb_cards
BEGIN
  DELETE FROM kb_cards_fts WHERE rowid = old.rowid;
  INSERT INTO kb_cards_fts(rowid, card_id, title, summary, entities, cjk_tokens)
  SELECT new.rowid, new.id, new.title, new.summary, new.entities_text, new.cjk_tokens
  WHERE new.deleted_at_ms IS NULL;
END;
''';

  static TopicFolder rowToFolder(Row row) {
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
      anchorTags: decodeStringList(row['anchor_tags_json'] as String?),
      userPinned: ((row['user_pinned'] as num?)?.toInt() ?? 0) != 0,
      sortOrder: (row['sort_order'] as num?)?.toInt() ?? 0,
      createdAtMs: (row['created_at_ms'] as num?)?.toInt() ?? 0,
      updatedAtMs: (row['updated_at_ms'] as num?)?.toInt() ?? 0,
      archivedAtMs: (row['archived_at_ms'] as num?)?.toInt(),
    );
  }

  static TagEntry rowToTag(Row row) {
    return TagEntry(
      id: (row['id'] as String?) ?? '',
      canonicalName: (row['canonical_name'] as String?) ?? '',
      usageCount: (row['usage_count'] as num?)?.toInt() ?? 0,
      lastUsedAtMs: (row['last_used_at_ms'] as num?)?.toInt() ?? 0,
      status: TagStatus.fromWire(row['status'] as String?),
    );
  }

  static TagAlias rowToAlias(Row row) {
    return TagAlias(
      aliasNormalized: (row['alias_normalized'] as String?) ?? '',
      canonicalTagId: (row['canonical_tag_id'] as String?) ?? '',
      createdAtMs: (row['created_at_ms'] as num?)?.toInt() ?? 0,
      reason: row['reason'] as String?,
    );
  }

  static SessionOverlay rowToOverlay(Row row) {
    return SessionOverlay(
      anchor: SourceAnchor(
        nodeId: (row['node_id'] as String?) ?? '',
        sessionId: (row['session_id'] as String?) ?? '',
        entryId: row['entry_id'] as String?,
      ),
      folderId: row['folder_id'] as String?,
      topicTags: decodeStringList(row['topic_tags_json'] as String?),
      digestSummary: row['digest_summary'] as String?,
      userPinned: ((row['user_pinned'] as num?)?.toInt() ?? 0) != 0,
      updatedBy: CurationActor.fromWire(row['updated_by'] as String?),
      updatedAtMs: (row['updated_at_ms'] as num?)?.toInt() ?? 0,
    );
  }

  static KnowledgeCard rowToCard(Row row) {
    final rawAnchors = decodeList(row['anchors_json'] as String?);
    final anchors = rawAnchors
        .whereType<Map<Object?, Object?>>()
        .map((m) => SourceAnchor.fromJson(m.cast<String, Object?>()))
        .toList(growable: false);
    final rawEmbeddingModel = (row['embedding_model'] as String?)?.trim();
    return KnowledgeCard(
      id: (row['id'] as String?) ?? '',
      folderId: row['folder_id'] as String?,
      kind: KnowledgeCardKind.fromWire(row['kind'] as String?),
      title: (row['title'] as String?) ?? '',
      summary: (row['summary'] as String?) ?? '',
      entities: decodeStringList(row['entities_json'] as String?),
      topicTags: decodeStringList(row['topic_tags_json'] as String?),
      anchors: anchors,
      scope: row['scope'] as String?,
      userPinned: ((row['user_pinned'] as num?)?.toInt() ?? 0) != 0,
      embeddingModel: (rawEmbeddingModel == null || rawEmbeddingModel.isEmpty)
          ? null
          : rawEmbeddingModel,
      createdAtMs: (row['created_at_ms'] as num?)?.toInt() ?? 0,
      updatedAtMs: (row['updated_at_ms'] as num?)?.toInt() ?? 0,
      deletedAtMs: (row['deleted_at_ms'] as num?)?.toInt(),
    );
  }

  static KnowledgeEdge rowToEdge(Row row) {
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

  static CurationPatch rowToPatch(Row row) {
    final ops = decodeList(row['ops_json'] as String?)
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

  static List<Object?> decodeList(String? raw) {
    if (raw == null || raw.isEmpty) return const <Object?>[];
    try {
      final decoded = jsonDecode(raw);
      return decoded is List<Object?> ? decoded : const <Object?>[];
    } catch (_) {
      return const <Object?>[];
    }
  }

  static List<String> decodeStringList(String? raw) {
    return decodeList(raw).whereType<String>().toList(growable: false);
  }

  /// Appends SQL `WHERE` filter predicates (archive/tombstone policy,
  /// `FolderScope.isolated` exclusion, folder, kind, scope, and multi-tag
  /// `json_each` membership) onto [where]/[params] before `LIMIT`.
  static void appendCardFilterPredicates({
    required List<String> where,
    required List<Object?> params,
    required String columnPrefix,
    required String? folderId,
    required KnowledgeCardKind? kind,
    required List<String> requiredTags,
    required String? normalizedScope,
    required bool includeArchived,
    required bool excludeIsolatedFolders,
  }) {
    if (!includeArchived) {
      where.add('${columnPrefix}deleted_at_ms IS NULL');
      where.add('(f.id IS NULL OR f.archived_at_ms IS NULL)');
    }
    if (excludeIsolatedFolders) {
      where.add(
        "(f.id IS NULL OR f.scope != '${FolderScope.isolated.wireValue}')",
      );
      where.add(
        "(${columnPrefix}folder_id IS NULL OR ${columnPrefix}folder_id = '' OR f.id IS NOT NULL)",
      );
    }
    if (folderId != null) {
      if (folderId == '__inbox__') {
        where.add(
          "(${columnPrefix}folder_id IS NULL OR ${columnPrefix}folder_id = '')",
        );
      } else {
        where.add('${columnPrefix}folder_id = ?');
        params.add(folderId);
      }
    }
    if (kind != null) {
      where.add('${columnPrefix}kind = ?');
      params.add(kind.wireValue);
    }
    if (normalizedScope != null) {
      where.add("LOWER(COALESCE(${columnPrefix}scope, 'global')) = ?");
      params.add(normalizedScope);
    }
    for (final tagId in requiredTags) {
      where.add(
        'EXISTS (SELECT 1 FROM json_each(${columnPrefix}topic_tags_json) WHERE value = ?)',
      );
      params.add(tagId);
    }
  }
}
