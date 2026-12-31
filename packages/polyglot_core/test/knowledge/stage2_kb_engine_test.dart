import 'dart:convert';

import 'package:polyglot_core/polyglot_core.dart';
import 'package:test/test.dart';

/// Minimal Stage-1-only adapter implementing ONLY [KnowledgeStore] (without
/// [KnowledgeCardIndexPort]) to prove compile-time and runtime backwards
/// compatibility for external callers (`app/`, `polyglot-mobile`).
class _LegacyStage1OnlyStore implements KnowledgeStore {
  _LegacyStage1OnlyStore(this._delegate);

  final InMemoryKnowledgeStore _delegate;

  @override
  String get authorityNodeId => _delegate.authorityNodeId;
  @override
  int get currentRev => _delegate.currentRev;
  @override
  T runInTransaction<T>(T Function() action) => _delegate.runInTransaction(action);
  @override
  List<TopicFolder> listFolders({bool includeArchived = false}) =>
      _delegate.listFolders(includeArchived: includeArchived);
  @override
  TopicFolder? getFolder(String folderId) => _delegate.getFolder(folderId);
  @override
  void upsertFolder(TopicFolder folder) => _delegate.upsertFolder(folder);
  @override
  List<TagEntry> listTags({bool includePruned = false}) =>
      _delegate.listTags(includePruned: includePruned);
  @override
  TagEntry? getTag(String tagId) => _delegate.getTag(tagId);
  @override
  void upsertTag(TagEntry tag) => _delegate.upsertTag(tag);
  @override
  List<TagAlias> listAliases() => _delegate.listAliases();
  @override
  TagAlias? getAlias(String aliasNormalized) =>
      _delegate.getAlias(aliasNormalized);
  @override
  void upsertAlias(TagAlias alias) => _delegate.upsertAlias(alias);
  @override
  List<SessionOverlay> listOverlays() => _delegate.listOverlays();
  @override
  SessionOverlay? getOverlay(String sessionKey) =>
      _delegate.getOverlay(sessionKey);
  @override
  void upsertOverlay(SessionOverlay overlay) => _delegate.upsertOverlay(overlay);
  @override
  SessionOverlay? getOverlayBySessionId(String sessionId) =>
      _delegate.getOverlayBySessionId(sessionId);
  @override
  List<SessionOverlay> queryOverlaysFiltered({
    String? folderId,
    int? sinceMs,
    int? limit,
  }) =>
      _delegate.queryOverlaysFiltered(
        folderId: folderId,
        sinceMs: sinceMs,
        limit: limit,
      );
  @override
  List<SessionOverlay> listRadarOverlays({
    required Set<String> eligibleFolderIds,
    String? excludeSessionKey,
    int limit = 64,
  }) =>
      _delegate.listRadarOverlays(
        eligibleFolderIds: eligibleFolderIds,
        excludeSessionKey: excludeSessionKey,
        limit: limit,
      );
  @override
  List<KnowledgeCard> listCards({bool includeDeleted = false}) =>
      _delegate.listCards(includeDeleted: includeDeleted);
  @override
  KnowledgeCard? getCard(String cardId) => _delegate.getCard(cardId);
  @override
  void upsertCard(KnowledgeCard card) => _delegate.upsertCard(card);
  @override
  bool hasActiveCards() => _delegate.hasActiveCards();
  @override
  List<KnowledgeEdge> listEdges({bool includeDeleted = false}) =>
      _delegate.listEdges(includeDeleted: includeDeleted);
  @override
  KnowledgeEdge? getEdge(String edgeId) => _delegate.getEdge(edgeId);
  @override
  void upsertEdge(KnowledgeEdge edge) => _delegate.upsertEdge(edge);
  @override
  CurationPatch? findPatchByClientOpId(String clientOpId) =>
      _delegate.findPatchByClientOpId(clientOpId);
  @override
  CurationPatch? findPatchById(String patchId) =>
      _delegate.findPatchById(patchId);
  @override
  List<CurationPatch> listPatchesAfter(int afterRev, {int limit = 200}) =>
      _delegate.listPatchesAfter(afterRev, limit: limit);
  @override
  void recordCommittedPatch(
    CurationPatch patch, {
    required KnowledgeSnapshot undoBeforeSnapshot,
  }) =>
      _delegate.recordCommittedPatch(
        patch,
        undoBeforeSnapshot: undoBeforeSnapshot,
      );
  @override
  KnowledgeSnapshot? getUndoSnapshot(String patchId) =>
      _delegate.getUndoSnapshot(patchId);
  @override
  KnowledgeSnapshot exportSnapshot({required int generatedAtMs}) =>
      _delegate.exportSnapshot(generatedAtMs: generatedAtMs);
  @override
  void replaceFromSnapshot(KnowledgeSnapshot snapshot) =>
      _delegate.replaceFromSnapshot(snapshot);
  @override
  void enqueueOutbox(CurationPatch patch) => _delegate.enqueueOutbox(patch);
  @override
  List<CurationPatch> peekOutbox() => _delegate.peekOutbox();
  @override
  void ackOutbox(String clientOpId) => _delegate.ackOutbox(clientOpId);
}

class _SpyCloudEmbeddingProvider implements KnowledgeEmbeddingProvider {
  _SpyCloudEmbeddingProvider({
    this.isExternalCloud = true,
    this.cannedHits = const <KnowledgeEmbeddingHit>[],
  });

  @override
  String get modelId => 'stub-cloud-embed-v1';

  @override
  final bool isExternalCloud;

  final List<KnowledgeEmbeddingHit> cannedHits;
  int callCount = 0;
  final List<String> receivedQueries = <String>[];
  final List<Set<String>> receivedAllowedIdSets = <Set<String>>[];

  @override
  Future<List<KnowledgeEmbeddingHit>> searchSimilar({
    required String queryText,
    required Set<String> allowedCardIds,
    int limit = 10,
  }) async {
    callCount++;
    receivedQueries.add(queryText);
    receivedAllowedIdSets.add(Set<String>.of(allowedCardIds));
    return cannedHits.take(limit).toList(growable: false);
  }
}

void main() {
  group('ADR 0016 Stage 2 Wave A2 — Pure-Dart KB Engine', () {
    test('Stage 2 models preserve Stage 1 JSON compatibility and query extensions work on legacy stores', () {
      // Stage 1 JSON omitting kind, scope, and embeddingModel decodes cleanly.
      final legacyJson = <String, Object?>{
        'id': 'card-legacy-1',
        'folderId': 'fld-mesh',
        'title': 'Legacy Card',
        'summary': 'Uses verbatim symbol ERR_WAL_BUSY.',
        'entities': <Object?>['ERR_WAL_BUSY', 'polyglot_knowledge.db'],
        'topicTags': <Object?>['tag-sqlite'],
        'anchors': <Object?>[
          <String, Object?>{
            'nodeId': 'desktop',
            'sessionId': 'sess-sqlite-1',
            'entryId': 'msg-9',
          },
        ],
        'userPinned': false,
        'createdAtMs': 1000,
        'updatedAtMs': 2000,
        'deletedAtMs': null,
      };
      final parsed = KnowledgeCard.fromJson(legacyJson);
      expect(parsed.kind, KnowledgeCardKind.atomic);
      expect(parsed.scope, defaultKnowledgeScope);
      expect(parsed.embeddingModel, isNull);
      expect(parsed.toJson().containsKey('kind'), isFalse);
      expect(parsed.toJson().containsKey('embeddingModel'), isFalse);

      // MOC + optional embeddingModel round-trip cleanly.
      const moc = KnowledgeCard(
        id: 'moc-sqlite',
        folderId: 'fld-mesh',
        kind: KnowledgeCardKind.moc,
        title: 'SQLite MOC',
        summary: '- WAL contention notes [#card-legacy-1]',
        entities: <String>['WAL'],
        topicTags: <String>['tag-sqlite'],
        embeddingModel: 'local-bge-small',
        createdAtMs: 3000,
        updatedAtMs: 3000,
      );
      final mocRoundTrip = KnowledgeCard.fromJson(moc.toJson());
      expect(mocRoundTrip.kind, KnowledgeCardKind.moc);
      expect(mocRoundTrip.isMoc, isTrue);
      expect(mocRoundTrip.scope, 'global');
      expect(mocRoundTrip.embeddingModel, 'local-bge-small');
      expect(mocRoundTrip.anchors, isEmpty);

      // KnowledgeEdgeType typedef works identically to KnowledgeEdgeKind.
      const KnowledgeEdgeType edgeType = KnowledgeEdgeType.supersedes;
      expect(edgeType, KnowledgeEdgeKind.supersedes);

      // Verify indexed & legacy-fallback queries return identical results.
      final mem = InMemoryKnowledgeStore();
      mem.upsertCard(parsed);
      mem.upsertCard(moc);
      mem.upsertEdge(
        const KnowledgeEdge(
          id: 'edge-1',
          fromId: 'card-legacy-1',
          toId: 'moc-sqlite',
          kind: KnowledgeEdgeType.belongsToMoc,
          createdAtMs: 3000,
        ),
      );
      final KnowledgeStore legacyStore = _LegacyStage1OnlyStore(mem);

      for (final store in <KnowledgeStore>[mem, legacyStore]) {
        expect(
          store.searchCards('ERR_WAL_BUSY').first.id,
          'card-legacy-1',
        );
        expect(
          store
              .searchCards('ERR_WAL_BUSY', kind: KnowledgeCardKind.atomic)
              .map((c) => c.id),
          equals(<String>['card-legacy-1']),
        );
        expect(
          store.listCardsBySessionAnchor('sess-sqlite-1').map((c) => c.id),
          equals(<String>['card-legacy-1']),
        );
        expect(
          store.listCardsBySessionAnchor('sess-sqlite-1', nodeId: 'pda'),
          isEmpty,
        );
        expect(
          store.listEdgesForCard('card-legacy-1').map((e) => e.id),
          equals(<String>['edge-1']),
        );
        expect(
          store
              .listEdgesForCard('moc-sqlite', kind: KnowledgeEdgeType.belongsToMoc)
              .map((e) => e.id),
          equals(<String>['edge-1']),
        );
      }
    });

    test('GroundingValidator rejects 100% of uncited, dangling, deleted, self-cited, and cross-isolation MOC drafts', () {
      final store = InMemoryKnowledgeStore();
      final engine = KnowledgeEngine(store);
      const validator = GroundingValidator();

      engine.commitPatch(
        const CurationPatch(
          patchId: 'seed-grounding',
          clientOpId: 'op-seed-grounding',
          baseRev: 0,
          actor: CurationActor.user,
          deviceId: 'desktop',
          ops: <CurationOp>[
            CurationOp(
              op: 'upsert_folder',
              fields: <String, Object?>{
                'folderId': 'fld-mesh',
                'name': 'Mesh',
                'scope': 'personalMesh',
              },
            ),
            CurationOp(
              op: 'upsert_folder',
              fields: <String, Object?>{
                'folderId': 'fld-isolated',
                'name': 'Isolated Work',
                'scope': 'isolated',
              },
            ),
            CurationOp(
              op: 'upsert_card',
              fields: <String, Object?>{
                'id': 'card-a',
                'folderId': 'fld-mesh',
                'title': 'Card A',
                'summary': 'Fact A',
                'anchors': <Object?>[
                  <String, Object?>{'nodeId': 'desktop', 'sessionId': 's1'},
                ],
              },
            ),
            CurationOp(
              op: 'upsert_card',
              fields: <String, Object?>{
                'id': 'card-deleted',
                'folderId': 'fld-mesh',
                'title': 'Card Deleted',
                'summary': 'Old fact',
                'anchors': <Object?>[
                  <String, Object?>{'nodeId': 'desktop', 'sessionId': 's2'},
                ],
              },
            ),
            CurationOp(
              op: 'upsert_card',
              fields: <String, Object?>{
                'id': 'card-secret',
                'folderId': 'fld-isolated',
                'title': 'Secret Work Card',
                'summary': 'Confidential',
                'anchors': <Object?>[
                  <String, Object?>{'nodeId': 'desktop', 'sessionId': 's3'},
                ],
              },
            ),
          ],
          createdAtMs: 1000,
        ),
      );

      // Soft-delete card-deleted.
      engine.commitPatch(
        const CurationPatch(
          patchId: 'del-card',
          clientOpId: 'op-del-card',
          baseRev: 1,
          actor: CurationActor.user,
          deviceId: 'desktop',
          ops: <CurationOp>[
            CurationOp(
              op: 'delete_card',
              fields: <String, Object?>{'cardId': 'card-deleted'},
            ),
          ],
          createdAtMs: 2000,
        ),
      );

      // 1. Valid MOC passes cleanly.
      const validMoc = KnowledgeCard(
        id: 'moc-valid',
        folderId: 'fld-mesh',
        kind: KnowledgeCardKind.moc,
        title: 'Valid MOC',
        summary: '## Summary\n---\n- Grounded claim [#card-a]',
        createdAtMs: 3000,
        updatedAtMs: 3000,
      );
      final okRes = validator.validate(validMoc, store);
      expect(okRes.isValid, isTrue);
      expect(okRes.citedCardIds, equals(<String>['card-a']));

      // 2. Uncited bullet line fails with exact offending line number.
      const uncitedMoc = KnowledgeCard(
        id: 'moc-uncited',
        folderId: 'fld-mesh',
        kind: KnowledgeCardKind.moc,
        title: 'Uncited MOC',
        summary: '## Overview\n- Grounded [#card-a]\n- Hallucinated bullet without citation',
        createdAtMs: 3000,
        updatedAtMs: 3000,
      );
      final uncitedRes = validator.validate(uncitedMoc, store);
      expect(uncitedRes.isValid, isFalse);
      expect(uncitedRes.uncitedLineNumbers, equals(<int>[3]));

      // 3. Dangling non-existent citation fails (even alongside a valid citation).
      const danglingMoc = KnowledgeCard(
        id: 'moc-dangling',
        folderId: 'fld-mesh',
        kind: KnowledgeCardKind.moc,
        title: 'Dangling MOC',
        summary: '- Mixed line [#card-a] [#card-ghost]',
        createdAtMs: 3000,
        updatedAtMs: 3000,
      );
      final danglingRes = validator.validate(danglingMoc, store);
      expect(danglingRes.isValid, isFalse);
      expect(danglingRes.missingCardIds, equals(<String>['card-ghost']));

      // 4. Soft-deleted card citation fails.
      const deletedCiteMoc = KnowledgeCard(
        id: 'moc-del-cite',
        folderId: 'fld-mesh',
        kind: KnowledgeCardKind.moc,
        title: 'Deleted Cite MOC',
        summary: '- Stale claim [#card-deleted]',
        createdAtMs: 3000,
        updatedAtMs: 3000,
      );
      final deletedCiteRes = validator.validate(deletedCiteMoc, store);
      expect(deletedCiteRes.isValid, isFalse);
      expect(deletedCiteRes.deletedCardIds, equals(<String>['card-deleted']));

      // 5. Self-citing MOC fails.
      const selfCiteMoc = KnowledgeCard(
        id: 'moc-self',
        folderId: 'fld-mesh',
        kind: KnowledgeCardKind.moc,
        title: 'Self Cite MOC',
        summary: '- Circular claim [#moc-self]',
        createdAtMs: 3000,
        updatedAtMs: 3000,
      );
      final selfCiteRes = validator.validate(selfCiteMoc, store);
      expect(selfCiteRes.isValid, isFalse);
      expect(selfCiteRes.selfCited, isTrue);

      // 6. Headings-only / empty MOC body fails.
      const emptyMoc = KnowledgeCard(
        id: 'moc-empty',
        folderId: 'fld-mesh',
        kind: KnowledgeCardKind.moc,
        title: 'Empty MOC',
        summary: '## Only Heading\n---',
        createdAtMs: 3000,
        updatedAtMs: 3000,
      );
      expect(validator.validate(emptyMoc, store).isValid, isFalse);

      // 7. Cross-isolation citation fails (personalMesh MOC citing isolated card).
      const crossIsoMoc = KnowledgeCard(
        id: 'moc-leak',
        folderId: 'fld-mesh',
        kind: KnowledgeCardKind.moc,
        title: 'Leaky MOC',
        summary: '- Secret leak [#card-secret]',
        createdAtMs: 3000,
        updatedAtMs: 3000,
      );
      final crossIsoRes = validator.validate(crossIsoMoc, store);
      expect(crossIsoRes.isValid, isFalse);
      expect(
        crossIsoRes.violations.single.kind,
        GroundingViolationKind.isolationBoundaryCrossed,
      );

      // 8. Engine rejects invalid MOC commit atomically, rolling back earlier ops in the same patch!
      final revBefore = store.currentRev;
      final commitRes = engine.commitPatch(
        const CurationPatch(
          patchId: 'bad-moc-batch',
          clientOpId: 'op-bad-moc-batch',
          baseRev: 2,
          actor: CurationActor.librarian,
          deviceId: 'desktop',
          ops: <CurationOp>[
            CurationOp(
              op: 'upsert_card',
              fields: <String, Object?>{
                'id': 'card-must-rollback',
                'folderId': 'fld-mesh',
                'title': 'Should Roll Back',
                'summary': 'Must not persist when MOC op fails',
                'anchors': <Object?>[
                  <String, Object?>{'nodeId': 'desktop', 'sessionId': 's-rb'},
                ],
              },
            ),
            CurationOp(
              op: 'upsert_card',
              fields: <String, Object?>{
                'id': 'moc-rejected',
                'folderId': 'fld-mesh',
                'kind': 'moc',
                'title': 'Rejected MOC',
                'summary': '- Uncited hallucination',
              },
            ),
          ],
          createdAtMs: 4000,
        ),
      );
      expect(commitRes.ok, isFalse);
      expect(commitRes.conflictCode, 'grounding_failed');
      expect(store.currentRev, revBefore);
      expect(store.getCard('card-must-rollback'), isNull);
      expect(store.getCard('moc-rejected'), isNull);
    });

    test('scoped supersedes enforces Anti-False-Supersede, tag folding, userPinned protection, and reversible undo', () {
      var now = 10000;
      final store = InMemoryKnowledgeStore();
      final engine = KnowledgeEngine(store, clock: () => now);

      // Seed alias + three cards across windows-localhost and android-proot.
      final seed = engine.commitPatch(
        CurationPatch(
          patchId: 'p-seed',
          clientOpId: 'op-seed',
          baseRev: 0,
          actor: CurationActor.user,
          deviceId: 'desktop',
          ops: const <CurationOp>[
            CurationOp(
              op: 'merge_tag_alias',
              fields: <String, Object?>{
                'aliasNormalized': 'win32',
                'canonicalTagId': 'tag-windows',
              },
            ),
            CurationOp(
              op: 'upsert_card',
              fields: <String, Object?>{
                'id': 'card-win-old',
                'title': 'Windows Proxy v1',
                'summary': 'Use port 7890 on Windows localhost.',
                'entities': <String>['127.0.0.1:7890', 'HTTP_PROXY'],
                'topicTags': <String>[
                  '#Win32',
                  'networking',
                  'proxy',
                  't4',
                  't5',
                  't6-dropped',
                ],
                'anchors': <Object?>[
                  <String, Object?>{'nodeId': 'desktop', 'sessionId': 's-w1'},
                ],
                'scope': 'windows-localhost',
              },
            ),
            CurationOp(
              op: 'upsert_card',
              fields: <String, Object?>{
                'id': 'card-win-new',
                'title': 'Windows Proxy v2',
                'summary': 'Switched to port 10808 on Windows localhost.',
                'entities': <String>['127.0.0.1:10808', 'SOCKS5'],
                'topicTags': <String>['windows'],
                'anchors': <Object?>[
                  <String, Object?>{'nodeId': 'desktop', 'sessionId': 's-w2'},
                ],
                'scope': 'windows-localhost',
              },
            ),
            CurationOp(
              op: 'upsert_card',
              fields: <String, Object?>{
                'id': 'card-android',
                'title': 'Android Proot Proxy',
                'summary': 'Use host gateway inside proot.',
                'entities': <String>['proot-distro', '10.0.2.2'],
                'topicTags': <String>['android'],
                'anchors': <Object?>[
                  <String, Object?>{'nodeId': 'pda', 'sessionId': 's-a1'},
                ],
                'scope': 'android-proot',
              },
            ),
          ],
          createdAtMs: now,
        ),
      );
      expect(seed.ok, isTrue);

      // Verify tag alias folding + max 5 cap + verbatim entities preserved untouched.
      final winOld = store.getCard('card-win-old')!;
      expect(winOld.topicTags.length, 5);
      expect(winOld.topicTags.first, 'tag-windows');
      expect(winOld.entities, equals(<String>['127.0.0.1:7890', 'HTTP_PROXY']));

      // 1. Cross-scope supersedes (windows-localhost vs android-proot) MUST BE REJECTED atomically!
      now += 1000;
      final crossScope = engine.commitPatch(
        CurationPatch(
          patchId: 'p-bad-sup',
          clientOpId: 'op-bad-sup',
          baseRev: store.currentRev,
          actor: CurationActor.agent,
          deviceId: 'desktop',
          ops: const <CurationOp>[
            CurationOp(
              op: 'upsert_edge',
              fields: <String, Object?>{
                'id': 'edge-cross-scope',
                'fromId': 'card-win-new',
                'toId': 'card-android',
                'kind': 'supersedes',
              },
            ),
          ],
          createdAtMs: now,
        ),
      );
      expect(crossScope.ok, isFalse);
      expect(crossScope.conflictCode, 'invalid_supersedes_scope');
      expect(store.getEdge('edge-cross-scope'), isNull);

      // 2. Same-scope supersedes (windows-localhost -> windows-localhost) succeeds
      //    WITHOUT deleting or overwriting the superseded card!
      now += 1000;
      final sameScope = engine.commitPatch(
        CurationPatch(
          patchId: 'p-good-sup',
          clientOpId: 'op-good-sup',
          baseRev: store.currentRev,
          actor: CurationActor.agent,
          deviceId: 'desktop',
          ops: const <CurationOp>[
            CurationOp(
              op: 'upsert_edge',
              fields: <String, Object?>{
                'id': 'edge-win-sup',
                'fromId': 'card-win-new',
                'toId': 'card-win-old',
                'kind': 'supersedes',
              },
            ),
          ],
          createdAtMs: now,
        ),
      );
      expect(sameScope.ok, isTrue);
      final supEdge = store.getEdge('edge-win-sup')!;
      expect(supEdge.isDeleted, isFalse);
      expect(supEdge.scope, 'windows-localhost');
      // Old card stays 100% alive and untouched!
      final oldAfterSup = store.getCard('card-win-old')!;
      expect(oldAfterSup.isDeleted, isFalse);
      expect(oldAfterSup.summary, 'Use port 7890 on Windows localhost.');

      // 3. Undo reverts the supersedes edge cleanly.
      now += 1000;
      final undone = engine.undoPatch(
        targetPatchId: 'p-good-sup',
        newPatchId: 'p-undo-sup',
        clientOpId: 'op-undo-sup',
        deviceId: 'desktop',
      );
      expect(undone.ok, isTrue);
      expect(store.getEdge('edge-win-sup'), isNull);
      expect(store.listEdgesForCard('card-win-old'), isEmpty);

      // 4. Soft-delete tombstone on card + reversible undo.
      now += 1000;
      final delRes = engine.commitPatch(
        CurationPatch(
          patchId: 'p-del-win-old',
          clientOpId: 'op-del-win-old',
          baseRev: store.currentRev,
          actor: CurationActor.user,
          deviceId: 'desktop',
          ops: const <CurationOp>[
            CurationOp(
              op: 'delete_card',
              fields: <String, Object?>{'cardId': 'card-win-old'},
            ),
          ],
          createdAtMs: now,
        ),
      );
      expect(delRes.ok, isTrue);
      expect(store.getCard('card-win-old')!.isDeleted, isTrue);
      expect(store.listCards(includeDeleted: false).any((c) => c.id == 'card-win-old'), isFalse);

      now += 1000;
      final undoDel = engine.undoPatch(
        targetPatchId: 'p-del-win-old',
        newPatchId: 'p-undo-del',
        clientOpId: 'op-undo-del',
        deviceId: 'desktop',
      );
      expect(undoDel.ok, isTrue);
      expect(store.getCard('card-win-old')!.isDeleted, isFalse);
    });

    test('R1/R2/R3 regressions: delete_edge non-resurrection, userPinned belongs_to_moc guard, [#123]/CJK grounding, and __inbox__ + cross-folder mesh funnel', () {
      var now = 20000;
      final store = InMemoryKnowledgeStore();
      final engine = KnowledgeEngine(store, clock: () => now);
      const consolidator = KbConsolidator();
      const validator = GroundingValidator();

      // Seed two personalMesh folders, one isolated folder, Inbox cards,
      // a pinned atomic card, and 4 CJK-tagged cards with [#123] in title/summary.
      final seed = engine.commitPatch(
        CurationPatch(
          patchId: 'p-reg-seed',
          clientOpId: 'op-reg-seed',
          baseRev: 0,
          actor: CurationActor.user,
          deviceId: 'desktop',
          ops: <CurationOp>[
            const CurationOp(
              op: 'upsert_folder',
              fields: <String, Object?>{
                'folderId': 'fld-mesh-a',
                'name': 'Mesh A',
                'scope': 'personalMesh',
              },
            ),
            const CurationOp(
              op: 'upsert_folder',
              fields: <String, Object?>{
                'folderId': 'fld-mesh-b',
                'name': 'Mesh B',
                'scope': 'personalMesh',
              },
            ),
            const CurationOp(
              op: 'upsert_folder',
              fields: <String, Object?>{
                'folderId': 'fld-iso',
                'name': 'Isolated',
                'scope': 'isolated',
              },
            ),
            const CurationOp(
              op: 'upsert_card',
              fields: <String, Object?>{
                'id': 'card-inbox-1',
                'title': 'Inbox Note',
                'summary': 'Unfiled idea in inbox.',
                'topicTags': <String>['inbox-tag'],
                'anchors': <Object?>[
                  <String, Object?>{'nodeId': 'desktop', 'sessionId': 's-inb'},
                ],
              },
            ),
            const CurationOp(
              op: 'upsert_card',
              fields: <String, Object?>{
                'id': 'card-mesh-b-wg',
                'folderId': 'fld-mesh-b',
                'title': 'WireGuard Mesh Route',
                'summary': 'Sibling personalMesh folder note about WireGuard.',
                'topicTags': <String>['networking'],
                'anchors': <Object?>[
                  <String, Object?>{'nodeId': 'desktop', 'sessionId': 's-mb'},
                ],
              },
            ),
            const CurationOp(
              op: 'upsert_card',
              fields: <String, Object?>{
                'id': 'card-iso-wg',
                'folderId': 'fld-iso',
                'title': 'Isolated WireGuard Secret',
                'summary': 'Must never leak into personalMesh lexical search.',
                'topicTags': <String>['networking'],
                'anchors': <Object?>[
                  <String, Object?>{'nodeId': 'desktop', 'sessionId': 's-iso'},
                ],
              },
            ),
            const CurationOp(
              op: 'upsert_card',
              fields: <String, Object?>{
                'id': 'card-pinned-atomic',
                'folderId': 'fld-mesh-a',
                'title': 'Pinned Atomic',
                'summary': 'Must never be autonomously attached to a MOC.',
                'topicTags': <String>['数据库'],
                'anchors': <Object?>[
                  <String, Object?>{'nodeId': 'desktop', 'sessionId': 's-pin'},
                ],
                'userPinned': true,
              },
            ),
            for (var i = 1; i <= 4; i++)
              CurationOp(
                op: 'upsert_card',
                fields: <String, Object?>{
                  'id': 'card-cjk-$i',
                  'folderId': 'fld-mesh-a',
                  'title': 'Fix SQLite lock [#12$i] in WAL',
                  'summary': 'See PR [#99$i] and [#section-$i] for benchmark.',
                  'topicTags': <String>['数据库'],
                  'anchors': <Object?>[
                    <String, Object?>{
                      'nodeId': 'desktop',
                      'sessionId': 's-cjk-$i',
                    },
                  ],
                },
              ),
          ],
          createdAtMs: now,
        ),
      );
      expect(seed.ok, isTrue);

      // R2: Consolidate CJK-tagged cards containing [#123] -> Auto-MOC succeeds and passes GroundingValidator!
      now += 1000;
      final c1 = consolidator.consolidate(
        engine,
        patchId: 'p-cjk-moc',
        clientOpId: 'op-cjk-moc',
        deviceId: 'desktop',
        nowMs: now,
        folderId: 'fld-mesh-a',
      );
      expect(c1.commitResult?.ok, isTrue);
      expect(c1.report.createdMocIds, hasLength(1));
      final cjkMocId = c1.report.createdMocIds.single;
      final cjkMoc = store.getCard(cjkMocId)!;
      expect(cjkMoc.summary, isNot(contains('[#121]')));
      expect(validator.validate(cjkMoc, store).isValid, isTrue);
      // CJK MOC ID itself can be validly cited by another MOC.
      final metaMoc = KnowledgeCard(
        id: 'moc-meta',
        folderId: 'fld-mesh-a',
        kind: KnowledgeCardKind.moc,
        title: 'Meta MOC',
        summary: '- Links to CJK MOC [#$cjkMocId]',
        createdAtMs: now,
        updatedAtMs: now,
      );
      expect(validator.validate(metaMoc, store).isValid, isTrue);

      // R1: Autonomous agent CANNOT attach a userPinned atomic card to a MOC via belongs_to_moc.
      now += 1000;
      final pinnedAttach = engine.commitPatch(
        CurationPatch(
          patchId: 'p-pin-attach',
          clientOpId: 'op-pin-attach',
          baseRev: store.currentRev,
          actor: CurationActor.agent,
          deviceId: 'desktop',
          ops: <CurationOp>[
            CurationOp(
              op: 'upsert_edge',
              fields: <String, Object?>{
                'id': 'edge-bad-pin-attach',
                'fromId': 'card-pinned-atomic',
                'toId': cjkMocId,
                'kind': 'belongs_to_moc',
              },
            ),
          ],
          createdAtMs: now,
        ),
      );
      expect(pinnedAttach.ok, isFalse);
      expect(pinnedAttach.conflictCode, 'no_effective_ops');
      expect(store.getEdge('edge-bad-pin-attach'), isNull);

      // R1 + S5: User soft-deletes a belongs_to_moc edge -> neither direct autonomous
      // upsert_edge nor a subsequent KbConsolidator pass may resurrect it!
      final targetEdgeId = 'edge-moc-card-cjk-1--$cjkMocId';
      expect(store.getEdge(targetEdgeId)?.isDeleted, isFalse);

      now += 1000;
      final delEdge = engine.commitPatch(
        CurationPatch(
          patchId: 'p-del-edge',
          clientOpId: 'op-del-edge',
          baseRev: store.currentRev,
          actor: CurationActor.user,
          deviceId: 'desktop',
          ops: <CurationOp>[
            CurationOp(
              op: 'delete_edge',
              fields: <String, Object?>{'edgeId': targetEdgeId},
            ),
          ],
          createdAtMs: now,
        ),
      );
      expect(delEdge.ok, isTrue);
      expect(store.getEdge(targetEdgeId)!.isDeleted, isTrue);

      // Direct autonomous resurrection attempt is rejected (no_effective_ops).
      now += 1000;
      final resurrectAttempt = engine.commitPatch(
        CurationPatch(
          patchId: 'p-resurrect-edge',
          clientOpId: 'op-resurrect-edge',
          baseRev: store.currentRev,
          actor: CurationActor.librarian,
          deviceId: 'desktop',
          ops: <CurationOp>[
            CurationOp(
              op: 'upsert_edge',
              fields: <String, Object?>{
                'id': targetEdgeId,
                'fromId': 'card-cjk-1',
                'toId': cjkMocId,
                'kind': 'belongs_to_moc',
              },
            ),
          ],
          createdAtMs: now,
        ),
      );
      expect(resurrectAttempt.ok, isFalse);
      expect(store.getEdge(targetEdgeId)!.isDeleted, isTrue);

      // Subsequent consolidation pass does NOT re-propose or resurrect the tombstoned edge!
      now += 1000;
      final c2 = consolidator.consolidate(
        engine,
        patchId: 'p-cjk-moc-2',
        clientOpId: 'op-cjk-moc-2',
        deviceId: 'desktop',
        nowMs: now,
        folderId: 'fld-mesh-a',
      );
      expect(c2.report.hasChanges, isFalse);
      expect(c2.commitResult, isNull);
      expect(store.getEdge(targetEdgeId)!.isDeleted, isTrue);

      // R3: Stage A funnel with folderId: '__inbox__' is NOT isolated and finds Inbox cards!
      final inboxFunnel = consolidator.buildLocalFunnel(
        store,
        folderId: '__inbox__',
      );
      expect(inboxFunnel.isolatedContext, isFalse);
      expect(
        inboxFunnel.relatedCards.map((c) => c.id),
        equals(<String>['card-inbox-1']),
      );

      // Advisory: Non-empty lexical query from personalMesh folder A recalls sibling personalMesh folder B,
      // while strictly excluding isolated folders.
      final meshLexical = consolidator.buildLocalFunnel(
        store,
        folderId: 'fld-mesh-a',
        queryText: 'WireGuard',
      );
      expect(meshLexical.isolatedContext, isFalse);
      expect(
        meshLexical.relatedCards.map((c) => c.id),
        equals(<String>['card-mesh-b-wg']),
      );
    });

    test('FolderPolicy.isolated enforces zero-bleed in Stage A and zero cloud-embedding leakage', () async {
      final store = InMemoryKnowledgeStore();
      final engine = KnowledgeEngine(store);
      const consolidator = KbConsolidator();

      engine.commitPatch(
        const CurationPatch(
          patchId: 'seed-iso',
          clientOpId: 'op-seed-iso',
          baseRev: 0,
          actor: CurationActor.user,
          deviceId: 'desktop',
          ops: <CurationOp>[
            CurationOp(
              op: 'upsert_folder',
              fields: <String, Object?>{
                'folderId': 'fld-work-iso',
                'name': 'Secret Work Repo',
                'scope': 'isolated',
                'radarEligible': false,
              },
            ),
            CurationOp(
              op: 'upsert_folder',
              fields: <String, Object?>{
                'folderId': 'fld-work-iso-2',
                'name': 'Other Isolated Repo',
                'scope': 'isolated',
                'radarEligible': false,
              },
            ),
            CurationOp(
              op: 'upsert_folder',
              fields: <String, Object?>{
                'folderId': 'fld-personal',
                'name': 'Personal Mesh',
                'scope': 'personalMesh',
                'radarEligible': true,
              },
            ),
            CurationOp(
              op: 'upsert_card',
              fields: <String, Object?>{
                'id': 'card-iso-1',
                'folderId': 'fld-work-iso',
                'title': 'Internal Auth Token Rotation',
                'summary': 'Rotate SECRET_INTERNAL_KEY every 24h.',
                'entities': <String>['SECRET_INTERNAL_KEY', 'auth'],
                'topicTags': <String>['security'],
                'anchors': <Object?>[
                  <String, Object?>{'nodeId': 'desktop', 'sessionId': 's-iso-1'},
                ],
              },
            ),
            CurationOp(
              op: 'upsert_card',
              fields: <String, Object?>{
                'id': 'card-iso-2',
                'folderId': 'fld-work-iso',
                'title': 'Internal Auth KMS Policy',
                'summary': 'KMS wraps SECRET_INTERNAL_KEY in prod.',
                'entities': <String>['SECRET_INTERNAL_KEY', 'KMS'],
                'topicTags': <String>['security'],
                'anchors': <Object?>[
                  <String, Object?>{'nodeId': 'desktop', 'sessionId': 's-iso-2'},
                ],
              },
            ),
            CurationOp(
              op: 'upsert_card',
              fields: <String, Object?>{
                'id': 'card-iso-other',
                'folderId': 'fld-work-iso-2',
                'title': 'Other Repo Auth',
                'summary': 'Uses SECRET_INTERNAL_KEY in repo 2.',
                'entities': <String>['SECRET_INTERNAL_KEY'],
                'topicTags': <String>['security'],
                'anchors': <Object?>[
                  <String, Object?>{'nodeId': 'desktop', 'sessionId': 's-iso-3'},
                ],
              },
            ),
            CurationOp(
              op: 'upsert_card',
              fields: <String, Object?>{
                'id': 'card-personal-1',
                'folderId': 'fld-personal',
                'title': 'Home NAS Security',
                'summary': 'Personal WireGuard security notes.',
                'entities': <String>['WireGuard', 'auth'],
                'topicTags': <String>['security'],
                'anchors': <Object?>[
                  <String, Object?>{'nodeId': 'pda', 'sessionId': 's-p1'},
                ],
              },
            ),
            CurationOp(
              op: 'upsert_card',
              fields: <String, Object?>{
                'id': 'card-personal-2',
                'folderId': 'fld-personal',
                'title': 'Personal YubiKey Backup',
                'summary': 'Keep FIDO2 security key in home safe.',
                'entities': <String>['YubiKey', 'FIDO2'],
                'topicTags': <String>['security'],
                'anchors': <Object?>[
                  <String, Object?>{'nodeId': 'pda', 'sessionId': 's-p2'},
                ],
              },
            ),
          ],
          createdAtMs: 1000,
        ),
      );

      final foldersById = <String, TopicFolder>{
        for (final f in store.listFolders(includeArchived: true)) f.id: f,
      };
      final isoCard1 = store.getCard('card-iso-1')!;
      final personalCard1 = store.getCard('card-personal-1')!;

      // Privacy helper checks (including fail-closed on unknown folderId).
      expect(canSendCardToCloudEmbedding(isoCard1, foldersById), isFalse);
      expect(canSendCardToCloudEmbedding(personalCard1, foldersById), isTrue);
      expect(
        canSendCardToCloudEmbedding(
          personalCard1.copyWith(folderId: 'fld-unknown-ghost'),
          foldersById,
        ),
        isFalse,
      );
      expect(
        canSendCardToCloudEmbedding(
          personalCard1.copyWith(folderId: null),
          foldersById,
        ),
        isTrue,
      );

      // 1. Target inside isolated folder -> cloud embedding provider MUST NEVER BE CALLED!
      final spyForIsolated = _SpyCloudEmbeddingProvider(
        isExternalCloud: true,
        cannedHits: const <KnowledgeEmbeddingHit>[
          KnowledgeEmbeddingHit(cardId: 'card-personal-1', score: 0.99),
        ],
      );
      final isoFunnel = await consolidator.buildFunnel(
        store,
        targetCard: isoCard1,
        embeddingProvider: spyForIsolated,
      );
      expect(spyForIsolated.callCount, 0);
      expect(isoFunnel.cloudEmbeddingSkippedForPrivacy, isTrue);
      expect(isoFunnel.usedCloudEmbeddings, isFalse);
      expect(isoFunnel.isolatedContext, isTrue);
      // Only same-folder isolated card is visible; zero bleed from other isolated or personalMesh!
      expect(
        isoFunnel.relatedCards.map((c) => c.id),
        equals(<String>['card-iso-2']),
      );
      expect(isoFunnel.promptContext, isNot(contains('WireGuard')));
      expect(isoFunnel.promptContext, isNot(contains('card-iso-other')));

      // 2. Target inside personalMesh -> cloud provider allowed ONLY with personalMesh IDs,
      //    and even if a rogue provider returns an isolated card ID, Stage A filters it out!
      final spyForPersonal = _SpyCloudEmbeddingProvider(
        isExternalCloud: true,
        cannedHits: const <KnowledgeEmbeddingHit>[
          KnowledgeEmbeddingHit(cardId: 'card-iso-1', score: 0.999),
          KnowledgeEmbeddingHit(cardId: 'card-personal-2', score: 0.95),
        ],
      );
      final meshFunnel = await consolidator.buildFunnel(
        store,
        targetCard: personalCard1,
        embeddingProvider: spyForPersonal,
      );
      expect(spyForPersonal.callCount, 1);
      expect(meshFunnel.usedCloudEmbeddings, isTrue);
      expect(meshFunnel.cloudEmbeddingSkippedForPrivacy, isFalse);
      expect(
        spyForPersonal.receivedAllowedIdSets.single,
        isNot(contains('card-iso-1')),
      );
      expect(
        spyForPersonal.receivedAllowedIdSets.single,
        isNot(contains('card-iso-2')),
      );
      expect(
        spyForPersonal.receivedAllowedIdSets.single,
        isNot(contains('card-iso-other')),
      );
      expect(
        meshFunnel.relatedCards.map((c) => c.id),
        equals(<String>['card-personal-2']),
      );
      expect(meshFunnel.promptContext, isNot(contains('SECRET_INTERNAL_KEY')));
    });

    test('simulated 1,000-card consolidation enforces O(1) Stage A bounds, userPinned immutability, GroundingValidator, and clean undo', () {
      var now = 1798344000000;
      final store = InMemoryKnowledgeStore(authorityNodeId: 'desktop-primary');
      final engine = KnowledgeEngine(store, clock: () => now);
      const consolidator = KbConsolidator();
      const validator = GroundingValidator();

      // Seed folders: 1 personalMesh folder + 1 isolated work folder.
      final setupOps = <CurationOp>[
        const CurationOp(
          op: 'upsert_folder',
          fields: <String, Object?>{
            'folderId': 'fld-mesh',
            'name': 'Knowledge Mesh',
            'scope': 'personalMesh',
            'radarEligible': true,
          },
        ),
        const CurationOp(
          op: 'upsert_folder',
          fields: <String, Object?>{
            'folderId': 'fld-iso',
            'name': 'Isolated Engineering',
            'scope': 'isolated',
            'radarEligible': false,
          },
        ),
      ];

      // Seed 1,000 atomic cards across 25 topics (40 cards per topic, plus
      // a low-volume topic with only 3 cards to prove >= 4 high hysteresis).
      // Card 0..19: userPinned atomic cards (must stay 100% untouched).
      for (var i = 0; i < 1000; i++) {
        final isIsolated = i >= 900;
        final folderId = isIsolated ? 'fld-iso' : 'fld-mesh';
        final isSmallCluster = i >= 897 && i < 900; // exactly 3 cards (< 4 threshold)
        final topicSlug = isSmallCluster
            ? 'tiny-topic'
            : (isIsolated ? 'iso-topic-${i % 5}' : 'topic-${i % 20}');
        final isPinned = i < 20;

        setupOps.add(
          CurationOp(
            op: 'upsert_card',
            fields: <String, Object?>{
              'id': 'card-${i.toString().padLeft(4, '0')}',
              'folderId': folderId,
              'title': 'Insight #$i on $topicSlug with detailed context',
              'summary':
                  'Distilled engineering finding #$i covering TOKEN_${i % 15} and subsystem $topicSlug with actionable trade-offs and benchmarks.',
              'entities': <String>[
                'TOKEN_${i % 15}',
                'SYM_${topicSlug.toUpperCase()}',
              ],
              'topicTags': <String>[topicSlug],
              'anchors': <Object?>[
                <String, Object?>{
                  'nodeId': 'desktop',
                  'sessionId': 'sess-${i % 50}',
                  'entryId': 'msg-$i',
                },
              ],
              'scope': isIsolated ? 'work-prod' : 'global',
              'userPinned': isPinned,
            },
          ),
        );
      }

      // Seed 5 existing MOCs (including 2 userPinned MOCs + 3 unpinned MOCs)
      // citing valid existing cards.
      for (var m = 0; m < 5; m++) {
        final citedId = 'card-${(m + 20).toString().padLeft(4, '0')}';
        final isPinnedMoc = m < 2;
        setupOps.add(
          CurationOp(
            op: 'upsert_card',
            fields: <String, Object?>{
              'id': 'moc-existing-$m',
              'folderId': 'fld-mesh',
              'kind': 'moc',
              'title': 'Existing MOC $m',
              'summary': '## Existing Topic $m\n- Seeded insight [#$citedId]',
              'entities': <String>['TOKEN_${m % 15}', 'SYM_TOPIC-$m'],
              'topicTags': <String>['topic-$m'],
              'userPinned': isPinnedMoc,
            },
          ),
        );
      }

      final seedCommit = engine.commitPatch(
        CurationPatch(
          patchId: 'seed-1000',
          clientOpId: 'op-seed-1000',
          baseRev: 0,
          actor: CurationActor.user,
          deviceId: 'desktop-primary',
          ops: setupOps,
          createdAtMs: now,
        ),
      );
      expect(seedCommit.ok, isTrue);
      expect(store.listCards(includeDeleted: false).length, 1005);

      // Snapshot userPinned cards & MOCs before consolidation to assert 100% immutability.
      final pinnedBeforeJson = <String, Map<String, Object?>>{
        for (final c in store.listCards(includeDeleted: false))
          if (c.userPinned) c.id: c.toJson(),
      };
      expect(pinnedBeforeJson.length, 22); // 20 pinned atomic + 2 pinned MOCs

      // (a) Stage A $O(1)$ Funnel on 1,005-card store stays strictly bounded!
      final probeCard = store.getCard('card-0025')!; // topic-5 in fld-mesh
      final funnel = consolidator.buildLocalFunnel(
        store,
        targetCard: probeCard,
      );
      expect(funnel.relatedCards.length,
          lessThanOrEqualTo(KnowledgeGuardrails.maxStageARelatedCards));
      expect(funnel.relatedCards.length, 5);
      expect(funnel.candidateMocs.length,
          lessThanOrEqualTo(KnowledgeGuardrails.maxStageACandidateMocs));
      expect(funnel.estimatedTokens,
          lessThanOrEqualTo(KnowledgeGuardrails.maxStageATokens));
      expect(funnel.utf8ByteLength,
          lessThanOrEqualTo(KnowledgeGuardrails.maxStageAUtf8Bytes));
      expect(utf8.encode(funnel.promptContext).length, funnel.utf8ByteLength);
      // Zero bleed from isolated folder into mesh funnel.
      expect(
        funnel.relatedCards.every((c) => c.folderId != 'fld-iso'),
        isTrue,
      );

      // (b) Dry-run consolidation preview mutates ZERO store state.
      now += 5000;
      final revBeforeConsolidate = store.currentRev;
      final dryRunRes = consolidator.consolidate(
        engine,
        patchId: 'dry-run-only',
        clientOpId: 'op-dry-run-only',
        deviceId: 'desktop-primary',
        nowMs: now,
        dryRun: true,
        maxAutoMocsPerPass: 10,
      );
      expect(dryRunRes.commitResult, isNull);
      expect(dryRunRes.report.hasChanges, isTrue);
      expect(store.currentRev, revBeforeConsolidate);
      expect(store.listCards(includeDeleted: false).length, 1005);

      // (c) Apply consolidation patch atomically with CAS expectedRev.
      final applied = consolidator.consolidate(
        engine,
        patchId: 'consolidate-1000',
        clientOpId: 'op-consolidate-1000',
        deviceId: 'desktop-primary',
        nowMs: now,
        dryRun: false,
        maxAutoMocsPerPass: 10,
      );
      expect(applied.commitResult, isNotNull);
      expect(applied.commitResult!.ok, isTrue);
      expect(applied.report.createdMocIds, isNotEmpty);
      expect(applied.report.attachedCardIds.length, greaterThan(100));

      // High hysteresis check: tiny-topic (3 cards < 4) must NOT spawn an Auto-MOC!
      expect(
        store
            .listCards(includeDeleted: false)
            .where((c) => c.isMoc && c.topicTags.contains('tag-tiny-topic')),
        isEmpty,
      );

      // Attach-first check: existing MOCs 0..4 absorbed topic-0..4 without creating duplicate MOCs for them.
      for (var m = 0; m < 5; m++) {
        final mocsForTopic = store
            .listCards(includeDeleted: false)
            .where((c) => c.isMoc && c.topicTags.contains('tag-topic-$m'))
            .toList();
        expect(mocsForTopic.length, 1);
        expect(mocsForTopic.single.id, 'moc-existing-$m');
      }

      // (d) EVERY generated/updated Auto-MOC passes Hard GroundingValidator!
      for (final mocId in <String>[
        ...applied.report.createdMocIds,
        ...applied.report.updatedMocIds,
      ]) {
        final moc = store.getCard(mocId)!;
        expect(moc.isMoc, isTrue);
        final check = validator.validate(moc, store);
        expect(
          check.isValid,
          isTrue,
          reason: 'MOC $mocId failed grounding: ${check.formatDiagnostic()}',
        );
      }

      // (e) ALL userPinned cards & userPinned MOCs survived 100% untouched!
      for (final entry in pinnedBeforeJson.entries) {
        final after = store.getCard(entry.key)!;
        expect(
          after.toJson(),
          equals(entry.value),
          reason: 'userPinned item ${entry.key} was mutated during consolidation!',
        );
        if (!after.isMoc) {
          expect(
            store.listEdgesForCard(entry.key),
            isEmpty,
            reason: 'userPinned atomic card ${entry.key} should have zero autonomous edges!',
          );
        }
      }

      // (f) Undo reverts the entire 1,000-card consolidation cleanly!
      now += 5000;
      final undoRes = engine.undoPatch(
        targetPatchId: 'consolidate-1000',
        newPatchId: 'undo-consolidate-1000',
        clientOpId: 'op-undo-consolidate-1000',
        deviceId: 'desktop-primary',
      );
      expect(undoRes.ok, isTrue);
      expect(store.listCards(includeDeleted: false).length, 1005);
      expect(store.listEdges(includeDeleted: false), isEmpty);
      for (final createdId in applied.report.createdMocIds) {
        expect(store.getCard(createdId), isNull);
      }
    });

    test('findCompatibleExistingMoc matches active MOC while respecting userPinned, tombstones, and isolation', () {
      var now = 30000;
      final store = InMemoryKnowledgeStore();
      final engine = KnowledgeEngine(store, clock: () => now);
      const consolidator = KbConsolidator();

      engine.commitPatch(
        CurationPatch(
          patchId: 'fc-seed',
          clientOpId: 'op-fc-seed',
          baseRev: 0,
          actor: CurationActor.user,
          deviceId: 'desktop',
          ops: const <CurationOp>[
            CurationOp(
              op: 'upsert_folder',
              fields: <String, Object?>{
                'folderId': 'fld-mesh',
                'name': 'Mesh',
                'scope': 'personalMesh',
              },
            ),
            CurationOp(
              op: 'upsert_folder',
              fields: <String, Object?>{
                'folderId': 'fld-iso',
                'name': 'Isolated',
                'scope': 'isolated',
              },
            ),
            CurationOp(
              op: 'upsert_card',
              fields: <String, Object?>{
                'id': 'card-base',
                'folderId': 'fld-mesh',
                'title': 'Base Card',
                'summary': 'Base fact.',
                'topicTags': <String>['sqlite'],
                'anchors': <Object?>[
                  <String, Object?>{'nodeId': 'desktop', 'sessionId': 's-base'},
                ],
              },
            ),
            CurationOp(
              op: 'upsert_card',
              fields: <String, Object?>{
                'id': 'moc-sqlite',
                'folderId': 'fld-mesh',
                'kind': 'moc',
                'title': 'SQLite Hub',
                'summary': '- Base fact [#card-base]',
                'topicTags': <String>['sqlite'],
              },
            ),
          ],
          createdAtMs: now,
        ),
      );

      // 1. Unpinned matching atomic card in same folder finds moc-sqlite immediately.
      final freshCard = KnowledgeCard(
        id: 'card-new',
        folderId: 'fld-mesh',
        title: 'WAL Checkpoint Note',
        summary: 'Use TRUNCATE mode.',
        topicTags: const <String>['sqlite'],
        anchors: const <SourceAnchor>[
          SourceAnchor(nodeId: 'desktop', sessionId: 's-new'),
        ],
        createdAtMs: now,
        updatedAtMs: now,
      );
      expect(
        consolidator.findCompatibleExistingMoc(store, freshCard)?.id,
        'moc-sqlite',
      );

      // 2. userPinned atomic card is never auto-attached.
      expect(
        consolidator.findCompatibleExistingMoc(
          store,
          freshCard.copyWith(userPinned: true),
        ),
        isNull,
      );

      // 3. Isolated card in a different folder never matches a personalMesh MOC.
      expect(
        consolidator.findCompatibleExistingMoc(
          store,
          freshCard.copyWith(folderId: 'fld-iso'),
        ),
        isNull,
      );

      // 4. Deleted belongs_to_moc tombstone prevents re-attaching card-new -> moc-sqlite.
      now += 1000;
      engine.commitPatch(
        CurationPatch(
          patchId: 'fc-attach-and-del',
          clientOpId: 'op-fc-attach-and-del',
          baseRev: store.currentRev,
          actor: CurationActor.user,
          deviceId: 'desktop',
          ops: <CurationOp>[
            CurationOp(op: 'upsert_card', fields: freshCard.toJson()),
            consolidator.buildBelongsToMocEdgeOp(freshCard, 'moc-sqlite', now),
          ],
          createdAtMs: now,
        ),
      );
      // Already attached -> returns null (no duplicate edge).
      expect(consolidator.findCompatibleExistingMoc(store, freshCard), isNull);

      now += 1000;
      engine.commitPatch(
        CurationPatch(
          patchId: 'fc-unlink',
          clientOpId: 'op-fc-unlink',
          baseRev: store.currentRev,
          actor: CurationActor.user,
          deviceId: 'desktop',
          ops: const <CurationOp>[
            CurationOp(
              op: 'delete_edge',
              fields: <String, Object?>{'edgeId': 'edge-moc-card-new--moc-sqlite'},
            ),
          ],
          createdAtMs: now,
        ),
      );
      // Tombstoned -> MUST NOT resurrect.
      expect(consolidator.findCompatibleExistingMoc(store, freshCard), isNull);
    });
  });
}
