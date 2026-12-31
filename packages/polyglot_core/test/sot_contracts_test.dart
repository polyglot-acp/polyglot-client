import 'package:polyglot_core/polyglot_core.dart';
import 'package:test/test.dart';

void main() {
  group('LocalNodeIdentity', () {
    test('unifies localEngineNodeId and pairedDeviceId checks', () {
      final id = LocalNodeIdentity(
        localEngineNodeId: 'desktop-ffi',
        pairedDeviceId: 'dev_desktop_alpha',
      );
      expect(id.isPaired, isTrue);
      expect(id.effectiveNodeId, 'dev_desktop_alpha');
      expect(id.isLocal(null), isTrue);
      expect(id.isLocal(''), isTrue);
      expect(id.isLocal('   '), isTrue);
      expect(id.isLocal('desktop-ffi'), isTrue);
      expect(id.isLocal('  desktop-ffi '), isTrue);
      expect(id.isLocal('dev_desktop_alpha'), isTrue);
      expect(id.isLocal('dev_other_peer'), isFalse);

      expect(id.matchesExplicit(null), isFalse);
      expect(id.matchesExplicit(''), isFalse);
      expect(id.matchesExplicit('desktop-ffi'), isTrue);
      expect(id.matchesExplicit('dev_desktop_alpha'), isTrue);
      expect(id.matchesExplicit('dev_other_peer'), isFalse);

      expect(id.isRemote(null), isFalse);
      expect(id.isRemote(''), isFalse);
      expect(id.isRemote('desktop-ffi'), isFalse);
      expect(id.isRemote('dev_desktop_alpha'), isFalse);
      expect(id.isRemote('dev_other_peer'), isTrue);
    });

    test('falls back to localEngineNodeId when unpaired', () {
      final unpaired = LocalNodeIdentity(localEngineNodeId: 'desktop-ffi');
      expect(unpaired.isPaired, isFalse);
      expect(unpaired.effectiveNodeId, 'desktop-ffi');
      expect(unpaired.isLocal('desktop-ffi'), isTrue);
      expect(unpaired.isLocal('dev_remote_1'), isFalse);
      expect(unpaired.isRemote('dev_remote_1'), isTrue);
    });

    test('integrates seamlessly with HubChildCompletionRouting', () {
      final identity = LocalNodeIdentity(
        localEngineNodeId: 'desktop-ffi',
        pairedDeviceId: 'node-desktop-a',
      );
      expect(
        HubChildCompletionRouting.isLocalNodeRef(
          'desktop-ffi',
          identity: identity,
        ),
        isTrue,
      );
      expect(
        HubChildCompletionRouting.isLocalNodeRef(
          'node-desktop-a',
          identity: identity,
        ),
        isTrue,
      );
      expect(
        HubChildCompletionRouting.isLocalNodeRef(
          'node-desktop-b',
          identity: identity,
        ),
        isFalse,
      );
      final outbound = HubChildCompletionRouting.prepareOutboundPayload(
        payload: const <String, Object?>{
          'sourceNodeId': 'desktop-ffi',
          'parentNodeId': 'node-desktop-b',
          'parentSessionId': 'sess-parent',
        },
        identity: identity,
        isRegisteredAsNode: true,
      );
      expect(outbound, isNotNull);
      expect(outbound!['sourceNodeId'], 'node-desktop-a');
      expect(outbound['parentNodeId'], 'node-desktop-b');

      final inboundEcho = HubChildCompletionRouting.prepareInboundForLocalEngine(
        payload: const <String, Object?>{
          'sourceNodeId': 'node-desktop-a',
          'parentNodeId': 'node-desktop-a',
          'parentSessionId': 'sess-parent',
        },
        identity: identity,
      );
      expect(inboundEcho, isNull);

      final inboundValid = HubChildCompletionRouting.prepareInboundForLocalEngine(
        payload: const <String, Object?>{
          'sourceNodeId': 'node-desktop-b',
          'parentNodeId': 'node-desktop-a',
          'parentSessionId': 'sess-parent',
        },
        identity: identity,
      );
      expect(inboundValid, isNotNull);
      expect(inboundValid!['parentNodeId'], 'desktop-ffi');
    });
  });

  group('HubDeltaOpKind', () {
    test('covers all 24 canonical acpd/hub-protocol-v1 ops with unique wireNames', () {
      const expectedWireNames = <String>{
        'entry_append',
        'text_append',
        'entry_finalize',
        'tool_call_patch',
        'thought_patch',
        'local_shell_patch',
        'plan_replace',
        'goal_update',
        'usage_update',
        'config_options_replace',
        'commands_replace',
        'status_update',
        'title_update',
        'session_meta_update',
        'entry_update',
        'queue_replace',
        'affinities_replace',
        'steer_state_update',
        'background_tasks_replace',
        'mainline_reset',
        'mainline_undo_reset',
        'side_branches_replace',
        'branch_handles_replace',
        'subagents_replace',
      };
      final actualWireNames = HubDeltaOpKind.values
          .map((k) => k.wireName)
          .toSet();
      expect(actualWireNames, equals(expectedWireNames));
      expect(actualWireNames.length, HubDeltaOpKind.values.length);

      for (final kind in HubDeltaOpKind.values) {
        expect(HubDeltaOpKind.tryParse(kind.wireName), kind);
      }
      expect(HubDeltaOpKind.tryParse('thought_append'), isNull);
      expect(HubDeltaOpKind.tryParse('tool_output_append'), isNull);
      expect(HubDeltaOpKind.tryParse(null), isNull);
    });

    test('boundCatalogSubagents enforces maxCount, active-first retention, and UTF-8 field caps', () {
      final records = <SubagentRecord>[
        for (var i = 0; i < 80; i++)
          SubagentRecord(
            id: 'sub-$i',
            title: 'T' * 400,
            description: 'D' * 700,
            status: i == 3 ? SubagentStatus.running : SubagentStatus.completed,
            entryCount: i,
          ),
      ];
      final bounded = boundCatalogSubagents(records);
      expect(bounded.length, kMaxCatalogSubagents);
      expect(bounded.any((r) => r.id == 'sub-3'), isTrue);
      expect(bounded.last.id, 'sub-79');
      expect(bounded.first.title!.length, lessThanOrEqualTo(kMaxSubagentTitleBytes));
      expect(bounded.first.description!.length, lessThanOrEqualTo(kMaxSubagentDescriptionBytes));

      // Omitted status defaults cleanly to idle (matches schema required=["id"]).
      final minimal = SubagentRecord.fromJson(const <String, Object?>{'id': 'sub-min'});
      expect(minimal.status, SubagentStatus.idle);
      expect(minimal.entryCount, 0);
    });

    test('isStreamingOnlyOp treats terminalExitCode and structural fields as non-streaming', () {
      expect(
        HubDeltaOpKind.isStreamingOnlyOp(const <String, Object?>{
          'op': 'text_append',
          'entryId': 'e1',
          'delta': 'hi',
        }),
        isTrue,
      );
      expect(
        HubDeltaOpKind.isStreamingOnlyOp(const <String, Object?>{
          'op': 'tool_call_patch',
          'entryId': 'e1',
          'terminalOutputDelta': 'stdout\n',
        }),
        isTrue,
      );
      expect(
        HubDeltaOpKind.isStreamingOnlyOp(const <String, Object?>{
          'op': 'tool_call_patch',
          'entryId': 'e1',
          'rawOutput': 'final output',
          'terminalOutputDelta': 'stdout\n',
        }),
        isFalse,
      );
      expect(
        HubDeltaOpKind.isStreamingOnlyOp(const <String, Object?>{
          'op': 'tool_call_patch',
          'entryId': 'e1',
          'terminalExitCode': 0,
        }),
        isFalse,
      );
      expect(
        HubDeltaOpKind.isStreamingOnlyOp(const <String, Object?>{
          'op': 'tool_call_patch',
          'entryId': 'e1',
          'status': 'completed',
        }),
        isFalse,
      );
      expect(
        HubDeltaOpKind.isStreamingOnlyOp(const <String, Object?>{
          'op': 'config_options_replace',
        }),
        isFalse,
      );
      expect(
        HubDeltaOpKind.isStreamingOnlyOp(const <String, Object?>{
          'op': 'steer_state_update',
        }),
        isFalse,
      );
      expect(
        HubDeltaOpKind.isStreamingOnlyOp(const <String, Object?>{
          'op': 'background_tasks_replace',
        }),
        isFalse,
      );
      expect(
        HubDeltaOpKind.isStreamingOnlyOp(const <String, Object?>{
          'op': 'thought_append',
        }),
        isFalse,
      );
      // Malformed non-String wire op/entry.type degrades safely without TypeError.
      expect(
        HubDeltaOpKind.isStreamingOnlyOp(const <String, Object?>{
          'op': 123,
        }),
        isFalse,
      );
      expect(
        StreamingDeltaCoalescer.isStreamingOnlyDeltaOps(const <Object?>[
          <String, Object?>{'op': 'text_append', 'delta': 'ok'},
          <String, Object?>{'op': 123},
        ]),
        isFalse,
      );
      expect(
        HubDeltaOpKind.payloadAffectsInventory(const <String, Object?>{
          'ops': <Object?>[
            <String, Object?>{'op': 42},
            <String, Object?>{
              'op': 'entry_append',
              'entry': <String, Object?>{'type': 99},
            },
          ],
        }),
        isFalse,
      );
    });

    test('payloadAffectsInventory matches canonical inventory-mutating ops', () {
      expect(
        HubDeltaOpKind.payloadAffectsInventory(const <String, Object?>{
          'ops': <Object?>[
            <String, Object?>{'op': 'text_append'},
            <String, Object?>{'op': 'status_update', 'status': 'running'},
          ],
        }),
        isTrue,
      );
      expect(
        HubDeltaOpKind.payloadAffectsInventory(const <String, Object?>{
          'ops': <Object?>[
            <String, Object?>{'op': 'title_update', 'title': 'Renamed'},
          ],
        }),
        isTrue,
      );
      expect(
        HubDeltaOpKind.payloadAffectsInventory(const <String, Object?>{
          'ops': <Object?>[
            <String, Object?>{'op': 'session_meta_update'},
          ],
        }),
        isTrue,
      );
      expect(
        HubDeltaOpKind.payloadAffectsInventory(const <String, Object?>{
          'ops': <Object?>[
            <String, Object?>{'op': 'text_append'},
            <String, Object?>{'op': 'usage_update'},
            <String, Object?>{'op': 'background_tasks_replace'},
          ],
        }),
        isFalse,
      );
    });
  });

  group('KnowledgeConflictCode', () {
    test('wireNames are unique and round-trip via tryParse', () {
      final seen = <String>{};
      for (final code in KnowledgeConflictCode.values) {
        expect(seen.add(code.wireName), isTrue, reason: code.wireName);
        expect(KnowledgeConflictCode.tryParse(code.wireName), code);
        expect(KnowledgeConflictCode.tryParse('  ${code.wireName}  '), code);
      }
      expect(KnowledgeConflictCode.tryParse('unknown_code'), isNull);
      expect(KnowledgeConflictCode.tryParse(null), isNull);
    });

    test('marks permanent rejections and HTTP statuses accurately', () {
      const expectedPermanent = <KnowledgeConflictCode>[
        KnowledgeConflictCode.cardPinned,
        KnowledgeConflictCode.edgeProtected,
        KnowledgeConflictCode.patchProtected,
        KnowledgeConflictCode.cloudEmbeddingIsolatedForbidden,
        KnowledgeConflictCode.cardNotFound,
        KnowledgeConflictCode.edgeNotFound,
        KnowledgeConflictCode.folderNotFound,
        KnowledgeConflictCode.isolationBoundaryCrossed,
        KnowledgeConflictCode.invalidSupersedesScope,
        KnowledgeConflictCode.invalidSupersedesEndpoints,
        KnowledgeConflictCode.groundingFailed,
        KnowledgeConflictCode.duplicatePatchId,
      ];
      for (final code in expectedPermanent) {
        expect(code.isPermanentRejection, isTrue, reason: code.wireName);
        expect(
          KnowledgeConflictCode.isPermanentWireCode(code.wireName),
          isTrue,
          reason: code.wireName,
        );
      }

      expect(KnowledgeConflictCode.compactionStale.isPermanentRejection, isTrue);
      expect(KnowledgeConflictCode.busy.isPermanentRejection, isFalse);
      expect(
        KnowledgeConflictCode.distillationTimeout.isPermanentRejection,
        isFalse,
      );
      expect(KnowledgeConflictCode.cardPinned.httpStatus, 403);
      expect(KnowledgeConflictCode.edgeProtected.httpStatus, 403);
      expect(KnowledgeConflictCode.patchProtected.httpStatus, 403);
      expect(
        KnowledgeConflictCode.cloudEmbeddingIsolatedForbidden.httpStatus,
        403,
      );
      expect(KnowledgeConflictCode.isolationBoundaryCrossed.httpStatus, 403);
      expect(KnowledgeConflictCode.cardNotFound.httpStatus, 404);
      expect(KnowledgeConflictCode.edgeNotFound.httpStatus, 404);
      expect(KnowledgeConflictCode.folderNotFound.httpStatus, 404);
      expect(KnowledgeConflictCode.compactionStale.httpStatus, 409);
      expect(KnowledgeConflictCode.invalidPatch.httpStatus, 400);
      expect(
        KnowledgeConflictCode.httpStatusForWireCode('card_pinned'),
        403,
      );
      expect(
        KnowledgeConflictCode.httpStatusForWireCode('unknown_xyz', fallback: 422),
        422,
      );

      final result = KnowledgeCommitResult(
        ok: false,
        rev: 1,
        conflictCode: KnowledgeConflictCode.cardPinned.wireName,
        error: 'pinned',
      );
      expect(result.conflictKind, KnowledgeConflictCode.cardPinned);
    });

    test('KnowledgeEngine.syncFollower drops permanent rejections without blocking queued patches, while retaining transient rejections', () async {
      final store = InMemoryKnowledgeStore(authorityNodeId: 'authority-1');
      final engine = KnowledgeEngine(store);

      CurationPatch makePatch(String id) => CurationPatch(
        patchId: 'patch-$id',
        clientOpId: 'op-$id',
        baseRev: 0,
        actor: CurationActor.user,
        deviceId: 'mobile-1',
        ops: const <CurationOp>[],
        createdAtMs: 1,
      );

      store.enqueueOutbox(makePatch('perm-no-ops'));
      store.enqueueOutbox(makePatch('perm-grounding'));
      store.enqueueOutbox(makePatch('perm-folder-cap'));
      store.enqueueOutbox(makePatch('perm-isolation'));
      store.enqueueOutbox(makePatch('ok-after-perm'));
      store.enqueueOutbox(makePatch('transient-busy'));
      store.enqueueOutbox(makePatch('blocked-behind-busy'));

      final attempted = <String>[];
      final responses = <String, KnowledgeCommitResult>{
        'op-perm-no-ops': KnowledgeCommitResult(
          ok: false,
          rev: 1,
          conflictCode: KnowledgeConflictCode.noEffectiveOps.wireName,
        ),
        'op-perm-grounding': KnowledgeCommitResult(
          ok: false,
          rev: 1,
          conflictCode: KnowledgeConflictCode.groundingFailed.wireName,
        ),
        'op-perm-folder-cap': KnowledgeCommitResult(
          ok: false,
          rev: 1,
          conflictCode: KnowledgeConflictCode.folderCapReached.wireName,
        ),
        'op-perm-isolation': KnowledgeCommitResult(
          ok: false,
          rev: 1,
          conflictCode: KnowledgeConflictCode.isolationBoundaryCrossed.wireName,
        ),
        'op-ok-after-perm': const KnowledgeCommitResult(ok: true, rev: 2),
        'op-transient-busy': KnowledgeCommitResult(
          ok: false,
          rev: 2,
          conflictCode: KnowledgeConflictCode.busy.wireName,
        ),
      };

      final syncPort = _FakeSyncPort(
        onCommit: (patch) {
          attempted.add(patch.clientOpId);
          return responses[patch.clientOpId] ??
              const KnowledgeCommitResult(ok: true, rev: 2);
        },
      );

      await engine.syncFollower(
        syncPort: syncPort,
        authorityNodeId: 'authority-1',
      );

      expect(
        attempted,
        equals(<String>[
          'op-perm-no-ops',
          'op-perm-grounding',
          'op-perm-folder-cap',
          'op-perm-isolation',
          'op-ok-after-perm',
          'op-transient-busy',
        ]),
      );
      expect(
        store.peekOutbox().map((p) => p.clientOpId).toList(),
        equals(<String>['op-transient-busy', 'op-blocked-behind-busy']),
      );
    });
  });

  group('ApprovalModeKind & approvalModeKindForId', () {
    test('classifies compound mode IDs deterministically without substring traps', () {
      expect(approvalModeKindForId('auto-edit'), ApprovalModeKind.acceptEdits);
      expect(approvalModeKindForId('auto_edit'), ApprovalModeKind.acceptEdits);
      expect(
        approvalModeKindForId('workspace-access'),
        ApprovalModeKind.acceptEdits,
      );
      expect(
        approvalModeKindForId('workspace-write'),
        ApprovalModeKind.acceptEdits,
      );
      expect(
        approvalModeKindForId('accept-edits'),
        ApprovalModeKind.acceptEdits,
      );
      expect(
        approvalModeKindForId('acceptEdits'),
        ApprovalModeKind.acceptEdits,
      );
      expect(
        approvalModeKindForId('custom-auto-edit'),
        ApprovalModeKind.acceptEdits,
      );

      expect(approvalModeKindForId('auto'), ApprovalModeKind.auto);
      expect(approvalModeKindForId('full-auto'), ApprovalModeKind.auto);
      expect(
        approvalModeKindForId('bypass-permissions'),
        ApprovalModeKind.bypass,
      );
      expect(approvalModeKindForId('yolo'), ApprovalModeKind.bypass);
      expect(approvalModeKindForId('plan'), ApprovalModeKind.plan);
      expect(approvalModeKindForId('read-only'), ApprovalModeKind.ask);
      expect(
        approvalModeKindForId('workspace-readonly'),
        ApprovalModeKind.ask,
      );
      expect(approvalModeKindForId('ask-edits'), ApprovalModeKind.ask);
      expect(approvalModeKindForId('confirm-edits'), ApprovalModeKind.ask);
      expect(approvalModeKindForId('manual-edit'), ApprovalModeKind.ask);
      expect(approvalModeKindForId('workspace-ask'), ApprovalModeKind.ask);
      expect(approvalModeKindForId('no-auto-edit'), ApprovalModeKind.ask);
      expect(approvalModeKindForId('ask-bypass'), ApprovalModeKind.ask);
      expect(approvalModeKindForId('automobile'), ApprovalModeKind.ask);
      expect(approvalModeKindForId('default'), ApprovalModeKind.ask);
      expect(approvalModeKindForId(null), ApprovalModeKind.ask);

      // Fail-closed security boundary for edit auto-approval.
      for (final modeId in const <String>[
        'accept-edits',
        'acceptEdits',
        'auto-edit',
        'auto-edits',
        'workspace-write',
        'workspace-access',
      ]) {
        expect(isCanonicalEditAutoApproveModeId(modeId), isTrue, reason: modeId);
      }
      for (final modeId in const <String>[
        'agent',
        'custom-auto-edit',
        'ask-edits',
        'confirm-edits',
        'workspace-ask',
        'workspace-readonly',
        'no-auto-edit',
        'auto',
        'bypass-permissions',
        'plan',
        'read-only',
        'default',
      ]) {
        expect(isCanonicalEditAutoApproveModeId(modeId), isFalse, reason: modeId);
      }
      expect(isCanonicalEditAutoApproveModeId(null), isFalse);
    });
  });
}

final class _FakeSyncPort implements KnowledgeSyncPort {
  _FakeSyncPort({required this.onCommit});

  final KnowledgeCommitResult Function(CurationPatch patch) onCommit;

  @override
  Future<KnowledgeCommitResult> commitPatch({
    required String authorityNodeId,
    required CurationPatch patch,
  }) async => onCommit(patch);

  @override
  Future<({int currentRev, List<CurationPatch> patches, bool requiresSnapshot})>
  fetchPatches({
    required String authorityNodeId,
    required int afterRev,
    int limit = 200,
  }) async => (
    currentRev: afterRev,
    patches: const <CurationPatch>[],
    requiresSnapshot: false,
  );

  @override
  Future<KnowledgeSnapshot> fetchSnapshot({
    required String authorityNodeId,
    bool includePruned = false,
    bool includeArchived = false,
  }) async => KnowledgeSnapshot(
    rev: 0,
    authorityNodeId: authorityNodeId,
    generatedAtMs: 0,
  );
}
