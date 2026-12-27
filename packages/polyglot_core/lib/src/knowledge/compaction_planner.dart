import 'knowledge_models.dart';
import 'knowledge_ports.dart';
import 'tag_normalizer.dart';

/// Deterministic counter-triggered taxonomy compaction planner (`ADR 0016 §3.6`).
///
/// Zero background timers or polling: hosts invoke [shouldTrigger] on write/session
/// milestones and run [evaluate] in `dryRun` or `autoWithUndo` mode guarded by
/// `expectedRev` CAS.
class CompactionPlanner {
  const CompactionPlanner();

  /// Counter-based compaction trigger (zero background polling).
  bool shouldTrigger({
    required int newSessionsSinceCompaction,
    required int newTagsSinceCompaction,
    int sessionThreshold = 10,
    int tagThreshold = 10,
  }) {
    return newSessionsSinceCompaction >= sessionThreshold ||
        newTagsSinceCompaction >= tagThreshold;
  }

  /// Evaluates deterministic compaction proposals without mutating [store].
  CompactionEvalReport evaluate(
    KnowledgeStore store, {
    required int nowMs,
    List<TagAlias> proposedSynonymMerges = const <TagAlias>[],
    int coldOrphanPruneDays = KnowledgeGuardrails.coldOrphanPruneDays,
    int inboxPromotionThreshold = KnowledgeGuardrails.inboxPromotionThreshold,
  }) {
    final activeFolders = store.listFolders(includeArchived: false);
    final activeTags = store.listTags(includePruned: false);
    final anchoredTagIds = <String>{
      for (final f in activeFolders) ...f.anchorTags,
    };

    final ops = <CurationOp>[];
    final appliedAliases = <TagAlias>[];
    final mergedAwayTagIds = <String>{};

    // 1. Synonym folding into TagAlias.
    for (final alias in proposedSynonymMerges) {
      final norm = normalizeTagName(alias.aliasNormalized);
      if (norm.isEmpty || alias.canonicalTagId.trim().isEmpty) continue;
      final sourceId = canonicalTagIdFor(norm);
      if (sourceId == alias.canonicalTagId) continue;
      if (store.getAlias(norm)?.canonicalTagId == alias.canonicalTagId) {
        continue;
      }
      appliedAliases.add(
        TagAlias(
          aliasNormalized: norm,
          canonicalTagId: alias.canonicalTagId,
          createdAtMs: nowMs,
          reason: alias.reason ?? 'compaction_synonym_fold',
        ),
      );
      mergedAwayTagIds.add(sourceId);
      ops.add(
        CurationOp(
          op: 'merge_tag_alias',
          fields: <String, Object?>{
            'aliasNormalized': norm,
            'canonicalTagId': alias.canonicalTagId,
            'reason': alias.reason ?? 'compaction_synonym_fold',
          },
        ),
      );
    }

    // 2. 30-day cold single-use orphan tag pruning (never deletes sessions or FTS5).
    final cutoffMs = nowMs - (coldOrphanPruneDays * Duration.millisecondsPerDay);
    final prunedTagIds = <String>[];
    for (final tag in activeTags) {
      if (mergedAwayTagIds.contains(tag.id)) continue;
      if (anchoredTagIds.contains(tag.id)) continue;
      if (tag.usageCount <= 1 && tag.lastUsedAtMs <= cutoffMs) {
        prunedTagIds.add(tag.id);
        ops.add(
          CurationOp(
            op: 'prune_tag',
            fields: <String, Object?>{'tagId': tag.id},
          ),
        );
      }
    }

    // 3. Inbox tag-cluster folder promotion (>= inboxPromotionThreshold unfiled sessions)
    //    strictly bounded by activeFolderSoftCap (24).
    final inboxOverlays = store
        .listOverlays()
        .where((o) => o.folderId == null || o.folderId!.isEmpty)
        .toList(growable: false);
    final inboxByTag = <String, List<SessionOverlay>>{};
    for (final overlay in inboxOverlays) {
      for (final tagId in overlay.topicTags) {
        if (mergedAwayTagIds.contains(tagId) || prunedTagIds.contains(tagId)) {
          continue;
        }
        inboxByTag.putIfAbsent(tagId, () => <SessionOverlay>[]).add(overlay);
      }
    }

    final tagById = <String, TagEntry>{for (final t in activeTags) t.id: t};
    final promotedFolderNames = <String>[];
    var projectedActiveFolders = activeFolders.length;
    final promotedTagCandidates = inboxByTag.entries
        .where((e) =>
            e.value.length >= inboxPromotionThreshold &&
            !anchoredTagIds.contains(e.key))
        .toList()
      ..sort((a, b) {
        final cmp = b.value.length.compareTo(a.value.length);
        return cmp != 0 ? cmp : a.key.compareTo(b.key);
      });

    final alreadyAssignedSessionKeys = <String>{};
    for (final entry in promotedTagCandidates) {
      if (projectedActiveFolders >= KnowledgeGuardrails.activeFolderSoftCap) {
        break;
      }
      final tagId = entry.key;
      final tagName = tagById[tagId]?.canonicalName ?? normalizeTagName(tagId);
      final folderName = _titleCaseFromSlug(tagName);
      final folderId = 'fld-auto-$tagName';
      if (store.getFolder(folderId) != null) continue;

      projectedActiveFolders++;
      promotedFolderNames.add(folderName);
      ops.add(
        CurationOp(
          op: 'upsert_folder',
          fields: <String, Object?>{
            'folderId': folderId,
            'name': folderName,
            'scope': FolderScope.personalMesh.wireValue,
            'retention': RetentionState.active.wireValue,
            'autoFile': true,
            'radarEligible': true,
            'anchorTags': <String>[tagId],
          },
        ),
      );
      for (final overlay in entry.value) {
        if (!alreadyAssignedSessionKeys.add(overlay.anchor.sessionKey)) {
          continue;
        }
        if (overlay.userPinned) continue;
        ops.add(
          CurationOp(
            op: 'file_session',
            fields: <String, Object?>{
              'anchor': overlay.anchor.toJson(),
              'folderId': folderId,
              'tags': overlay.topicTags,
            },
          ),
        );
      }
    }

    final removedActiveCount =
        prunedTagIds.length +
            mergedAwayTagIds
                .where((id) => activeTags.any((t) => t.id == id))
                .length;
    final activeTagsAfter = (activeTags.length - removedActiveCount)
        .clamp(0, activeTags.length);

    return CompactionEvalReport(
      baseRev: store.currentRev,
      synonymMerges: List<TagAlias>.unmodifiable(appliedAliases),
      prunedTagIds: List<String>.unmodifiable(prunedTagIds),
      promotedFolderNames: List<String>.unmodifiable(promotedFolderNames),
      activeTagsBefore: activeTags.length,
      activeTagsAfter: activeTagsAfter,
      activeFoldersBefore: activeFolders.length,
      activeFoldersAfter: projectedActiveFolders,
      proposedOps: List<CurationOp>.unmodifiable(ops),
    );
  }

  /// Builds a CAS-guarded [CurationPatch] from an evaluation report.
  CurationPatch buildCompactionPatch({
    required CompactionEvalReport report,
    required String patchId,
    required String clientOpId,
    required String deviceId,
    required int createdAtMs,
    CurationActor actor = CurationActor.agent,
  }) {
    return CurationPatch(
      patchId: patchId,
      clientOpId: clientOpId,
      baseRev: report.baseRev,
      expectedRev: report.baseRev,
      actor: actor,
      deviceId: deviceId,
      ops: report.proposedOps,
      reason: 'counter_triggered_compaction',
      createdAtMs: createdAtMs,
    );
  }

  static String _titleCaseFromSlug(String slug) {
    return slug
        .split('-')
        .where((part) => part.isNotEmpty)
        .map((part) => '${part[0].toUpperCase()}${part.substring(1)}')
        .join(' ');
  }
}
