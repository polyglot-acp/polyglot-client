import 'package:meta/meta.dart';

import 'knowledge_models.dart';
import 'tag_normalizer.dart';

/// Deterministic clock abstraction for testing 30-day compaction decay & timestamps.
typedef KnowledgeClock = int Function();

int systemKnowledgeClockMs() => DateTime.now().toUtc().millisecondsSinceEpoch;

/// Storage port implemented by decoupled local SQLite (`polyglot_knowledge.db`)
/// on Desktop/Mobile, IndexedDB on Web, and [InMemoryKnowledgeStore] in tests.
abstract class KnowledgeStore {
  String get authorityNodeId;
  int get currentRev;

  /// Executes [action] inside an atomic transaction when supported by the
  /// backing store (re-entrant safe). Default implementation runs inline so
  /// lightweight/external [KnowledgeStore] implementations remain compatible.
  T runInTransaction<T>(T Function() action) => action();

  List<TopicFolder> listFolders({bool includeArchived = false});
  TopicFolder? getFolder(String folderId);
  void upsertFolder(TopicFolder folder);

  List<TagEntry> listTags({bool includePruned = false});
  TagEntry? getTag(String tagId);
  void upsertTag(TagEntry tag);

  List<TagAlias> listAliases();
  TagAlias? getAlias(String aliasNormalized);
  void upsertAlias(TagAlias alias);

  List<SessionOverlay> listOverlays();
  SessionOverlay? getOverlay(String sessionKey);
  void upsertOverlay(SessionOverlay overlay);

  /// Indexed point lookup for the most recently updated overlay matching
  /// [sessionId] across any nodeId. Overridden with SQL index lookup by SQLite stores.
  SessionOverlay? getOverlayBySessionId(String sessionId) {
    final trimmed = sessionId.trim();
    if (trimmed.isEmpty) return null;
    for (final overlay in listOverlays()) {
      if (overlay.anchor.sessionId == trimmed) {
        return overlay;
      }
    }
    return null;
  }

  /// Filtered overlay query pushing folder/time/limit predicates to SQL where supported.
  List<SessionOverlay> queryOverlaysFiltered({
    String? folderId,
    int? sinceMs,
    int? limit,
  }) {
    Iterable<SessionOverlay> iter = listOverlays();
    if (folderId != null) {
      if (folderId == '__inbox__') {
        iter = iter.where((o) => o.folderId == null || o.folderId!.isEmpty);
      } else {
        iter = iter.where((o) => o.folderId == folderId);
      }
    }
    if (sinceMs != null) {
      iter = iter.where((o) => o.updatedAtMs >= sinceMs);
    }
    if (limit != null) {
      iter = iter.take(limit);
    }
    return iter.toList(growable: false);
  }

  /// Bounded recent digest query for [ContextRadarBuilder] avoiding full scans.
  List<SessionOverlay> listRadarOverlays({
    required Set<String> eligibleFolderIds,
    String? excludeSessionKey,
    int limit = 64,
  }) {
    if (eligibleFolderIds.isEmpty || limit <= 0) {
      return const <SessionOverlay>[];
    }
    return listOverlays()
        .where((o) {
          if (excludeSessionKey != null &&
              o.anchor.sessionKey == excludeSessionKey) {
            return false;
          }
          if (o.digestSummary == null || o.digestSummary!.trim().isEmpty) {
            return false;
          }
          return o.folderId != null && eligibleFolderIds.contains(o.folderId);
        })
        .take(limit)
        .toList(growable: false);
  }

  List<KnowledgeCard> listCards({bool includeDeleted = false});
  KnowledgeCard? getCard(String cardId);
  void upsertCard(KnowledgeCard card);

  /// Lightweight existence check avoiding empty Stage-1 `kb_cards` scans.
  bool hasActiveCards() => listCards(includeDeleted: false).isNotEmpty;

  List<KnowledgeEdge> listEdges({bool includeDeleted = false});
  KnowledgeEdge? getEdge(String edgeId);
  void upsertEdge(KnowledgeEdge edge);

  /// Returns an already-committed patch matching [clientOpId] for `UNIQUE(client_op_id)` idempotency.
  CurationPatch? findPatchByClientOpId(String clientOpId);

  /// Returns a committed patch by [patchId].
  CurationPatch? findPatchById(String patchId);

  /// Returns patches strictly after [afterRev] ordered ascending by `rev`.
  List<CurationPatch> listPatchesAfter(int afterRev, {int limit = 200});

  /// Records a committed patch, advances `currentRev`, and persists its pre-mutation undo snapshot.
  void recordCommittedPatch(
    CurationPatch patch, {
    required KnowledgeSnapshot undoBeforeSnapshot,
  });

  /// Retrieves the pre-mutation snapshot recorded before [patchId] was applied.
  KnowledgeSnapshot? getUndoSnapshot(String patchId);

  /// Captures a complete linearizable snapshot of current store state.
  KnowledgeSnapshot exportSnapshot({required int generatedAtMs});

  /// Replaces the entire local store state from a Primary Authority snapshot.
  void replaceFromSnapshot(KnowledgeSnapshot snapshot);

  /// Follower offline FIFO outbox operations (`kb_sync_outbox`).
  void enqueueOutbox(CurationPatch patch);
  List<CurationPatch> peekOutbox();
  void ackOutbox(String clientOpId);
}

/// Optional Stage 2 indexed query port implemented by SQLite FTS5 stores
/// (`Wave B1/C2`) and [InMemoryKnowledgeStore].
///
/// Kept as a separate mixin-friendly interface so existing Stage 1 classes using
/// `implements KnowledgeStore` (e.g. `app/` and `polyglot-mobile`) stay 100%
/// backwards-compatible at compile time while gaining [KnowledgeStoreStage2Queries].
abstract class KnowledgeCardIndexPort {
  /// Searches non-deleted cards matching [query] with optional folder, kind,
  /// canonical tag, and scope filters.
  List<KnowledgeCard> searchCards(
    String query, {
    String? folderId,
    KnowledgeCardKind? kind,
    String? tagId,
    String? scope,
    int limit = 20,
  });

  /// Lists non-deleted cards anchored to [sessionId] (optionally scoped to [nodeId]).
  List<KnowledgeCard> listCardsBySessionAnchor(
    String sessionId, {
    String? nodeId,
  });

  /// Lists edges incident to [cardId] (`fromId == cardId` or `toId == cardId`).
  List<KnowledgeEdge> listEdgesForCard(
    String cardId, {
    KnowledgeEdgeKind? kind,
    bool includeDeleted = false,
  });
}

/// Backwards-compatible Stage 2 indexed query helpers exposed directly on any
/// [KnowledgeStore].
///
/// Dispatches to [KnowledgeCardIndexPort] when implemented by the concrete store
/// (such as [InMemoryKnowledgeStore] or Stage 2 SQLite FTS5 stores), falling back
/// cleanly to [KnowledgeStore.listCards] / [KnowledgeStore.listEdges] otherwise.
extension KnowledgeStoreStage2Queries on KnowledgeStore {
  List<KnowledgeCard> searchCards(
    String query, {
    String? folderId,
    KnowledgeCardKind? kind,
    String? tagId,
    String? scope,
    int limit = 20,
  }) {
    if (this case final KnowledgeCardIndexPort indexed) {
      return indexed.searchCards(
        query,
        folderId: folderId,
        kind: kind,
        tagId: tagId,
        scope: scope,
        limit: limit,
      );
    }
    return defaultSearchKnowledgeCards(
      listCards(includeDeleted: false),
      query: query,
      folderId: folderId,
      kind: kind,
      tagId: tagId,
      scope: scope,
      limit: limit,
    );
  }

  List<KnowledgeCard> listCardsBySessionAnchor(
    String sessionId, {
    String? nodeId,
  }) {
    if (this case final KnowledgeCardIndexPort indexed) {
      return indexed.listCardsBySessionAnchor(sessionId, nodeId: nodeId);
    }
    return defaultListCardsBySessionAnchor(
      listCards(includeDeleted: false),
      sessionId: sessionId,
      nodeId: nodeId,
    );
  }

  List<KnowledgeEdge> listEdgesForCard(
    String cardId, {
    KnowledgeEdgeKind? kind,
    bool includeDeleted = false,
  }) {
    if (this case final KnowledgeCardIndexPort indexed) {
      return indexed.listEdgesForCard(
        cardId,
        kind: kind,
        includeDeleted: includeDeleted,
      );
    }
    return defaultListEdgesForCard(
      listEdges(includeDeleted: includeDeleted),
      cardId: cardId,
      kind: kind,
    );
  }
}

/// Semantic similarity hit returned by an optional [KnowledgeEmbeddingProvider].
@immutable
class KnowledgeEmbeddingHit {
  const KnowledgeEmbeddingHit({
    required this.cardId,
    required this.score,
  });

  final String cardId;
  final double score;
}

/// Minimal optional pluggable port for semantic retrieval in Stage A (`ADR 0016 Stage 2`).
///
/// Local-first default is `null` (pure lexical + verbatim `entities[]` + canonical
/// `topicTags` scoring with zero cloud dependency). Providers backed by an external
/// cloud API MUST keep [isExternalCloud] = `true` so callers enforce the
/// `FolderPolicy.isolated` privacy gate before transmitting any card text.
abstract class KnowledgeEmbeddingProvider {
  /// Stable model identifier stored on `KnowledgeCard.embeddingModel` (never
  /// carries API keys, credentials, or raw vector blobs).
  String get modelId;

  /// Whether this provider transmits text to an external cloud service.
  /// Defaults to `true` (fail-closed privacy posture).
  bool get isExternalCloud => true;

  /// Returns top semantically similar card IDs (descending score) for [queryText],
  /// strictly restricted to [allowedCardIds].
  Future<List<KnowledgeEmbeddingHit>> searchSimilar({
    required String queryText,
    required Set<String> allowedCardIds,
    int limit = 10,
  });
}

/// Returns `true` when [folderId] denotes the unfiled Inbox (`null`, empty, or
/// the first-party `'__inbox__'` query sentinel).
bool isInboxFolderId(String? folderId) {
  final trimmed = folderId?.trim();
  return trimmed == null || trimmed.isEmpty || trimmed == '__inbox__';
}

/// Privacy guardrail (`ADR 0016 Stage 2`): returns `false` whenever [card] is
/// deleted, resides in a folder with [FolderScope.isolated], or references an
/// unresolvable folder ID (fail-closed).
bool canSendCardToCloudEmbedding(
  KnowledgeCard card,
  Map<String, TopicFolder> foldersById,
) {
  if (card.isDeleted) return false;
  if (isInboxFolderId(card.folderId)) {
    return true;
  }
  final folder = foldersById[card.folderId!.trim()];
  if (folder == null) {
    return false;
  }
  return folder.policy.scope != FolderScope.isolated;
}

/// Returns `true` when [sourceFolderId] and [targetFolderId] may see or reference
/// one another without crossing a [FolderScope.isolated] barrier (fail-closed).
bool areFolderIsolationScopesCompatible({
  required String? sourceFolderId,
  required String? targetFolderId,
  required Map<String, TopicFolder> foldersById,
}) {
  final srcEmpty = isInboxFolderId(sourceFolderId);
  final dstEmpty = isInboxFolderId(targetFolderId);
  final srcId = srcEmpty ? null : sourceFolderId!.trim();
  final dstId = dstEmpty ? null : targetFolderId!.trim();

  bool isIsolatedOrUnknown(String? id, bool empty) {
    if (empty) return false;
    final folder = foldersById[id!];
    if (folder == null) return true; // Fail-closed on unknown folder ID.
    return folder.policy.scope == FolderScope.isolated;
  }

  final srcIsolated = isIsolatedOrUnknown(srcId, srcEmpty);
  final dstIsolated = isIsolatedOrUnknown(dstId, dstEmpty);

  if (srcIsolated || dstIsolated) {
    return !srcEmpty && !dstEmpty && srcId == dstId;
  }
  return true;
}

/// Deterministic fallback card search used when a [KnowledgeStore] does not
/// implement [KnowledgeCardIndexPort].
List<KnowledgeCard> defaultSearchKnowledgeCards(
  Iterable<KnowledgeCard> cards, {
  required String query,
  String? folderId,
  KnowledgeCardKind? kind,
  String? tagId,
  String? scope,
  int limit = 20,
}) {
  if (limit <= 0) return const <KnowledgeCard>[];
  final trimmedQuery = query.trim();
  final queryTokens = tokenizeKnowledgeText(trimmedQuery);
  final queryLower = trimmedQuery.toLowerCase();
  final normalizedTag =
      (tagId != null && tagId.trim().isNotEmpty) ? canonicalTagIdFor(tagId) : null;
  final normalizedScope =
      (scope != null && scope.trim().isNotEmpty)
          ? normalizeKnowledgeScope(scope).toLowerCase()
          : null;

  final scored = <({KnowledgeCard card, double score})>[];
  for (final card in cards) {
    if (card.isDeleted) continue;
    if (!_matchesCardFilters(
      card,
      folderId: folderId,
      kind: kind,
      normalizedTag: normalizedTag,
      normalizedScope: normalizedScope,
    )) {
      continue;
    }

    if (trimmedQuery.isEmpty) {
      scored.add((card: card, score: 0.0));
      continue;
    }

    final score = scoreKnowledgeCard(
      card,
      queryRaw: trimmedQuery,
      queryLower: queryLower,
      queryTokens: queryTokens,
    );
    if (score > 0.0) {
      scored.add((card: card, score: score));
    }
  }

  scored.sort((a, b) {
    final scoreCmp = b.score.compareTo(a.score);
    if (scoreCmp != 0) return scoreCmp;
    final timeCmp = b.card.updatedAtMs.compareTo(a.card.updatedAtMs);
    if (timeCmp != 0) return timeCmp;
    return a.card.id.compareTo(b.card.id);
  });

  return scored.take(limit).map((e) => e.card).toList(growable: false);
}

List<KnowledgeCard> defaultListCardsBySessionAnchor(
  Iterable<KnowledgeCard> cards, {
  required String sessionId,
  String? nodeId,
}) {
  final trimmedSession = sessionId.trim();
  if (trimmedSession.isEmpty) return const <KnowledgeCard>[];
  final trimmedNode = nodeId?.trim();
  final hasNodeFilter = trimmedNode != null && trimmedNode.isNotEmpty;

  final matches = <KnowledgeCard>[];
  for (final card in cards) {
    if (card.isDeleted) continue;
    final hit = card.anchors.any((a) {
      if (a.sessionId != trimmedSession) return false;
      if (hasNodeFilter && a.nodeId != trimmedNode) return false;
      return true;
    });
    if (hit) {
      matches.add(card);
    }
  }
  matches.sort((a, b) {
    final timeCmp = b.updatedAtMs.compareTo(a.updatedAtMs);
    return timeCmp != 0 ? timeCmp : a.id.compareTo(b.id);
  });
  return List<KnowledgeCard>.unmodifiable(matches);
}

List<KnowledgeEdge> defaultListEdgesForCard(
  Iterable<KnowledgeEdge> edges, {
  required String cardId,
  KnowledgeEdgeKind? kind,
}) {
  final trimmed = cardId.trim();
  if (trimmed.isEmpty) return const <KnowledgeEdge>[];
  final matches = edges
      .where((e) =>
          (e.fromId == trimmed || e.toId == trimmed) &&
          (kind == null || e.kind == kind))
      .toList(growable: false);
  matches.sort((a, b) => a.id.compareTo(b.id));
  return List<KnowledgeEdge>.unmodifiable(matches);
}

bool _matchesCardFilters(
  KnowledgeCard card, {
  required String? folderId,
  required KnowledgeCardKind? kind,
  required String? normalizedTag,
  required String? normalizedScope,
}) {
  if (folderId != null) {
    if (folderId == '__inbox__') {
      if (card.folderId != null && card.folderId!.isNotEmpty) return false;
    } else if (card.folderId != folderId) {
      return false;
    }
  }
  if (kind != null && card.kind != kind) return false;
  if (normalizedTag != null &&
      normalizedTag.isNotEmpty &&
      !card.topicTags.contains(normalizedTag)) {
    return false;
  }
  if (normalizedScope != null &&
      normalizeKnowledgeScope(card.scope).toLowerCase() != normalizedScope) {
    return false;
  }
  return true;
}

/// Unified deterministic local card scorer shared by [defaultSearchKnowledgeCards]
/// and Stage A funnel ranking (`ADR 0016 Stage 2`).
///
/// Combines verbatim `entities[]` overlap, canonical `topicTags` overlap,
/// title/summary lexical token overlap, and optional folder/scope affinity.
double scoreKnowledgeCard(
  KnowledgeCard card, {
  String queryRaw = '',
  String? queryLower,
  Set<String> queryTokens = const <String>{},
  Set<String> exactEntities = const <String>{},
  Set<String> lowerEntities = const <String>{},
  Set<String> canonicalTags = const <String>{},
  Iterable<String>? resolvedCardTags,
  String? preferredFolderId,
  String? preferredScope,
}) {
  var score = 0.0;
  final effectiveQueryLower = queryLower ?? queryRaw.toLowerCase();

  // 1. Verbatim entities[] overlap (highest precision).
  for (final rawEntity in card.entities) {
    final entity = rawEntity.trim();
    if (entity.isEmpty) continue;
    final entityLower = entity.toLowerCase();

    if (exactEntities.contains(entity)) {
      score += 4.0;
      continue;
    }
    if (queryRaw.isNotEmpty &&
        (entity == queryRaw || queryRaw.contains(entity))) {
      score += 5.0;
      continue;
    }
    if (lowerEntities.contains(entityLower)) {
      score += 2.5;
      continue;
    }
    if (effectiveQueryLower.isNotEmpty &&
        (entityLower == effectiveQueryLower ||
            effectiveQueryLower.contains(entityLower))) {
      score += 3.5;
      continue;
    }
    if (queryTokens.isNotEmpty) {
      if (queryTokens.contains(entityLower)) {
        score += 2.0;
      } else {
        final entityTokens = tokenizeKnowledgeText(entity);
        for (final qt in queryTokens) {
          if (entityTokens.contains(qt)) {
            score += 2.0;
          }
        }
      }
    }
  }

  // 2. Canonical topicTags overlap.
  for (final tag in resolvedCardTags ?? card.topicTags) {
    if (canonicalTags.contains(tag)) {
      score += 3.0;
      continue;
    }
    final norm = normalizeTagName(tag);
    if (norm.isNotEmpty &&
        ((effectiveQueryLower.isNotEmpty &&
                effectiveQueryLower.contains(norm)) ||
            queryTokens.contains(norm))) {
      score += 2.5;
    }
  }

  // 3. Title & summary lexical token overlap.
  if (effectiveQueryLower.length >= 2 &&
      card.title.toLowerCase().contains(effectiveQueryLower)) {
    score += 4.0;
  }
  if (queryTokens.isNotEmpty) {
    final titleTokens = tokenizeKnowledgeText(card.title);
    final summaryTokens = tokenizeKnowledgeText(card.summary);
    for (final qt in queryTokens) {
      if (titleTokens.contains(qt)) {
        score += 2.0;
      } else if (summaryTokens.contains(qt)) {
        score += 1.0;
      }
    }
  }

  // 4. Optional folder & scope affinity bonuses.
  if (preferredFolderId != null &&
      !isInboxFolderId(preferredFolderId) &&
      card.folderId == preferredFolderId) {
    score += 1.5;
  }
  if (preferredScope != null &&
      areKnowledgeScopesCompatible(preferredScope, card.scope)) {
    score += 0.5;
  }

  return score;
}

/// Transport port used by followers to sync with the Primary Knowledge Authority over Hub WS.
abstract class KnowledgeSyncPort {
  Future<KnowledgeSnapshot> fetchSnapshot({
    required String authorityNodeId,
    bool includePruned = false,
    bool includeArchived = false,
  });

  Future<({int currentRev, List<CurationPatch> patches, bool requiresSnapshot})>
      fetchPatches({
    required String authorityNodeId,
    required int afterRev,
    int limit = 200,
  });

  Future<KnowledgeCommitResult> commitPatch({
    required String authorityNodeId,
    required CurationPatch patch,
  });
}

/// Pure-Dart in-memory [KnowledgeStore] with Stage 2 secondary indexes for
/// deterministic tests and headless embedders.
class InMemoryKnowledgeStore implements KnowledgeStore, KnowledgeCardIndexPort {
  InMemoryKnowledgeStore({
    String authorityNodeId = 'local-primary',
    int initialRev = 0,
  })  : _authorityNodeId = authorityNodeId.trim(),
        _currentRev = initialRev;

  String _authorityNodeId;
  int _currentRev;
  int _txnDepth = 0;

  final Map<String, TopicFolder> _folders = <String, TopicFolder>{};
  final Map<String, TagEntry> _tags = <String, TagEntry>{};
  final Map<String, TagAlias> _aliases = <String, TagAlias>{};
  final Map<String, SessionOverlay> _overlays = <String, SessionOverlay>{};
  final Map<String, KnowledgeCard> _cards = <String, KnowledgeCard>{};
  final Map<String, KnowledgeEdge> _edges = <String, KnowledgeEdge>{};

  // Stage 2 secondary indexes maintained incrementally on upsert & rebuilt on snapshot/rollback.
  final Map<String, Set<String>> _cardsBySessionId = <String, Set<String>>{};
  final Map<String, Set<String>> _cardsByTag = <String, Set<String>>{};
  final Map<String, Set<String>> _cardsByToken = <String, Set<String>>{};
  final Set<String> _activeMocIds = <String>{};
  final Map<String, Set<String>> _edgesByCardId = <String, Set<String>>{};

  final List<CurationPatch> _patchLog = <CurationPatch>[];
  final Map<String, CurationPatch> _byClientOpId = <String, CurationPatch>{};
  final Map<String, CurationPatch> _byPatchId = <String, CurationPatch>{};
  final Map<String, KnowledgeSnapshot> _undoSnapshots =
      <String, KnowledgeSnapshot>{};
  final List<CurationPatch> _outbox = <CurationPatch>[];

  void _deindexCard(KnowledgeCard oldCard) {
    _activeMocIds.remove(oldCard.id);
    for (final anchor in oldCard.anchors) {
      final bucket = _cardsBySessionId[anchor.sessionId];
      if (bucket != null) {
        bucket.remove(oldCard.id);
        if (bucket.isEmpty) _cardsBySessionId.remove(anchor.sessionId);
      }
    }
    for (final tag in oldCard.topicTags) {
      final bucket = _cardsByTag[tag];
      if (bucket != null) {
        bucket.remove(oldCard.id);
        if (bucket.isEmpty) _cardsByTag.remove(tag);
      }
    }
    for (final token in _indexTokensForCard(oldCard)) {
      final bucket = _cardsByToken[token];
      if (bucket != null) {
        bucket.remove(oldCard.id);
        if (bucket.isEmpty) _cardsByToken.remove(token);
      }
    }
  }

  void _indexCard(KnowledgeCard card) {
    if (card.isDeleted) return;
    if (card.isMoc) {
      _activeMocIds.add(card.id);
    }
    for (final anchor in card.anchors) {
      if (anchor.sessionId.isNotEmpty) {
        _cardsBySessionId
            .putIfAbsent(anchor.sessionId, () => <String>{})
            .add(card.id);
      }
    }
    for (final tag in card.topicTags) {
      _cardsByTag.putIfAbsent(tag, () => <String>{}).add(card.id);
    }
    for (final token in _indexTokensForCard(card)) {
      _cardsByToken.putIfAbsent(token, () => <String>{}).add(card.id);
    }
  }

  static Set<String> _indexTokensForCard(KnowledgeCard card) {
    final out = <String>{
      ...tokenizeKnowledgeText(card.title),
      ...tokenizeKnowledgeText(card.summary),
    };
    for (final entity in card.entities) {
      final lower = entity.trim().toLowerCase();
      if (lower.isNotEmpty) out.add(lower);
      out.addAll(tokenizeKnowledgeText(entity));
    }
    for (final tag in card.topicTags) {
      final norm = normalizeTagName(tag);
      if (norm.isNotEmpty) out.add(norm);
    }
    return out;
  }

  void _deindexEdge(KnowledgeEdge oldEdge) {
    for (final endpoint in <String>[oldEdge.fromId, oldEdge.toId]) {
      final bucket = _edgesByCardId[endpoint];
      if (bucket != null) {
        bucket.remove(oldEdge.id);
        if (bucket.isEmpty) _edgesByCardId.remove(endpoint);
      }
    }
  }

  void _indexEdge(KnowledgeEdge edge) {
    _edgesByCardId.putIfAbsent(edge.fromId, () => <String>{}).add(edge.id);
    _edgesByCardId.putIfAbsent(edge.toId, () => <String>{}).add(edge.id);
  }

  void _rebuildSecondaryIndexes() {
    _cardsBySessionId.clear();
    _cardsByTag.clear();
    _cardsByToken.clear();
    _activeMocIds.clear();
    _edgesByCardId.clear();
    for (final card in _cards.values) {
      _indexCard(card);
    }
    for (final edge in _edges.values) {
      _indexEdge(edge);
    }
  }

  @override
  T runInTransaction<T>(T Function() action) {
    if (_txnDepth > 0) {
      return action();
    }
    final savedAuthority = _authorityNodeId;
    final savedRev = _currentRev;
    final savedFolders = Map<String, TopicFolder>.of(_folders);
    final savedTags = Map<String, TagEntry>.of(_tags);
    final savedAliases = Map<String, TagAlias>.of(_aliases);
    final savedOverlays = Map<String, SessionOverlay>.of(_overlays);
    final savedCards = Map<String, KnowledgeCard>.of(_cards);
    final savedEdges = Map<String, KnowledgeEdge>.of(_edges);
    final savedPatchLog = List<CurationPatch>.of(_patchLog);
    final savedByClientOpId = Map<String, CurationPatch>.of(_byClientOpId);
    final savedByPatchId = Map<String, CurationPatch>.of(_byPatchId);
    final savedUndoSnapshots =
        Map<String, KnowledgeSnapshot>.of(_undoSnapshots);

    _txnDepth++;
    try {
      return action();
    } catch (_) {
      _authorityNodeId = savedAuthority;
      _currentRev = savedRev;
      _folders
        ..clear()
        ..addAll(savedFolders);
      _tags
        ..clear()
        ..addAll(savedTags);
      _aliases
        ..clear()
        ..addAll(savedAliases);
      _overlays
        ..clear()
        ..addAll(savedOverlays);
      _cards
        ..clear()
        ..addAll(savedCards);
      _edges
        ..clear()
        ..addAll(savedEdges);
      _patchLog
        ..clear()
        ..addAll(savedPatchLog);
      _byClientOpId
        ..clear()
        ..addAll(savedByClientOpId);
      _byPatchId
        ..clear()
        ..addAll(savedByPatchId);
      _undoSnapshots
        ..clear()
        ..addAll(savedUndoSnapshots);
      _rebuildSecondaryIndexes();
      rethrow;
    } finally {
      _txnDepth--;
    }
  }

  @override
  String get authorityNodeId => _authorityNodeId;

  @override
  int get currentRev => _currentRev;

  @override
  List<TopicFolder> listFolders({bool includeArchived = false}) {
    final items = _folders.values
        .where((f) => includeArchived || !f.isArchived)
        .toList(growable: false);
    items.sort((a, b) {
      final orderCmp = a.sortOrder.compareTo(b.sortOrder);
      return orderCmp != 0 ? orderCmp : a.id.compareTo(b.id);
    });
    return items;
  }

  @override
  TopicFolder? getFolder(String folderId) => _folders[folderId];

  @override
  void upsertFolder(TopicFolder folder) {
    _folders[folder.id] = folder;
  }

  @override
  List<TagEntry> listTags({bool includePruned = false}) {
    final items = _tags.values
        .where((t) => includePruned || t.status == TagStatus.active)
        .toList(growable: false);
    items.sort((a, b) => a.canonicalName.compareTo(b.canonicalName));
    return items;
  }

  @override
  TagEntry? getTag(String tagId) => _tags[tagId];

  @override
  void upsertTag(TagEntry tag) {
    _tags[tag.id] = tag;
  }

  @override
  List<TagAlias> listAliases() {
    final items = _aliases.values.toList(growable: false);
    items.sort((a, b) => a.aliasNormalized.compareTo(b.aliasNormalized));
    return items;
  }

  @override
  TagAlias? getAlias(String aliasNormalized) => _aliases[aliasNormalized];

  @override
  void upsertAlias(TagAlias alias) {
    _aliases[alias.aliasNormalized] = alias;
  }

  @override
  List<SessionOverlay> listOverlays() {
    final items = _overlays.values.toList(growable: false);
    items.sort((a, b) => b.updatedAtMs.compareTo(a.updatedAtMs));
    return items;
  }

  @override
  SessionOverlay? getOverlay(String sessionKey) => _overlays[sessionKey];

  @override
  void upsertOverlay(SessionOverlay overlay) {
    _overlays[overlay.anchor.sessionKey] = overlay;
  }

  @override
  SessionOverlay? getOverlayBySessionId(String sessionId) {
    final trimmed = sessionId.trim();
    if (trimmed.isEmpty) return null;
    SessionOverlay? best;
    for (final overlay in _overlays.values) {
      if (overlay.anchor.sessionId == trimmed) {
        if (best == null || overlay.updatedAtMs > best.updatedAtMs) {
          best = overlay;
        }
      }
    }
    return best;
  }

  @override
  List<SessionOverlay> queryOverlaysFiltered({
    String? folderId,
    int? sinceMs,
    int? limit,
  }) {
    Iterable<SessionOverlay> iter = listOverlays();
    if (folderId != null) {
      if (folderId == '__inbox__') {
        iter = iter.where((o) => o.folderId == null || o.folderId!.isEmpty);
      } else {
        iter = iter.where((o) => o.folderId == folderId);
      }
    }
    if (sinceMs != null) {
      iter = iter.where((o) => o.updatedAtMs >= sinceMs);
    }
    if (limit != null) {
      iter = iter.take(limit);
    }
    return iter.toList(growable: false);
  }

  @override
  List<SessionOverlay> listRadarOverlays({
    required Set<String> eligibleFolderIds,
    String? excludeSessionKey,
    int limit = 64,
  }) {
    if (eligibleFolderIds.isEmpty || limit <= 0) {
      return const <SessionOverlay>[];
    }
    return listOverlays()
        .where((o) {
          if (excludeSessionKey != null &&
              o.anchor.sessionKey == excludeSessionKey) {
            return false;
          }
          if (o.digestSummary == null || o.digestSummary!.trim().isEmpty) {
            return false;
          }
          return o.folderId != null && eligibleFolderIds.contains(o.folderId);
        })
        .take(limit)
        .toList(growable: false);
  }

  @override
  bool hasActiveCards() => _cards.values.any((c) => !c.isDeleted);

  @override
  List<KnowledgeCard> listCards({bool includeDeleted = false}) {
    final items = _cards.values
        .where((c) => includeDeleted || !c.isDeleted)
        .toList(growable: false);
    items.sort((a, b) => b.updatedAtMs.compareTo(a.updatedAtMs));
    return items;
  }

  @override
  KnowledgeCard? getCard(String cardId) => _cards[cardId];

  @override
  void upsertCard(KnowledgeCard card) {
    final prev = _cards[card.id];
    if (prev != null) {
      _deindexCard(prev);
    }
    _cards[card.id] = card;
    _indexCard(card);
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
    if (limit <= 0) return const <KnowledgeCard>[];
    final trimmedQuery = query.trim();
    final normalizedTag = (tagId != null && tagId.trim().isNotEmpty)
        ? canonicalTagIdFor(tagId)
        : null;

    // Use inverted secondary indexes to avoid full-store scans when querying.
    Iterable<KnowledgeCard> candidatePool;
    if (kind == KnowledgeCardKind.moc) {
      candidatePool = _activeMocIds
          .map((id) => _cards[id])
          .whereType<KnowledgeCard>();
    } else if (normalizedTag != null && normalizedTag.isNotEmpty) {
      final taggedIds = _cardsByTag[normalizedTag] ?? const <String>{};
      candidatePool = taggedIds
          .map((id) => _cards[id])
          .whereType<KnowledgeCard>();
    } else if (trimmedQuery.isNotEmpty) {
      final qTokens = tokenizeKnowledgeText(trimmedQuery);
      final qLower = trimmedQuery.toLowerCase();
      final candidateIds = <String>{};
      final direct = _cardsByToken[qLower];
      if (direct != null) candidateIds.addAll(direct);
      for (final tok in qTokens) {
        final hits = _cardsByToken[tok];
        if (hits != null) candidateIds.addAll(hits);
      }
      candidatePool = candidateIds
          .map((id) => _cards[id])
          .whereType<KnowledgeCard>();
    } else {
      candidatePool = _cards.values;
    }

    return defaultSearchKnowledgeCards(
      candidatePool,
      query: query,
      folderId: folderId,
      kind: kind,
      tagId: tagId,
      scope: scope,
      limit: limit,
    );
  }

  @override
  List<KnowledgeCard> listCardsBySessionAnchor(
    String sessionId, {
    String? nodeId,
  }) {
    final trimmed = sessionId.trim();
    if (trimmed.isEmpty) return const <KnowledgeCard>[];
    final ids = _cardsBySessionId[trimmed];
    if (ids == null || ids.isEmpty) return const <KnowledgeCard>[];
    return defaultListCardsBySessionAnchor(
      ids.map((id) => _cards[id]).whereType<KnowledgeCard>(),
      sessionId: trimmed,
      nodeId: nodeId,
    );
  }

  @override
  List<KnowledgeEdge> listEdgesForCard(
    String cardId, {
    KnowledgeEdgeKind? kind,
    bool includeDeleted = false,
  }) {
    final trimmed = cardId.trim();
    if (trimmed.isEmpty) return const <KnowledgeEdge>[];
    final edgeIds = _edgesByCardId[trimmed];
    if (edgeIds == null || edgeIds.isEmpty) return const <KnowledgeEdge>[];
    final edges = edgeIds
        .map((id) => _edges[id])
        .whereType<KnowledgeEdge>()
        .where((e) => includeDeleted || !e.isDeleted);
    return defaultListEdgesForCard(edges, cardId: trimmed, kind: kind);
  }

  @override
  List<KnowledgeEdge> listEdges({bool includeDeleted = false}) {
    final items = _edges.values
        .where((e) => includeDeleted || !e.isDeleted)
        .toList(growable: false);
    items.sort((a, b) => a.id.compareTo(b.id));
    return items;
  }

  @override
  KnowledgeEdge? getEdge(String edgeId) => _edges[edgeId];

  @override
  void upsertEdge(KnowledgeEdge edge) {
    final prev = _edges[edge.id];
    if (prev != null) {
      _deindexEdge(prev);
    }
    _edges[edge.id] = edge;
    _indexEdge(edge);
  }

  @override
  CurationPatch? findPatchByClientOpId(String clientOpId) =>
      _byClientOpId[clientOpId];

  @override
  CurationPatch? findPatchById(String patchId) => _byPatchId[patchId];

  @override
  List<CurationPatch> listPatchesAfter(int afterRev, {int limit = 200}) {
    return _patchLog
        .where((p) => (p.rev ?? 0) > afterRev)
        .take(limit)
        .toList(growable: false);
  }

  @override
  void recordCommittedPatch(
    CurationPatch patch, {
    required KnowledgeSnapshot undoBeforeSnapshot,
  }) {
    final assignedRev = patch.rev ?? (_currentRev + 1);
    final stored = patch.copyWith(rev: assignedRev);
    _currentRev = assignedRev;
    _patchLog.add(stored);
    _byClientOpId[stored.clientOpId] = stored;
    _byPatchId[stored.patchId] = stored;
    _undoSnapshots[stored.patchId] = undoBeforeSnapshot;
  }

  @override
  KnowledgeSnapshot? getUndoSnapshot(String patchId) => _undoSnapshots[patchId];

  @override
  KnowledgeSnapshot exportSnapshot({required int generatedAtMs}) {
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
    _authorityNodeId = snapshot.authorityNodeId;
    _currentRev = snapshot.rev;
    _folders
      ..clear()
      ..addEntries(snapshot.folders.map((f) => MapEntry(f.id, f)));
    _tags
      ..clear()
      ..addEntries(snapshot.tags.map((t) => MapEntry(t.id, t)));
    _aliases
      ..clear()
      ..addEntries(snapshot.aliases.map((a) => MapEntry(a.aliasNormalized, a)));
    _overlays
      ..clear()
      ..addEntries(
          snapshot.overlays.map((o) => MapEntry(o.anchor.sessionKey, o)));
    _cards
      ..clear()
      ..addEntries(snapshot.cards.map((c) => MapEntry(c.id, c)));
    _edges
      ..clear()
      ..addEntries(snapshot.edges.map((e) => MapEntry(e.id, e)));
    _rebuildSecondaryIndexes();
  }

  @override
  void enqueueOutbox(CurationPatch patch) {
    if (_outbox.any((p) => p.clientOpId == patch.clientOpId)) {
      return;
    }
    _outbox.add(patch);
  }

  @override
  List<CurationPatch> peekOutbox() => List<CurationPatch>.unmodifiable(_outbox);

  @override
  void ackOutbox(String clientOpId) {
    _outbox.removeWhere((p) => p.clientOpId == clientOpId);
  }
}
