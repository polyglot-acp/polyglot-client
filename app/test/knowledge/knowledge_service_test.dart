import 'package:flutter_test/flutter_test.dart';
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
  });
}
