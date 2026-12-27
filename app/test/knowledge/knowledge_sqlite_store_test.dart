import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot/knowledge/knowledge_sqlite_store.dart';
import 'package:polyglot_core/polyglot_core.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  group('KnowledgeSqliteStore', () {
    late Directory tempDir;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('polyglot_kb_store_test_');
    });

    tearDown(() {
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    });

    test('persists full taxonomy & card state across close/reopen', () {
      final dbPath = p.join(tempDir.path, 'polyglot_knowledge.db');
      var nowMs = 1766800000000;
      final store = KnowledgeSqliteStore.open(
        dbPath,
        authorityNodeId: 'desktop-home',
        hubServerId: 'hub.example.com',
        userId: 'usr-alice',
      );
      final engine = KnowledgeEngine(store, clock: () => nowMs);

      final r1 = engine.commitPatch(
        CurationPatch(
          patchId: 'p-1',
          clientOpId: 'op-1',
          baseRev: 0,
          actor: CurationActor.user,
          deviceId: 'desktop-home',
          ops: const <CurationOp>[
            CurationOp(
              op: 'upsert_folder',
              fields: <String, Object?>{
                'folderId': 'fld-tennis',
                'name': 'Tennis & Fitness',
                'icon': 'sports_tennis',
                'colorToken': 'amber',
                'scope': 'personalMesh',
                'retention': 'active',
                'autoFile': true,
                'radarEligible': true,
                'anchorTags': <String>['tennis', 'fitness'],
                'userPinned': true,
              },
            ),
            CurationOp(
              op: 'file_session',
              fields: <String, Object?>{
                'anchor': <String, Object?>{
                  'nodeId': 'desktop-home',
                  'sessionId': 'sess-101',
                },
                'folderId': 'fld-tennis',
                'tags': <String>['#Tennis', 'gear'],
                'digestSummary': 'Compared string tension 52lbs vs 55lbs.',
                'userPinned': true,
              },
            ),
            CurationOp(
              op: 'upsert_card',
              fields: <String, Object?>{
                'id': 'card-1',
                'folderId': 'fld-tennis',
                'title': 'String Tension Preference',
                'summary': '52lbs poly gives better spin with less elbow fatigue.',
                'entities': <String>['52lbs', 'RPM Blast'],
                'topicTags': <String>['tennis'],
                'anchors': <Map<String, Object?>>[
                  <String, Object?>{
                    'nodeId': 'desktop-home',
                    'sessionId': 'sess-101',
                    'entryId': 'entry-42',
                  },
                ],
                'userPinned': true,
              },
            ),
            CurationOp(
              op: 'upsert_edge',
              fields: <String, Object?>{
                'id': 'edge-1',
                'fromId': 'card-1',
                'toId': 'moc-tennis',
                'kind': 'belongs_to_moc',
              },
            ),
          ],
          createdAtMs: nowMs,
        ),
      );
      expect(r1.ok, isTrue);
      expect(r1.rev, 1);

      nowMs += 5000;
      final r2 = engine.commitPatch(
        CurationPatch(
          patchId: 'p-2',
          clientOpId: 'op-2',
          baseRev: 1,
          actor: CurationActor.agent,
          deviceId: 'desktop-home',
          ops: const <CurationOp>[
            CurationOp(
              op: 'merge_tag_alias',
              fields: <String, Object?>{
                'aliasNormalized': 'racket-gear',
                'canonicalTagId': 'tag-gear',
                'reason': 'synonym_merge',
              },
            ),
          ],
          createdAtMs: nowMs,
        ),
      );
      expect(r2.ok, isTrue);
      expect(r2.rev, 2);

      store.writeCompactionCounters(
        const CompactionCounters(newlyTaggedSessions: 7, newTags: 3),
      );
      store.dispose();
      expect(store.isClosed, isTrue);
      // Idempotent close/dispose.
      store.close();
      expect(() => store.listFolders(), throwsStateError);

      // Reopen from disk and verify exact state durability.
      final reopened = KnowledgeSqliteStore.open(
        dbPath,
        hubServerId: 'hub.example.com',
        userId: 'usr-alice',
      );
      addTearDown(reopened.dispose);

      expect(reopened.authorityNodeId, 'desktop-home');
      expect(reopened.currentRev, 2);
      expect(reopened.listFolders(), hasLength(1));
      final folder = reopened.getFolder('fld-tennis')!;
      expect(folder.name, 'Tennis & Fitness');
      expect(folder.policy.scope, FolderScope.personalMesh);
      expect(folder.policy.radarEligible, isTrue);
      expect(folder.userPinned, isTrue);
      expect(folder.anchorTags, containsAll(<String>['tag-tennis', 'tag-fitness']));

      final overlay = reopened.getOverlay('desktop-home::sess-101')!;
      expect(overlay.folderId, 'fld-tennis');
      expect(overlay.topicTags, containsAll(<String>['tag-tennis', 'tag-gear']));
      expect(overlay.digestSummary, 'Compared string tension 52lbs vs 55lbs.');
      expect(overlay.userPinned, isTrue);

      expect(reopened.getAlias('racket-gear')?.canonicalTagId, 'tag-gear');
      expect(reopened.getCard('card-1')?.entities, <String>['52lbs', 'RPM Blast']);
      expect(reopened.getEdge('edge-1')?.kind, KnowledgeEdgeKind.belongsToMoc);
      expect(reopened.listPatchesAfter(0), hasLength(2));
      expect(reopened.getUndoSnapshot('p-1'), isNotNull);

      final counters = reopened.readCompactionCounters();
      expect(counters.newlyTaggedSessions, 7);
      expect(counters.newTags, 3);
    });

    test('enforces UNIQUE(client_op_id) idempotency and undo snapshot restore', () {
      final dbPath = p.join(tempDir.path, 'polyglot_knowledge.db');
      final store = KnowledgeSqliteStore.open(
        dbPath,
        authorityNodeId: 'desktop-1',
      );
      addTearDown(store.dispose);
      final engine = KnowledgeEngine(store, clock: () => 1766800001000);

      final patch = CurationPatch(
        patchId: 'patch-a',
        clientOpId: 'client-op-unique-1',
        baseRev: 0,
        actor: CurationActor.user,
        deviceId: 'desktop-1',
        ops: const <CurationOp>[
          CurationOp(
            op: 'upsert_folder',
            fields: <String, Object?>{
              'folderId': 'fld-a',
              'name': 'Travel',
              'scope': 'personalMesh',
              'radarEligible': true,
            },
          ),
        ],
        createdAtMs: 1766800001000,
      );

      final first = engine.commitPatch(patch);
      expect(first.ok, isTrue);
      expect(first.duplicate, isFalse);
      expect(first.rev, 1);

      // Re-committing same clientOpId is idempotent and does not advance rev.
      final retry = engine.commitPatch(patch);
      expect(retry.ok, isTrue);
      expect(retry.duplicate, isTrue);
      expect(retry.rev, 1);
      expect(store.currentRev, 1);

      // Direct duplicate SQLite insert is rejected by UNIQUE(client_op_id).
      expect(
        () => store.recordCommittedPatch(
          CurationPatch(
            patchId: 'patch-collision',
            clientOpId: 'client-op-unique-1',
            rev: 2,
            baseRev: 1,
            actor: CurationActor.user,
            deviceId: 'desktop-1',
            ops: const <CurationOp>[],
            createdAtMs: 1766800002000,
          ),
          undoBeforeSnapshot: store.exportSnapshot(generatedAtMs: 1766800002000),
        ),
        throwsA(isA<Exception>()),
      );

      // Undo restores state before patch-a while advancing rev monotonically to 2.
      final undo = engine.undoPatch(
        targetPatchId: 'patch-a',
        newPatchId: 'patch-undo-a',
        clientOpId: 'op-undo-a',
        deviceId: 'desktop-1',
      );
      expect(undo.ok, isTrue);
      expect(undo.rev, 2);
      expect(store.getFolder('fld-a'), isNull);
      expect(store.listPatchesAfter(0), hasLength(2));
    });

    test('persists FIFO sync outbox across reopen with clientOpId dedupe', () {
      final dbPath = p.join(tempDir.path, 'outbox.db');
      final store = KnowledgeSqliteStore.open(dbPath);

      final p1 = CurationPatch(
        patchId: 'out-1',
        clientOpId: 'op-out-1',
        baseRev: 0,
        actor: CurationActor.agent,
        deviceId: 'pda-1',
        ops: const <CurationOp>[
          CurationOp(op: 'upsert_tag', fields: <String, Object?>{'name': 'coffee'}),
        ],
        createdAtMs: 1000,
      );
      final p2 = CurationPatch(
        patchId: 'out-2',
        clientOpId: 'op-out-2',
        baseRev: 0,
        actor: CurationActor.agent,
        deviceId: 'pda-1',
        ops: const <CurationOp>[
          CurationOp(op: 'upsert_tag', fields: <String, Object?>{'name': 'music'}),
        ],
        createdAtMs: 2000,
      );

      store.enqueueOutbox(p1);
      store.enqueueOutbox(p1); // duplicate clientOpId ignored
      store.enqueueOutbox(p2);
      expect(store.peekOutbox().map((e) => e.clientOpId), <String>[
        'op-out-1',
        'op-out-2',
      ]);
      store.dispose();

      final reopened = KnowledgeSqliteStore.open(dbPath);
      addTearDown(reopened.dispose);
      expect(reopened.peekOutbox().map((e) => e.clientOpId), <String>[
        'op-out-1',
        'op-out-2',
      ]);

      reopened.ackOutbox('op-out-1');
      expect(reopened.peekOutbox().map((e) => e.clientOpId), <String>[
        'op-out-2',
      ]);
    });

    test('partitions databases cleanly by (hubServerId, userId) tenant', () {
      final tenantA = KnowledgeSqliteStore.openForTenant(
        baseDir: tempDir.path,
        hubServerId: 'https://hub.example.com',
        userId: 'user-a',
      );
      final tenantB = KnowledgeSqliteStore.openForTenant(
        baseDir: tempDir.path,
        hubServerId: 'https://hub.example.com',
        userId: 'user-b',
      );
      addTearDown(() {
        tenantA.dispose();
        tenantB.dispose();
      });

      expect(tenantA.path, isNot(equals(tenantB.path)));
      tenantA.upsertFolder(
        const TopicFolder(
          id: 'fld-secret-a',
          name: 'Alice Private',
          policy: FolderPolicy(scope: FolderScope.personalMesh, radarEligible: true),
          createdAtMs: 100,
          updatedAtMs: 100,
        ),
      );
      expect(tenantA.listFolders(), hasLength(1));
      expect(tenantB.listFolders(), isEmpty);
    });

    test('rolls back SQLite transaction atomically on mid-transaction failure and supports indexed SQL queries', () {
      final dbPath = p.join(tempDir.path, 'atomic_queries.db');
      final store = KnowledgeSqliteStore.open(
        dbPath,
        authorityNodeId: 'desktop-atomic',
      );
      addTearDown(store.dispose);

      // 1. Atomic rollback restores both SQLite rows and cached currentRev.
      expect(store.currentRev, 0);
      expect(
        () => store.runInTransaction(() {
          store.upsertFolder(
            const TopicFolder(
              id: 'fld-must-rollback',
              name: 'Transient Folder',
              policy: FolderPolicy(
                scope: FolderScope.personalMesh,
                radarEligible: true,
              ),
              createdAtMs: 100,
              updatedAtMs: 100,
            ),
          );
          store.recordCommittedPatch(
            CurationPatch(
              patchId: 'patch-rollback-1',
              clientOpId: 'op-rollback-1',
              rev: 1,
              baseRev: 0,
              actor: CurationActor.user,
              deviceId: 'desktop-atomic',
              ops: const <CurationOp>[],
              createdAtMs: 100,
            ),
            undoBeforeSnapshot: store.exportSnapshot(generatedAtMs: 100),
          );
          expect(store.currentRev, 1);
          throw StateError('simulated_mid_patch_failure');
        }),
        throwsStateError,
      );
      expect(store.getFolder('fld-must-rollback'), isNull);
      expect(store.findPatchByClientOpId('op-rollback-1'), isNull);
      expect(store.currentRev, 0);

      // 2. Indexed SQL query helpers & count helpers avoid full hydration.
      final engine = KnowledgeEngine(store, clock: () => 1766800005000);
      final commit = engine.commitPatch(
        CurationPatch(
          patchId: 'p-q-1',
          clientOpId: 'op-q-1',
          baseRev: 0,
          actor: CurationActor.user,
          deviceId: 'desktop-atomic',
          ops: const <CurationOp>[
            CurationOp(
              op: 'upsert_folder',
              fields: <String, Object?>{
                'folderId': 'fld-mesh',
                'name': 'Mesh Topic',
                'scope': 'personalMesh',
                'radarEligible': true,
              },
            ),
            CurationOp(
              op: 'upsert_folder',
              fields: <String, Object?>{
                'folderId': 'fld-iso',
                'name': 'Isolated Topic',
                'scope': 'isolated',
                'radarEligible': false,
              },
            ),
            CurationOp(
              op: 'file_session',
              fields: <String, Object?>{
                'anchor': <String, Object?>{
                  'nodeId': 'desktop-atomic',
                  'sessionId': 'sess-mesh-1',
                },
                'folderId': 'fld-mesh',
                'tags': <String>['radar-tag'],
                'digestSummary': 'Eligible mesh summary',
              },
            ),
            CurationOp(
              op: 'file_session',
              fields: <String, Object?>{
                'anchor': <String, Object?>{
                  'nodeId': 'desktop-atomic',
                  'sessionId': 'sess-iso-1',
                },
                'folderId': 'fld-iso',
                'tags': <String>['secret-tag'],
                'digestSummary': 'Isolated summary must not appear in radar',
              },
            ),
          ],
          createdAtMs: 1766800005000,
        ),
      );
      expect(commit.ok, isTrue);

      expect(store.countActiveFolders(), 2);
      expect(store.countActiveTags(), 2);
      expect(store.hasActiveCards(), isFalse);
      expect(
        store.getOverlayBySessionId('sess-mesh-1')?.folderId,
        'fld-mesh',
      );
      expect(
        store.queryOverlaysFiltered(folderId: 'fld-mesh', limit: 10).map(
          (o) => o.anchor.sessionId,
        ),
        <String>['sess-mesh-1'],
      );
      expect(
        store
            .listRadarOverlays(
              eligibleFolderIds: const <String>{'fld-mesh'},
              limit: 10,
            )
            .map((o) => o.anchor.sessionId),
        <String>['sess-mesh-1'],
      );

      // Adding an active card flips hasActiveCards() to true.
      store.upsertCard(
        const KnowledgeCard(
          id: 'card-active-1',
          title: 'Active Card',
          summary: 'Summary',
          anchors: <SourceAnchor>[
            SourceAnchor(nodeId: 'desktop-atomic', sessionId: 'sess-mesh-1'),
          ],
          createdAtMs: 1766800006000,
          updatedAtMs: 1766800006000,
        ),
      );
      expect(store.hasActiveCards(), isTrue);
    });

    test(
      'migrates a Stage 1 polyglot_knowledge.db cleanly into Stage 2 FTS5 + kb_card_anchors + nullable embeddings',
      () {
        final dbPath = p.join(tempDir.path, 'stage1_upgrade.db');
        // Construct a raw Stage 1 database lacking Stage 2 columns/tables.
        final rawDb = sqlite3.open(dbPath);
        rawDb.execute('''
          CREATE TABLE kb_meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);
          INSERT INTO kb_meta(key, value) VALUES
            ('schema_version', '1'),
            ('authority_node_id', 'desktop-legacy'),
            ('current_rev', '3');
          CREATE TABLE kb_cards (
            id TEXT PRIMARY KEY,
            folder_id TEXT,
            title TEXT NOT NULL,
            summary TEXT NOT NULL,
            entities_json TEXT NOT NULL,
            topic_tags_json TEXT NOT NULL,
            anchors_json TEXT NOT NULL,
            scope TEXT,
            user_pinned INTEGER NOT NULL DEFAULT 0,
            created_at_ms INTEGER NOT NULL,
            updated_at_ms INTEGER NOT NULL,
            deleted_at_ms INTEGER
          );
          INSERT INTO kb_cards VALUES (
            'card-legacy-1',
            'fld-legacy',
            '手冲咖啡研磨参数',
            'V60 93C water temperature with Ethiopian beans.',
            '["V60","手冲咖啡","93C"]',
            '["tag-coffee"]',
            '[{"nodeId":"desktop-legacy","sessionId":"sess-legacy-1","entryId":"e-1"}]',
            'home',
            1,
            1766800000000,
            1766800000000,
            NULL
          );
        ''');
        rawDb.close();

        // Open with Stage 2 KnowledgeSqliteStore -> additive migration + backfill.
        final store = KnowledgeSqliteStore.open(dbPath);
        addTearDown(store.dispose);

        expect(store.authorityNodeId, 'desktop-legacy');
        expect(store.currentRev, 3);

        final migrated = store.getCard('card-legacy-1')!;
        expect(migrated.kind, KnowledgeCardKind.atomic);
        expect(migrated.embeddingModel, isNull);
        expect(store.getCardEmbeddingBlob('card-legacy-1'), isNull);

        // Backfilled kb_cards_fts supports both English and CJK substring hits.
        expect(
          store.searchCards('Ethiopian').map((c) => c.id),
          <String>['card-legacy-1'],
        );
        expect(
          store.searchCards('咖啡').map((c) => c.id),
          <String>['card-legacy-1'],
        );

        // Backfilled kb_card_anchors supports O(log N) session anchor lookup.
        expect(
          store.listCardsBySessionAnchor('sess-legacy-1').map((c) => c.id),
          <String>['card-legacy-1'],
        );

        // Optional local embedding blob persists across close/reopen.
        final fakeBlob = Uint8List.fromList(<int>[1, 2, 3, 4, 5, 6, 7, 8]);
        store.setCardEmbedding(
          'card-legacy-1',
          modelId: 'local-bge-micro',
          blob: fakeBlob,
        );
        store.dispose();

        final reopened = KnowledgeSqliteStore.open(dbPath);
        addTearDown(reopened.dispose);
        expect(reopened.getCard('card-legacy-1')?.embeddingModel, 'local-bge-micro');
        expect(reopened.getCardEmbeddingBlob('card-legacy-1'), equals(fakeBlob));
      },
    );

    test(
      'sanitizes hostile FTS5 queries safely and preserves FTS5/anchor parity across rollback, snapshot restore, and undoPatch',
      () {
        final dbPath = p.join(tempDir.path, 'fts_parity.db');
        final store = KnowledgeSqliteStore.open(
          dbPath,
          authorityNodeId: 'desktop-fts',
        );
        addTearDown(store.dispose);
        final engine = KnowledgeEngine(store, clock: () => 1766800001000);

        final commit = engine.commitPatch(
          CurationPatch(
            patchId: 'p-fts-1',
            clientOpId: 'op-fts-1',
            baseRev: 0,
            actor: CurationActor.user,
            deviceId: 'desktop-fts',
            ops: const <CurationOp>[
              CurationOp(
                op: 'upsert_card',
                fields: <String, Object?>{
                  'id': 'card-cjk-1',
                  'folderId': 'fld-notes',
                  'title': '星夜天文摄影笔记',
                  'summary': 'Sony FE 24mm f/1.4 GM at ISO 1600, 13s exposure.',
                  'entities': <String>['FE 24mm', 'ISO 1600', '天文摄影'],
                  'topicTags': <String>['astronomy'],
                  'anchors': <Map<String, Object?>>[
                    <String, Object?>{
                      'nodeId': 'desktop-fts',
                      'sessionId': 'sess-astro-1',
                      'entryId': 'e-9',
                    },
                  ],
                  'scope': 'night-sky',
                },
              ),
              CurationOp(
                op: 'upsert_edge',
                fields: <String, Object?>{
                  'id': 'edge-in-1',
                  'fromId': 'card-other',
                  'toId': 'card-cjk-1',
                  'kind': 'related_to',
                },
              ),
            ],
            createdAtMs: 1766800001000,
          ),
        );
        expect(commit.ok, isTrue);

        // Hostile FTS5 inputs must never throw SqliteException.
        const hostileQueries = <String>[
          '"unbalanced quote',
          'NOT OR AND NEAR/5',
          'title:foo -bar * (baz) ^10',
          '!!! ??? ::: /// --- ***',
          'C++ / C# "24mm" -ISO* (GM)',
          '天文',
          '摄影',
          '星夜天文摄影',
        ];
        for (final q in hostileQueries) {
          expect(
            () => store.searchCards(q),
            returnsNormally,
            reason: 'FTS5 threw on hostile query: $q',
          );
        }
        expect(
          store.searchCards('"24mm" -NOT*').map((c) => c.id),
          <String>['card-cjk-1'],
        );
        expect(
          store.searchCards('天文').map((c) => c.id),
          <String>['card-cjk-1'],
        );
        expect(
          store.listEdgesForCard('card-cjk-1').map((e) => e.id),
          <String>['edge-in-1'],
        );

        // Transaction rollback must also roll back kb_cards_fts and kb_card_anchors.
        expect(
          () => store.runInTransaction(() {
            store.upsertCard(
              const KnowledgeCard(
                id: 'card-transient',
                title: 'Transient Quantum Flux',
                summary: 'Should disappear completely on rollback.',
                entities: <String>['QuantumFluxToken'],
                anchors: <SourceAnchor>[
                  SourceAnchor(
                    nodeId: 'desktop-fts',
                    sessionId: 'sess-rollback',
                  ),
                ],
                createdAtMs: 1766800002000,
                updatedAtMs: 1766800002000,
              ),
            );
            expect(
              store.searchCards('QuantumFluxToken'),
              hasLength(1),
            );
            throw StateError('abort_fts_tx');
          }),
          throwsStateError,
        );
        expect(store.searchCards('QuantumFluxToken'), isEmpty);
        expect(store.listCardsBySessionAnchor('sess-rollback'), isEmpty);

        // Snapshot export + replaceFromSnapshot rebuilds FTS5 & kb_card_anchors cleanly.
        final snapshot = store.exportSnapshot(generatedAtMs: 1766800003000);
        final mirror = KnowledgeSqliteStore.inMemory(authorityNodeId: 'mirror');
        addTearDown(mirror.dispose);
        mirror.replaceFromSnapshot(snapshot);
        expect(
          mirror.searchCards('天文').map((c) => c.id),
          <String>['card-cjk-1'],
        );
        expect(
          mirror.listCardsBySessionAnchor('sess-astro-1').map((c) => c.id),
          <String>['card-cjk-1'],
        );
        expect(
          mirror.listEdgesForCard('card-cjk-1').map((e) => e.id),
          <String>['edge-in-1'],
        );

        // undoPatch clears FTS5 and kb_card_anchors for the reverted card.
        final undo = engine.undoPatch(
          targetPatchId: 'p-fts-1',
          newPatchId: 'p-fts-undo',
          clientOpId: 'op-fts-undo',
          deviceId: 'desktop-fts',
        );
        expect(undo.ok, isTrue);
        expect(store.searchCards('24mm'), isEmpty);
        expect(store.searchCards('天文'), isEmpty);
        expect(store.listCardsBySessionAnchor('sess-astro-1'), isEmpty);
        expect(store.listEdgesForCard('card-cjk-1'), isEmpty);
      },
    );

    test(
      'benchmarks FTS5 searchCards under 5ms median latency across 1,000 cards with filters',
      () {
        final store = KnowledgeSqliteStore.inMemory(
          authorityNodeId: 'desktop-bench',
        );
        addTearDown(store.dispose);

        store.runInTransaction(() {
          for (var i = 0; i < 1000; i++) {
            final isTarget = i % 50 == 0;
            final folderId = i.isEven ? 'fld-even' : 'fld-odd';
            store.upsertCard(
              KnowledgeCard(
                id: 'card-bench-$i',
                folderId: folderId,
                kind: i % 100 == 0
                    ? KnowledgeCardKind.moc
                    : KnowledgeCardKind.atomic,
                title: isTarget
                    ? 'Acoustic Crossover Calibration #$i'
                    : 'General Knowledge Entry #$i',
                summary: isTarget
                    ? 'Subwoofer 80Hz phase alignment and room mode EQ notes for desk setup.'
                    : 'Routine project note number $i covering everyday workflow topics.',
                entities: isTarget
                    ? const <String>['80Hz', 'Subwoofer', 'DSP-EQ']
                    : <String>['Note-$i'],
                topicTags: isTarget
                    ? const <String>['tag-acoustics', 'tag-audio']
                    : const <String>['tag-general'],
                anchors: <SourceAnchor>[
                  SourceAnchor(
                    nodeId: 'desktop-bench',
                    sessionId: 'sess-bench-${i % 100}',
                  ),
                ],
                scope: isTarget ? 'studio-2.1' : 'general',
                createdAtMs: 1766800000000 + i,
                updatedAtMs: 1766800000000 + i,
              ),
            );
          }
        });

        expect(store.countActiveCards(), 1000);

        // Warm up SQLite prepared statement cache & page cache.
        final warmup = store.searchCards(
          'Subwoofer 80Hz',
          folderId: 'fld-even',
          tagId: 'tag-acoustics',
          scope: 'studio-2.1',
          limit: 10,
        );
        expect(warmup, isNotEmpty);
        expect(warmup.length, lessThanOrEqualTo(10));
        expect(
          warmup.every(
            (c) => c.folderId == 'fld-even' && c.scope == 'studio-2.1',
          ),
          isTrue,
        );

        final samplesUs = <int>[];
        for (var run = 0; run < 15; run++) {
          final sw = Stopwatch()..start();
          final hits = store.searchCards(
            'Subwoofer 80Hz',
            folderId: 'fld-even',
            tagId: 'tag-acoustics',
            scope: 'studio-2.1',
            limit: 10,
          );
          sw.stop();
          expect(hits, isNotEmpty);
          samplesUs.add(sw.elapsedMicroseconds);
        }
        samplesUs.sort();
        final medianUs = samplesUs[samplesUs.length ~/ 2];
        expect(
          medianUs,
          lessThan(5000),
          reason:
              'Expected 1,000-card FTS5 median query latency < 5ms, got ${(medianUs / 1000).toStringAsFixed(2)}ms (samplesUs=$samplesUs)',
        );
      },
    );

    test(
      'pushes tag, archive, and isolation filters before LIMIT (no post-LIMIT truncation, no full scan) and invalidates stale embedding_blob on text edit',
      () {
        final store = KnowledgeSqliteStore.inMemory(
          authorityNodeId: 'desktop-sql-policy',
        );
        addTearDown(store.dispose);

        store.upsertFolder(
          const TopicFolder(
            id: 'fld-mesh',
            name: 'Mesh',
            policy: FolderPolicy(scope: FolderScope.personalMesh),
            createdAtMs: 100,
            updatedAtMs: 100,
          ),
        );
        store.upsertFolder(
          const TopicFolder(
            id: 'fld-iso',
            name: 'Isolated',
            policy: FolderPolicy(scope: FolderScope.isolated),
            createdAtMs: 100,
            updatedAtMs: 100,
          ),
        );
        store.upsertFolder(
          const TopicFolder(
            id: 'fld-archived',
            name: 'Archived',
            policy: FolderPolicy(
              scope: FolderScope.personalMesh,
              retention: RetentionState.archived,
            ),
            createdAtMs: 100,
            updatedAtMs: 100,
            archivedAtMs: 200,
          ),
        );

        store.runInTransaction(() {
          // Seed 80 high-scoring isolated cards matching "SQLite".
          for (var i = 0; i < 80; i++) {
            store.upsertCard(
              KnowledgeCard(
                id: 'card-iso-$i',
                folderId: 'fld-iso',
                title: 'SQLite SQLite Isolated #$i',
                summary: 'SQLite isolated entry #$i.',
                topicTags: const <String>['tag-db'],
                anchors: const <SourceAnchor>[
                  SourceAnchor(nodeId: 'desktop-sql-policy', sessionId: 's-iso'),
                ],
                createdAtMs: 1000 + i,
                updatedAtMs: 1000 + i,
              ),
            );
          }
          // Seed 1 active personalMesh card matching "SQLite" + tag-perf.
          store.upsertCard(
            const KnowledgeCard(
              id: 'card-mesh-needle',
              folderId: 'fld-mesh',
              title: 'SQLite Needle',
              summary: 'Active personalMesh match.',
              topicTags: <String>['tag-db', 'tag-perf'],
              anchors: <SourceAnchor>[
                SourceAnchor(nodeId: 'desktop-sql-policy', sessionId: 's-mesh'),
              ],
              createdAtMs: 500,
              updatedAtMs: 500,
            ),
          );
          // Seed 1 archived-folder card and 1 soft-deleted tombstone matching "SQLite".
          store.upsertCard(
            const KnowledgeCard(
              id: 'card-in-archived-folder',
              folderId: 'fld-archived',
              title: 'SQLite Archived Folder',
              summary: 'Inside archived folder.',
              topicTags: <String>['tag-db'],
              anchors: <SourceAnchor>[
                SourceAnchor(nodeId: 'desktop-sql-policy', sessionId: 's-arch'),
              ],
              createdAtMs: 600,
              updatedAtMs: 600,
            ),
          );
          store.upsertCard(
            const KnowledgeCard(
              id: 'card-soft-deleted',
              folderId: 'fld-mesh',
              title: 'SQLite Soft Deleted',
              summary: 'Tombstone card.',
              topicTags: <String>['tag-db'],
              anchors: <SourceAnchor>[
                SourceAnchor(nodeId: 'desktop-sql-policy', sessionId: 's-del'),
              ],
              createdAtMs: 700,
              updatedAtMs: 700,
              deletedAtMs: 800,
            ),
          );
        });

        // 80 isolated cards MUST NOT crowd out card-mesh-needle when excludeIsolatedFolders=true.
        final meshHits = store.searchCardsWithPolicy(
          query: 'SQLite',
          requiredTags: const <String>['tag-db', 'tag-perf'],
          includeArchived: false,
          excludeIsolatedFolders: true,
          limit: 5,
        );
        expect(meshHits.map((c) => c.id), <String>['card-mesh-needle']);

        // includeArchived=true finds active + archived-folder + soft-deleted in one bounded query.
        final archivedHits = store.searchCardsWithPolicy(
          query: 'SQLite',
          includeArchived: true,
          excludeIsolatedFolders: true,
          limit: 10,
        );
        expect(
          archivedHits.map((c) => c.id),
          containsAll(<String>[
            'card-mesh-needle',
            'card-in-archived-folder',
            'card-soft-deleted',
          ]),
        );
        expect(
          archivedHits.any((c) => c.id.startsWith('card-iso-')),
          isFalse,
        );

        // Editing card text clears stale embedding_blob even if embeddingModel stays identical.
        store.setCardEmbedding(
          'card-mesh-needle',
          modelId: 'local-embed-v1',
          blob: Uint8List.fromList(<int>[9, 8, 7, 6]),
        );
        expect(store.getCardEmbeddingBlob('card-mesh-needle'), isNotNull);
        final original = store.getCard('card-mesh-needle')!;
        store.upsertCard(
          original.copyWith(
            summary: 'Updated text invalidating old vector.',
            updatedAtMs: 2000,
          ),
        );
        expect(store.getCardEmbeddingBlob('card-mesh-needle'), isNull);
      },
    );
  });
}
