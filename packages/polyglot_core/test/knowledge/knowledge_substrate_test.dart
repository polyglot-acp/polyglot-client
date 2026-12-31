import 'dart:convert';
import 'dart:io';

import 'package:polyglot_core/polyglot_core.dart';
import 'package:test/test.dart';

class _InMemorySyncBridge implements KnowledgeSyncPort {
  _InMemorySyncBridge(this.primaryEngine, {this.pageLimit = 200});

  final KnowledgeEngine primaryEngine;
  final int pageLimit;
  bool forceSnapshot = false;
  int fetchPatchesCalls = 0;
  int fetchSnapshotCalls = 0;

  @override
  Future<KnowledgeCommitResult> commitPatch({
    required String authorityNodeId,
    required CurationPatch patch,
  }) async {
    return primaryEngine.commitPatch(patch);
  }

  @override
  Future<({int currentRev, List<CurationPatch> patches, bool requiresSnapshot})>
      fetchPatches({
    required String authorityNodeId,
    required int afterRev,
    int limit = 200,
  }) async {
    fetchPatchesCalls++;
    if (forceSnapshot) {
      return (
        currentRev: primaryEngine.store.currentRev,
        patches: const <CurationPatch>[],
        requiresSnapshot: true,
      );
    }
    final effectiveLimit = limit < pageLimit ? limit : pageLimit;
    final patches =
        primaryEngine.store.listPatchesAfter(afterRev, limit: effectiveLimit);
    return (
      currentRev: primaryEngine.store.currentRev,
      patches: patches,
      requiresSnapshot: false,
    );
  }

  @override
  Future<KnowledgeSnapshot> fetchSnapshot({
    required String authorityNodeId,
    bool includePruned = false,
    bool includeArchived = false,
  }) async {
    fetchSnapshotCalls++;
    return primaryEngine.store.exportSnapshot(
      generatedAtMs: 1798344600000,
    );
  }
}

void main() {
  group('ADR 0016 Unified Knowledge Substrate (N1)', () {
    test('golden wire models round-trip cleanly with knowledge-v1 schema shape', () {
      final rawSnapshot = <String, Object?>{
        'schemaVersion': 1,
        'rev': 7,
        'authorityNodeId': 'dev_desktop_home',
        'folders': <Object?>[
          <String, Object?>{
            'id': 'fld-sports-tt',
            'name': 'Sports & Table Tennis',
            'icon': 'sports_tennis',
            'colorToken': 'amber',
            'policy': <String, Object?>{
              'scope': 'personalMesh',
              'retention': 'active',
              'autoFile': true,
              'radarEligible': true,
            },
            'anchorTags': <Object?>['tag-table-tennis', 'tag-eatt'],
            'userPinned': true,
            'sortOrder': 1,
            'createdAtMs': 1798300000000,
            'updatedAtMs': 1798344000000,
            'archivedAtMs': null,
          },
        ],
        'tags': <Object?>[
          <String, Object?>{
            'id': 'tag-table-tennis',
            'canonicalName': 'table-tennis',
            'usageCount': 4,
            'lastUsedAtMs': 1798344000000,
            'status': 'active',
          },
        ],
        'aliases': <Object?>[
          <String, Object?>{
            'aliasNormalized': 'pingpong',
            'canonicalTagId': 'tag-table-tennis',
            'createdAtMs': 1798340000000,
            'reason': 'synonym_compaction',
          },
        ],
        'overlays': <Object?>[
          <String, Object?>{
            'anchor': <String, Object?>{
              'nodeId': 'dev_pda_android',
              'sessionId': 'sess_bca13bde1ae0e133',
              'entryId': null,
            },
            'folderId': 'fld-sports-tt',
            'topicTags': <Object?>['tag-table-tennis'],
            'digestSummary':
                'Picked 87.7g Fan A blade (D09C + Rozena) and booked EATT 1v1 trial.',
            'userPinned': false,
            'updatedBy': 'agent',
            'updatedAtMs': 1798344000000,
          },
        ],
        'cards': <Object?>[
          <String, Object?>{
            'id': 'card-tt-setup-1',
            'folderId': 'fld-sports-tt',
            'title': 'Butterfly Fan A Racket Setup & Care',
            'summary':
                '87.7g Fan A with D09C forehand and Rozena backhand; clean with 75810 foam.',
            'entities': <Object?>['Fan A', '87.7g', 'D09C', 'Rozena'],
            'topicTags': <Object?>['tag-table-tennis'],
            'anchors': <Object?>[
              <String, Object?>{
                'nodeId': 'dev_pda_android',
                'sessionId': 'sess_bca13bde1ae0e133',
                'entryId': 'msg_308',
              },
            ],
            'scope': 'personal',
            'userPinned': false,
            'createdAtMs': 1798344100000,
            'updatedAtMs': 1798344100000,
            'deletedAtMs': null,
          },
        ],
        'edges': <Object?>[],
        'generatedAtMs': 1798344600000,
      };

      final parsed = KnowledgeSnapshot.fromJson(rawSnapshot);
      expect(parsed.toJson(), equals(rawSnapshot));
      expect(parsed.folders.single.policy.allowsRadarSharing, isTrue);
      expect(parsed.cards.single.anchors.single.entryId, 'msg_308');
    });

    test('tag normalization, alias folding, cycle safety, and max-5 guardrail', () {
      expect(normalizeTagName('  ##Table_Tennis / Club '), 'table-tennis-club');
      expect(canonicalTagIdFor('#PingPong'), 'tag-pingpong');

      final resolver = AliasResolver(
        tags: <TagEntry>[
          const TagEntry(
            id: 'tag-table-tennis',
            canonicalName: 'table-tennis',
            usageCount: 3,
            lastUsedAtMs: 1000,
          ),
        ],
        aliases: const <TagAlias>[
          TagAlias(
            aliasNormalized: 'pingpong',
            canonicalTagId: 'tag-table-tennis',
            createdAtMs: 1000,
          ),
          TagAlias(
            aliasNormalized: 'tt',
            canonicalTagId: 'tag-pingpong',
            createdAtMs: 1000,
          ),
          // Intentional cycle to verify cycle protection never loops infinitely.
          TagAlias(
            aliasNormalized: 'loop-a',
            canonicalTagId: 'tag-loop-b',
            createdAtMs: 1000,
          ),
          TagAlias(
            aliasNormalized: 'loop-b',
            canonicalTagId: 'tag-loop-a',
            createdAtMs: 1000,
          ),
        ],
      );

      expect(resolver.resolveToCanonicalTagId('TT'), 'tag-table-tennis');
      expect(resolver.resolveToCanonicalTagId('#pingpong'), 'tag-table-tennis');
      expect(resolver.resolveToCanonicalTagId('loop-a'), isNotEmpty);

      final capped = resolver.resolveAndCap(<String>[
        'tt',
        'pingpong',
        'table-tennis',
        'a',
        'b',
        'c',
        'd',
        'e',
        'f',
      ]);
      expect(capped.length, KnowledgeGuardrails.maxTagsPerItem);
      expect(capped.first, 'tag-table-tennis');
    });

    test('5-rule sync: idempotency, commutative tag merge, userPinned precedence, CAS, and undo', () {
      var now = 1798344000000;
      final store = InMemoryKnowledgeStore(authorityNodeId: 'desktop-home');
      final engine = KnowledgeEngine(store, clock: () => now);

      // 1. User creates folder and pins session into it.
      final res1 = engine.commitPatch(
        CurationPatch(
          patchId: 'p1',
          clientOpId: 'op-1',
          baseRev: 0,
          actor: CurationActor.user,
          deviceId: 'desktop-home',
          ops: const <CurationOp>[
            CurationOp(
              op: 'upsert_folder',
              fields: <String, Object?>{
                'folderId': 'fld-sports',
                'name': 'Table Tennis',
                'scope': 'personalMesh',
                'radarEligible': true,
                'userPinned': true,
              },
            ),
            CurationOp(
              op: 'file_session',
              fields: <String, Object?>{
                'anchor': <String, Object?>{
                  'nodeId': 'pda',
                  'sessionId': 'sess-tt',
                },
                'folderId': 'fld-sports',
                'tags': <String>['table-tennis'],
                'userPinned': true,
                'digestSummary': 'Initial Fan A setup.',
              },
            ),
          ],
          createdAtMs: now,
        ),
      );
      expect(res1.ok, isTrue);
      expect(res1.rev, 1);
      expect(res1.duplicate, isFalse);

      // 2. Duplicate retry with identical clientOpId is idempotent.
      final dup = engine.commitPatch(
        CurationPatch(
          patchId: 'p1-retry',
          clientOpId: 'op-1',
          baseRev: 0,
          actor: CurationActor.user,
          deviceId: 'desktop-home',
          ops: const <CurationOp>[
            CurationOp(
              op: 'file_session',
              fields: <String, Object?>{
                'anchor': <String, Object?>{
                  'nodeId': 'pda',
                  'sessionId': 'sess-tt',
                },
                'folderId': 'fld-other',
              },
            ),
          ],
          createdAtMs: now,
        ),
      );
      expect(dup.ok, isTrue);
      expect(dup.duplicate, isTrue);
      expect(dup.rev, 1);

      // 3. Agent tries to move userPinned session & unpin it -> folderId and pin stay protected,
      //    while additive tags merge commutatively!
      now += 1000;
      final res2 = engine.commitPatch(
        CurationPatch(
          patchId: 'p2',
          clientOpId: 'op-2',
          baseRev: 1,
          actor: CurationActor.agent,
          deviceId: 'pda',
          ops: const <CurationOp>[
            CurationOp(
              op: 'file_session',
              fields: <String, Object?>{
                'anchor': <String, Object?>{
                  'nodeId': 'pda',
                  'sessionId': 'sess-tt',
                },
                'folderId': 'fld-wrong',
                'tags': <String>['eatt'],
                'userPinned': false,
                'digestSummary': 'Booked EATT 1v1 trial.',
              },
            ),
          ],
          createdAtMs: now,
        ),
      );
      expect(res2.ok, isTrue);
      expect(res2.rev, 2);

      final overlay = store.getOverlay('pda::sess-tt')!;
      expect(overlay.folderId, 'fld-sports');
      expect(overlay.userPinned, isTrue);
      expect(overlay.topicTags, containsAll(<String>['tag-table-tennis', 'tag-eatt']));
      expect(overlay.digestSummary, 'Booked EATT 1v1 trial.');

      // 4. Stale CAS compaction patch (expectedRev=1 while currentRev=2) fails cleanly.
      final stale = engine.commitPatch(
        CurationPatch(
          patchId: 'p-stale',
          clientOpId: 'op-stale',
          baseRev: 1,
          expectedRev: 1,
          actor: CurationActor.agent,
          deviceId: 'desktop-home',
          ops: const <CurationOp>[
            CurationOp(
              op: 'prune_tag',
              fields: <String, Object?>{'tagId': 'tag-eatt'},
            ),
          ],
          createdAtMs: now,
        ),
      );
      expect(stale.ok, isFalse);
      expect(stale.conflictCode, 'compaction_stale');
      expect(store.currentRev, 2);

      // 5. Undo reverts p2 cleanly while advancing rev monotonically to 3.
      now += 1000;
      final undone = engine.undoPatch(
        targetPatchId: 'p2',
        newPatchId: 'p3-undo',
        clientOpId: 'op-undo-2',
        deviceId: 'desktop-home',
      );
      expect(undone.ok, isTrue);
      expect(undone.rev, 3);
      final restored = store.getOverlay('pda::sess-tt')!;
      expect(restored.topicTags, equals(<String>['tag-table-tennis']));
      expect(restored.digestSummary, 'Initial Fan A setup.');
    });

    test('follower outbox drain and incremental patch + snapshot catch-up converge linearly', () async {
      final primaryStore = InMemoryKnowledgeStore(authorityNodeId: 'desktop');
      final primaryEngine = KnowledgeEngine(primaryStore);
      final followerStore = InMemoryKnowledgeStore(authorityNodeId: 'desktop');
      final followerEngine = KnowledgeEngine(followerStore);
      final bridge = _InMemorySyncBridge(primaryEngine);

      // Primary commits rev 1.
      primaryEngine.commitPatch(
        const CurationPatch(
          patchId: 'primary-1',
          clientOpId: 'op-primary-1',
          baseRev: 0,
          actor: CurationActor.user,
          deviceId: 'desktop',
          ops: <CurationOp>[
            CurationOp(
              op: 'upsert_folder',
              fields: <String, Object?>{
                'folderId': 'fld-hobby',
                'name': 'Hobbies',
                'scope': 'personalMesh',
                'radarEligible': true,
              },
            ),
          ],
          createdAtMs: 1000,
        ),
      );

      // Follower queues an offline mutation in its outbox.
      followerStore.enqueueOutbox(
        const CurationPatch(
          patchId: 'pda-offline-1',
          clientOpId: 'op-pda-offline-1',
          baseRev: 0,
          actor: CurationActor.user,
          deviceId: 'pda',
          ops: <CurationOp>[
            CurationOp(
              op: 'file_session',
              fields: <String, Object?>{
                'anchor': <String, Object?>{
                  'nodeId': 'pda',
                  'sessionId': 'sess-mobile-1',
                },
                'folderId': 'fld-hobby',
                'tags': <String>['astronomy'],
              },
            ),
          ],
          createdAtMs: 2000,
        ),
      );

      final syncedRev = await followerEngine.syncFollower(
        syncPort: bridge,
        authorityNodeId: 'desktop',
      );
      expect(syncedRev, 2);
      expect(followerStore.peekOutbox(), isEmpty);
      expect(followerStore.getFolder('fld-hobby')?.name, 'Hobbies');
      expect(followerStore.getOverlay('pda::sess-mobile-1')?.topicTags,
          equals(<String>['tag-astronomy']));

      // Verify snapshot fallback path also converges cleanly.
      primaryEngine.commitPatch(
        const CurationPatch(
          patchId: 'primary-3',
          clientOpId: 'op-primary-3',
          baseRev: 2,
          actor: CurationActor.agent,
          deviceId: 'desktop',
          ops: <CurationOp>[
            CurationOp(
              op: 'merge_tag_alias',
              fields: <String, Object?>{
                'aliasNormalized': 'astro',
                'canonicalTagId': 'tag-astronomy',
              },
            ),
          ],
          createdAtMs: 3000,
        ),
      );
      bridge.forceSnapshot = true;
      final snapRev = await followerEngine.syncFollower(
        syncPort: bridge,
        authorityNodeId: 'desktop',
      );
      expect(snapRev, 3);
      expect(followerStore.getAlias('astro')?.canonicalTagId, 'tag-astronomy');
    });

    test('90-day compaction simulation keeps tag & folder cardinality strictly bounded', () {
      const dayMs = Duration.millisecondsPerDay;
      final day0 = 1790000000000;
      final store = InMemoryKnowledgeStore(authorityNodeId: 'desktop');
      final engine = KnowledgeEngine(store, clock: () => day0);
      const planner = CompactionPlanner();

      // Seed 12 one-off cold orphan tags from day 0 + 5 Inbox sessions sharing "coffee" + synonym "pingpong".
      final seedOps = <CurationOp>[];
      for (var i = 0; i < 12; i++) {
        seedOps.add(
          CurationOp(
            op: 'file_session',
            fields: <String, Object?>{
              'anchor': <String, Object?>{
                'nodeId': 'desktop',
                'sessionId': 'sess-cold-$i',
              },
              'tags': <String>['orphan-$i'],
            },
          ),
        );
      }
      for (var i = 0; i < 5; i++) {
        seedOps.add(
          CurationOp(
            op: 'file_session',
            fields: <String, Object?>{
              'anchor': <String, Object?>{
                'nodeId': 'pda',
                'sessionId': 'sess-coffee-$i',
              },
              'tags': <String>['coffee'],
            },
          ),
        );
      }
      seedOps.add(
        const CurationOp(
          op: 'file_session',
          fields: <String, Object?>{
            'anchor': <String, Object?>{
              'nodeId': 'pda',
              'sessionId': 'sess-pp',
            },
            'tags': <String>['pingpong'],
          },
        ),
      );

      engine.commitPatch(
        CurationPatch(
          patchId: 'seed',
          clientOpId: 'op-seed',
          baseRev: 0,
          actor: CurationActor.agent,
          deviceId: 'desktop',
          ops: seedOps,
          createdAtMs: day0,
        ),
      );

      // Advance clock 45 days and run dryRun evaluation first.
      final day45 = day0 + 45 * dayMs;
      final report = planner.evaluate(
        store,
        nowMs: day45,
        proposedSynonymMerges: <TagAlias>[
          TagAlias(
            aliasNormalized: 'pingpong',
            canonicalTagId: 'tag-table-tennis',
            createdAtMs: day45,
          ),
        ],
      );

      expect(report.hasChanges, isTrue);
      expect(report.prunedTagIds.length, 12);
      expect(report.synonymMerges.single.canonicalTagId, 'tag-table-tennis');
      expect(report.promotedFolderNames, contains('Coffee'));
      // dryRun must NOT mutate store!
      expect(store.listFolders().length, 0);

      // Apply compaction patch with CAS expectedRev.
      final patch = planner.buildCompactionPatch(
        report: report,
        patchId: 'compact-day45',
        clientOpId: 'op-compact-day45',
        deviceId: 'desktop',
        createdAtMs: day45,
      );
      final applied = engine.commitPatch(patch);
      expect(applied.ok, isTrue);

      // Verify all 12 cold orphans pruned, synonym folded, Coffee folder promoted,
      // and ZERO session overlays were deleted.
      expect(store.listOverlays().length, 18);
      expect(store.listTags(includePruned: false).map((t) => t.id),
          unorderedEquals(<String>['tag-coffee', 'tag-table-tennis']));
      expect(store.getOverlay('pda::sess-pp')?.topicTags,
          equals(<String>['tag-table-tennis']));
      expect(store.getFolder('fld-auto-coffee')?.name, 'Coffee');
      expect(
        engine.queryOverlays(folderId: 'fld-auto-coffee').length,
        5,
      );
    });

    test('Active Context Radar enforces strict isolated zero-bleed and <= 1.5 KB UTF-8 cap', () {
      final store = InMemoryKnowledgeStore(authorityNodeId: 'desktop');
      final engine = KnowledgeEngine(store);
      const radarBuilder = ContextRadarBuilder();

      final ops = <CurationOp>[
        const CurationOp(
          op: 'upsert_folder',
          fields: <String, Object?>{
            'folderId': 'fld-work-secret',
            'name': 'Confidential Work Repo',
            'scope': 'isolated',
            'radarEligible': false,
          },
        ),
        const CurationOp(
          op: 'upsert_folder',
          fields: <String, Object?>{
            'folderId': 'fld-life',
            'name': 'Personal & Hobbies',
            'scope': 'personalMesh',
            'radarEligible': true,
            'anchorTags': <String>['table-tennis', 'coffee'],
          },
        ),
        const CurationOp(
          op: 'file_session',
          fields: <String, Object?>{
            'anchor': <String, Object?>{
              'nodeId': 'desktop',
              'sessionId': 'sess-secret',
            },
            'folderId': 'fld-work-secret',
            'digestSummary': 'TOP_SECRET_INTERNAL_TOKEN_NEVER_LEAK',
          },
        ),
      ];

      // Add 40 multi-byte Chinese digests in personalMesh to stress the 1536-byte UTF-8 cap.
      for (var i = 0; i < 40; i++) {
        ops.add(
          CurationOp(
            op: 'file_session',
            fields: <String, Object?>{
              'anchor': <String, Object?>{
                'nodeId': 'pda',
                'sessionId': 'sess-life-$i',
              },
              'folderId': 'fld-life',
              'digestSummary':
                  '第$i条跨端记录：87.7g樊A搭配D09C与Rozena，下午去EATT约练发球与反手拧拉体验课。',
            },
          ),
        );
      }

      engine.commitPatch(
        CurationPatch(
          patchId: 'radar-seed',
          clientOpId: 'op-radar-seed',
          baseRev: 0,
          actor: CurationActor.user,
          deviceId: 'desktop',
          ops: ops,
          createdAtMs: 1798344000000,
        ),
      );

      // 1. Inside an isolated folder -> strictly empty zero-bleed radar.
      final workFolder = store.getFolder('fld-work-secret')!;
      final isolatedRadar = radarBuilder.build(store, activeFolder: workFolder);
      expect(isolatedRadar.isolated, isTrue);
      expect(isolatedRadar.promptText, isEmpty);
      expect(isolatedRadar.utf8ByteLength, 0);

      // 2. Inside personalMesh -> excludes isolated secret & enforces <= 1536 UTF-8 bytes.
      final lifeFolder = store.getFolder('fld-life')!;
      final meshRadar = radarBuilder.build(
        store,
        activeFolder: lifeFolder,
        excludeSessionKey: 'pda::sess-life-0',
      );
      expect(meshRadar.isolated, isFalse);
      expect(meshRadar.promptText, isNot(contains('TOP_SECRET_INTERNAL_TOKEN')));
      expect(meshRadar.promptText, isNot(contains('Confidential Work Repo')));
      expect(meshRadar.promptText, isNot(contains('第0条跨端记录')));
      expect(meshRadar.utf8ByteLength,
          lessThanOrEqualTo(KnowledgeGuardrails.maxRadarUtf8Bytes));
      expect(utf8.encode(meshRadar.promptText).length,
          equals(meshRadar.utf8ByteLength));
    });

    test('Stage 2 cards, edges, and deterministic Markdown export', () {
      final store = InMemoryKnowledgeStore(authorityNodeId: 'desktop');
      final engine = KnowledgeEngine(store);

      engine.commitPatch(
        const CurationPatch(
          patchId: 's2-1',
          clientOpId: 'op-s2-1',
          baseRev: 0,
          actor: CurationActor.user,
          deviceId: 'desktop',
          ops: <CurationOp>[
            CurationOp(
              op: 'upsert_card',
              fields: <String, Object?>{
                'id': 'card-fan-a',
                'title': 'Fan A Racket Specs',
                'summary': '87.7g blade + D09C + Rozena.',
                'topicTags': <String>['table-tennis'],
                'anchors': <Object?>[
                  <String, Object?>{
                    'nodeId': 'pda',
                    'sessionId': 'sess-1',
                    'entryId': 'msg-12',
                  },
                ],
                'userPinned': true,
              },
            ),
            CurationOp(
              op: 'upsert_edge',
              fields: <String, Object?>{
                'id': 'edge-1',
                'fromId': 'card-fan-a',
                'toId': 'moc-table-tennis',
                'kind': 'belongs_to_moc',
              },
            ),
          ],
          createdAtMs: 1798344000000,
        ),
      );

      // Card tag usageCount is maintained accurately when active cards exist.
      expect(store.hasActiveCards(), isTrue);
      expect(store.getTag('tag-table-tennis')?.usageCount, 1);

      const exporter = KnowledgeMarkdownExporter();
      final snap = store.exportSnapshot(generatedAtMs: 1798344600000);
      final md1 = exporter.exportSnapshot(snap);
      final md2 = exporter.exportSnapshot(snap);
      expect(md1, equals(md2));
      expect(md1, contains('Fan A Racket Specs'));
      expect(md1, contains('pda/sess-1#msg-12'));
    });

    test('atomicity, paginated follower catch-up, folder unarchive, and zero-op rejection', () async {
      final primaryStore = InMemoryKnowledgeStore(authorityNodeId: 'desktop');
      final primaryEngine = KnowledgeEngine(primaryStore);

      // 1. Archive then unarchive a folder -> archivedAtMs clears cleanly.
      final created = primaryEngine.commitPatch(
        const CurationPatch(
          patchId: 'f-create',
          clientOpId: 'op-f-create',
          baseRev: 0,
          actor: CurationActor.user,
          deviceId: 'desktop',
          ops: <CurationOp>[
            CurationOp(
              op: 'upsert_folder',
              fields: <String, Object?>{
                'folderId': 'fld-cycle',
                'name': 'Cycle Test',
                'scope': 'personalMesh',
                'retention': 'active',
              },
            ),
          ],
          createdAtMs: 1000,
        ),
      );
      expect(created.ok, isTrue);

      primaryEngine.commitPatch(
        const CurationPatch(
          patchId: 'f-archive',
          clientOpId: 'op-f-archive',
          baseRev: 1,
          actor: CurationActor.user,
          deviceId: 'desktop',
          ops: <CurationOp>[
            CurationOp(
              op: 'archive_folder',
              fields: <String, Object?>{'folderId': 'fld-cycle'},
            ),
          ],
          createdAtMs: 2000,
        ),
      );
      expect(primaryStore.listFolders(includeArchived: false), isEmpty);

      primaryEngine.commitPatch(
        const CurationPatch(
          patchId: 'f-restore',
          clientOpId: 'op-f-restore',
          baseRev: 2,
          actor: CurationActor.user,
          deviceId: 'desktop',
          ops: <CurationOp>[
            CurationOp(
              op: 'upsert_folder',
              fields: <String, Object?>{
                'folderId': 'fld-cycle',
                'name': 'Cycle Test',
                'retention': 'active',
              },
            ),
          ],
          createdAtMs: 3000,
        ),
      );
      final restored = primaryStore.getFolder('fld-cycle')!;
      expect(restored.archivedAtMs, isNull);
      expect(primaryStore.listFolders(includeArchived: false), hasLength(1));

      // 2. Duplicate patchId (with fresh clientOpId) is rejected BEFORE mutating state.
      final dupPatchId = primaryEngine.commitPatch(
        const CurationPatch(
          patchId: 'f-create',
          clientOpId: 'op-fresh-client-id',
          baseRev: 3,
          actor: CurationActor.user,
          deviceId: 'desktop',
          ops: <CurationOp>[
            CurationOp(
              op: 'upsert_folder',
              fields: <String, Object?>{
                'folderId': 'fld-should-not-exist',
                'name': 'Ghost',
              },
            ),
          ],
          createdAtMs: 4000,
        ),
      );
      expect(dupPatchId.ok, isFalse);
      expect(dupPatchId.conflictCode, 'duplicate_patch_id');
      expect(primaryStore.getFolder('fld-should-not-exist'), isNull);
      expect(primaryStore.currentRev, 3);

      // 3. Patch with 0 effective ops does NOT bump rev or write patch log.
      final noOp = primaryEngine.commitPatch(
        const CurationPatch(
          patchId: 'p-noop',
          clientOpId: 'op-noop',
          baseRev: 3,
          actor: CurationActor.agent,
          deviceId: 'desktop',
          ops: <CurationOp>[
            CurationOp(
              op: 'prune_tag',
              fields: <String, Object?>{'tagId': 'tag-does-not-exist'},
            ),
          ],
          createdAtMs: 5000,
        ),
      );
      expect(noOp.ok, isFalse);
      expect(noOp.conflictCode, 'no_effective_ops');
      expect(primaryStore.currentRev, 3);

      // 4. Mid-patch exception rolls back earlier ops in the same transaction.
      expect(
        () => primaryEngine.commitPatch(
          const CurationPatch(
            patchId: 'p-crash',
            clientOpId: 'op-crash',
            baseRev: 3,
            actor: CurationActor.user,
            deviceId: 'desktop',
            ops: <CurationOp>[
              CurationOp(
                op: 'upsert_folder',
                fields: <String, Object?>{
                  'folderId': 'fld-rolled-back',
                  'name': 'Must Roll Back',
                },
              ),
              CurationOp(
                op: 'upsert_card',
                fields: <String, Object?>{
                  'id': 'bad-card',
                  'title': 12345, // triggers TypeError in KnowledgeCard.fromJson
                },
              ),
            ],
            createdAtMs: 6000,
          ),
        ),
        throwsA(isA<TypeError>()),
      );
      expect(primaryStore.getFolder('fld-rolled-back'), isNull);
      expect(primaryStore.currentRev, 3);

      // 5. Paginated follower catch-up across multiple delta pages converges to rev 6.
      for (var i = 1; i <= 3; i++) {
        primaryEngine.commitPatch(
          CurationPatch(
            patchId: 'p-page-$i',
            clientOpId: 'op-page-$i',
            baseRev: primaryStore.currentRev,
            actor: CurationActor.agent,
            deviceId: 'desktop',
            ops: <CurationOp>[
              CurationOp(
                op: 'file_session',
                fields: <String, Object?>{
                  'anchor': <String, Object?>{
                    'nodeId': 'desktop',
                    'sessionId': 'sess-page-$i',
                  },
                  'folderId': 'fld-cycle',
                  'tags': const <String>['paged'],
                },
              ),
            ],
            createdAtMs: 7000 + i * 1000,
          ),
        );
      }
      expect(primaryStore.currentRev, 6);

      final followerStore = InMemoryKnowledgeStore(authorityNodeId: 'desktop');
      final followerEngine = KnowledgeEngine(followerStore);
      final pagedBridge = _InMemorySyncBridge(primaryEngine, pageLimit: 2);
      final synced = await followerEngine.syncFollower(
        syncPort: pagedBridge,
        authorityNodeId: 'desktop',
      );
      expect(synced, 6);
      expect(pagedBridge.fetchPatchesCalls, 3);
      expect(pagedBridge.fetchSnapshotCalls, 0);
      expect(followerStore.getOverlay('desktop::sess-page-3'), isNotNull);
    });

    test('FolderPolicy.autoFile enforces non-human denial and unambiguous anchorTags auto-routing', () {
      var now = 1798344000000;
      final store = InMemoryKnowledgeStore(authorityNodeId: 'desktop');
      final engine = KnowledgeEngine(store, clock: () => now);

      // Seed:
      // 1) fld-tt (autoFile: true, anchorTags: [table-tennis])
      // 2) fld-life (autoFile: false, anchorTags: [career])
      // 3) fld-gear (autoFile: true, anchorTags: [equipment, shared-tag])
      // 4) fld-craft (autoFile: true, anchorTags: [shared-tag])
      final seed = engine.commitPatch(
        CurationPatch(
          patchId: 'af-seed',
          clientOpId: 'op-af-seed',
          baseRev: 0,
          actor: CurationActor.user,
          deviceId: 'desktop',
          ops: const <CurationOp>[
            CurationOp(
              op: 'upsert_folder',
              fields: <String, Object?>{
                'folderId': 'fld-tt',
                'name': 'Table Tennis',
                'scope': 'personalMesh',
                'autoFile': true,
                'radarEligible': true,
                'anchorTags': <String>['table-tennis'],
              },
            ),
            CurationOp(
              op: 'upsert_folder',
              fields: <String, Object?>{
                'folderId': 'fld-life',
                'name': 'Life Planning',
                'scope': 'personalMesh',
                'autoFile': false,
                'radarEligible': true,
                'anchorTags': <String>['career'],
              },
            ),
            CurationOp(
              op: 'upsert_folder',
              fields: <String, Object?>{
                'folderId': 'fld-gear',
                'name': 'Gear',
                'scope': 'personalMesh',
                'autoFile': true,
                'anchorTags': <String>['equipment', 'shared-tag'],
              },
            ),
            CurationOp(
              op: 'upsert_folder',
              fields: <String, Object?>{
                'folderId': 'fld-craft',
                'name': 'Craft',
                'scope': 'personalMesh',
                'autoFile': true,
                'anchorTags': <String>['shared-tag'],
              },
            ),
          ],
          createdAtMs: now,
        ),
      );
      expect(seed.ok, isTrue);

      // 1. Agent trying to explicitly file into autoFile=false folder fails closed with auto_file_disallowed.
      now += 1000;
      final denied = engine.commitPatch(
        CurationPatch(
          patchId: 'af-deny',
          clientOpId: 'op-af-deny',
          baseRev: store.currentRev,
          actor: CurationActor.agent,
          deviceId: 'desktop',
          ops: const <CurationOp>[
            CurationOp(
              op: 'file_session',
              fields: <String, Object?>{
                'anchor': <String, Object?>{'nodeId': 'desktop', 'sessionId': 'sess-life-1'},
                'folderId': 'fld-life',
                'tags': <String>['career'],
              },
            ),
          ],
          createdAtMs: now,
        ),
      );
      expect(denied.ok, isFalse);
      expect(denied.conflictCode, KnowledgeConflictCode.autoFileDisallowed.wireName);
      expect(denied.conflictKind, KnowledgeConflictCode.autoFileDisallowed);
      expect(store.getOverlay('desktop::sess-life-1'), isNull);

      // 2. Human CAN explicitly file into autoFile=false folder; afterwards agent may still enrich tags/digest in place.
      now += 1000;
      final humanFiled = engine.commitPatch(
        CurationPatch(
          patchId: 'af-human',
          clientOpId: 'op-af-human',
          baseRev: store.currentRev,
          actor: CurationActor.user,
          deviceId: 'desktop',
          ops: const <CurationOp>[
            CurationOp(
              op: 'file_session',
              fields: <String, Object?>{
                'anchor': <String, Object?>{'nodeId': 'desktop', 'sessionId': 'sess-life-1'},
                'folderId': 'fld-life',
                'tags': <String>['career'],
              },
            ),
          ],
          createdAtMs: now,
        ),
      );
      expect(humanFiled.ok, isTrue);
      expect(store.getOverlay('desktop::sess-life-1')?.folderId, 'fld-life');

      now += 1000;
      final agentEnrich = engine.commitPatch(
        CurationPatch(
          patchId: 'af-enrich',
          clientOpId: 'op-af-enrich',
          baseRev: store.currentRev,
          actor: CurationActor.agent,
          deviceId: 'desktop',
          ops: const <CurationOp>[
            CurationOp(
              op: 'file_session',
              fields: <String, Object?>{
                'anchor': <String, Object?>{'nodeId': 'desktop', 'sessionId': 'sess-life-1'},
                'folderId': 'fld-life',
                'digestSummary': 'Reviewed Q2 career roadmap.',
              },
            ),
          ],
          createdAtMs: now,
        ),
      );
      expect(agentEnrich.ok, isTrue);
      expect(store.getOverlay('desktop::sess-life-1')?.digestSummary, 'Reviewed Q2 career roadmap.');

      // 3. Unfiled session tagged with an autoFile=false folder's anchorTag stays in Inbox.
      now += 1000;
      engine.commitPatch(
        CurationPatch(
          patchId: 'af-no-auto-false',
          clientOpId: 'op-af-no-auto-false',
          baseRev: store.currentRev,
          actor: CurationActor.agent,
          deviceId: 'desktop',
          ops: const <CurationOp>[
            CurationOp(
              op: 'file_session',
              fields: <String, Object?>{
                'anchor': <String, Object?>{'nodeId': 'desktop', 'sessionId': 'sess-career-unfiled'},
                'tags': <String>['career'],
              },
            ),
          ],
          createdAtMs: now,
        ),
      );
      expect(store.getOverlay('desktop::sess-career-unfiled')?.folderId, isNull);

      // 4. Unfiled session matching a unique autoFile=true anchorTag is auto-filed immediately!
      now += 1000;
      engine.commitPatch(
        CurationPatch(
          patchId: 'af-auto-match',
          clientOpId: 'op-af-auto-match',
          baseRev: store.currentRev,
          actor: CurationActor.agent,
          deviceId: 'desktop',
          ops: const <CurationOp>[
            CurationOp(
              op: 'file_session',
              fields: <String, Object?>{
                'anchor': <String, Object?>{'nodeId': 'pda', 'sessionId': 'sess-tt-new'},
                'tags': <String>['table-tennis'],
              },
            ),
          ],
          createdAtMs: now,
        ),
      );
      expect(store.getOverlay('pda::sess-tt-new')?.folderId, 'fld-tt');

      // 5. Explicitly unfiling back to Inbox (folderId: null) is NOT overridden by auto-routing.
      now += 1000;
      engine.commitPatch(
        CurationPatch(
          patchId: 'af-explicit-unfile',
          clientOpId: 'op-af-explicit-unfile',
          baseRev: store.currentRev,
          actor: CurationActor.user,
          deviceId: 'desktop',
          ops: const <CurationOp>[
            CurationOp(
              op: 'file_session',
              fields: <String, Object?>{
                'anchor': <String, Object?>{'nodeId': 'pda', 'sessionId': 'sess-tt-new'},
                'folderId': null,
              },
            ),
          ],
          createdAtMs: now,
        ),
      );
      expect(store.getOverlay('pda::sess-tt-new')?.folderId, isNull);

      // 6. Ambiguous tag matching multiple autoFile=true folders stays safely in Inbox.
      now += 1000;
      engine.commitPatch(
        CurationPatch(
          patchId: 'af-ambiguous',
          clientOpId: 'op-af-ambiguous',
          baseRev: store.currentRev,
          actor: CurationActor.agent,
          deviceId: 'desktop',
          ops: const <CurationOp>[
            CurationOp(
              op: 'add_session_tags',
              fields: <String, Object?>{
                'anchor': <String, Object?>{'nodeId': 'pda', 'sessionId': 'sess-ambig'},
                'tags': <String>['shared-tag'],
              },
            ),
          ],
          createdAtMs: now,
        ),
      );
      expect(store.getOverlay('pda::sess-ambig')?.folderId, isNull);

      // 7. add_session_tags with unambiguous tag also auto-files immediately.
      now += 1000;
      engine.commitPatch(
        CurationPatch(
          patchId: 'af-add-tags-match',
          clientOpId: 'op-af-add-tags-match',
          baseRev: store.currentRev,
          actor: CurationActor.agent,
          deviceId: 'desktop',
          ops: const <CurationOp>[
            CurationOp(
              op: 'add_session_tags',
              fields: <String, Object?>{
                'anchor': <String, Object?>{'nodeId': 'pda', 'sessionId': 'sess-gear-1'},
                'tags': <String>['equipment'],
              },
            ),
          ],
          createdAtMs: now,
        ),
      );
      expect(store.getOverlay('pda::sess-gear-1')?.folderId, 'fld-gear');

      // 8. Parked autoFile=true folder neither hijacks Inbox sessions nor collides with active folder.
      now += 1000;
      engine.commitPatch(
        CurationPatch(
          patchId: 'af-parked',
          clientOpId: 'op-af-parked',
          baseRev: store.currentRev,
          actor: CurationActor.user,
          deviceId: 'desktop',
          ops: const <CurationOp>[
            CurationOp(
              op: 'upsert_folder',
              fields: <String, Object?>{
                'folderId': 'fld-tt-parked',
                'name': 'Old Table Tennis Archive',
                'scope': 'personalMesh',
                'retention': 'parked',
                'autoFile': true,
                'anchorTags': <String>['table-tennis', 'parked-only'],
              },
            ),
          ],
          createdAtMs: now,
        ),
      );
      now += 1000;
      engine.commitPatch(
        CurationPatch(
          patchId: 'af-parked-check',
          clientOpId: 'op-af-parked-check',
          baseRev: store.currentRev,
          actor: CurationActor.agent,
          deviceId: 'desktop',
          ops: const <CurationOp>[
            CurationOp(
              op: 'file_session',
              fields: <String, Object?>{
                'anchor': <String, Object?>{'nodeId': 'pda', 'sessionId': 'sess-parked-only'},
                'tags': <String>['parked-only'],
              },
            ),
            CurationOp(
              op: 'file_session',
              fields: <String, Object?>{
                'anchor': <String, Object?>{'nodeId': 'pda', 'sessionId': 'sess-tt-active-wins'},
                'tags': <String>['table-tennis'],
              },
            ),
          ],
          createdAtMs: now,
        ),
      );
      expect(store.getOverlay('pda::sess-parked-only')?.folderId, isNull);
      expect(store.getOverlay('pda::sess-tt-active-wins')?.folderId, 'fld-tt');

      // 9. '__inbox__' sentinel cleanly unfiles to null without auto-filing back.
      now += 1000;
      engine.commitPatch(
        CurationPatch(
          patchId: 'af-inbox-sentinel',
          clientOpId: 'op-af-inbox-sentinel',
          baseRev: store.currentRev,
          actor: CurationActor.user,
          deviceId: 'desktop',
          ops: const <CurationOp>[
            CurationOp(
              op: 'file_session',
              fields: <String, Object?>{
                'anchor': <String, Object?>{'nodeId': 'pda', 'sessionId': 'sess-tt-active-wins'},
                'folderId': '__inbox__',
              },
            ),
          ],
          createdAtMs: now,
        ),
      );
      expect(store.getOverlay('pda::sess-tt-active-wins')?.folderId, isNull);

      // 10. userPinned Inbox session stays in Inbox even on human digest/tag edits.
      now += 1000;
      engine.commitPatch(
        CurationPatch(
          patchId: 'af-pin-inbox',
          clientOpId: 'op-af-pin-inbox',
          baseRev: store.currentRev,
          actor: CurationActor.user,
          deviceId: 'desktop',
          ops: const <CurationOp>[
            CurationOp(
              op: 'file_session',
              fields: <String, Object?>{
                'anchor': <String, Object?>{'nodeId': 'pda', 'sessionId': 'sess-pinned-inbox'},
                'tags': <String>['table-tennis'],
                'userPinned': true,
              },
            ),
          ],
          createdAtMs: now,
        ),
      );
      expect(store.getOverlay('pda::sess-pinned-inbox')?.folderId, isNull);
      now += 1000;
      engine.commitPatch(
        CurationPatch(
          patchId: 'af-pin-inbox-edit',
          clientOpId: 'op-af-pin-inbox-edit',
          baseRev: store.currentRev,
          actor: CurationActor.user,
          deviceId: 'desktop',
          ops: const <CurationOp>[
            CurationOp(
              op: 'file_session',
              fields: <String, Object?>{
                'anchor': <String, Object?>{'nodeId': 'pda', 'sessionId': 'sess-pinned-inbox'},
                'digestSummary': 'Human edited digest on pinned Inbox session.',
              },
            ),
          ],
          createdAtMs: now,
        ),
      );
      expect(store.getOverlay('pda::sess-pinned-inbox')?.folderId, isNull);
    });

    test('Active Context Radar includes curation hint only in non-isolated personalMesh within 1.5 KB cap', () {
      final store = InMemoryKnowledgeStore(authorityNodeId: 'desktop');
      final engine = KnowledgeEngine(store);
      const radarBuilder = ContextRadarBuilder();

      engine.commitPatch(
        const CurationPatch(
          patchId: 'hint-seed',
          clientOpId: 'op-hint-seed',
          baseRev: 0,
          actor: CurationActor.user,
          deviceId: 'desktop',
          ops: <CurationOp>[
            CurationOp(
              op: 'upsert_folder',
              fields: <String, Object?>{
                'folderId': 'fld-mesh',
                'name': 'Hobbies',
                'scope': 'personalMesh',
                'radarEligible': true,
                'anchorTags': <String>['coffee'],
              },
            ),
            CurationOp(
              op: 'upsert_folder',
              fields: <String, Object?>{
                'folderId': 'fld-iso',
                'name': 'Work',
                'scope': 'isolated',
                'radarEligible': false,
              },
            ),
          ],
          createdAtMs: 1798344000000,
        ),
      );

      final mesh = radarBuilder.build(store, activeFolder: store.getFolder('fld-mesh'));
      expect(mesh.isolated, isFalse);
      expect(mesh.promptText, contains('polyglot_taxonomy_file_session'));
      expect(mesh.promptText, contains('polyglot_kb_crystallize'));
      expect(mesh.utf8ByteLength, lessThanOrEqualTo(KnowledgeGuardrails.maxRadarUtf8Bytes));

      final iso = radarBuilder.build(store, activeFolder: store.getFolder('fld-iso'));
      expect(iso.isolated, isTrue);
      expect(iso.promptText, isEmpty);

      // Tiny custom byte cap never exceeds maxUtf8Bytes (even below header length).
      final tiny = radarBuilder.build(
        store,
        activeFolder: store.getFolder('fld-mesh'),
        maxUtf8Bytes: 12,
      );
      expect(tiny.utf8ByteLength, lessThanOrEqualTo(12));
      expect(tiny.promptText, isEmpty);
    });

    test('pure-Dart boundary: knowledge/ has zero Flutter, SQLite, or FFI imports', () {
      final dir = Directory('lib/src/knowledge');
      expect(dir.existsSync(), isTrue);
      final dartFiles = dir
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) => f.path.endsWith('.dart'))
          .toList();
      expect(dartFiles.length, greaterThanOrEqualTo(6));

      final forbidden = RegExp(
        r'''import\s+['"](package:flutter/|package:sqlite3/|dart:ffi|package:polyglot/)''',
      );
      for (final file in dartFiles) {
        final content = file.readAsStringSync();
        expect(
          forbidden.hasMatch(content),
          isFalse,
          reason: '${file.path} violated pure-Dart boundary!',
        );
      }
    });
  });
}
