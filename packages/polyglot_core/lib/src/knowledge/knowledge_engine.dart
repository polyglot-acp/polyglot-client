import 'grounding_validator.dart';
import 'knowledge_conflict_code.dart';
import 'knowledge_models.dart';
import 'knowledge_ports.dart';
import 'tag_normalizer.dart';

/// Internal control-flow exception thrown inside [KnowledgeStore.runInTransaction]
/// so hard invariant violations (e.g. failed MOC grounding or cross-scope
/// `supersedes`) roll back the entire patch atomically.
final class _PatchAbortException implements Exception {
  const _PatchAbortException(this.conflictCode, this.message);

  final KnowledgeConflictCode conflictCode;
  final String message;
}

/// Deterministic single-leader knowledge & session taxonomy engine (`ADR 0016`).
///
/// Implements the 5-rule linear `rev` sync & conflict semantics:
/// 1. `UNIQUE(clientOpId)` idempotency on commit.
/// 2. Monotonic linear `rev` assignment on Primary Knowledge Authority.
/// 3. Commutative set-merge for tags/anchors/edges + write-time `TagAlias` folding.
/// 4. Human authority precedence (`userPinned` & `actor: user` outrank `agent`/`librarian`).
/// 5. Optimistic CAS (`expectedRev`) guarding compaction (`compaction_stale`) + reversible `undo`.
class KnowledgeEngine {
  KnowledgeEngine(
    this.store, {
    KnowledgeClock? clock,
    GroundingValidator? groundingValidator,
  })  : _clock = clock ?? systemKnowledgeClockMs,
        _groundingValidator = groundingValidator ?? const GroundingValidator();

  final KnowledgeStore store;
  final KnowledgeClock _clock;
  final GroundingValidator _groundingValidator;

  /// Builds a fresh [AliasResolver] over the store's current tags and aliases.
  AliasResolver get aliasResolver => AliasResolver(
        tags: store.listTags(includePruned: true),
        aliases: store.listAliases(),
      );

  /// Commits [patch] atomically on the Primary Knowledge Authority (or local store).
  KnowledgeCommitResult commitPatch(CurationPatch patch) {
    if (patch.clientOpId.trim().isEmpty) {
      return KnowledgeCommitResult(
        ok: false,
        rev: store.currentRev,
        conflictCode: KnowledgeConflictCode.invalidPatch.wireName,
        error: 'clientOpId must be non-empty',
      );
    }
    if (patch.patchId.trim().isEmpty) {
      return KnowledgeCommitResult(
        ok: false,
        rev: store.currentRev,
        conflictCode: KnowledgeConflictCode.invalidPatch.wireName,
        error: 'patchId must be non-empty',
      );
    }
    if (patch.ops.isEmpty) {
      return KnowledgeCommitResult(
        ok: false,
        rev: store.currentRev,
        conflictCode: KnowledgeConflictCode.invalidPatch.wireName,
        error: 'patch must contain at least one op',
      );
    }

    try {
      return store.runInTransaction(() {
        // Rule 1: UNIQUE(clientOpId) idempotency for retries & reconnects.
        final existing = store.findPatchByClientOpId(patch.clientOpId);
        if (existing != null) {
          return KnowledgeCommitResult(
            ok: true,
            rev: existing.rev ?? store.currentRev,
            duplicate: true,
            appliedOpCount: existing.ops.length,
          );
        }

        if (store.findPatchById(patch.patchId) != null) {
          return KnowledgeCommitResult(
            ok: false,
            rev: store.currentRev,
            conflictCode: KnowledgeConflictCode.duplicatePatchId.wireName,
            error: 'patchId "${patch.patchId}" has already been committed',
          );
        }

        // Rule 5: Optimistic CAS guard for compaction patches.
        if (patch.expectedRev != null && patch.expectedRev != store.currentRev) {
          return KnowledgeCommitResult(
            ok: false,
            rev: store.currentRev,
            conflictCode: KnowledgeConflictCode.compactionStale.wireName,
            error:
                'expectedRev ${patch.expectedRev} does not match currentRev ${store.currentRev}',
          );
        }

        final now = patch.createdAtMs > 0 ? patch.createdAtMs : _clock();
        final undoBefore = store.exportSnapshot(generatedAtMs: now);

        var applied = 0;
        var skipped = 0;
        var affectsTagUsage = false;

        for (final op in patch.ops) {
          final didApply = _applyOp(op, actor: patch.actor, nowMs: now);
          if (didApply) {
            applied++;
            if (_opAffectsTagUsage(op.op)) {
              affectsTagUsage = true;
            }
          } else {
            skipped++;
          }
        }

        // Never bump rev, persist a no-op patch log row, or emit knowledge.changed
        // when every op in the patch was rejected/skipped (e.g. folder cap reached).
        if (applied == 0) {
          return KnowledgeCommitResult(
            ok: false,
            rev: store.currentRev,
            conflictCode: KnowledgeConflictCode.noEffectiveOps.wireName,
            appliedOpCount: 0,
            skippedOpCount: skipped,
            error: 'Patch produced no effective changes',
          );
        }

        if (affectsTagUsage) {
          _recomputeTagUsageCounts(nowMs: now);
        }

        final nextRev = store.currentRev + 1;
        final committed = patch.copyWith(rev: nextRev);
        store.recordCommittedPatch(
          committed,
          undoBeforeSnapshot: undoBefore,
        );

        return KnowledgeCommitResult(
          ok: true,
          rev: nextRev,
          duplicate: false,
          appliedOpCount: applied,
          skippedOpCount: skipped,
        );
      });
    } on _PatchAbortException catch (e) {
      return KnowledgeCommitResult(
        ok: false,
        rev: store.currentRev,
        conflictCode: e.conflictCode.wireName,
        error: e.message,
      );
    }
  }

  /// Reverts a previously committed [targetPatchId] by restoring its pre-mutation
  /// snapshot while advancing `rev` monotonically so followers converge linearly.
  KnowledgeCommitResult undoPatch({
    required String targetPatchId,
    required String newPatchId,
    required String clientOpId,
    required String deviceId,
    CurationActor actor = CurationActor.user,
  }) {
    if (clientOpId.trim().isEmpty || newPatchId.trim().isEmpty) {
      return KnowledgeCommitResult(
        ok: false,
        rev: store.currentRev,
        conflictCode: KnowledgeConflictCode.invalidPatch.wireName,
        error: 'newPatchId and clientOpId must be non-empty',
      );
    }

    return store.runInTransaction(() {
      final existing = store.findPatchByClientOpId(clientOpId);
      if (existing != null) {
        return KnowledgeCommitResult(
          ok: true,
          rev: existing.rev ?? store.currentRev,
          duplicate: true,
        );
      }

      if (store.findPatchById(newPatchId) != null) {
        return KnowledgeCommitResult(
          ok: false,
          rev: store.currentRev,
          conflictCode: KnowledgeConflictCode.duplicatePatchId.wireName,
          error: 'patchId "$newPatchId" has already been committed',
        );
      }

      final beforeTarget = store.getUndoSnapshot(targetPatchId);
      if (beforeTarget == null) {
        return KnowledgeCommitResult(
          ok: false,
          rev: store.currentRev,
          conflictCode: KnowledgeConflictCode.undoSnapshotMissing.wireName,
          error: 'No undo snapshot recorded for patchId "$targetPatchId"',
        );
      }

      final now = _clock();
      final undoBeforeRevert = store.exportSnapshot(generatedAtMs: now);
      final nextRev = store.currentRev + 1;

      store.replaceFromSnapshot(
        KnowledgeSnapshot(
          rev: nextRev - 1,
          authorityNodeId: store.authorityNodeId,
          folders: beforeTarget.folders,
          tags: beforeTarget.tags,
          aliases: beforeTarget.aliases,
          overlays: beforeTarget.overlays,
          cards: beforeTarget.cards,
          edges: beforeTarget.edges,
          generatedAtMs: now,
        ),
      );

      final revertPatch = CurationPatch(
        patchId: newPatchId,
        clientOpId: clientOpId,
        rev: nextRev,
        baseRev: nextRev - 1,
        actor: actor,
        deviceId: deviceId,
        ops: const <CurationOp>[],
        reason: 'undo:$targetPatchId',
        revertsPatchId: targetPatchId,
        createdAtMs: now,
      );
      store.recordCommittedPatch(
        revertPatch,
        undoBeforeSnapshot: undoBeforeRevert,
      );

      return KnowledgeCommitResult(
        ok: true,
        rev: nextRev,
        duplicate: false,
        appliedOpCount: 1,
      );
    });
  }

  static const int _maxFollowerCatchUpPages = 10;

  /// Syncs a follower store against the Primary Authority:
  /// 1. Drains offline FIFO outbox patches idempotently.
  /// 2. Catches up via paginated `fetchPatches(afterRev)` or falls back to `fetchSnapshot`.
  Future<int> syncFollower({
    required KnowledgeSyncPort syncPort,
    required String authorityNodeId,
  }) async {
    for (final pending in store.peekOutbox()) {
      final result = await syncPort.commitPatch(
        authorityNodeId: authorityNodeId,
        patch: pending,
      );
      if (result.ok || (result.conflictKind?.isPermanentRejection ?? false)) {
        store.ackOutbox(pending.clientOpId);
      } else {
        break;
      }
    }

    Future<int> applyFullSnapshot() async {
      final snap = await syncPort.fetchSnapshot(
        authorityNodeId: authorityNodeId,
        includeArchived: true,
        includePruned: true,
      );
      store.replaceFromSnapshot(snap);
      return store.currentRev;
    }

    for (var page = 0; page < _maxFollowerCatchUpPages; page++) {
      final revBeforePage = store.currentRev;
      final catchUp = await syncPort.fetchPatches(
        authorityNodeId: authorityNodeId,
        afterRev: revBeforePage,
      );
      if (catchUp.requiresSnapshot) {
        return applyFullSnapshot();
      }
      if (catchUp.patches.isEmpty) {
        if (catchUp.currentRev > store.currentRev) {
          return applyFullSnapshot();
        }
        return store.currentRev;
      }

      for (final remotePatch in catchUp.patches) {
        if ((remotePatch.rev ?? 0) <= store.currentRev) {
          continue;
        }
        if (remotePatch.revertsPatchId != null || remotePatch.ops.isEmpty) {
          // Revert patches require snapshot sync when follower lacks target undo state.
          return applyFullSnapshot();
        }
        final res = commitPatch(remotePatch);
        if (!res.ok) {
          return applyFullSnapshot();
        }
      }

      if (store.currentRev >= catchUp.currentRev) {
        return store.currentRev;
      }
      if (store.currentRev <= revBeforePage) {
        // Zero progress across a non-empty delta page -> resync cleanly via snapshot.
        return applyFullSnapshot();
      }
    }

    // Exceeded bounded page budget while still behind -> fall back to snapshot.
    return applyFullSnapshot();
  }

  /// Lists overlays filtered by folderId (`"__inbox__"` for unfiled), tag/alias,
  /// retention state, or `sinceMs`.
  List<SessionOverlay> queryOverlays({
    String? folderId,
    String? tagOrAlias,
    RetentionState? retention,
    int? sinceMs,
    int limit = 50,
  }) {
    final resolvedTag =
        tagOrAlias != null && tagOrAlias.trim().isNotEmpty
            ? aliasResolver.resolveToCanonicalTagId(tagOrAlias)
            : null;
    final needsPostFilter =
        (resolvedTag != null && resolvedTag.isNotEmpty) || retention != null;
    final candidates = store.queryOverlaysFiltered(
      folderId: folderId,
      sinceMs: sinceMs,
      limit: needsPostFilter ? null : limit,
    );
    if (!needsPostFilter) {
      return candidates;
    }

    final folderMap = retention != null
        ? <String, TopicFolder>{
            for (final f in store.listFolders(includeArchived: true)) f.id: f,
          }
        : const <String, TopicFolder>{};

    return candidates
        .where((o) {
          if (resolvedTag != null && resolvedTag.isNotEmpty) {
            if (!o.topicTags.contains(resolvedTag)) return false;
          }
          if (retention != null) {
            final f = o.folderId != null ? folderMap[o.folderId!] : null;
            final effectiveRetention =
                f?.policy.retention ?? RetentionState.active;
            if (effectiveRetention != retention) return false;
          }
          return true;
        })
        .take(limit)
        .toList(growable: false);
  }

  bool _applyOp(
    CurationOp op, {
    required CurationActor actor,
    required int nowMs,
  }) {
    switch (op.op) {
      case 'upsert_folder':
        return _applyUpsertFolder(op.fields, actor: actor, nowMs: nowMs);
      case 'archive_folder':
        return _applyArchiveFolder(op.fields, actor: actor, nowMs: nowMs);
      case 'file_session':
        return _applyFileSession(op.fields, actor: actor, nowMs: nowMs);
      case 'add_session_tags':
        return _applyAddSessionTags(op.fields, actor: actor, nowMs: nowMs);
      case 'remove_session_tags':
        return _applyRemoveSessionTags(op.fields, actor: actor, nowMs: nowMs);
      case 'upsert_tag':
        return _applyUpsertTag(op.fields, nowMs: nowMs);
      case 'merge_tag_alias':
        return _applyMergeTagAlias(op.fields, nowMs: nowMs);
      case 'prune_tag':
        return _applyPruneTag(op.fields);
      case 'upsert_card':
        return _applyUpsertCard(op.fields, actor: actor, nowMs: nowMs);
      case 'delete_card':
        return _applyDeleteCard(op.fields, actor: actor, nowMs: nowMs);
      case 'upsert_edge':
        return _applyUpsertEdge(op.fields, actor: actor, nowMs: nowMs);
      case 'delete_edge':
        return _applyDeleteEdge(op.fields, actor: actor, nowMs: nowMs);
      default:
        return false;
    }
  }

  bool _applyUpsertFolder(
    Map<String, Object?> fields, {
    required CurationActor actor,
    required int nowMs,
  }) {
    final folderId = (fields['folderId'] ?? fields['id']) as String?;
    final name = (fields['name'] as String?)?.trim();
    if (folderId == null || folderId.trim().isEmpty) return false;

    final existing = store.getFolder(folderId);
    if (existing == null) {
      if (name == null || name.isEmpty) return false;
      final activeCount = store.listFolders(includeArchived: false).length;
      if (!actor.isHuman &&
          activeCount >= KnowledgeGuardrails.activeFolderSoftCap) {
        return false;
      }
      final policyMap = (fields['policy'] as Map<Object?, Object?>?)
          ?.cast<String, Object?>();
      final policy = policyMap != null
          ? FolderPolicy.fromJson(policyMap)
          : FolderPolicy(
              scope: FolderScope.fromWire(fields['scope'] as String?),
              retention: RetentionState.fromWire(fields['retention'] as String?),
              autoFile: (fields['autoFile'] as bool?) ?? true,
              radarEligible: (fields['radarEligible'] as bool?) ?? false,
            );
      final rawAnchorTags =
          ((fields['anchorTags'] as List<Object?>?) ?? const <Object?>[])
              .whereType<String>();
      final resolvedAnchorTags = _resolveAndEnsureTags(rawAnchorTags, nowMs: nowMs);
      store.upsertFolder(
        TopicFolder(
          id: folderId,
          name: name,
          icon: fields['icon'] as String?,
          colorToken: fields['colorToken'] as String?,
          policy: policy,
          anchorTags: resolvedAnchorTags,
          userPinned:
              actor.isHuman ? ((fields['userPinned'] as bool?) ?? false) : false,
          sortOrder: (fields['sortOrder'] as num?)?.toInt() ?? activeCount,
          createdAtMs: nowMs,
          updatedAtMs: nowMs,
          archivedAtMs:
              policy.retention == RetentionState.archived ? nowMs : null,
        ),
      );
      return true;
    }

    // Existing folder: respect userPinned against non-human overwrites.
    final rawAnchorTags = (fields['anchorTags'] as List<Object?>?)
        ?.whereType<String>();
    final mergedAnchors = rawAnchorTags == null
        ? existing.anchorTags
        : _resolveAndEnsureTags(
            <String>[...existing.anchorTags, ...rawAnchorTags],
            nowMs: nowMs,
            maxCount: 16,
          );

    if (existing.userPinned && !actor.isHuman) {
      store.upsertFolder(
        existing.copyWith(
          anchorTags: mergedAnchors,
          updatedAtMs: nowMs,
        ),
      );
      return true;
    }

    final policyMap = (fields['policy'] as Map<Object?, Object?>?)
        ?.cast<String, Object?>();
    final updatedPolicy = policyMap != null
        ? FolderPolicy.fromJson(policyMap)
        : existing.policy.copyWith(
            scope: fields.containsKey('scope')
                ? FolderScope.fromWire(fields['scope'] as String?)
                : null,
            retention: fields.containsKey('retention')
                ? RetentionState.fromWire(fields['retention'] as String?)
                : null,
            autoFile: fields['autoFile'] as bool?,
            radarEligible: fields['radarEligible'] as bool?,
          );

    store.upsertFolder(
      existing.copyWith(
        name: (name != null && name.isNotEmpty) ? name : existing.name,
        icon: fields.containsKey('icon') ? fields['icon'] as String? : existing.icon,
        colorToken: fields.containsKey('colorToken')
            ? fields['colorToken'] as String?
            : existing.colorToken,
        policy: updatedPolicy,
        anchorTags: mergedAnchors,
        userPinned: actor.isHuman
            ? ((fields['userPinned'] as bool?) ?? existing.userPinned)
            : existing.userPinned,
        sortOrder: (fields['sortOrder'] as num?)?.toInt() ?? existing.sortOrder,
        updatedAtMs: nowMs,
        archivedAtMs: updatedPolicy.retention == RetentionState.archived
            ? (existing.archivedAtMs ?? nowMs)
            : null,
      ),
    );
    return true;
  }

  bool _applyArchiveFolder(
    Map<String, Object?> fields, {
    required CurationActor actor,
    required int nowMs,
  }) {
    final folderId = (fields['folderId'] ?? fields['id']) as String?;
    if (folderId == null || folderId.isEmpty) return false;
    final existing = store.getFolder(folderId);
    if (existing == null) return false;
    if (existing.userPinned && !actor.isHuman) return false;

    store.upsertFolder(
      existing.copyWith(
        policy: existing.policy.copyWith(retention: RetentionState.archived),
        archivedAtMs: nowMs,
        updatedAtMs: nowMs,
      ),
    );
    return true;
  }

  bool _applyFileSession(
    Map<String, Object?> fields, {
    required CurationActor actor,
    required int nowMs,
  }) {
    final anchorMap = (fields['anchor'] as Map<Object?, Object?>?)
        ?.cast<String, Object?>();
    final anchor = anchorMap != null
        ? SourceAnchor.fromJson(anchorMap)
        : SourceAnchor(
            nodeId: (fields['sourceNodeId'] as String?) ?? '',
            sessionId: (fields['sessionId'] as String?) ?? '',
          );
    if (anchor.sessionId.trim().isEmpty) return false;

    final existing = store.getOverlay(anchor.sessionKey);
    final isLockedByUser = (existing?.userPinned ?? false) && !actor.isHuman;

    final hasExplicitFolderField = fields.containsKey('folderId');
    final rawRequestedFolder =
        hasExplicitFolderField ? (fields['folderId'] as String?)?.trim() : null;
    final explicitlyUnfiled =
        hasExplicitFolderField && isInboxFolderId(rawRequestedFolder);

    String? nextFolderId = existing?.folderId;
    if (!isLockedByUser && hasExplicitFolderField) {
      final requestedFolderId =
          isInboxFolderId(rawRequestedFolder) ? null : rawRequestedFolder;
      if (!actor.isHuman &&
          requestedFolderId != null &&
          requestedFolderId != existing?.folderId) {
        final targetFolder = store.getFolder(requestedFolderId);
        if (targetFolder != null && !targetFolder.policy.autoFile) {
          throw _PatchAbortException(
            KnowledgeConflictCode.autoFileDisallowed,
            'Folder "${targetFolder.name}" (${targetFolder.id}) has autoFile=false; only human actions may file sessions into it.',
          );
        }
      }
      nextFolderId = requestedFolderId;
    }

    final rawTags = ((fields['tags'] as List<Object?>?) ??
            (fields['topicTags'] as List<Object?>?) ??
            const <Object?>[])
        .whereType<String>()
        .toList(growable: false);
    final proposedNewTags =
        ((fields['proposeNewTags'] as List<Object?>?) ?? const <Object?>[])
            .whereType<String>()
            .take(KnowledgeGuardrails.maxNewTagProposalsPerCall)
            .toList(growable: false);

    // Commutative additive merge of existing + new tags (user explicit replace when actor.isHuman && replaceTags=true).
    final replaceTags = actor.isHuman && (fields['replaceTags'] as bool? ?? false);
    final combinedRaw = <String>[
      if (!replaceTags && existing != null) ...existing.topicTags,
      ...rawTags,
      ...proposedNewTags,
    ];
    final nextTags = _resolveAndEnsureTags(
      combinedRaw,
      nowMs: nowMs,
      maxCount: KnowledgeGuardrails.maxTagsPerItem,
    );

    String? nextDigest = existing?.digestSummary;
    if (fields.containsKey('digestSummary')) {
      final rawDigest = fields['digestSummary'] as String?;
      nextDigest = (rawDigest == null || rawDigest.trim().isEmpty)
          ? null
          : sanitizeDigestSummary(rawDigest);
    }

    var nextPinned = existing?.userPinned ?? false;
    if (fields.containsKey('userPinned')) {
      final requestedPin = fields['userPinned'] as bool? ?? false;
      if (actor.isHuman) {
        nextPinned = requestedPin;
      } else if (requestedPin) {
        // Non-human cannot unpin a userPinned overlay.
        nextPinned = existing?.userPinned ?? false;
      }
    }

    // Deterministic structural auto-filing: when a non-pinned session remains
    // unfiled (and was not explicitly returned to Inbox) and matches a single
    // active `autoFile=true` folder via `anchorTags`, assign it immediately
    // without waiting on arbitrary compaction counters.
    if (!isLockedByUser &&
        !(existing?.userPinned ?? false) &&
        !nextPinned &&
        !explicitlyUnfiled &&
        nextFolderId == null &&
        nextTags.isNotEmpty) {
      nextFolderId = _resolveUnambiguousAutoFileFolderId(nextTags);
    }

    store.upsertOverlay(
      SessionOverlay(
        anchor: anchor,
        folderId: nextFolderId,
        topicTags: nextTags,
        digestSummary: nextDigest,
        userPinned: nextPinned,
        updatedBy: isLockedByUser ? (existing?.updatedBy ?? actor) : actor,
        updatedAtMs: nowMs,
      ),
    );
    return true;
  }

  bool _applyAddSessionTags(
    Map<String, Object?> fields, {
    required CurationActor actor,
    required int nowMs,
  }) {
    final anchorMap = (fields['anchor'] as Map<Object?, Object?>?)
        ?.cast<String, Object?>();
    if (anchorMap == null) return false;
    final anchor = SourceAnchor.fromJson(anchorMap);
    if (anchor.sessionId.trim().isEmpty) return false;

    final addTags =
        ((fields['tags'] as List<Object?>?) ?? const <Object?>[])
            .whereType<String>();
    final existing = store.getOverlay(anchor.sessionKey);
    final merged = _resolveAndEnsureTags(
      <String>[...?existing?.topicTags, ...addTags],
      nowMs: nowMs,
      maxCount: KnowledgeGuardrails.maxTagsPerItem,
    );
    var nextFolderId = existing?.folderId;
    if (!(existing?.userPinned ?? false) &&
        nextFolderId == null &&
        merged.isNotEmpty) {
      nextFolderId = _resolveUnambiguousAutoFileFolderId(merged);
    }

    store.upsertOverlay(
      (existing ??
              SessionOverlay(
                anchor: anchor,
                updatedBy: actor,
                updatedAtMs: nowMs,
              ))
          .copyWith(
        folderId: nextFolderId,
        topicTags: merged,
        updatedAtMs: nowMs,
      ),
    );
    return true;
  }

  /// Resolves a unique `RetentionState.active` + `autoFile=true` folder whose
  /// `anchorTags` intersect [canonicalTags]. Returns `null` when zero or
  /// multiple active folders match so ambiguous sessions stay safely in Inbox.
  String? _resolveUnambiguousAutoFileFolderId(List<String> canonicalTags) {
    if (canonicalTags.isEmpty) return null;
    final tagSet = canonicalTags.toSet();
    final resolver = aliasResolver;
    String? matchedFolderId;
    for (final folder in store.listFolders(includeArchived: false)) {
      if (folder.policy.retention != RetentionState.active ||
          !folder.policy.autoFile ||
          folder.anchorTags.isEmpty) {
        continue;
      }
      final matches = folder.anchorTags.any((rawAnchor) {
        final canonicalAnchor = resolver.resolveToCanonicalTagId(rawAnchor);
        return canonicalAnchor.isNotEmpty && tagSet.contains(canonicalAnchor);
      });
      if (matches) {
        if (matchedFolderId != null) {
          return null;
        }
        matchedFolderId = folder.id;
      }
    }
    return matchedFolderId;
  }

  bool _applyRemoveSessionTags(
    Map<String, Object?> fields, {
    required CurationActor actor,
    required int nowMs,
  }) {
    final anchorMap = (fields['anchor'] as Map<Object?, Object?>?)
        ?.cast<String, Object?>();
    if (anchorMap == null) return false;
    final anchor = SourceAnchor.fromJson(anchorMap);
    final existing = store.getOverlay(anchor.sessionKey);
    if (existing == null) return false;

    final resolver = aliasResolver;
    final toRemove =
        ((fields['tags'] as List<Object?>?) ?? const <Object?>[])
            .whereType<String>()
            .map(resolver.resolveToCanonicalTagId)
            .toSet();
    final remaining = existing.topicTags
        .where((t) => !toRemove.contains(t))
        .toList(growable: false);

    store.upsertOverlay(
      existing.copyWith(
        topicTags: remaining,
        updatedAtMs: nowMs,
      ),
    );
    return true;
  }

  bool _applyUpsertTag(
    Map<String, Object?> fields, {
    required int nowMs,
  }) {
    final rawName =
        (fields['canonicalName'] ?? fields['name']) as String? ?? '';
    final resolved = _resolveAndEnsureTags(<String>[rawName], nowMs: nowMs);
    return resolved.isNotEmpty;
  }

  bool _applyMergeTagAlias(
    Map<String, Object?> fields, {
    required int nowMs,
  }) {
    final rawAlias = (fields['aliasNormalized'] as String?) ?? '';
    final aliasNorm = normalizeTagName(rawAlias);
    final canonicalTagId = (fields['canonicalTagId'] as String?)?.trim() ?? '';
    if (aliasNorm.isEmpty || canonicalTagId.isEmpty) return false;

    final aliasTagId = canonicalTagIdFor(aliasNorm);
    if (aliasTagId == canonicalTagId) return false;

    // Ensure target canonical tag exists and is active.
    final canonicalTag = store.getTag(canonicalTagId);
    if (canonicalTag == null) {
      final normTarget = normalizeTagName(canonicalTagId);
      store.upsertTag(
        TagEntry(
          id: canonicalTagId,
          canonicalName: normTarget,
          usageCount: 0,
          lastUsedAtMs: nowMs,
          status: TagStatus.active,
        ),
      );
    } else if (canonicalTag.status == TagStatus.pruned) {
      store.upsertTag(canonicalTag.copyWith(status: TagStatus.active));
    }

    store.upsertAlias(
      TagAlias(
        aliasNormalized: aliasNorm,
        canonicalTagId: canonicalTagId,
        createdAtMs: nowMs,
        reason: fields['reason'] as String?,
      ),
    );

    // Mark old tag pruned so cardinality decreases monotonically.
    final oldTag = store.getTag(aliasTagId);
    if (oldTag != null && oldTag.id != canonicalTagId) {
      store.upsertTag(oldTag.copyWith(status: TagStatus.pruned));
    }

    // Rewrite references across overlays, folders, and cards transparently.
    final resolver = aliasResolver;
    for (final overlay in store.listOverlays()) {
      final folded = resolver.resolveAndCap(overlay.topicTags);
      if (!_listEquals(folded, overlay.topicTags)) {
        store.upsertOverlay(overlay.copyWith(topicTags: folded));
      }
    }
    for (final folder in store.listFolders(includeArchived: true)) {
      final folded = resolver.resolveAndCap(folder.anchorTags, maxCount: 16);
      if (!_listEquals(folded, folder.anchorTags)) {
        store.upsertFolder(folder.copyWith(anchorTags: folded));
      }
    }
    for (final card in store.listCards(includeDeleted: true)) {
      final folded = resolver.resolveAndCap(card.topicTags);
      if (!_listEquals(folded, card.topicTags)) {
        store.upsertCard(card.copyWith(topicTags: folded));
      }
    }
    return true;
  }

  bool _applyPruneTag(Map<String, Object?> fields) {
    final tagId = (fields['tagId'] ?? fields['id']) as String? ?? '';
    final existing = store.getTag(tagId);
    if (existing == null || existing.status == TagStatus.pruned) return false;
    store.upsertTag(existing.copyWith(status: TagStatus.pruned));
    return true;
  }

  bool _applyUpsertCard(
    Map<String, Object?> fields, {
    required CurationActor actor,
    required int nowMs,
  }) {
    final cardMap =
        (fields['card'] as Map<Object?, Object?>?)?.cast<String, Object?>() ??
            fields;
    final incoming = KnowledgeCard.fromJson(cardMap);
    if (incoming.id.trim().isEmpty || incoming.title.trim().isEmpty) {
      return false;
    }

    final existing = store.getCard(incoming.id);
    // Preserve userPinned cards & MOCs 100% untouched against autonomous writes.
    if (existing != null && existing.userPinned && !actor.isHuman) {
      return false;
    }
    // Autonomous actors must not silently resurrect soft-deleted cards.
    if (existing != null && existing.isDeleted && !actor.isHuman) {
      return false;
    }

    final nextKind = cardMap.containsKey('kind')
        ? incoming.kind
        : (existing?.kind ?? incoming.kind);
    if (existing != null && existing.kind != nextKind && !actor.isHuman) {
      return false;
    }

    final mergedAnchors = existing == null
        ? incoming.anchors
        : _mergeAnchors(existing.anchors, incoming.anchors);
    // Atomic cards require at least one source anchor; MOCs ground via [#card_id].
    if (nextKind == KnowledgeCardKind.atomic && mergedAnchors.isEmpty) {
      return false;
    }

    final replaceTags =
        actor.isHuman && (fields['replaceTags'] as bool? ?? false);
    final rawTags = <String>[
      if (!replaceTags && existing != null) ...existing.topicTags,
      ...incoming.topicTags,
    ];
    final mergedTags = _resolveAndEnsureTags(
      rawTags,
      nowMs: nowMs,
      maxCount: KnowledgeGuardrails.maxTagsPerItem,
    );

    final nextEntities = _deduplicateVerbatimEntities(
      cardMap.containsKey('entities')
          ? incoming.entities
          : (existing?.entities ?? incoming.entities),
    );
    final nextFolderId = cardMap.containsKey('folderId')
        ? incoming.folderId
        : existing?.folderId;
    final nextScope = normalizeKnowledgeScope(
      cardMap.containsKey('scope')
          ? cardMap['scope'] as String?
          : (existing?.scope ?? incoming.scope),
    );
    final nextEmbeddingModel = cardMap.containsKey('embeddingModel')
        ? incoming.embeddingModel
        : existing?.embeddingModel;

    final candidate = KnowledgeCard(
      id: incoming.id,
      folderId: nextFolderId,
      kind: nextKind,
      title: incoming.title,
      summary: incoming.summary,
      entities: nextEntities,
      topicTags: mergedTags,
      anchors: mergedAnchors,
      scope: nextScope,
      userPinned: actor.isHuman
          ? (cardMap.containsKey('userPinned')
              ? incoming.userPinned
              : (existing?.userPinned ?? false))
          : (existing?.userPinned ?? false),
      embeddingModel: nextEmbeddingModel,
      createdAtMs: existing?.createdAtMs ?? nowMs,
      updatedAtMs: nowMs,
      deletedAtMs: null,
    );

    // ADR 0016 §3.4 Hard Grounding gate: reject 100% of uncited or dangling MOCs
    // atomically before commit.
    if (candidate.isMoc) {
      final grounding = _groundingValidator.validate(candidate, store);
      if (!grounding.isValid) {
        throw _PatchAbortException(
          KnowledgeConflictCode.groundingFailed,
          grounding.formatDiagnostic(),
        );
      }
    }

    store.upsertCard(candidate);
    return true;
  }

  bool _applyDeleteCard(
    Map<String, Object?> fields, {
    required CurationActor actor,
    required int nowMs,
  }) {
    final cardId = (fields['cardId'] ?? fields['id']) as String? ?? '';
    final existing = store.getCard(cardId);
    if (existing == null || existing.isDeleted) return false;
    if (existing.userPinned && !actor.isHuman) return false;
    store.upsertCard(existing.copyWith(deletedAtMs: nowMs, updatedAtMs: nowMs));
    return true;
  }

  bool _applyUpsertEdge(
    Map<String, Object?> fields, {
    required CurationActor actor,
    required int nowMs,
  }) {
    final edgeMap =
        (fields['edge'] as Map<Object?, Object?>?)?.cast<String, Object?>() ??
            fields;
    final incoming = KnowledgeEdge.fromJson(edgeMap);
    if (incoming.id.trim().isEmpty ||
        incoming.fromId.trim().isEmpty ||
        incoming.toId.trim().isEmpty) {
      return false;
    }
    if (incoming.fromId == incoming.toId) {
      throw _PatchAbortException(
        KnowledgeConflictCode.invalidEdge,
        'Edge "${incoming.id}" cannot self-link "${incoming.fromId}".',
      );
    }

    final existing = store.getEdge(incoming.id);
    // Autonomous actors must never resurrect soft-deleted edge tombstones or
    // overwrite human-created edges (ADR 0016 §Storage Rule 4).
    if (existing != null && !actor.isHuman) {
      if (existing.isDeleted || existing.createdBy.isHuman) {
        return false;
      }
    }

    final fromCard = store.getCard(incoming.fromId);
    final toCard = store.getCard(incoming.toId);
    // belongs_to_moc requires a live atomic source card and must preserve
    // userPinned atomic cards' MOC membership against autonomous writes.
    if (incoming.kind == KnowledgeEdgeKind.belongsToMoc) {
      if (fromCard == null || fromCard.isDeleted || fromCard.isMoc) {
        return false;
      }
      if (!actor.isHuman && fromCard.userPinned) {
        return false;
      }
    }
    if (fromCard != null && toCard != null) {
      final foldersById = <String, TopicFolder>{
        for (final f in store.listFolders(includeArchived: true)) f.id: f,
      };
      if (!areFolderIsolationScopesCompatible(
        sourceFolderId: fromCard.folderId,
        targetFolderId: toCard.folderId,
        foldersById: foldersById,
      )) {
        throw _PatchAbortException(
          KnowledgeConflictCode.isolationBoundaryCrossed,
          'Edge "${incoming.id}" cannot link "${fromCard.id}" and "${toCard.id}" across a FolderPolicy.isolated boundary.',
        );
      }
    }

    var effectiveScope = incoming.scope;

    // ADR 0016 §3.2 Anti-False-Supersede:
    // - Both source and target cards must exist and be non-deleted.
    // - Both cards (and explicit edge scope, if provided) must share a
    //   compatible environment scope (e.g. windows-localhost != android-proot).
    // - Never deletes or overwrites the superseded card.
    if (incoming.kind == KnowledgeEdgeKind.supersedes) {
      if (fromCard == null ||
          fromCard.isDeleted ||
          toCard == null ||
          toCard.isDeleted) {
        throw _PatchAbortException(
          KnowledgeConflictCode.invalidSupersedesEndpoints,
          'supersedes edge "${incoming.id}" requires active source "${incoming.fromId}" and target "${incoming.toId}" cards.',
        );
      }
      if (toCard.userPinned && !actor.isHuman) {
        return false;
      }
      if (!areKnowledgeScopesCompatible(fromCard.scope, toCard.scope)) {
        throw _PatchAbortException(
          KnowledgeConflictCode.invalidSupersedesScope,
          'Cannot create supersedes edge "${incoming.id}" across incompatible scopes: "${fromCard.scope}" vs "${toCard.scope}".',
        );
      }
      final rawEdgeScope = (edgeMap['scope'] as String?)?.trim();
      if (rawEdgeScope != null &&
          rawEdgeScope.isNotEmpty &&
          !areKnowledgeScopesCompatible(rawEdgeScope, fromCard.scope)) {
        throw _PatchAbortException(
          KnowledgeConflictCode.invalidSupersedesScope,
          'supersedes edge "${incoming.id}" scope "$rawEdgeScope" does not match card scope "${fromCard.scope}".',
        );
      }
      effectiveScope = normalizeKnowledgeScope(fromCard.scope);
    }

    store.upsertEdge(
      KnowledgeEdge(
        id: incoming.id,
        fromId: incoming.fromId,
        toId: incoming.toId,
        kind: incoming.kind,
        scope: effectiveScope,
        createdBy: actor,
        createdAtMs: incoming.createdAtMs > 0 ? incoming.createdAtMs : nowMs,
        deletedAtMs: null,
      ),
    );
    return true;
  }

  bool _applyDeleteEdge(
    Map<String, Object?> fields, {
    required CurationActor actor,
    required int nowMs,
  }) {
    final edgeId = (fields['edgeId'] ?? fields['id']) as String? ?? '';
    final existing = store.getEdge(edgeId);
    if (existing == null || existing.isDeleted) return false;
    if (existing.createdBy.isHuman && !actor.isHuman) return false;
    if (existing.kind == KnowledgeEdgeKind.belongsToMoc && !actor.isHuman) {
      if ((store.getCard(existing.toId)?.userPinned ?? false) ||
          (store.getCard(existing.fromId)?.userPinned ?? false)) {
        return false;
      }
    }
    store.upsertEdge(existing.copyWith(deletedAtMs: nowMs));
    return true;
  }

  List<String> _resolveAndEnsureTags(
    Iterable<String> rawTags, {
    required int nowMs,
    int maxCount = KnowledgeGuardrails.maxTagsPerItem,
  }) {
    final resolver = aliasResolver;
    final resolvedIds = resolver.resolveAndCap(rawTags, maxCount: maxCount);
    for (final tagId in resolvedIds) {
      final existing = store.getTag(tagId);
      if (existing == null) {
        final norm = normalizeTagName(tagId);
        store.upsertTag(
          TagEntry(
            id: tagId,
            canonicalName: norm,
            usageCount: 0,
            lastUsedAtMs: nowMs,
            status: TagStatus.active,
          ),
        );
      } else {
        store.upsertTag(
          existing.copyWith(
            lastUsedAtMs:
                nowMs > existing.lastUsedAtMs ? nowMs : existing.lastUsedAtMs,
            status: TagStatus.active,
          ),
        );
      }
    }
    return resolvedIds;
  }

  static bool _opAffectsTagUsage(String opName) {
    return opName != 'upsert_folder' &&
        opName != 'archive_folder' &&
        opName != 'upsert_edge' &&
        opName != 'delete_edge';
  }

  void _recomputeTagUsageCounts({required int nowMs}) {
    final counts = <String, int>{};
    for (final overlay in store.listOverlays()) {
      for (final tagId in overlay.topicTags) {
        counts[tagId] = (counts[tagId] ?? 0) + 1;
      }
    }
    if (store.hasActiveCards()) {
      for (final card in store.listCards(includeDeleted: false)) {
        for (final tagId in card.topicTags) {
          counts[tagId] = (counts[tagId] ?? 0) + 1;
        }
      }
    }
    for (final tag in store.listTags(includePruned: true)) {
      final nextCount = counts[tag.id] ?? 0;
      if (nextCount != tag.usageCount) {
        store.upsertTag(
          tag.copyWith(
            usageCount: nextCount,
            lastUsedAtMs: nextCount > tag.usageCount ? nowMs : tag.lastUsedAtMs,
          ),
        );
      }
    }
  }

  static List<String> _deduplicateVerbatimEntities(List<String> entities) {
    final seen = <String>{};
    final out = <String>[];
    for (final raw in entities) {
      final trimmed = raw.trim();
      if (trimmed.isEmpty) continue;
      if (seen.add(trimmed)) {
        out.add(trimmed);
      }
    }
    return List<String>.unmodifiable(out);
  }

  static List<SourceAnchor> _mergeAnchors(
    List<SourceAnchor> a,
    List<SourceAnchor> b,
  ) {
    final seen = <String>{};
    final out = <SourceAnchor>[];
    for (final anchor in <SourceAnchor>[...a, ...b]) {
      if (seen.add(anchor.fullKey)) {
        out.add(anchor);
      }
    }
    return List<SourceAnchor>.unmodifiable(out);
  }

  static bool _listEquals(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}
