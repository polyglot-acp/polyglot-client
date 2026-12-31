import 'dart:convert';

import 'package:meta/meta.dart';

import 'grounding_validator.dart';
import 'knowledge_engine.dart';
import 'knowledge_models.dart';
import 'knowledge_ports.dart';
import 'tag_normalizer.dart';

/// Conservative deterministic token estimator for bounding Stage A context
/// packages across both English/code and CJK text without external tokenizers.
///
/// Counts non-ASCII runes (CJK, symbols) at 1 token each and ASCII characters
/// at ~4 chars/token (rounded up), guaranteeing real BPE token count stays
/// comfortably within budget.
int estimateKnowledgeTokenCount(String text) {
  if (text.isEmpty) return 0;
  var asciiChars = 0;
  var nonAsciiRunes = 0;
  for (final rune in text.runes) {
    if (rune <= 0x7F) {
      asciiChars++;
    } else {
      nonAsciiRunes++;
    }
  }
  return nonAsciiRunes + ((asciiChars + 3) ~/ 4);
}

/// Strictly $O(1)$ bounded Stage A retrieval payload (`<= 5` related cards +
/// `<= 3` candidate MOCs, `<= 2,500` tokens / deterministic UTF-8 byte cap).
@immutable
class StageAFunnelPackage {
  const StageAFunnelPackage({
    this.targetCardId,
    this.folderId,
    required this.isolatedContext,
    this.relatedCards = const <KnowledgeCard>[],
    this.candidateMocs = const <KnowledgeCard>[],
    this.usedCloudEmbeddings = false,
    this.cloudEmbeddingSkippedForPrivacy = false,
    required this.promptContext,
    required this.estimatedTokens,
    required this.utf8ByteLength,
  });

  final String? targetCardId;
  final String? folderId;
  final bool isolatedContext;
  final List<KnowledgeCard> relatedCards;
  final List<KnowledgeCard> candidateMocs;
  final bool usedCloudEmbeddings;
  final bool cloudEmbeddingSkippedForPrivacy;
  final String promptContext;
  final int estimatedTokens;
  final int utf8ByteLength;

  Map<String, Object?> toJson() => <String, Object?>{
        'targetCardId': targetCardId,
        'folderId': folderId,
        'isolatedContext': isolatedContext,
        'relatedCardIds':
            relatedCards.map((c) => c.id).toList(growable: false),
        'candidateMocIds':
            candidateMocs.map((c) => c.id).toList(growable: false),
        'usedCloudEmbeddings': usedCloudEmbeddings,
        'cloudEmbeddingSkippedForPrivacy': cloudEmbeddingSkippedForPrivacy,
        'estimatedTokens': estimatedTokens,
        'utf8ByteLength': utf8ByteLength,
      };
}

/// Preview report emitted by [KbConsolidator.evaluate] in `dryRun` or before
/// applying a reversible CAS-guarded consolidation patch (`ADR 0016 Stage 2`).
@immutable
class ConsolidationEvalReport {
  const ConsolidationEvalReport({
    required this.baseRev,
    this.attachedCardIds = const <String>[],
    this.createdMocIds = const <String>[],
    this.updatedMocIds = const <String>[],
    this.skippedPinnedCardIds = const <String>[],
    required this.proposedOps,
  });

  final int baseRev;
  final List<String> attachedCardIds;
  final List<String> createdMocIds;
  final List<String> updatedMocIds;
  final List<String> skippedPinnedCardIds;
  final List<CurationOp> proposedOps;

  bool get hasChanges => proposedOps.isNotEmpty;

  Map<String, Object?> toJson() => <String, Object?>{
        'baseRev': baseRev,
        'attachedCardCount': attachedCardIds.length,
        'createdMocIds': createdMocIds,
        'updatedMocIds': updatedMocIds,
        'skippedPinnedCardCount': skippedPinnedCardIds.length,
        'proposedOpCount': proposedOps.length,
      };
}

/// Two-Stage $O(1)$ Knowledge Base Consolidator & Auto-MOC Planner
/// (`ADR 0016 Stage 2 §§3.1–3.4`).
///
/// - **Stage A ($O(1)$ Local Funnel)**: Local-first lexical + verbatim
///   `entities[]` + canonical `topicTags` scoring returning strictly bounded
///   `<= 5` related cards + `<= 3` candidate MOCs inside `<= 2,500` tokens.
///   Optional semantic retrieval via [KnowledgeEmbeddingProvider] uses RRF
///   blending ONLY when supplied and strictly permitted by
///   [canSendCardToCloudEmbedding] (cards in `FolderPolicy.isolated` folders
///   are NEVER sent to external cloud embedding providers).
/// - **Stage B (Anti-Clustering-Drift Patch Planner)**: Attaches unclustered
///   atomic cards to existing MOCs before ever proposing a new MOC; triggers
///   new Auto-MOC synthesis only at high hysteresis (`>= 4` unclustered atomic
///   cards in a topic/folder); validates every Auto-MOC draft with
///   [GroundingValidator]; never modifies, renames, splits, or discards
///   `userPinned` cards or MOCs; supports `dryRun` preview + reversible `apply`
///   + `undo`.
class KbConsolidator {
  const KbConsolidator({
    this.groundingValidator = const GroundingValidator(),
  });

  final GroundingValidator groundingValidator;

  static const int _rrfK = 60;
  static const int _localPrefetchPerSignal = 48;
  static const int _maxExcerptChars = 240;

  /// Pure-local synchronous Stage A $O(1)$ funnel (zero cloud dependency).
  StageAFunnelPackage buildLocalFunnel(
    KnowledgeStore store, {
    KnowledgeCard? targetCard,
    String? folderId,
    String? queryText,
    int maxRelatedCards = KnowledgeGuardrails.maxStageARelatedCards,
    int maxCandidateMocs = KnowledgeGuardrails.maxStageACandidateMocs,
    int maxTokens = KnowledgeGuardrails.maxStageATokens,
    int maxUtf8Bytes = KnowledgeGuardrails.maxStageAUtf8Bytes,
  }) {
    final prepared = _prepareLocalFunnel(
      store,
      targetCard: targetCard,
      folderId: folderId,
      queryText: queryText,
      maxRelatedCards: maxRelatedCards,
      maxCandidateMocs: maxCandidateMocs,
    );

    final related = prepared.scored.atomic
        .take(prepared.boundedRelatedCap)
        .map((e) => e.card)
        .toList(growable: false);
    final mocs = prepared.scored.mocs
        .take(prepared.boundedMocCap)
        .map((e) => e.card)
        .toList(growable: false);

    return _renderBoundedPackage(
      targetCard: targetCard,
      effectiveFolderId: prepared.effectiveFolderId,
      isolatedContext: prepared.isolatedContext,
      relatedCards: related,
      candidateMocs: mocs,
      usedCloudEmbeddings: false,
      cloudEmbeddingSkippedForPrivacy: false,
      maxTokens: maxTokens,
      maxUtf8Bytes: maxUtf8Bytes,
    );
  }

  /// Stage A $O(1)$ funnel with optional privacy-gated semantic RRF blend.
  ///
  /// When [embeddingProvider] is `null`, behaves identically to
  /// [buildLocalFunnel]. When [embeddingProvider] is non-null and
  /// `embeddingProvider.isExternalCloud == true`, enforces the hard privacy
  /// invariant that cards inside `FolderPolicy.isolated` (or unresolvable)
  /// folders are NEVER transmitted as query text or allowed candidates.
  Future<StageAFunnelPackage> buildFunnel(
    KnowledgeStore store, {
    KnowledgeCard? targetCard,
    String? folderId,
    String? queryText,
    KnowledgeEmbeddingProvider? embeddingProvider,
    int maxRelatedCards = KnowledgeGuardrails.maxStageARelatedCards,
    int maxCandidateMocs = KnowledgeGuardrails.maxStageACandidateMocs,
    int maxTokens = KnowledgeGuardrails.maxStageATokens,
    int maxUtf8Bytes = KnowledgeGuardrails.maxStageAUtf8Bytes,
  }) async {
    if (embeddingProvider == null) {
      return buildLocalFunnel(
        store,
        targetCard: targetCard,
        folderId: folderId,
        queryText: queryText,
        maxRelatedCards: maxRelatedCards,
        maxCandidateMocs: maxCandidateMocs,
        maxTokens: maxTokens,
        maxUtf8Bytes: maxUtf8Bytes,
      );
    }

    final prepared = _prepareLocalFunnel(
      store,
      targetCard: targetCard,
      folderId: folderId,
      queryText: queryText,
      maxRelatedCards: maxRelatedCards,
      maxCandidateMocs: maxCandidateMocs,
    );
    final foldersById = prepared.foldersById;
    final scored = prepared.scored;

    var usedCloudEmbeddings = false;
    var cloudSkippedForPrivacy = false;

    final canUseProviderForQuery = !embeddingProvider.isExternalCloud ||
        (targetCard != null
            ? canSendCardToCloudEmbedding(targetCard, foldersById)
            : !prepared.isolatedContext);

    if (!canUseProviderForQuery) {
      cloudSkippedForPrivacy = true;
    }

    final candidateById = <String, KnowledgeCard>{
      for (final s in scored.atomic) s.card.id: s.card,
      for (final s in scored.mocs) s.card.id: s.card,
    };
    final allowedSemanticIds = <String>{
      for (final entry in candidateById.entries)
        if (!embeddingProvider.isExternalCloud ||
            canSendCardToCloudEmbedding(entry.value, foldersById))
          entry.key,
    };

    final effectiveQuery = _buildSemanticQueryText(
      targetCard: targetCard,
      queryText: queryText,
    );

    List<KnowledgeCard> finalRelated;
    List<KnowledgeCard> finalMocs;

    if (canUseProviderForQuery &&
        allowedSemanticIds.isNotEmpty &&
        effectiveQuery.isNotEmpty) {
      final hits = await embeddingProvider.searchSimilar(
        queryText: effectiveQuery,
        allowedCardIds: Set<String>.unmodifiable(allowedSemanticIds),
        limit: 20,
      );
      usedCloudEmbeddings = embeddingProvider.isExternalCloud;

      // Defense in depth: discard any ID outside allowedSemanticIds.
      final filteredHits = hits
          .where((h) => allowedSemanticIds.contains(h.cardId))
          .toList(growable: false);
      final semanticRank = <String, int>{};
      for (var i = 0; i < filteredHits.length; i++) {
        semanticRank.putIfAbsent(filteredHits[i].cardId, () => i + 1);
      }

      finalRelated = _blendWithRrf(
        scored.atomic,
        semanticRank,
        limit: prepared.boundedRelatedCap,
      );
      finalMocs = _blendWithRrf(
        scored.mocs,
        semanticRank,
        limit: prepared.boundedMocCap,
      );
    } else {
      finalRelated = scored.atomic
          .take(prepared.boundedRelatedCap)
          .map((e) => e.card)
          .toList(growable: false);
      finalMocs = scored.mocs
          .take(prepared.boundedMocCap)
          .map((e) => e.card)
          .toList(growable: false);
    }

    return _renderBoundedPackage(
      targetCard: targetCard,
      effectiveFolderId: prepared.effectiveFolderId,
      isolatedContext: prepared.isolatedContext,
      relatedCards: finalRelated,
      candidateMocs: finalMocs,
      usedCloudEmbeddings: usedCloudEmbeddings,
      cloudEmbeddingSkippedForPrivacy: cloudSkippedForPrivacy,
      maxTokens: maxTokens,
      maxUtf8Bytes: maxUtf8Bytes,
    );
  }

  /// Finds the single best existing compatible non-tombstoned active MOC for
  /// [card] using the same folder-isolation, canonical-tag overlap, and
  /// tombstone non-resurrection invariants as [evaluate] — enabling instant
  /// write-time attachment without waiting for batch consolidation counters.
  ///
  /// Returns `null` when [card] is already a MOC, is `userPinned`, is deleted,
  /// belongs to an archived folder, already has an active `belongs_to_moc`
  /// edge to an active MOC, or has no compatible non-tombstoned MOC.
  KnowledgeCard? findCompatibleExistingMoc(
    KnowledgeStore store,
    KnowledgeCard card,
  ) {
    if (card.isMoc || card.userPinned || card.isDeleted) return null;
    final foldersById = _loadFoldersById(store);
    if (card.folderId != null &&
        (foldersById[card.folderId!]?.isArchived ?? false)) {
      return null;
    }

    final resolver = AliasResolver(
      tags: store.listTags(includePruned: true),
      aliases: store.listAliases(),
    );
    final canonicalTags = resolver.resolveAndCap(card.topicTags);
    if (canonicalTags.isEmpty) return null;

    final targetBucket = _folderBucketKey(card.folderId);
    final activeMocsById = <String, KnowledgeCard>{};
    final mocsByFolderAndTag = <String, List<KnowledgeCard>>{};

    for (final existing in store.listCards(includeDeleted: false)) {
      if (!existing.isMoc || existing.id == card.id) continue;
      if (_folderBucketKey(existing.folderId) != targetBucket) continue;
      if (existing.folderId != null &&
          (foldersById[existing.folderId!]?.isArchived ?? false)) {
        continue;
      }
      activeMocsById[existing.id] = existing;
      for (final rawTag in existing.topicTags) {
        final canonical = resolver.resolveToCanonicalTagId(rawTag);
        if (canonical.isEmpty) continue;
        mocsByFolderAndTag
            .putIfAbsent('$targetBucket::$canonical', () => <KnowledgeCard>[])
            .add(existing);
      }
    }
    if (activeMocsById.isEmpty) return null;

    final tombstonedMocPairs = <String>{};
    for (final edge in store.listEdgesForCard(
      card.id,
      kind: KnowledgeEdgeKind.belongsToMoc,
      includeDeleted: true,
    )) {
      if (edge.fromId != card.id) continue;
      if (edge.isDeleted) {
        tombstonedMocPairs.add('${edge.fromId}::${edge.toId}');
      } else {
        final linkedMoc = store.getCard(edge.toId);
        final linkedMocActive = linkedMoc != null &&
            !linkedMoc.isDeleted &&
            linkedMoc.isMoc &&
            !(linkedMoc.folderId != null &&
                (foldersById[linkedMoc.folderId!]?.isArchived ?? false));
        if (linkedMocActive) {
          // Card is already attached to an active MOC (even in another folder).
          return null;
        }
      }
    }

    return _findBestExistingMoc(
      card: card,
      canonicalTags: canonicalTags,
      mocsByFolderAndTag: mocsByFolderAndTag,
      foldersById: foldersById,
      tombstonedMocPairs: tombstonedMocPairs,
    );
  }

  /// Builds the canonical deterministic `belongs_to_moc` [CurationOp] linking
  /// [card] to [mocId] so both instant write-time attachment and batch
  /// consolidation share identical edge IDs and undo semantics.
  CurationOp buildBelongsToMocEdgeOp(
    KnowledgeCard card,
    String mocId,
    int createdAtMs,
  ) =>
      _buildBelongsToMocEdgeOp(card, mocId, createdAtMs);

  /// Stage B dry-run consolidation planner (zero mutation to [store]).
  ///
  /// 1. Attaches unclustered non-pinned atomic cards to existing compatible
  ///    MOCs first (Anti-Clustering-Drift).
  /// 2. Proposes new Auto-MOCs only when a topic/folder cluster reaches the
  ///    high-hysteresis threshold (`>= autoMocClusterThreshold`, default `4`).
  /// 3. Validates every proposed Auto-MOC draft through [GroundingValidator].
  /// 4. Leaves all `userPinned` cards and `userPinned` MOCs 100% untouched.
  ConsolidationEvalReport evaluate(
    KnowledgeStore store, {
    String? folderId,
    int? nowMs,
    int autoMocClusterThreshold = KnowledgeGuardrails.autoMocClusterThreshold,
    int maxAutoMocsPerPass = KnowledgeGuardrails.maxAutoMocsPerPass,
  }) {
    final effectiveNow = nowMs ?? systemKnowledgeClockMs();
    final foldersById = _loadFoldersById(store);
    final allTags = store.listTags(includePruned: true);
    final resolver = AliasResolver(
      tags: allTags,
      aliases: store.listAliases(),
    );
    final tagNameById = <String, String>{
      for (final t in allTags) t.id: t.canonicalName,
    };

    final activeCards = store.listCards(includeDeleted: false);
    final activeMocsById = <String, KnowledgeCard>{};
    final candidateAtomics = <KnowledgeCard>[];
    final skippedPinned = <String>[];

    for (final card in activeCards) {
      if (folderId != null) {
        if (folderId == '__inbox__') {
          if (card.folderId != null && card.folderId!.isNotEmpty) continue;
        } else if (card.folderId != folderId) {
          continue;
        }
      }
      // Never consolidate inside archived folders.
      if (card.folderId != null &&
          (foldersById[card.folderId!]?.isArchived ?? false)) {
        continue;
      }
      if (card.isMoc) {
        activeMocsById[card.id] = card;
        if (card.userPinned) {
          skippedPinned.add(card.id);
        }
      } else {
        if (card.userPinned) {
          skippedPinned.add(card.id);
        } else {
          candidateAtomics.add(card);
        }
      }
    }

    // Identify already-clustered atomic cards and user-deleted tombstoned pairs
    // so autonomous consolidation never resurrects user-removed MOC links.
    final clusteredCardIds = <String>{};
    final tombstonedMocPairs = <String>{};
    for (final edge in store.listEdges(includeDeleted: true)) {
      if (edge.kind != KnowledgeEdgeKind.belongsToMoc) continue;
      if (edge.isDeleted) {
        tombstonedMocPairs.add('${edge.fromId}::${edge.toId}');
      } else if (activeMocsById.containsKey(edge.toId)) {
        clusteredCardIds.add(edge.fromId);
      }
    }

    // Index active MOCs by (folderBucket, canonicalTagId) for fast O(1) lookup.
    final mocsByFolderAndTag = <String, List<KnowledgeCard>>{};
    for (final moc in activeMocsById.values) {
      final fKey = _folderBucketKey(moc.folderId);
      for (final rawTag in moc.topicTags) {
        final canonical = resolver.resolveToCanonicalTagId(rawTag);
        if (canonical.isEmpty) continue;
        mocsByFolderAndTag
            .putIfAbsent('$fKey::$canonical', () => <KnowledgeCard>[])
            .add(moc);
      }
    }
    for (final list in mocsByFolderAndTag.values) {
      list.sort((a, b) {
        final timeCmp = b.updatedAtMs.compareTo(a.updatedAtMs);
        return timeCmp != 0 ? timeCmp : a.id.compareTo(b.id);
      });
    }

    final ops = <CurationOp>[];
    final attachedCardIds = <String>[];
    final updatedMocIds = <String>[];
    final createdMocIds = <String>[];

    // Newly attached cards grouped by target unpinned MOC so each MOC gets at
    // most one clean summary update + matching edge batch after grounding passes.
    final newMembersByUnpinnedMoc = <String, List<KnowledgeCard>>{};
    final remainingUnclustered = <KnowledgeCard>[];

    // Step B1: Attach unclustered non-pinned atomic cards to existing MOCs first.
    for (final card in candidateAtomics) {
      if (clusteredCardIds.contains(card.id)) continue;

      final canonicalTags = resolver.resolveAndCap(card.topicTags);
      final bestMoc = _findBestExistingMoc(
        card: card,
        canonicalTags: canonicalTags,
        mocsByFolderAndTag: mocsByFolderAndTag,
        foldersById: foldersById,
        tombstonedMocPairs: tombstonedMocPairs,
      );

      if (bestMoc != null) {
        if (bestMoc.userPinned) {
          // Never mutate a userPinned MOC's content; only link the unpinned card.
          attachedCardIds.add(card.id);
          clusteredCardIds.add(card.id);
          ops.add(_buildBelongsToMocEdgeOp(card, bestMoc.id, effectiveNow));
        } else {
          // Defer edge emission until the updated MOC summary passes grounding.
          newMembersByUnpinnedMoc
              .putIfAbsent(bestMoc.id, () => <KnowledgeCard>[])
              .add(card);
        }
      } else {
        remainingUnclustered.add(card);
      }
    }

    // Emit grounded updates + matching edges atomically for unpinned existing MOCs.
    final sortedUpdatedMocIds = newMembersByUnpinnedMoc.keys.toList()..sort();
    for (final mocId in sortedUpdatedMocIds) {
      final moc = activeMocsById[mocId]!;
      final additions = newMembersByUnpinnedMoc[mocId]!;
      final alreadyCited =
          groundingValidator.extractCitedCardIds(moc.summary).toSet();
      final newLines = <String>[];
      for (final member in additions) {
        if (alreadyCited.contains(member.id)) continue;
        newLines.add(_formatGroundedBullet(member));
      }

      if (newLines.isNotEmpty) {
        final updatedSummary = moc.summary.trimRight().isEmpty
            ? newLines.join('\n')
            : '${moc.summary.trimRight()}\n${newLines.join('\n')}';
        final draft = moc.copyWith(
          summary: updatedSummary,
          updatedAtMs: effectiveNow,
        );
        final validation = groundingValidator.validate(
          draft,
          store,
          foldersById: foldersById,
        );
        if (!validation.isValid) {
          remainingUnclustered.addAll(additions);
          continue;
        }
        updatedMocIds.add(moc.id);
        ops.add(
          CurationOp(
            op: 'upsert_card',
            fields: draft.toJson(),
          ),
        );
      }

      for (final member in additions) {
        attachedCardIds.add(member.id);
        clusteredCardIds.add(member.id);
        ops.add(_buildBelongsToMocEdgeOp(member, moc.id, effectiveNow));
      }
    }

    // Step B2: High-hysteresis Auto-MOC synthesis (>= autoMocClusterThreshold
    // unclustered non-pinned atomic cards in the same folder & canonical tag).
    final clusters = <String, _TopicCluster>{};
    for (final card in remainingUnclustered) {
      final canonicalTags = resolver.resolveAndCap(card.topicTags);
      if (canonicalTags.isEmpty) continue;
      final fKey = _folderBucketKey(card.folderId);
      for (final tagId in canonicalTags) {
        final key = '$fKey::$tagId';
        clusters
            .putIfAbsent(
              key,
              () => _TopicCluster(
                folderId: card.folderId,
                tagId: tagId,
                members: <KnowledgeCard>[],
              ),
            )
            .members
            .add(card);
      }
    }

    final qualifying = clusters.values
        .where((c) => c.members.length >= autoMocClusterThreshold)
        .toList()
      ..sort((a, b) {
        final sizeCmp = b.members.length.compareTo(a.members.length);
        if (sizeCmp != 0) return sizeCmp;
        final folderCmp =
            _folderBucketKey(a.folderId).compareTo(_folderBucketKey(b.folderId));
        return folderCmp != 0 ? folderCmp : a.tagId.compareTo(b.tagId);
      });

    final assignedToNewMoc = <String>{};
    final reservedMocIds = <String>{
      for (final c in store.listCards(includeDeleted: true)) c.id,
    };

    for (final cluster in qualifying) {
      if (createdMocIds.length >= maxAutoMocsPerPass) break;

      final availableMembers = cluster.members
          .where((m) => !assignedToNewMoc.contains(m.id))
          .toList(growable: false);
      if (availableMembers.length < autoMocClusterThreshold) continue;

      final tagSlug =
          tagNameById[cluster.tagId] ?? normalizeTagName(cluster.tagId);
      final mocId = _allocateDeterministicMocId(
        folderId: cluster.folderId,
        tagSlug: tagSlug,
        reservedIds: reservedMocIds,
      );
      reservedMocIds.add(mocId);

      final title = '${titleCaseFromSlug(tagSlug, fallback: 'Topic')} — Map of Content';
      final summaryLines = <String>[
        '## ${titleCaseFromSlug(tagSlug, fallback: 'Topic')}',
        for (final member in availableMembers) _formatGroundedBullet(member),
      ];
      final sharedScope = _resolveClusterScope(availableMembers);
      final topEntities = _collectTopVerbatimEntities(availableMembers);

      final draftMoc = KnowledgeCard(
        id: mocId,
        folderId: cluster.folderId,
        kind: KnowledgeCardKind.moc,
        title: title,
        summary: summaryLines.join('\n'),
        entities: topEntities,
        topicTags: <String>[cluster.tagId],
        anchors: const <SourceAnchor>[],
        scope: sharedScope,
        userPinned: false,
        createdAtMs: effectiveNow,
        updatedAtMs: effectiveNow,
      );

      final validation = groundingValidator.validate(
        draftMoc,
        store,
        foldersById: foldersById,
      );
      if (!validation.isValid) continue;

      createdMocIds.add(mocId);
      ops.add(
        CurationOp(
          op: 'upsert_card',
          fields: draftMoc.toJson(),
        ),
      );
      for (final member in availableMembers) {
        assignedToNewMoc.add(member.id);
        attachedCardIds.add(member.id);
        ops.add(_buildBelongsToMocEdgeOp(member, mocId, effectiveNow));
      }
    }

    return ConsolidationEvalReport(
      baseRev: store.currentRev,
      attachedCardIds: List<String>.unmodifiable(attachedCardIds),
      createdMocIds: List<String>.unmodifiable(createdMocIds),
      updatedMocIds: List<String>.unmodifiable(updatedMocIds),
      skippedPinnedCardIds: List<String>.unmodifiable(skippedPinned),
      proposedOps: List<CurationOp>.unmodifiable(ops),
    );
  }

  /// Builds a CAS-guarded reversible [CurationPatch] from [report].
  CurationPatch buildConsolidationPatch({
    required ConsolidationEvalReport report,
    required String patchId,
    required String clientOpId,
    required String deviceId,
    required int createdAtMs,
    CurationActor actor = CurationActor.librarian,
  }) {
    return CurationPatch(
      patchId: patchId,
      clientOpId: clientOpId,
      baseRev: report.baseRev,
      expectedRev: report.baseRev,
      actor: actor,
      deviceId: deviceId,
      ops: report.proposedOps,
      reason: 'stage2_auto_moc_consolidation',
      createdAtMs: createdAtMs,
    );
  }

  /// Convenience helper evaluating and committing a reversible consolidation
  /// pass through [engine] (skipping commit when [dryRun] is `true` or no ops
  /// are proposed).
  ({ConsolidationEvalReport report, KnowledgeCommitResult? commitResult})
      consolidate(
    KnowledgeEngine engine, {
    required String patchId,
    required String clientOpId,
    required String deviceId,
    required int nowMs,
    String? folderId,
    bool dryRun = false,
    int autoMocClusterThreshold = KnowledgeGuardrails.autoMocClusterThreshold,
    int maxAutoMocsPerPass = KnowledgeGuardrails.maxAutoMocsPerPass,
    CurationActor actor = CurationActor.librarian,
  }) {
    final report = evaluate(
      engine.store,
      folderId: folderId,
      nowMs: nowMs,
      autoMocClusterThreshold: autoMocClusterThreshold,
      maxAutoMocsPerPass: maxAutoMocsPerPass,
    );
    if (dryRun || !report.hasChanges) {
      return (report: report, commitResult: null);
    }
    final patch = buildConsolidationPatch(
      report: report,
      patchId: patchId,
      clientOpId: clientOpId,
      deviceId: deviceId,
      createdAtMs: nowMs,
      actor: actor,
    );
    final commitResult = engine.commitPatch(patch);
    return (report: report, commitResult: commitResult);
  }

  // ---------------------------------------------------------------------------
  // Internal scoring, RRF, formatting, and privacy helpers
  // ---------------------------------------------------------------------------

  static Map<String, TopicFolder> _loadFoldersById(KnowledgeStore store) {
    return <String, TopicFolder>{
      for (final f in store.listFolders(includeArchived: true)) f.id: f,
    };
  }

  ({
    int boundedRelatedCap,
    int boundedMocCap,
    Map<String, TopicFolder> foldersById,
    String? effectiveFolderId,
    bool isolatedContext,
    ({List<_ScoredCard> atomic, List<_ScoredCard> mocs}) scored,
  }) _prepareLocalFunnel(
    KnowledgeStore store, {
    required KnowledgeCard? targetCard,
    required String? folderId,
    required String? queryText,
    required int maxRelatedCards,
    required int maxCandidateMocs,
  }) {
    final boundedRelatedCap =
        maxRelatedCards.clamp(0, KnowledgeGuardrails.maxStageARelatedCards);
    final boundedMocCap =
        maxCandidateMocs.clamp(0, KnowledgeGuardrails.maxStageACandidateMocs);
    final foldersById = _loadFoldersById(store);
    final rawFolderId = targetCard?.folderId ?? folderId;
    final effectiveFolderId =
        isInboxFolderId(rawFolderId) ? null : rawFolderId!.trim();
    final isolatedContext = _isIsolatedContext(effectiveFolderId, foldersById);
    final scored = _scoreLocalCandidates(
      store,
      foldersById: foldersById,
      targetCard: targetCard,
      effectiveFolderId: effectiveFolderId,
      explicitInboxFilter: folderId == '__inbox__' && targetCard == null,
      isolatedContext: isolatedContext,
      queryText: queryText,
    );
    return (
      boundedRelatedCap: boundedRelatedCap,
      boundedMocCap: boundedMocCap,
      foldersById: foldersById,
      effectiveFolderId: effectiveFolderId,
      isolatedContext: isolatedContext,
      scored: scored,
    );
  }

  static bool _isIsolatedContext(
    String? folderId,
    Map<String, TopicFolder> foldersById,
  ) {
    if (isInboxFolderId(folderId)) return false;
    final folder = foldersById[folderId!.trim()];
    if (folder == null) return true; // Fail-closed on unknown folder ID.
    return folder.policy.scope == FolderScope.isolated;
  }

  ({List<_ScoredCard> atomic, List<_ScoredCard> mocs}) _scoreLocalCandidates(
    KnowledgeStore store, {
    required Map<String, TopicFolder> foldersById,
    required KnowledgeCard? targetCard,
    required String? effectiveFolderId,
    required bool explicitInboxFilter,
    required bool isolatedContext,
    required String? queryText,
  }) {
    final resolver = AliasResolver(
      tags: store.listTags(includePruned: true),
      aliases: store.listAliases(),
    );

    final queryEntitiesExact = <String>{
      if (targetCard != null)
        for (final e in targetCard.entities)
          if (e.trim().isNotEmpty) e.trim(),
    };
    final queryEntitiesLower = <String>{
      for (final e in queryEntitiesExact) e.toLowerCase(),
    };
    final queryTags = <String>{
      if (targetCard != null)
        ...resolver.resolveAndCap(targetCard.topicTags),
    };
    final combinedQueryText = <String>[
      if (targetCard != null) targetCard.title,
      if (targetCard != null) targetCard.summary,
      if (queryText != null && queryText.trim().isNotEmpty) queryText.trim(),
    ].join(' ');
    final queryTokens = tokenizeKnowledgeText(combinedQueryText);
    for (final e in queryEntitiesExact) {
      queryTokens.addAll(tokenizeKnowledgeText(e));
    }

    // Pull a bounded local candidate set via KnowledgeStoreStage2Queries
    // (backed by SQLite FTS5 or InMemoryKnowledgeStore inverted indexes).
    final folderFilter = isolatedContext
        ? effectiveFolderId
        : (explicitInboxFilter ? '__inbox__' : null);
    final workingPool = <String, KnowledgeCard>{};

    void addAllToPool(Iterable<KnowledgeCard> cards) {
      for (final c in cards) {
        if (c.isDeleted) continue;
        if (targetCard != null && c.id == targetCard.id) continue;
        if (explicitInboxFilter && !isInboxFolderId(c.folderId)) continue;
        if (c.folderId != null &&
            (foldersById[c.folderId!]?.isArchived ?? false)) {
          continue;
        }
        if (!areFolderIsolationScopesCompatible(
          sourceFolderId: effectiveFolderId,
          targetFolderId: c.folderId,
          foldersById: foldersById,
        )) {
          continue;
        }
        workingPool[c.id] = c;
      }
    }

    // 1. Always inspect bounded active MOCs in scope.
    addAllToPool(
      store.searchCards(
        '',
        folderId: folderFilter,
        kind: KnowledgeCardKind.moc,
        limit: 32,
      ),
    );

    // 2. Query by canonical tags.
    for (final tagId in queryTags) {
      addAllToPool(
        store.searchCards(
          '',
          folderId: folderFilter,
          tagId: tagId,
          limit: _localPrefetchPerSignal,
        ),
      );
    }

    // 3. Query by verbatim entities (top 6 to keep retrieval O(1)).
    for (final entity in queryEntitiesExact.take(6)) {
      addAllToPool(
        store.searchCards(
          entity,
          folderId: folderFilter,
          limit: _localPrefetchPerSignal,
        ),
      );
    }

    // 4. Query by combined lexical text (or recent cards in folder when blank).
    final lexicalProbe = (queryText != null && queryText.trim().isNotEmpty)
        ? queryText.trim()
        : (targetCard?.title ?? '');
    addAllToPool(
      store.searchCards(
        lexicalProbe,
        folderId: lexicalProbe.isEmpty
            ? (folderFilter ?? effectiveFolderId)
            : folderFilter,
        limit: _localPrefetchPerSignal,
      ),
    );

    final hasQuerySignals = queryEntitiesExact.isNotEmpty ||
        queryTags.isNotEmpty ||
        queryTokens.isNotEmpty;

    final atomicScored = <_ScoredCard>[];
    final mocScored = <_ScoredCard>[];

    for (final candidate in workingPool.values) {
      final score = scoreKnowledgeCard(
        candidate,
        queryTokens: queryTokens,
        exactEntities: queryEntitiesExact,
        lowerEntities: queryEntitiesLower,
        canonicalTags: queryTags,
        resolvedCardTags: resolver.resolveAndCap(candidate.topicTags),
        preferredFolderId: effectiveFolderId,
        preferredScope: targetCard?.scope,
      );

      if (hasQuerySignals && score <= 0.0) continue;

      final entry = _ScoredCard(card: candidate, score: score);
      if (candidate.isMoc) {
        mocScored.add(entry);
      } else {
        atomicScored.add(entry);
      }
    }

    int compareScored(_ScoredCard a, _ScoredCard b) {
      final scoreCmp = b.score.compareTo(a.score);
      if (scoreCmp != 0) return scoreCmp;
      final timeCmp = b.card.updatedAtMs.compareTo(a.card.updatedAtMs);
      if (timeCmp != 0) return timeCmp;
      return a.card.id.compareTo(b.card.id);
    }

    atomicScored.sort(compareScored);
    mocScored.sort(compareScored);

    return (atomic: atomicScored, mocs: mocScored);
  }

  static List<KnowledgeCard> _blendWithRrf(
    List<_ScoredCard> localRanked,
    Map<String, int> semanticRank, {
    required int limit,
  }) {
    if (limit <= 0 || localRanked.isEmpty) return const <KnowledgeCard>[];
    final blended = <({KnowledgeCard card, double rrf})>[];
    for (var i = 0; i < localRanked.length; i++) {
      final card = localRanked[i].card;
      final localRrf = 1.0 / (_rrfK + i + 1);
      final semPos = semanticRank[card.id];
      final semRrf = semPos != null ? 1.0 / (_rrfK + semPos) : 0.0;
      blended.add((card: card, rrf: localRrf + semRrf));
    }
    blended.sort((a, b) {
      final rrfCmp = b.rrf.compareTo(a.rrf);
      if (rrfCmp != 0) return rrfCmp;
      final timeCmp = b.card.updatedAtMs.compareTo(a.card.updatedAtMs);
      if (timeCmp != 0) return timeCmp;
      return a.card.id.compareTo(b.card.id);
    });
    return blended.take(limit).map((e) => e.card).toList(growable: false);
  }

  static StageAFunnelPackage _renderBoundedPackage({
    required KnowledgeCard? targetCard,
    required String? effectiveFolderId,
    required bool isolatedContext,
    required List<KnowledgeCard> relatedCards,
    required List<KnowledgeCard> candidateMocs,
    required bool usedCloudEmbeddings,
    required bool cloudEmbeddingSkippedForPrivacy,
    required int maxTokens,
    required int maxUtf8Bytes,
  }) {
    final buf = StringBuffer();

    bool tryAppend(String chunk) {
      final nextText = '$buf$chunk';
      if (estimateKnowledgeTokenCount(nextText) > maxTokens ||
          utf8.encode(nextText).length > maxUtf8Bytes) {
        return false;
      }
      buf.write(chunk);
      return true;
    }

    tryAppend(
      '[Polyglot KB Stage-A Funnel | isolated=$isolatedContext]\n',
    );

    if (targetCard != null) {
      final targetBlock = _formatCardSnippet('Target', targetCard);
      tryAppend('$targetBlock\n');
    }

    final includedMocs = <KnowledgeCard>[];
    if (candidateMocs.isNotEmpty) {
      if (tryAppend('Candidate MOCs:\n')) {
        for (final moc in candidateMocs) {
          final line = '${_formatCardSnippet('MOC', moc)}\n';
          if (!tryAppend(line)) break;
          includedMocs.add(moc);
        }
      }
    }

    final includedRelated = <KnowledgeCard>[];
    if (relatedCards.isNotEmpty) {
      if (tryAppend('Related Atomic Cards:\n')) {
        for (final card in relatedCards) {
          final line = '${_formatCardSnippet('Card', card)}\n';
          if (!tryAppend(line)) break;
          includedRelated.add(card);
        }
      }
    }

    final rendered = buf.toString().trimRight();
    final currentTokens = estimateKnowledgeTokenCount(rendered);
    final currentBytes = utf8.encode(rendered).length;

    return StageAFunnelPackage(
      targetCardId: targetCard?.id,
      folderId: effectiveFolderId,
      isolatedContext: isolatedContext,
      relatedCards: List<KnowledgeCard>.unmodifiable(includedRelated),
      candidateMocs: List<KnowledgeCard>.unmodifiable(includedMocs),
      usedCloudEmbeddings: usedCloudEmbeddings,
      cloudEmbeddingSkippedForPrivacy: cloudEmbeddingSkippedForPrivacy,
      promptContext: rendered,
      estimatedTokens: currentTokens,
      utf8ByteLength: currentBytes,
    );
  }

  static String _formatCardSnippet(String label, KnowledgeCard card) {
    final cleanTitle = _truncate(card.title.replaceAll(RegExp(r'\s+'), ' '), 96);
    final cleanSummary =
        _truncate(card.summary.replaceAll(RegExp(r'\s+'), ' '), _maxExcerptChars);
    final tags = card.topicTags.take(5).join(', ');
    final entities = card.entities.take(6).join(', ');
    final meta = <String>[
      if (card.scope != defaultKnowledgeScope) 'scope:${card.scope}',
      if (tags.isNotEmpty) 'tags:[$tags]',
      if (entities.isNotEmpty) 'entities:[$entities]',
    ].join(' ');
    return '- [$label #${card.id}] $cleanTitle'
        '${meta.isNotEmpty ? ' ($meta)' : ''}: $cleanSummary';
  }

  static CurationOp _buildBelongsToMocEdgeOp(
    KnowledgeCard card,
    String mocId,
    int createdAtMs,
  ) {
    return CurationOp(
      op: 'upsert_edge',
      fields: <String, Object?>{
        'id': 'edge-moc-${card.id}--$mocId',
        'fromId': card.id,
        'toId': mocId,
        'kind': KnowledgeEdgeKind.belongsToMoc.wireValue,
        'scope': card.scope,
        'createdAtMs': createdAtMs,
      },
    );
  }

  static KnowledgeCard? _findBestExistingMoc({
    required KnowledgeCard card,
    required List<String> canonicalTags,
    required Map<String, List<KnowledgeCard>> mocsByFolderAndTag,
    required Map<String, TopicFolder> foldersById,
    required Set<String> tombstonedMocPairs,
  }) {
    if (canonicalTags.isEmpty) return null;
    final fKey = _folderBucketKey(card.folderId);
    final scores = <String, ({KnowledgeCard moc, int score})>{};

    for (final tagId in canonicalTags) {
      final bucket = mocsByFolderAndTag['$fKey::$tagId'];
      if (bucket == null) continue;
      for (final moc in bucket) {
        if (tombstonedMocPairs.contains('${card.id}::${moc.id}')) {
          continue;
        }
        if (!areFolderIsolationScopesCompatible(
          sourceFolderId: card.folderId,
          targetFolderId: moc.folderId,
          foldersById: foldersById,
        )) {
          continue;
        }
        final prev = scores[moc.id];
        scores[moc.id] = (moc: moc, score: (prev?.score ?? 0) + 1);
      }
    }

    if (scores.isEmpty) return null;
    final ranked = scores.values.toList()
      ..sort((a, b) {
        final scoreCmp = b.score.compareTo(a.score);
        if (scoreCmp != 0) return scoreCmp;
        final timeCmp = b.moc.updatedAtMs.compareTo(a.moc.updatedAtMs);
        return timeCmp != 0 ? timeCmp : a.moc.id.compareTo(b.moc.id);
      });
    return ranked.first.moc;
  }

  static String _buildSemanticQueryText({
    required KnowledgeCard? targetCard,
    required String? queryText,
  }) {
    final parts = <String>[
      if (targetCard != null) targetCard.title,
      if (targetCard != null && targetCard.summary.isNotEmpty)
        _truncate(targetCard.summary, 320),
      if (targetCard != null && targetCard.entities.isNotEmpty)
        targetCard.entities.take(8).join(' '),
      if (queryText != null && queryText.trim().isNotEmpty) queryText.trim(),
    ];
    return parts.join(' ').trim();
  }

  static String _formatGroundedBullet(KnowledgeCard member) {
    final title = _truncate(
      member.title.replaceAll(RegExp(r'\s+'), ' ').replaceAll('[#', '(#'),
      100,
    );
    final excerpt = _truncate(
      member.summary.replaceAll(RegExp(r'\s+'), ' ').replaceAll('[#', '(#'),
      120,
    );
    if (excerpt.isEmpty) {
      return '- $title [#${member.id}]';
    }
    return '- $title: $excerpt [#${member.id}]';
  }

  static String _allocateDeterministicMocId({
    required String? folderId,
    required String tagSlug,
    required Set<String> reservedIds,
  }) {
    final folderPart =
        (folderId == null || folderId.trim().isEmpty)
            ? 'inbox'
            : normalizeTagName(folderId);
    final tagPart = tagSlug.isEmpty ? 'topic' : tagSlug;
    final base = 'moc-$folderPart-$tagPart';
    if (!reservedIds.contains(base)) return base;
    var suffix = 2;
    while (reservedIds.contains('$base-$suffix')) {
      suffix++;
    }
    return '$base-$suffix';
  }

  static String _resolveClusterScope(List<KnowledgeCard> members) {
    final scopes = members
        .map((m) => normalizeKnowledgeScope(m.scope))
        .toSet();
    return scopes.length == 1 ? scopes.first : defaultKnowledgeScope;
  }

  static List<String> _collectTopVerbatimEntities(List<KnowledgeCard> members) {
    final seen = <String>{};
    final out = <String>[];
    for (final m in members) {
      for (final e in m.entities) {
        final trimmed = e.trim();
        if (trimmed.isEmpty || !seen.add(trimmed)) continue;
        out.add(trimmed);
        if (out.length >= 12) {
          return List<String>.unmodifiable(out);
        }
      }
    }
    return List<String>.unmodifiable(out);
  }

  static String _folderBucketKey(String? folderId) {
    return isInboxFolderId(folderId) ? '__inbox__' : folderId!.trim();
  }

  static String _truncate(String input, int maxChars) {
    final trimmed = input.trim();
    if (trimmed.length <= maxChars) return trimmed;
    return '${trimmed.substring(0, maxChars - 1)}…';
  }
}

final class _ScoredCard {
  const _ScoredCard({required this.card, required this.score});

  final KnowledgeCard card;
  final double score;
}

final class _TopicCluster {
  _TopicCluster({
    required this.folderId,
    required this.tagId,
    required this.members,
  });

  final String? folderId;
  final String tagId;
  final List<KnowledgeCard> members;
}
