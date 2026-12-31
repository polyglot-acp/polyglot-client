import 'package:flutter_test/flutter_test.dart';
import 'package:polyglot/knowledge/knowledge_kb_operations.dart';
import 'package:polyglot/knowledge/knowledge_service.dart';
import 'package:polyglot/knowledge/knowledge_sqlite_store.dart';
import 'package:polyglot_core/polyglot_core.dart';

void main() {
  group('KnowledgeService Primary Authority', () {
    late List<HubEnvelope> outbound;
    late int clockMs;
    late KnowledgeService service;

    setUp(() {
      outbound = <HubEnvelope>[];
      clockMs = 1766800000000;
      service = KnowledgeService(
        store: KnowledgeSqliteStore.inMemory(authorityNodeId: 'desktop-primary'),
        ownsStore: true,
        clock: () => clockMs,
        getLocalNodeId: () => 'desktop-primary',
        sendHubEnvelope: outbound.add,
        isHubConnected: () => true,
        autoCompactEnabled: false,
      );
    });

    tearDown(() {
      service.dispose();
    });

    test(
      'handles knowledge.patch.commit.req, emits knowledge.changed, and enforces idempotency + CAS compaction_stale',
      () {
        final patch1 = CurationPatch(
          patchId: 'patch-1',
          clientOpId: 'op-remote-1',
          baseRev: 0,
          actor: CurationActor.user,
          deviceId: 'pda-1',
          ops: const <CurationOp>[
            CurationOp(
              op: 'upsert_folder',
              fields: <String, Object?>{
                'folderId': 'fld-life',
                'name': 'Personal Life',
                'scope': 'personalMesh',
                'radarEligible': true,
                'anchorTags': <String>['health'],
              },
            ),
            CurationOp(
              op: 'file_session',
              fields: <String, Object?>{
                'anchor': <String, Object?>{
                  'nodeId': 'pda-1',
                  'sessionId': 'sess-pda-1',
                },
                'folderId': 'fld-life',
                'tags': <String>['health'],
                'digestSummary': 'Planned weekend trail hike itinerary.',
              },
            ),
          ],
          createdAtMs: clockMs,
        );

        final handled = service.handleHubEnvelope(
          HubEnvelope(
            type: KnowledgeMessageType.patchCommitReq,
            id: 'req-1',
            nodeId: 'desktop-primary',
            payload: <String, Object?>{'patch': patch1.toJson()},
          ),
        );
        expect(handled, isTrue);

        // Expect knowledge.changed + knowledge.patch.commit.res.
        final changedFrames = outbound
            .where((e) => e.type == KnowledgeMessageType.changed)
            .toList();
        expect(changedFrames, hasLength(1));
        expect(changedFrames.single.payload['authorityNodeId'], 'desktop-primary');
        expect(changedFrames.single.payload['rev'], 1);

        final commitRes = outbound.singleWhere(
          (e) => e.type == KnowledgeMessageType.patchCommitRes,
        );
        expect(commitRes.correlationId, 'req-1');
        expect(commitRes.payload['ok'], isTrue);
        expect(commitRes.payload['rev'], 1);
        expect(commitRes.payload['duplicate'], isFalse);

        // Retry with same clientOpId returns duplicate=true and does NOT re-emit knowledge.changed.
        outbound.clear();
        service.handleHubEnvelope(
          HubEnvelope(
            type: KnowledgeMessageType.patchCommitReq,
            id: 'req-1-retry',
            nodeId: 'desktop-primary',
            payload: <String, Object?>{'patch': patch1.toJson()},
          ),
        );
        expect(
          outbound.where((e) => e.type == KnowledgeMessageType.changed),
          isEmpty,
        );
        final retryRes = outbound.singleWhere(
          (e) => e.type == KnowledgeMessageType.patchCommitRes,
        );
        expect(retryRes.payload['ok'], isTrue);
        expect(retryRes.payload['duplicate'], isTrue);
        expect(retryRes.payload['rev'], 1);

        // Stale compaction CAS expectedRev=0 fails cleanly with conflictCode=compaction_stale.
        outbound.clear();
        final staleCompaction = CurationPatch(
          patchId: 'patch-stale-compact',
          clientOpId: 'op-stale-compact',
          baseRev: 0,
          expectedRev: 0,
          actor: CurationActor.agent,
          deviceId: 'pda-1',
          ops: const <CurationOp>[
            CurationOp(op: 'prune_tag', fields: <String, Object?>{'tagId': 'tag-health'}),
          ],
          createdAtMs: clockMs + 1000,
        );
        service.handleHubEnvelope(
          HubEnvelope(
            type: KnowledgeMessageType.patchCommitReq,
            id: 'req-stale',
            nodeId: 'desktop-primary',
            payload: <String, Object?>{'patch': staleCompaction.toJson()},
          ),
        );
        expect(
          outbound.where((e) => e.type == KnowledgeMessageType.changed),
          isEmpty,
        );
        final staleRes = outbound.singleWhere(
          (e) => e.type == KnowledgeMessageType.patchCommitRes,
        );
        expect(staleRes.payload['ok'], isFalse);
        expect(staleRes.payload['conflictCode'], 'compaction_stale');
        expect(staleRes.payload['rev'], 1);
      },
    );

    test('handles knowledge.snapshot.req and knowledge.patches.req accurately', () {
      for (var i = 1; i <= 3; i++) {
        service.commitPatch(
          CurationPatch(
            patchId: 'p-$i',
            clientOpId: 'op-$i',
            baseRev: i - 1,
            actor: CurationActor.agent,
            deviceId: 'desktop-primary',
            ops: <CurationOp>[
              CurationOp(
                op: 'file_session',
                fields: <String, Object?>{
                  'anchor': <String, Object?>{
                    'nodeId': 'desktop-primary',
                    'sessionId': 'sess-$i',
                  },
                  'tags': <String>['topic-$i'],
                  'digestSummary': 'Session $i summary',
                },
              ),
            ],
            createdAtMs: clockMs + i * 1000,
          ),
        );
      }
      expect(service.currentRev, 3);
      outbound.clear();

      // Snapshot request returns full snapshot at rev=3.
      service.handleHubEnvelope(
        HubEnvelope(
          type: KnowledgeMessageType.snapshotReq,
          id: 'snap-req-1',
          nodeId: 'desktop-primary',
          payload: const <String, Object?>{
            'includeArchived': true,
            'includePruned': true,
          },
        ),
      );
      final snapRes = outbound.singleWhere(
        (e) => e.type == KnowledgeMessageType.snapshotRes,
      );
      expect(snapRes.correlationId, 'snap-req-1');
      expect(snapRes.payload['ok'], isTrue);
      final snap = KnowledgeSnapshot.fromJson(
        (snapRes.payload['snapshot']! as Map<Object?, Object?>)
            .cast<String, Object?>(),
      );
      expect(snap.rev, 3);
      expect(snap.authorityNodeId, 'desktop-primary');
      expect(snap.overlays, hasLength(3));

      // Patches request afterRev=1 returns rev 2 & 3 with requiresSnapshot=false.
      outbound.clear();
      service.handleHubEnvelope(
        HubEnvelope(
          type: KnowledgeMessageType.patchesReq,
          id: 'patches-req-1',
          nodeId: 'desktop-primary',
          payload: const <String, Object?>{'afterRev': 1, 'limit': 50},
        ),
      );
      final patchesRes = outbound.singleWhere(
        (e) => e.type == KnowledgeMessageType.patchesRes,
      );
      expect(patchesRes.correlationId, 'patches-req-1');
      expect(patchesRes.payload['ok'], isTrue);
      expect(patchesRes.payload['currentRev'], 3);
      expect(patchesRes.payload['requiresSnapshot'], isFalse);
      final patches = (patchesRes.payload['patches']! as List<Object?>)
          .cast<Map<Object?, Object?>>()
          .map((m) => CurationPatch.fromJson(m.cast<String, Object?>()))
          .toList();
      expect(patches.map((p) => p.rev), <int?>[2, 3]);

      // Out-of-bounds afterRev > currentRev signals requiresSnapshot=true.
      outbound.clear();
      service.handleHubEnvelope(
        HubEnvelope(
          type: KnowledgeMessageType.patchesReq,
          id: 'patches-req-future',
          nodeId: 'desktop-primary',
          payload: const <String, Object?>{'afterRev': 99},
        ),
      );
      final futureRes = outbound.singleWhere(
        (e) => e.type == KnowledgeMessageType.patchesRes,
      );
      expect(futureRes.payload['requiresSnapshot'], isTrue);
      expect(futureRes.payload['patches'], isEmpty);
    });

    test(
      'counter-triggered autoWithUndo compaction runs without timers and supports full undo',
      () {
        final autoOutbound = <HubEnvelope>[];
        var autoClock = 1766800000000;
        final autoService = KnowledgeService(
          store: KnowledgeSqliteStore.inMemory(authorityNodeId: 'desktop-auto'),
          ownsStore: true,
          clock: () => autoClock,
          getLocalNodeId: () => 'desktop-auto',
          sendHubEnvelope: autoOutbound.add,
          isHubConnected: () => true,
          autoCompactEnabled: true,
          compactionSessionThreshold: 4,
          compactionTagThreshold: 99,
        );
        addTearDown(autoService.dispose);

        // File 4 unfiled Inbox sessions sharing the same tag ("astronomy") -> triggers
        // Inbox tag-cluster folder promotion on the 4th commit.
        for (var i = 1; i <= 4; i++) {
          autoClock += 1000;
          autoService.commitPatch(
            CurationPatch(
              patchId: 'inbox-p-$i',
              clientOpId: 'inbox-op-$i',
              baseRev: autoService.currentRev,
              actor: CurationActor.agent,
              deviceId: 'desktop-auto',
              ops: <CurationOp>[
                CurationOp(
                  op: 'file_session',
                  fields: <String, Object?>{
                    'anchor': <String, Object?>{
                      'nodeId': 'desktop-auto',
                      'sessionId': 'astro-$i',
                    },
                    'tags': const <String>['astronomy'],
                    'digestSummary': 'Observation log #$i',
                  },
                ),
              ],
              createdAtMs: autoClock,
            ),
          );
        }

        // Compaction ran synchronously on the 4th commit (rev 4 + compaction rev 5).
        expect(autoService.lastAutoCompactionPatchId, isNotNull);
        expect(autoService.currentRev, 5);
        expect(autoService.store.getFolder('fld-auto-astronomy'), isNotNull);
        expect(autoService.newlyTaggedSessionsSinceCompaction, 0);

        // Undo reverts the auto-compaction cleanly and emits knowledge.changed at rev 6.
        final undoRes = autoService.undoPatch(
          autoService.lastAutoCompactionPatchId!,
        );
        expect(undoRes.ok, isTrue);
        expect(undoRes.rev, 6);
        expect(autoService.store.getFolder('fld-auto-astronomy'), isNull);
        expect(
          autoService.store.getOverlay('desktop-auto::astro-1')?.folderId,
          isNull,
        );
        expect(
          autoOutbound.where((e) => e.type == KnowledgeMessageType.changed).last.payload['rev'],
          6,
        );
        expect(autoService.memoryParticipantId, 'knowledge');
        expect(autoService.collectMemoryBudgets(), isNotEmpty);
      },
    );

    test(
      'returns invalid_patch error on malformed patch commit and requiresSnapshot on undo patch delta',
      () {
        // 1. Malformed patch payload never crashes handleHubEnvelope and responds with error.
        outbound.clear();
        final handledMalformed = service.handleHubEnvelope(
          HubEnvelope(
            type: KnowledgeMessageType.patchCommitReq,
            id: 'req-malformed',
            nodeId: 'desktop-primary',
            payload: <String, Object?>{
              'patch': <String, Object?>{
                'patchId': '',
                'clientOpId': 'op-bad',
                'ops': <Object?>[],
              },
            },
          ),
        );
        expect(handledMalformed, isTrue);
        final errRes = outbound.singleWhere(
          (e) => e.type == KnowledgeMessageType.patchCommitRes,
        );
        expect(errRes.correlationId, 'req-malformed');
        expect(errRes.payload['ok'], isFalse);
        expect(errRes.payload['conflictCode'], 'invalid_patch');

        // 2. Commit a patch then undo it -> patches.req spanning the undo patch signals requiresSnapshot=true.
        final commitRes = service.commitPatch(
          CurationPatch(
            patchId: 'p-undo-target',
            clientOpId: 'op-undo-target',
            baseRev: 0,
            actor: CurationActor.user,
            deviceId: 'desktop-primary',
            ops: const <CurationOp>[
              CurationOp(
                op: 'upsert_folder',
                fields: <String, Object?>{
                  'folderId': 'fld-temp',
                  'name': 'Temp Folder',
                },
              ),
            ],
            createdAtMs: clockMs,
          ),
        );
        expect(commitRes.ok, isTrue);
        final undoRes = service.undoPatch('p-undo-target');
        expect(undoRes.ok, isTrue);
        expect(service.currentRev, 2);

        outbound.clear();
        service.handleHubEnvelope(
          HubEnvelope(
            type: KnowledgeMessageType.patchesReq,
            id: 'patches-across-undo',
            nodeId: 'desktop-primary',
            payload: const <String, Object?>{'afterRev': 0, 'limit': 50},
          ),
        );
        final deltaRes = outbound.singleWhere(
          (e) => e.type == KnowledgeMessageType.patchesRes,
        );
        expect(deltaRes.correlationId, 'patches-across-undo');
        expect(deltaRes.payload['ok'], isTrue);
        expect(deltaRes.payload['currentRev'], 2);
        expect(deltaRes.payload['requiresSnapshot'], isTrue);
        expect(deltaRes.payload['patches'], isEmpty);
      },
    );

    test(
      'deriveTenantUserPartitionKey produces distinct non-secret keys and rebindTenant isolates tenants cleanly',
      () {
        final keyA = KnowledgeService.deriveTenantUserPartitionKey(
          hubToken: 'secret-token-alpha',
        );
        final keyB = KnowledgeService.deriveTenantUserPartitionKey(
          hubToken: 'secret-token-beta',
        );
        expect(keyA, isNotEmpty);
        expect(keyB, isNotEmpty);
        expect(keyA, isNot(equals(keyB)));
        expect(keyA, isNot(contains('secret-token')));
        expect(
          KnowledgeService.deriveTenantUserPartitionKey(
            hubToken: 'secret-token-alpha',
          ),
          equals(keyA),
        );

        var notifications = 0;
        service.addListener(() => notifications++);

        // Seed tenant A state and prime tagsById memoization cache.
        service.fileSession(
          sessionId: 'sess-tenant-a',
          tags: const <String>['alpha-only'],
          actor: CurationActor.user,
          reason: 'test_seed',
        );
        expect(service.tagsById.containsKey('tag-alpha-only'), isTrue);

        // Rebinding to the same partition (with unnormalized URL casing/slash) is a no-op.
        final noopRebind = service.rebindTenant(
          hubServerId: 'LOCAL',
          userId: '',
          authorityNodeId: 'desktop-primary',
        );
        expect(noopRebind, isFalse);

        // Rebinding to a different tenant isolates state, invalidates tagsById, and notifies listeners.
        final beforeNotify = notifications;
        final rebound = service.rebindTenant(
          hubServerId: 'https://hub.example.com',
          userId: keyB,
          authorityNodeId: 'desktop-tenant-b',
        );
        expect(rebound, isTrue);
        expect(notifications, greaterThan(beforeNotify));
        expect(service.currentRev, 0);
        expect(service.findOverlayForSession('sess-tenant-a'), isNull);
        expect(service.tagsById, isEmpty);
      },
    );

    test(
      'exposes headless Stage 2 KB APIs with UNIQUE(client_op_id) idempotency, graph edges, consolidation, and undo',
      () {
        service.upsertFolder(
          folderId: 'fld-dev',
          name: 'Engineering',
          scope: 'personalMesh',
          radarEligible: true,
          actor: CurationActor.user,
          reason: 'seed_folder',
        );

        // 1. crystallizeCard with explicit clientOpId is idempotent.
        final first = service.crystallizeCard(
          cardId: 'card-arch-1',
          title: 'ADR 0016 Local-First Search',
          summary: 'Use SQLite FTS5 as zero-dependency default search engine.',
          entities: const <String>['SQLite FTS5', 'ADR 0016'],
          topicTags: const <String>['architecture', 'sqlite'],
          updateFolder: true,
          folderId: 'fld-dev',
          anchors: const <SourceAnchor>[
            SourceAnchor(
              nodeId: 'desktop-primary',
              sessionId: 'sess-arch-1',
              entryId: 'entry-1',
            ),
          ],
          scope: 'desktop',
          clientOpId: 'op-cryst-idem-1',
          actor: CurationActor.agent,
          reason: 'stage2_test',
        );
        expect(first.result.ok, isTrue);
        expect(first.result.duplicate, isFalse);
        expect(first.card?.id, 'card-arch-1');
        final revAfterFirst = service.currentRev;

        final retry = service.crystallizeCard(
          cardId: 'card-arch-1',
          title: 'ADR 0016 Local-First Search',
          summary: 'Use SQLite FTS5 as zero-dependency default search engine.',
          entities: const <String>['SQLite FTS5', 'ADR 0016'],
          topicTags: const <String>['architecture', 'sqlite'],
          updateFolder: true,
          folderId: 'fld-dev',
          anchors: const <SourceAnchor>[
            SourceAnchor(
              nodeId: 'desktop-primary',
              sessionId: 'sess-arch-1',
              entryId: 'entry-1',
            ),
          ],
          scope: 'desktop',
          clientOpId: 'op-cryst-idem-1',
          actor: CurationActor.agent,
          reason: 'stage2_test',
        );
        expect(retry.result.ok, isTrue);
        expect(retry.result.duplicate, isTrue);
        expect(service.currentRev, revAfterFirst);

        // 2. listCardsForSession & searchCards return the crystallized card.
        expect(
          service.listCardsForSession('sess-arch-1').map((c) => c.id),
          <String>['card-arch-1'],
        );
        expect(
          service.searchCards(query: 'FTS5', folderId: 'fld-dev').map((c) => c.id),
          <String>['card-arch-1'],
        );

        // 3. Crystallize a second card and create + reversibly remove a typed edge.
        final second = service.crystallizeCard(
          cardId: 'card-arch-2',
          title: 'ADR 0016 Scoped Supersedes',
          summary: 'Supersedes requires identical scope and never destroys history.',
          entities: const <String>['Anti-False-Supersede'],
          topicTags: const <String>['architecture'],
          updateFolder: true,
          folderId: 'fld-dev',
          anchors: const <SourceAnchor>[
            SourceAnchor(nodeId: 'desktop-primary', sessionId: 'sess-arch-2'),
          ],
          scope: 'desktop',
          actor: CurationActor.agent,
          reason: 'stage2_test',
        );
        expect(second.result.ok, isTrue);

        final linked = service.linkEdge(
          fromCardId: 'card-arch-2',
          toCardId: 'card-arch-1',
          edgeType: KnowledgeEdgeKind.supersedes,
          scope: 'desktop',
          actor: CurationActor.agent,
        );
        expect(linked.result.ok, isTrue);
        expect(linked.edge?.kind, KnowledgeEdgeKind.supersedes);

        final graph = service.readCardWithGraph('card-arch-1');
        expect(graph, isNotNull);
        expect(graph!.blockedByIsolation, isFalse);
        expect(graph.edges, hasLength(1));
        expect(graph.edges.single.fromId, 'card-arch-2');

        final unlinked = service.linkEdge(
          fromCardId: 'card-arch-2',
          toCardId: 'card-arch-1',
          edgeType: KnowledgeEdgeKind.supersedes,
          remove: true,
          actor: CurationActor.agent,
        );
        expect(unlinked.result.ok, isTrue);
        expect(service.readCardWithGraph('card-arch-1')!.edges, isEmpty);
        expect(
          service.readCardWithGraph(
            'card-arch-1',
            includeDeletedEdges: true,
          )!.edges,
          hasLength(1),
        );

        // 4. Seed enough cards to exercise consolidate dryRun -> CAS mismatch -> apply -> undo.
        for (var i = 3; i <= 6; i++) {
          service.crystallizeCard(
            cardId: 'card-arch-$i',
            title: 'Architecture Note $i',
            summary: 'Architecture pattern note #$i.',
            topicTags: const <String>['architecture'],
            updateFolder: true,
            folderId: 'fld-dev',
            anchors: <SourceAnchor>[
              SourceAnchor(nodeId: 'desktop-primary', sessionId: 'sess-arch-$i'),
            ],
            actor: CurationActor.agent,
            reason: 'seed_cluster',
          );
        }

        final dry = service.consolidate(dryRun: true, folderId: 'fld-dev');
        expect(dry.dryRun, isTrue);
        expect(dry.report.hasChanges, isTrue);

        final stale = service.consolidate(
          dryRun: false,
          folderId: 'fld-dev',
          expectedRev: 0,
        );
        expect(stale.commitResult?.ok, isFalse);
        expect(stale.commitResult?.conflictCode, 'compaction_stale');

        final applied = service.consolidate(
          dryRun: false,
          folderId: 'fld-dev',
          expectedRev: service.currentRev,
        );
        expect(applied.applied, isTrue);
        expect(applied.patchId, isNotNull);
        expect(
          service.store.listCards().where((c) => c.kind == KnowledgeCardKind.moc),
          hasLength(1),
        );

        final undone = service.undoPatch(applied.patchId!);
        expect(undone.ok, isTrue);
        expect(
          service.store.listCards().where((c) => c.kind == KnowledgeCardKind.moc),
          isEmpty,
        );
      },
    );

    test(
      'isPatchIsolationCompatible resolves delete_edge edgeId endpoints fail-closed across FolderScope.isolated',
      () {
        service.upsertFolder(
          folderId: 'fld-secret',
          name: 'Secret',
          scope: 'isolated',
          radarEligible: false,
          actor: CurationActor.user,
          reason: 'seed_secret',
        );
        service.upsertFolder(
          folderId: 'fld-public',
          name: 'Public',
          scope: 'personalMesh',
          radarEligible: true,
          actor: CurationActor.user,
          reason: 'seed_public',
        );

        service.crystallizeCard(
          cardId: 'card-iso-a',
          title: 'Secret A',
          summary: 'Isolated card A.',
          updateFolder: true,
          folderId: 'fld-secret',
          anchors: const <SourceAnchor>[
            SourceAnchor(nodeId: 'desktop-primary', sessionId: 'sess-iso-a'),
          ],
          actor: CurationActor.user,
          reason: 'seed_iso_a',
        );
        service.crystallizeCard(
          cardId: 'card-iso-b',
          title: 'Secret B',
          summary: 'Isolated card B.',
          updateFolder: true,
          folderId: 'fld-secret',
          anchors: const <SourceAnchor>[
            SourceAnchor(nodeId: 'desktop-primary', sessionId: 'sess-iso-b'),
          ],
          actor: CurationActor.user,
          reason: 'seed_iso_b',
        );
        final linked = service.linkEdge(
          fromCardId: 'card-iso-a',
          toCardId: 'card-iso-b',
          edgeType: KnowledgeEdgeKind.relatedTo,
          actor: CurationActor.user,
        );
        expect(linked.result.ok, isTrue);

        final unlinked = service.linkEdge(
          fromCardId: 'card-iso-a',
          toCardId: 'card-iso-b',
          edgeType: KnowledgeEdgeKind.relatedTo,
          remove: true,
          actor: CurationActor.user,
        );
        expect(unlinked.result.ok, isTrue);
        final deletePatch = service.store.findPatchById(unlinked.patchId)!;
        final foldersById = <String, TopicFolder>{
          for (final f in service.store.listFolders(includeArchived: true))
            f.id: f,
        };

        // Cross-isolation caller MUST be blocked from undoing an isolated delete_edge patch.
        expect(
          KnowledgeKbOperations.isPatchIsolationCompatible(
            store: service.store,
            patch: deletePatch,
            callerFolderId: 'fld-public',
            foldersById: foldersById,
          ),
          isFalse,
        );
        // Same isolated folder caller is allowed.
        expect(
          KnowledgeKbOperations.isPatchIsolationCompatible(
            store: service.store,
            patch: deletePatch,
            callerFolderId: 'fld-secret',
            foldersById: foldersById,
          ),
          isTrue,
        );
      },
    );

    test(
      'defaults autoCompactEnabled to false (no silent magic-counter compaction)',
      () {
        var localClock = 1766800000000;
        final defaultService = KnowledgeService(
          store: KnowledgeSqliteStore.inMemory(authorityNodeId: 'desktop-def'),
          ownsStore: true,
          clock: () => localClock,
        );
        addTearDown(defaultService.dispose);

        expect(defaultService.autoCompactEnabled, isFalse);

        for (var i = 1; i <= 16; i++) {
          localClock += 1000;
          defaultService.fileSession(
            sessionId: 'sess-astro-$i',
            tags: const <Object?>['astronomy'],
            actor: CurationActor.agent,
            reason: 'test_seed',
          );
        }

        // No silent auto-compaction fired after 16 writes.
        expect(defaultService.lastAutoCompactionPatchId, isNull);
        expect(defaultService.currentRev, 16);
        expect(
          defaultService.store.getFolder('fld-auto-astronomy'),
          isNull,
        );
      },
    );

    test(
      'crystallizeCard immediately attaches non-pinned atomic card to existing compatible MOC and undoes atomically',
      () {
        service.upsertFolder(
          folderId: 'fld-sports',
          name: 'Sports',
          scope: 'personalMesh',
          radarEligible: true,
          actor: CurationActor.user,
          reason: 'seed_folder',
        );
        final seedCard = service.crystallizeCard(
          cardId: 'card-seed-tt',
          title: 'Fan A Blade Weight',
          summary: 'Selected 87.7g Fan A blade.',
          topicTags: const <String>['table-tennis'],
          updateFolder: true,
          folderId: 'fld-sports',
          anchors: const <SourceAnchor>[
            SourceAnchor(nodeId: 'desktop-primary', sessionId: 'sess-tt-1'),
          ],
          actor: CurationActor.user,
          reason: 'seed_card',
        );
        expect(seedCard.result.ok, isTrue);

        final mocRes = service.crystallizeCard(
          cardId: 'moc-sports-tt',
          kind: KnowledgeCardKind.moc,
          title: 'Table Tennis Hub',
          summary: '- Fan A blade specs [#card-seed-tt]',
          topicTags: const <String>['table-tennis'],
          updateFolder: true,
          folderId: 'fld-sports',
          actor: CurationActor.user,
          reason: 'seed_moc',
        );
        expect(mocRes.result.ok, isTrue);

        // New non-pinned atomic card immediately receives belongs_to_moc edge in the same patch!
        final attached = service.crystallizeCard(
          cardId: 'card-d09c',
          title: 'D09C Forehand Rubber',
          summary: 'Use 75810 foam cleaner after sessions.',
          topicTags: const <String>['table-tennis'],
          updateFolder: true,
          folderId: 'fld-sports',
          anchors: const <SourceAnchor>[
            SourceAnchor(nodeId: 'desktop-primary', sessionId: 'sess-tt-2'),
          ],
          actor: CurationActor.agent,
          reason: 'agent_crystallize',
        );
        expect(attached.result.ok, isTrue);
        expect(attached.result.appliedOpCount, 2);

        final edges = service.store.listEdgesForCard(
          'card-d09c',
          kind: KnowledgeEdgeKind.belongsToMoc,
        );
        expect(edges, hasLength(1));
        expect(edges.single.toId, 'moc-sports-tt');

        // Single undo reverts BOTH the card and its instant belongs_to_moc edge cleanly.
        final undone = service.undoPatch(attached.patchId);
        expect(undone.ok, isTrue);
        expect(service.store.getCard('card-d09c'), isNull);
        expect(
          service.store.listEdgesForCard(
            'card-d09c',
            kind: KnowledgeEdgeKind.belongsToMoc,
          ),
          isEmpty,
        );

        // Pinned atomic card is NOT auto-attached.
        final pinned = service.crystallizeCard(
          cardId: 'card-pinned-tt',
          title: 'Pinned Personal Note',
          summary: 'Keep standalone.',
          topicTags: const <String>['table-tennis'],
          updateFolder: true,
          folderId: 'fld-sports',
          userPinned: true,
          anchors: const <SourceAnchor>[
            SourceAnchor(nodeId: 'desktop-primary', sessionId: 'sess-tt-3'),
          ],
          actor: CurationActor.user,
          reason: 'user_pinned_card',
        );
        expect(pinned.result.ok, isTrue);
        expect(pinned.result.appliedOpCount, 1);
        expect(
          service.store.listEdgesForCard(
            'card-pinned-tt',
            kind: KnowledgeEdgeKind.belongsToMoc,
          ),
          isEmpty,
        );

        // Rejected atomic card write (empty anchors) MUST fail with no_effective_ops
        // and create ZERO ghost belongs_to_moc edges.
        final emptyAnchorRes = service.crystallizeCard(
          cardId: 'card-ghost-empty-anchors',
          title: 'Ghost Card',
          summary: 'Should not create dangling edge.',
          topicTags: const <String>['table-tennis'],
          updateFolder: true,
          folderId: 'fld-sports',
          anchors: const <SourceAnchor>[],
          actor: CurationActor.agent,
          reason: 'invalid_empty_anchors',
        );
        expect(emptyAnchorRes.result.ok, isFalse);
        expect(emptyAnchorRes.result.conflictCode, 'no_effective_ops');
        expect(service.store.getCard('card-ghost-empty-anchors'), isNull);
        expect(
          service.store.listEdgesForCard(
            'card-ghost-empty-anchors',
            kind: KnowledgeEdgeKind.belongsToMoc,
          ),
          isEmpty,
        );

        // Unknown/dangling folderId on overlay fails closed in buildContextRadar.
        service.fileSession(
          sessionId: 'sess-dangling-folder',
          updateFolder: true,
          folderId: 'fld-nonexistent',
          actor: CurationActor.user,
          reason: 'seed_dangling',
        );
        final danglingRadar = service.buildContextRadar(
          sessionId: 'sess-dangling-folder',
          forceIsolatedIfUnfiled: false,
        );
        expect(danglingRadar.isolated, isTrue);
        expect(danglingRadar.promptText, isEmpty);
      },
    );
  });
}
