import 'package:polyglot_core/polyglot_core.dart';

import 'knowledge_sqlite_store.dart';

/// Structured outcome returned by `KnowledgeService.consolidate` (`ADR 0016 Stage 2`).
final class KnowledgeConsolidationOutcome {
  const KnowledgeConsolidationOutcome({
    required this.report,
    required this.dryRun,
    this.funnel,
    this.commitResult,
    this.patchId,
  });

  final ConsolidationEvalReport report;
  final bool dryRun;
  final StageAFunnelPackage? funnel;
  final KnowledgeCommitResult? commitResult;
  final String? patchId;

  bool get applied =>
      !dryRun &&
      commitResult != null &&
      commitResult!.ok &&
      !commitResult!.duplicate;
}

/// Pure headless Stage 2 KB search, isolation guard, and scoped candidate
/// evaluation helpers supporting `KnowledgeService` (`ADR 0016 Stage 2`).
abstract final class KnowledgeKbOperations {
  /// Builds a folder lookup map including archived folders for fail-closed
  /// isolation scope checks.
  static Map<String, TopicFolder> foldersByIdMap(KnowledgeStore store) {
    return <String, TopicFolder>{
      for (final f in store.listFolders(includeArchived: true)) f.id: f,
    };
  }

  /// Normalizes a folder ID argument for write operations (`__inbox__` and
  /// blank values map to `null`).
  static String? normalizeWriteFolderId(String? rawFolderId) {
    return isInboxFolderId(rawFolderId) ? null : rawFolderId!.trim();
  }

  /// Returns `true` when [folderId] identifies a `FolderScope.isolated` (or
  /// unknown fail-closed) folder.
  static bool isIsolatedFolderId(
    String? folderId,
    Map<String, TopicFolder> foldersById,
  ) {
    final norm = normalizeWriteFolderId(folderId);
    if (norm == null) return false;
    final folder = foldersById[norm];
    return folder == null || folder.policy.scope == FolderScope.isolated;
  }

  /// Executes bounded local FTS5 + canonical tag alias search while enforcing
  /// `FolderScope.isolated` boundaries and `includeArchived` semantics directly
  /// in SQL (zero full-table scans, zero post-`LIMIT` truncation).
  static List<KnowledgeCard> searchCards({
    required KnowledgeStore store,
    required KnowledgeEngine engine,
    String query = '',
    String? folderId,
    List<String>? tags,
    KnowledgeCardKind? kind,
    String? scope,
    bool includeArchived = false,
    String? callerFolderId,
    bool enforceCallerIsolation = false,
    int limit = 20,
  }) {
    if (limit <= 0) return const <KnowledgeCard>[];
    final clampedLimit = limit.clamp(1, 50);
    final foldersById = foldersByIdMap(store);

    final normCallerFolder = normalizeWriteFolderId(callerFolderId);
    final callerIsolated =
        normCallerFolder != null &&
        isIsolatedFolderId(normCallerFolder, foldersById);

    // Fail-closed isolation check before touching SQL/store:
    // - An isolated caller can ONLY query their own folder.
    // - A non-isolated caller with enforceCallerIsolation=true (MCP) or explicit
    //   callerFolderId cannot query into an isolated folder even by passing
    //   folderId=<isolated>.
    String? effectiveFolderFilter = folderId;
    var excludeIsolatedFolders = false;
    if (callerIsolated) {
      if (folderId != null && folderId.trim() != normCallerFolder) {
        return const <KnowledgeCard>[];
      }
      effectiveFolderFilter = normCallerFolder;
    } else if (enforceCallerIsolation ||
        normCallerFolder != null ||
        folderId == null) {
      if (folderId != null && !isInboxFolderId(folderId)) {
        if (!areFolderIsolationScopesCompatible(
          sourceFolderId: normCallerFolder,
          targetFolderId: folderId.trim(),
          foldersById: foldersById,
        )) {
          return const <KnowledgeCard>[];
        }
      } else {
        excludeIsolatedFolders = true;
      }
    }

    final resolver = engine.aliasResolver;
    final resolvedTags = <String>[
      if (tags != null)
        for (final raw in tags)
          if (resolver.resolveToCanonicalTagId(raw).isNotEmpty)
            resolver.resolveToCanonicalTagId(raw),
    ];

    if (store is KnowledgeSqliteStore) {
      return List<KnowledgeCard>.unmodifiable(
        store.searchCardsWithPolicy(
          query: query,
          folderId: effectiveFolderFilter,
          kind: kind,
          requiredTags: resolvedTags,
          scope: scope,
          includeArchived: includeArchived,
          excludeIsolatedFolders: excludeIsolatedFolders,
          limit: clampedLimit,
        ),
      );
    }

    // Non-SQLite KnowledgeStore fallback (e.g. InMemoryKnowledgeStore).
    final primaryTag = resolvedTags.isEmpty ? null : resolvedTags.first;
    final fetchLimit = (clampedLimit * 4).clamp(40, 200);
    final activeHits = store.searchCards(
      query,
      folderId: effectiveFolderFilter,
      kind: kind,
      tagId: primaryTag,
      scope: scope,
      limit: fetchLimit,
    );

    final out = <KnowledgeCard>[];
    for (final card in activeHits) {
      if (!includeArchived && card.isDeleted) continue;
      if (!includeArchived &&
          card.folderId != null &&
          (foldersById[card.folderId!]?.isArchived ?? false)) {
        continue;
      }
      if (resolvedTags.isNotEmpty &&
          !resolvedTags.every(card.topicTags.contains)) {
        continue;
      }
      if (excludeIsolatedFolders &&
          !areFolderIsolationScopesCompatible(
            sourceFolderId: normCallerFolder,
            targetFolderId: card.folderId,
            foldersById: foldersById,
          )) {
        continue;
      }
      out.add(card);
      if (out.length >= clampedLimit) break;
    }
    return List<KnowledgeCard>.unmodifiable(out);
  }

  /// Reads a single [KnowledgeCard] and its incident [KnowledgeEdge]s while
  /// enforcing fail-closed `FolderScope.isolated` checks on both the card and
  /// every edge's peer card.
  static ({
    KnowledgeCard card,
    List<KnowledgeEdge> edges,
    bool blockedByIsolation,
  })?
  readCardWithGraph({
    required KnowledgeStore store,
    required String cardId,
    bool includeEdges = true,
    bool includeDeletedEdges = false,
    String? callerFolderId,
    bool enforceCallerIsolation = false,
  }) {
    final trimmed = cardId.trim();
    if (trimmed.isEmpty) return null;
    final card = store.getCard(trimmed);
    if (card == null) return null;

    final foldersById = foldersByIdMap(store);
    if (enforceCallerIsolation ||
        (callerFolderId != null && callerFolderId.trim().isNotEmpty)) {
      if (!areFolderIsolationScopesCompatible(
        sourceFolderId: callerFolderId,
        targetFolderId: card.folderId,
        foldersById: foldersById,
      )) {
        return (
          card: card,
          edges: const <KnowledgeEdge>[],
          blockedByIsolation: true,
        );
      }
    }

    if (!includeEdges) {
      return (
        card: card,
        edges: const <KnowledgeEdge>[],
        blockedByIsolation: false,
      );
    }

    final rawEdges = store.listEdgesForCard(
      trimmed,
      includeDeleted: includeDeletedEdges,
    );
    final filteredEdges = <KnowledgeEdge>[];
    for (final edge in rawEdges) {
      final peerId = edge.fromId == trimmed ? edge.toId : edge.fromId;
      final peerCard = store.getCard(peerId);
      if (peerCard != null &&
          !areFolderIsolationScopesCompatible(
            sourceFolderId: card.folderId,
            targetFolderId: peerCard.folderId,
            foldersById: foldersById,
          )) {
        continue;
      }
      filteredEdges.add(edge);
    }
    return (
      card: card,
      edges: List<KnowledgeEdge>.unmodifiable(filteredEdges),
      blockedByIsolation: false,
    );
  }

  /// Checks whether every op in [patch] is isolation-compatible with
  /// [callerFolderId] before allowing an MCP `mode="undo"` rollback.
  static bool isPatchIsolationCompatible({
    required KnowledgeStore store,
    required CurationPatch patch,
    required String? callerFolderId,
    required Map<String, TopicFolder> foldersById,
  }) {
    final normCaller = normalizeWriteFolderId(callerFolderId);
    for (final op in patch.ops) {
      final fields = op.fields;
      final rawFolder = fields['folderId'];
      if (rawFolder is String && rawFolder.trim().isNotEmpty) {
        if (!areFolderIsolationScopesCompatible(
          sourceFolderId: normCaller,
          targetFolderId: normalizeWriteFolderId(rawFolder),
          foldersById: foldersById,
        )) {
          return false;
        }
      }
      for (final cardKey in const <String>['id', 'cardId', 'fromId', 'toId']) {
        final rawId = fields[cardKey];
        if (rawId is String && rawId.trim().isNotEmpty) {
          final card = store.getCard(rawId.trim());
          if (card != null &&
              !areFolderIsolationScopesCompatible(
                sourceFolderId: normCaller,
                targetFolderId: card.folderId,
                foldersById: foldersById,
              )) {
            return false;
          }
        }
      }
      final rawEdgeId = fields['edgeId'];
      if (rawEdgeId is String && rawEdgeId.trim().isNotEmpty) {
        final edge = store.getEdge(rawEdgeId.trim());
        if (edge != null) {
          for (final endpointId in <String>[edge.fromId, edge.toId]) {
            final endpoint = store.getCard(endpointId);
            if (endpoint != null &&
                !areFolderIsolationScopesCompatible(
                  sourceFolderId: normCaller,
                  targetFolderId: endpoint.folderId,
                  foldersById: foldersById,
                )) {
              return false;
            }
          }
        }
      }
    }
    return true;
  }

  /// Wraps [store] in a read-only projection optionally restricting atomic
  /// cards to [allowedAtomicIds] and/or excluding `FolderScope.isolated`
  /// folders during unscoped non-isolated consolidation.
  static KnowledgeStore scopedCandidateView(
    KnowledgeStore store, {
    Set<String>? allowedAtomicIds,
    bool excludeIsolatedFolders = false,
  }) {
    return _ScopedCandidateStore(
      store,
      allowedAtomicIds: allowedAtomicIds,
      excludeIsolatedFolders: excludeIsolatedFolders,
    );
  }
}

final class _ScopedCandidateStore
    implements KnowledgeStore, KnowledgeCardIndexPort {
  const _ScopedCandidateStore(
    this._inner, {
    this.allowedAtomicIds,
    this.excludeIsolatedFolders = false,
  });

  final KnowledgeStore _inner;
  final Set<String>? allowedAtomicIds;
  final bool excludeIsolatedFolders;

  bool _isFolderExcluded(String? folderId, Map<String, TopicFolder> folders) {
    if (!excludeIsolatedFolders) return false;
    final norm = KnowledgeKbOperations.normalizeWriteFolderId(folderId);
    if (norm == null) return false;
    return KnowledgeKbOperations.isIsolatedFolderId(norm, folders);
  }

  @override
  String get authorityNodeId => _inner.authorityNodeId;
  @override
  int get currentRev => _inner.currentRev;
  @override
  T runInTransaction<T>(T Function() action) => action();
  @override
  List<TopicFolder> listFolders({bool includeArchived = false}) {
    final all = _inner.listFolders(includeArchived: includeArchived);
    if (!excludeIsolatedFolders) return all;
    return all
        .where((f) => f.policy.scope != FolderScope.isolated)
        .toList(growable: false);
  }

  @override
  TopicFolder? getFolder(String folderId) {
    final folder = _inner.getFolder(folderId);
    if (folder == null) return null;
    if (excludeIsolatedFolders && folder.policy.scope == FolderScope.isolated) {
      return null;
    }
    return folder;
  }

  @override
  void upsertFolder(TopicFolder folder) =>
      throw UnsupportedError('Read-only candidate scope');
  @override
  List<TagEntry> listTags({bool includePruned = false}) =>
      _inner.listTags(includePruned: includePruned);
  @override
  TagEntry? getTag(String tagId) => _inner.getTag(tagId);
  @override
  void upsertTag(TagEntry tag) =>
      throw UnsupportedError('Read-only candidate scope');
  @override
  List<TagAlias> listAliases() => _inner.listAliases();
  @override
  TagAlias? getAlias(String aliasNormalized) =>
      _inner.getAlias(aliasNormalized);
  @override
  void upsertAlias(TagAlias alias) =>
      throw UnsupportedError('Read-only candidate scope');
  @override
  List<SessionOverlay> listOverlays() => _inner.listOverlays();
  @override
  SessionOverlay? getOverlay(String sessionKey) => _inner.getOverlay(sessionKey);
  @override
  SessionOverlay? getOverlayBySessionId(String sessionId) =>
      _inner.getOverlayBySessionId(sessionId);
  @override
  List<SessionOverlay> queryOverlaysFiltered({
    String? folderId,
    int? sinceMs,
    int? limit,
  }) => _inner.queryOverlaysFiltered(
    folderId: folderId,
    sinceMs: sinceMs,
    limit: limit,
  );
  @override
  List<SessionOverlay> listRadarOverlays({
    required Set<String> eligibleFolderIds,
    String? excludeSessionKey,
    int limit = 64,
  }) => _inner.listRadarOverlays(
    eligibleFolderIds: eligibleFolderIds,
    excludeSessionKey: excludeSessionKey,
    limit: limit,
  );
  @override
  void upsertOverlay(SessionOverlay overlay) =>
      throw UnsupportedError('Read-only candidate scope');
  @override
  bool hasActiveCards() => listCards(includeDeleted: false).isNotEmpty;
  @override
  List<KnowledgeCard> listCards({bool includeDeleted = false}) {
    final folders = excludeIsolatedFolders
        ? KnowledgeKbOperations.foldersByIdMap(_inner)
        : const <String, TopicFolder>{};
    return _inner
        .listCards(includeDeleted: includeDeleted)
        .where((c) {
          if (_isFolderExcluded(c.folderId, folders)) return false;
          if (allowedAtomicIds != null &&
              !c.isMoc &&
              !allowedAtomicIds!.contains(c.id)) {
            return false;
          }
          return true;
        })
        .toList(growable: false);
  }

  @override
  KnowledgeCard? getCard(String cardId) {
    final card = _inner.getCard(cardId);
    if (card == null) return null;
    if (excludeIsolatedFolders) {
      final folders = KnowledgeKbOperations.foldersByIdMap(_inner);
      if (_isFolderExcluded(card.folderId, folders)) return null;
    }
    return card;
  }

  @override
  void upsertCard(KnowledgeCard card) =>
      throw UnsupportedError('Read-only candidate scope');
  @override
  List<KnowledgeEdge> listEdges({bool includeDeleted = false}) =>
      _inner.listEdges(includeDeleted: includeDeleted);
  @override
  KnowledgeEdge? getEdge(String edgeId) => _inner.getEdge(edgeId);
  @override
  void upsertEdge(KnowledgeEdge edge) =>
      throw UnsupportedError('Read-only candidate scope');
  @override
  CurationPatch? findPatchByClientOpId(String clientOpId) =>
      _inner.findPatchByClientOpId(clientOpId);
  @override
  CurationPatch? findPatchById(String patchId) => _inner.findPatchById(patchId);
  @override
  List<CurationPatch> listPatchesAfter(int afterRev, {int limit = 200}) =>
      _inner.listPatchesAfter(afterRev, limit: limit);
  @override
  void recordCommittedPatch(
    CurationPatch patch, {
    required KnowledgeSnapshot undoBeforeSnapshot,
  }) => throw UnsupportedError('Read-only candidate scope');
  @override
  KnowledgeSnapshot? getUndoSnapshot(String patchId) =>
      _inner.getUndoSnapshot(patchId);
  @override
  KnowledgeSnapshot exportSnapshot({required int generatedAtMs}) =>
      _inner.exportSnapshot(generatedAtMs: generatedAtMs);
  @override
  void replaceFromSnapshot(KnowledgeSnapshot snapshot) =>
      throw UnsupportedError('Read-only candidate scope');
  @override
  void enqueueOutbox(CurationPatch patch) =>
      throw UnsupportedError('Read-only candidate scope');
  @override
  List<CurationPatch> peekOutbox() => _inner.peekOutbox();
  @override
  void ackOutbox(String clientOpId) =>
      throw UnsupportedError('Read-only candidate scope');

  @override
  List<KnowledgeCard> searchCards(
    String query, {
    String? folderId,
    KnowledgeCardKind? kind,
    String? tagId,
    String? scope,
    int limit = 20,
  }) {
    final folders = excludeIsolatedFolders
        ? KnowledgeKbOperations.foldersByIdMap(_inner)
        : const <String, TopicFolder>{};
    return _inner
        .searchCards(
          query,
          folderId: folderId,
          kind: kind,
          tagId: tagId,
          scope: scope,
          limit: limit,
        )
        .where((c) {
          if (_isFolderExcluded(c.folderId, folders)) return false;
          if (allowedAtomicIds != null &&
              !c.isMoc &&
              !allowedAtomicIds!.contains(c.id)) {
            return false;
          }
          return true;
        })
        .toList(growable: false);
  }

  @override
  List<KnowledgeCard> listCardsBySessionAnchor(
    String sessionId, {
    String? nodeId,
  }) {
    final folders = excludeIsolatedFolders
        ? KnowledgeKbOperations.foldersByIdMap(_inner)
        : const <String, TopicFolder>{};
    return _inner
        .listCardsBySessionAnchor(sessionId, nodeId: nodeId)
        .where((c) {
          if (_isFolderExcluded(c.folderId, folders)) return false;
          if (allowedAtomicIds != null &&
              !c.isMoc &&
              !allowedAtomicIds!.contains(c.id)) {
            return false;
          }
          return true;
        })
        .toList(growable: false);
  }

  @override
  List<KnowledgeEdge> listEdgesForCard(
    String cardId, {
    KnowledgeEdgeKind? kind,
    bool includeDeleted = false,
  }) => _inner.listEdgesForCard(
    cardId,
    kind: kind,
    includeDeleted: includeDeleted,
  );
}
