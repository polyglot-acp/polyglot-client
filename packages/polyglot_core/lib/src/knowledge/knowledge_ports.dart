import 'knowledge_models.dart';

/// Deterministic clock abstraction for testing 30-day compaction decay & timestamps.
typedef KnowledgeClock = int Function();

int systemKnowledgeClockMs() => DateTime.now().toUtc().millisecondsSinceEpoch;

/// Storage port implemented by decoupled local SQLite (`polyglot_knowledge.db`)
/// on Desktop/Mobile, IndexedDB on Web, and [InMemoryKnowledgeStore] in tests.
abstract class KnowledgeStore {
  String get authorityNodeId;
  int get currentRev;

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

  List<KnowledgeCard> listCards({bool includeDeleted = false});
  KnowledgeCard? getCard(String cardId);
  void upsertCard(KnowledgeCard card);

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

/// Pure-Dart in-memory [KnowledgeStore] for deterministic tests and headless embedders.
class InMemoryKnowledgeStore implements KnowledgeStore {
  InMemoryKnowledgeStore({
    String authorityNodeId = 'local-primary',
    int initialRev = 0,
  })  : _authorityNodeId = authorityNodeId.trim(),
        _currentRev = initialRev;

  String _authorityNodeId;
  int _currentRev;

  final Map<String, TopicFolder> _folders = <String, TopicFolder>{};
  final Map<String, TagEntry> _tags = <String, TagEntry>{};
  final Map<String, TagAlias> _aliases = <String, TagAlias>{};
  final Map<String, SessionOverlay> _overlays = <String, SessionOverlay>{};
  final Map<String, KnowledgeCard> _cards = <String, KnowledgeCard>{};
  final Map<String, KnowledgeEdge> _edges = <String, KnowledgeEdge>{};

  final List<CurationPatch> _patchLog = <CurationPatch>[];
  final Map<String, CurationPatch> _byClientOpId = <String, CurationPatch>{};
  final Map<String, CurationPatch> _byPatchId = <String, CurationPatch>{};
  final Map<String, KnowledgeSnapshot> _undoSnapshots =
      <String, KnowledgeSnapshot>{};
  final List<CurationPatch> _outbox = <CurationPatch>[];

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
    _cards[card.id] = card;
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
    _edges[edge.id] = edge;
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
