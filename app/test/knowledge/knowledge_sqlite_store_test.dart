import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot/knowledge/knowledge_sqlite_store.dart';
import 'package:polyglot_core/polyglot_core.dart';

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
  });
}
