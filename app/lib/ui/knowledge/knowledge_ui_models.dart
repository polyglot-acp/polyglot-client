import 'package:flutter/foundation.dart';
import 'package:polyglot_core/polyglot_core.dart';

import '../../agents/agent_profile.dart';
import '../../knowledge/knowledge_kb_operations.dart';
import '../../knowledge/knowledge_service.dart';
import '../../services/hub_relay_service.dart';
import '../../session/session_controller.dart';

/// Top-level projection mode for the desktop left sidebar (`ADR 0016` N5 + Stage 2).
///
/// `projects` preserves the existing Git repository / worktree workflow
/// untouched; `topics`, `time`, and `cards` project the decoupled Knowledge
/// substrate (Session Taxonomy + Stage 2 Atomic Cards & Auto-MOCs).
enum SidebarViewMode {
  projects,
  topics,
  time,
  cards,
}

/// Filter options for the Stage 2 Knowledge Base Cards & Auto-MOC explorer.
enum KnowledgeCardKindFilter {
  all('All', null),
  atomic('Atomic', KnowledgeCardKind.atomic),
  moc('Auto-MOC', KnowledgeCardKind.moc);

  const KnowledgeCardKindFilter(this.label, this.kind);

  final String label;
  final KnowledgeCardKind? kind;
}

/// Dynamic rolling time buckets projected over sessions without baking dates
/// into folder hierarchies (`ADR 0016 §2.2`).
enum KnowledgeTimeBucket {
  today('Today'),
  thisWeek('This Week'),
  thisMonth('This Month'),
  earlier('Earlier');

  const KnowledgeTimeBucket(this.label);

  final String label;
}

/// Classifies [timestamp] relative to [now] into a glanceable rolling time bucket.
KnowledgeTimeBucket classifyKnowledgeTimeBucket(
  DateTime timestamp, {
  required DateTime now,
}) {
  final localNow = now.toLocal();
  final localTs = timestamp.toLocal();
  final startOfToday = DateTime(localNow.year, localNow.month, localNow.day);
  if (!localTs.isBefore(startOfToday)) {
    return KnowledgeTimeBucket.today;
  }
  final startOfWeek = startOfToday.subtract(const Duration(days: 6));
  if (!localTs.isBefore(startOfWeek)) {
    return KnowledgeTimeBucket.thisWeek;
  }
  final startOfMonth = startOfToday.subtract(const Duration(days: 29));
  if (!localTs.isBefore(startOfMonth)) {
    return KnowledgeTimeBucket.thisMonth;
  }
  return KnowledgeTimeBucket.earlier;
}

/// Glanceable view-model projecting a local, remote, or cross-node session
/// together with its decoupled [SessionOverlay] metadata.
///
/// Origin: ADR 0016 N5 — enforces Dual Glanceable Legibility (clean titles,
/// canonical tag labels, 1-line digest, zero raw internal IDs).
@immutable
final class KnowledgeSessionItem {
  const KnowledgeSessionItem({
    required this.sessionId,
    required this.nodeId,
    required this.title,
    required this.updatedAt,
    required this.isRemote,
    required this.isSelected,
    required this.isBusy,
    required this.isColdRestored,
    required this.hasOverlayOnly,
    this.remoteNodeName,
    this.providerKind,
    this.agentId,
    this.overlay,
    this.folder,
    this.canonicalTagIds = const <String>[],
    this.canonicalTagLabels = const <String>[],
  });

  final String sessionId;
  final String nodeId;
  final String title;
  final DateTime updatedAt;
  final bool isRemote;
  final bool isSelected;
  final bool isBusy;
  final bool isColdRestored;
  final bool hasOverlayOnly;
  final String? remoteNodeName;
  final AgentProviderKind? providerKind;
  final String? agentId;
  final SessionOverlay? overlay;
  final TopicFolder? folder;
  final List<String> canonicalTagIds;
  final List<String> canonicalTagLabels;

  String? get folderId => overlay?.folderId;
  String? get digestSummary => overlay?.digestSummary;
  bool get userPinned => overlay?.userPinned ?? false;
  bool get isUnfiled => folder == null;

  /// Human-readable folder label (`Unfiled` when in Inbox).
  String get folderLabel => folder?.name ?? 'Unfiled';
}

/// Reversible patch log entry formatted for the Compaction & Undo drawer.
@immutable
final class KnowledgePatchEntry {
  const KnowledgePatchEntry({
    required this.patch,
    required this.headline,
    required this.canUndo,
    required this.alreadyReverted,
  });

  final CurationPatch patch;
  final String headline;
  final bool canUndo;
  final bool alreadyReverted;
}

/// Resolves a canonical display label for a tag ID or raw tag string without
/// ever exposing internal `tag-` prefixes.
String displayTagLabel(String tagIdOrRaw, Map<String, TagEntry> tagsById) {
  final entry = tagsById[tagIdOrRaw];
  if (entry != null && entry.canonicalName.trim().isNotEmpty) {
    return entry.canonicalName.trim();
  }
  final normalized = normalizeTagName(tagIdOrRaw);
  return normalized.isNotEmpty ? normalized : tagIdOrRaw;
}

/// Projects local sessions, connected remote sessions, and any remaining
/// cross-node overlays into a unified, deduplicated, human-legible list.
List<KnowledgeSessionItem> buildKnowledgeSessionItems({
  required KnowledgeService knowledgeService,
  required SessionManager sessionManager,
  HubRelayService? hubRelayService,
  ({String nodeId, String sessionId})? selectedRemoteSession,
  DateTime? now,
}) {
  final effectiveNow = now ?? DateTime.now();
  final store = knowledgeService.store;
  final authorityNodeId = knowledgeService.authorityNodeId;
  final foldersById = <String, TopicFolder>{
    for (final f in store.listFolders(includeArchived: true)) f.id: f,
  };
  final tagsById = knowledgeService.tagsById;

  ({TopicFolder? folder, List<String> tagIds, List<String> tagLabels})
  resolveOverlayDisplay(SessionOverlay? overlay) {
    final folder = overlay?.folderId != null
        ? foldersById[overlay!.folderId!]
        : null;
    final tagIds = overlay?.topicTags ?? const <String>[];
    final tagLabels = tagIds
        .map((id) => displayTagLabel(id, tagsById))
        .toList(growable: false);
    return (folder: folder, tagIds: tagIds, tagLabels: tagLabels);
  }

  final items = <KnowledgeSessionItem>[];
  final seenSessionIds = <String>{};
  final matchedOverlayKeys = <String>{};

  // 1. Local desktop sessions.
  for (final controller in sessionManager.sessions) {
    final st = controller.state;
    seenSessionIds.add(st.id);
    final overlay = knowledgeService.findOverlayForSession(st.id);
    if (overlay != null) {
      matchedOverlayKeys.add(overlay.anchor.sessionKey);
    }
    final display = resolveOverlayDisplay(overlay);
    final rawTitle = st.title?.trim() ?? '';
    final title = rawTitle.isNotEmpty ? rawTitle : 'Untitled session';
    final updatedAt =
        st.updatedAt ??
        st.createdAt ??
        (overlay != null && overlay.updatedAtMs > 0
            ? DateTime.fromMillisecondsSinceEpoch(overlay.updatedAtMs)
            : effectiveNow);

    items.add(
      KnowledgeSessionItem(
        sessionId: st.id,
        nodeId: overlay?.anchor.nodeId.isNotEmpty == true
            ? overlay!.anchor.nodeId
            : authorityNodeId,
        title: title,
        updatedAt: updatedAt,
        isRemote: false,
        isSelected:
            selectedRemoteSession == null &&
            sessionManager.activeSessionId == st.id,
        isBusy:
            st.activityState == AgentActivityState.thinking ||
            st.activityState == AgentActivityState.talking ||
            st.activityState == AgentActivityState.working,
        isColdRestored: st.isColdRestored,
        hasOverlayOnly: false,
        providerKind: controller.profile.providerKind,
        agentId: st.agentProfileId,
        overlay: overlay,
        folder: display.folder,
        canonicalTagIds: display.tagIds,
        canonicalTagLabels: display.tagLabels,
      ),
    );
  }

  // 2. Connected remote sessions via Hub Relay.
  final remoteNodes = hubRelayService?.remoteNodes ?? const <HubNodeInfo>[];
  for (final node in remoteNodes) {
    for (final rs in node.sessions) {
      if (!seenSessionIds.add('${node.nodeId}::${rs.id}')) continue;
      final overlay = knowledgeService.findOverlayForSession(
        rs.id,
        nodeId: node.nodeId,
      );
      if (overlay != null) {
        matchedOverlayKeys.add(overlay.anchor.sessionKey);
      }
      final display = resolveOverlayDisplay(overlay);
      final rawTitle = rs.title.trim();
      final title = rawTitle.isNotEmpty ? rawTitle : 'Untitled session';
      final updatedAt =
          rs.updatedAt ??
          (overlay != null && overlay.updatedAtMs > 0
              ? DateTime.fromMillisecondsSinceEpoch(overlay.updatedAtMs)
              : effectiveNow);

      items.add(
        KnowledgeSessionItem(
          sessionId: rs.id,
          nodeId: node.nodeId,
          remoteNodeName: node.name,
          title: title,
          updatedAt: updatedAt,
          isRemote: true,
          isSelected:
              selectedRemoteSession?.nodeId == node.nodeId &&
              selectedRemoteSession?.sessionId == rs.id,
          isBusy: rs.status == 'running' || rs.status == 'connecting',
          isColdRestored: false,
          hasOverlayOnly: false,
          agentId: rs.agentId,
          overlay: overlay,
          folder: display.folder,
          canonicalTagIds: display.tagIds,
          canonicalTagLabels: display.tagLabels,
        ),
      );
    }
  }

  // 3. Cross-node overlays whose source session is currently offline/unmounted.
  for (final overlay in store.listOverlays()) {
    if (matchedOverlayKeys.contains(overlay.anchor.sessionKey)) continue;
    if (seenSessionIds.contains(overlay.anchor.sessionId)) continue;
    final display = resolveOverlayDisplay(overlay);
    final digest = overlay.digestSummary?.trim() ?? '';
    final fallbackTitle = digest.isNotEmpty
        ? digest
        : (display.folder != null
              ? '${display.folder!.name} thread'
              : 'Synced session');

    items.add(
      KnowledgeSessionItem(
        sessionId: overlay.anchor.sessionId,
        nodeId: overlay.anchor.nodeId,
        remoteNodeName: overlay.anchor.nodeId.isNotEmpty &&
                overlay.anchor.nodeId != authorityNodeId
            ? 'Synced device'
            : null,
        title: fallbackTitle,
        updatedAt: overlay.updatedAtMs > 0
            ? DateTime.fromMillisecondsSinceEpoch(overlay.updatedAtMs)
            : effectiveNow,
        isRemote: overlay.anchor.nodeId.isNotEmpty &&
            overlay.anchor.nodeId != authorityNodeId,
        isSelected: false,
        isBusy: false,
        isColdRestored: true,
        hasOverlayOnly: true,
        overlay: overlay,
        folder: display.folder,
        canonicalTagIds: display.tagIds,
        canonicalTagLabels: display.tagLabels,
      ),
    );
  }

  items.sort((a, b) {
    if (a.userPinned != b.userPinned) return a.userPinned ? -1 : 1;
    final timeCmp = b.updatedAt.compareTo(a.updatedAt);
    if (timeCmp != 0) return timeCmp;
    return a.title.toLowerCase().compareTo(b.title.toLowerCase());
  });
  return items;
}

/// Filters [items] by optional canonical [selectedTagOrAlias] (with transparent
/// `TagAlias` folding) and optional free-text [searchQuery].
List<KnowledgeSessionItem> filterKnowledgeSessionItems({
  required List<KnowledgeSessionItem> items,
  required KnowledgeService knowledgeService,
  String? selectedTagOrAlias,
  String searchQuery = '',
}) {
  final resolver = knowledgeService.engine.aliasResolver;
  final resolvedFilterTagId =
      selectedTagOrAlias != null && selectedTagOrAlias.trim().isNotEmpty
      ? resolver.resolveToCanonicalTagId(selectedTagOrAlias)
      : null;

  final q = searchQuery.trim().toLowerCase();
  final resolvedQueryTagId = q.isNotEmpty
      ? resolver.resolveToCanonicalTagId(q)
      : '';

  return items
      .where((item) {
        if (resolvedFilterTagId != null && resolvedFilterTagId.isNotEmpty) {
          if (!item.canonicalTagIds.contains(resolvedFilterTagId)) {
            return false;
          }
        }
        if (q.isEmpty) return true;
        if (item.title.toLowerCase().contains(q)) return true;
        if ((item.digestSummary ?? '').toLowerCase().contains(q)) return true;
        if (item.folderLabel.toLowerCase().contains(q)) return true;
        if (item.canonicalTagLabels.any((t) => t.toLowerCase().contains(q))) {
          return true;
        }
        if (resolvedQueryTagId.isNotEmpty &&
            item.canonicalTagIds.contains(resolvedQueryTagId)) {
          return true;
        }
        return false;
      })
      .toList(growable: false);
}

/// Groups [items] dynamically into `Today / This Week / This Month / Earlier`.
Map<KnowledgeTimeBucket, List<KnowledgeSessionItem>>
groupKnowledgeSessionItemsByTime(
  List<KnowledgeSessionItem> items, {
  DateTime? now,
}) {
  final effectiveNow = now ?? DateTime.now();
  final grouped = <KnowledgeTimeBucket, List<KnowledgeSessionItem>>{
    for (final bucket in KnowledgeTimeBucket.values)
      bucket: <KnowledgeSessionItem>[],
  };
  for (final item in items) {
    final bucket = classifyKnowledgeTimeBucket(
      item.updatedAt,
      now: effectiveNow,
    );
    grouped[bucket]!.add(item);
  }
  return grouped;
}

/// Formats a human-readable summary of a [CurationPatch] with zero raw IDs.
///
/// When [callerFolderId] does not match an isolated card's folder, verbatim
/// card titles from `FolderScope.isolated` folders are redacted so unscoped
/// history drawers never leak isolated titles across scopes.
String formatCurationPatchHeadline(
  CurationPatch patch,
  KnowledgeStore store, {
  String? callerFolderId,
}) {
  if (patch.revertsPatchId != null && patch.revertsPatchId!.isNotEmpty) {
    return 'Reverted prior curation';
  }
  if (patch.reason == 'on_demand_compaction' ||
      patch.reason == 'counter_triggered_compaction') {
    final count = patch.ops.length;
    return 'Taxonomy compaction ($count ${count == 1 ? 'change' : 'changes'})';
  }
  final reason = patch.reason ?? '';
  if (patch.patchId.startsWith('patch-kb-consolidate')) {
    final count = patch.ops.length;
    return 'Auto-MOC consolidation ($count ${count == 1 ? 'update' : 'updates'})';
  }
  if (reason.startsWith('stage2_insitu_distill')) {
    final cardOps = patch.ops.where((o) => o.op == 'upsert_card').length;
    return cardOps == 1
        ? 'Distilled 1 knowledge card'
        : 'Distilled $cardOps knowledge cards';
  }
  if (patch.ops.isEmpty) {
    return 'Curation update';
  }
  if (patch.ops.length == 1) {
    final op = patch.ops.first;
    switch (op.op) {
      case 'file_session':
        final folderId = (op['folderId'] as String?)?.trim() ?? '';
        if (folderId.isEmpty) return 'Moved session to Inbox';
        final folder = store.getFolder(folderId);
        return folder != null ? 'Filed into ${folder.name}' : 'Filed session';
      case 'upsert_folder':
        final name = (op['name'] as String?)?.trim() ?? '';
        return name.isNotEmpty ? 'Saved folder "$name"' : 'Updated folder';
      case 'archive_folder':
        final folderId = op['folderId'] as String?;
        final folder = folderId != null ? store.getFolder(folderId) : null;
        return folder != null
            ? 'Archived folder "${folder.name}"'
            : 'Archived folder';
      case 'add_session_tags':
        return 'Added session tags';
      case 'remove_session_tags':
        return 'Removed session tags';
      case 'merge_tag_alias':
        return 'Merged synonym tag';
      case 'prune_tag':
        return 'Pruned cold orphan tag';
      case 'upsert_card':
        final title = (op['title'] as String?)?.trim() ?? '';
        final kind = KnowledgeCardKind.fromWire(op['kind'] as String?);
        final foldersById = KnowledgeKbOperations.foldersByIdMap(store);
        final opFolder = KnowledgeKbOperations.normalizeWriteFolderId(
          op['folderId'] as String?,
        );
        final cid = (op['id'] as String?)?.trim() ?? '';
        final cardFolder = cid.isNotEmpty
            ? KnowledgeKbOperations.normalizeWriteFolderId(
                store.getCard(cid)?.folderId,
              )
            : null;
        final targetFolder = opFolder ?? cardFolder;
        final isIsolatedTarget =
            KnowledgeKbOperations.isIsolatedFolderId(
              targetFolder,
              foldersById,
            ) ||
            (targetFolder != null &&
                !areFolderIsolationScopesCompatible(
                  sourceFolderId: callerFolderId,
                  targetFolderId: targetFolder,
                  foldersById: foldersById,
                ));
        final sameIsolatedCaller =
            callerFolderId != null &&
            KnowledgeKbOperations.normalizeWriteFolderId(callerFolderId) ==
                targetFolder;
        if (isIsolatedTarget && !sameIsolatedCaller) {
          return kind == KnowledgeCardKind.moc
              ? 'Updated isolated Auto-MOC'
              : 'Captured isolated knowledge card';
        }
        if (kind == KnowledgeCardKind.moc) {
          return title.isNotEmpty
              ? 'Updated Auto-MOC "$title"'
              : 'Updated Auto-MOC';
        }
        return title.isNotEmpty
            ? 'Captured card "$title"'
            : 'Captured knowledge card';
      case 'delete_card':
        return 'Removed knowledge card';
      case 'upsert_edge':
        return 'Linked knowledge cards';
      case 'delete_edge':
        return 'Unlinked knowledge cards';
      default:
        return 'Curation update';
    }
  }

  final hasCard = patch.ops.any((o) => o.op == 'upsert_card');
  final hasEdge = patch.ops.any((o) => o.op == 'upsert_edge');
  if (hasCard && hasEdge) {
    return 'Updated knowledge graph (${patch.ops.length} updates)';
  }
  if (hasCard) {
    final cardCount = patch.ops.where((o) => o.op == 'upsert_card').length;
    return 'Captured $cardCount knowledge cards';
  }
  final hasArchive = patch.ops.any((o) => o.op == 'archive_folder');
  if (hasArchive) return 'Archived topic folder';
  final hasFolder = patch.ops.any((o) => o.op == 'upsert_folder');
  final hasFile = patch.ops.any((o) => o.op == 'file_session');
  if (hasFolder && hasFile) {
    return 'Organized topic folder (${patch.ops.length} updates)';
  }
  return 'Curation batch (${patch.ops.length} updates)';
}

/// Returns `true` when [card] resides in a `FolderScope.isolated` (or unknown,
/// fail-closed) folder.
bool isCardInIsolatedFolder(
  KnowledgeCard card,
  Map<String, TopicFolder> foldersById,
) => KnowledgeKbOperations.isIsolatedFolderId(card.folderId, foldersById);

/// Returns a concise human-readable label for a typed [KnowledgeEdgeKind] and
/// its direction relative to the inspected card.
String edgeKindDisplayLabel(
  KnowledgeEdgeKind kind, {
  required bool outgoing,
}) {
  return switch (kind) {
    KnowledgeEdgeKind.belongsToMoc => outgoing ? 'part_of' : 'includes',
    KnowledgeEdgeKind.supersedes => outgoing ? 'supersedes' : 'superseded_by',
    KnowledgeEdgeKind.contradicts => 'contradicts',
    KnowledgeEdgeKind.relatedTo => 'related_to',
  };
}

/// Resolves a human-readable label for a [SourceAnchor] without exposing raw
/// internal IDs when a session title or overlay digest is known.
String resolveSourceAnchorTitle(
  SourceAnchor anchor, {
  required KnowledgeService knowledgeService,
  SessionManager? sessionManager,
}) {
  if (anchor.sessionId == 'manual-note') {
    return 'Manual note';
  }
  if (sessionManager != null) {
    for (final ctrl in sessionManager.sessions) {
      if (ctrl.state.id == anchor.sessionId) {
        final t = ctrl.state.title?.trim() ?? '';
        if (t.isNotEmpty) return t;
      }
    }
  }
  final overlay = knowledgeService.findOverlayForSession(
    anchor.sessionId,
    nodeId: anchor.nodeId.isEmpty ? null : anchor.nodeId,
  );
  final digest = overlay?.digestSummary?.trim() ?? '';
  if (digest.isNotEmpty) return digest;
  final folder = overlay?.folderId != null
      ? knowledgeService.store.getFolder(overlay!.folderId!)
      : null;
  if (folder != null && folder.name.trim().isNotEmpty) {
    return '${folder.name.trim()} session';
  }
  return 'Originating session';
}

/// Compact non-chat Stage 2 Knowledge Base activity notice derived from the
/// latest non-reverted KB patch in [KnowledgeService] (`ADR 0016 Stage 2`).
@immutable
final class KnowledgeCardActivityNotice {
  const KnowledgeCardActivityNotice({
    required this.patchId,
    required this.rev,
    required this.label,
    required this.detail,
    required this.isConsolidation,
    required this.canUndo,
    this.primaryCardId,
    this.actor = CurationActor.agent,
  });

  final String patchId;
  final int rev;
  final String label;
  final String detail;
  final bool isConsolidation;
  final bool canUndo;
  final String? primaryCardId;
  final CurationActor actor;
}

/// Resolves the latest non-reverted, isolation-compatible Stage 2 KB activity
/// notice for the compact non-chat pill without polling or static caches.
KnowledgeCardActivityNotice? findLatestKnowledgeCardActivity({
  required KnowledgeService knowledgeService,
  String? activeFolderId,
  Set<String> dismissedPatchIds = const <String>{},
  int lookbackLimit = 20,
}) {
  final currentRev = knowledgeService.currentRev;
  if (currentRev <= 0) return null;
  final store = knowledgeService.store;
  final afterRev = currentRev > lookbackLimit ? currentRev - lookbackLimit : 0;
  final ascending = store.listPatchesAfter(afterRev, limit: lookbackLimit);
  if (ascending.isEmpty) return null;

  final revertedIds = ascending
      .where((p) => p.revertsPatchId != null && p.revertsPatchId!.isNotEmpty)
      .map((p) => p.revertsPatchId!)
      .toSet();
  final foldersById = <String, TopicFolder>{
    for (final f in store.listFolders(includeArchived: true)) f.id: f,
  };

  for (final patch in ascending.reversed) {
    if (patch.revertsPatchId != null && patch.revertsPatchId!.isNotEmpty) {
      continue;
    }
    if (revertedIds.contains(patch.patchId)) continue;
    if (dismissedPatchIds.contains(patch.patchId)) continue;

    final hasStage2Op = patch.ops.any(
      (op) =>
          op.op == 'upsert_card' ||
          op.op == 'delete_card' ||
          op.op == 'upsert_edge' ||
          op.op == 'delete_edge',
    );
    if (!hasStage2Op) continue;

    // Fail-closed isolation guard: reuse KnowledgeKbOperations SoT plus UI-side
    // resolution for delete_edge (`edgeId`) and unresolvable delete_card /
    // missing-card upsert_card targets.
    if (!KnowledgeKbOperations.isPatchIsolationCompatible(
          store: store,
          patch: patch,
          callerFolderId: activeFolderId,
          foldersById: foldersById,
        ) ||
        !_isStage2PatchEndpointIsolationSafe(
          store: store,
          patch: patch,
          callerFolderId: activeFolderId,
          foldersById: foldersById,
        )) {
      continue;
    }

    String? primaryCardId;
    var mocCount = 0;
    var atomicCount = 0;
    for (final op in patch.ops) {
      if (op.op == 'upsert_card') {
        final cid = (op['id'] as String?)?.trim();
        final kind = KnowledgeCardKind.fromWire(op['kind'] as String?);
        if (kind == KnowledgeCardKind.moc) {
          mocCount++;
        } else {
          atomicCount++;
        }
        if (cid != null && cid.isNotEmpty) {
          primaryCardId ??= cid;
        }
      } else if (op.op == 'upsert_edge') {
        for (final key in const <String>['fromId', 'toId']) {
          final cid = (op[key] as String?)?.trim();
          if (cid != null && cid.isNotEmpty) {
            primaryCardId ??= cid;
          }
        }
      }
    }

    final reason = patch.reason ?? '';
    final isConsolidation =
        patch.patchId.startsWith('patch-kb-consolidate') || mocCount > 0;
    final primaryCard = primaryCardId != null
        ? store.getCard(primaryCardId)
        : null;
    final headline = formatCurationPatchHeadline(
      patch,
      store,
      callerFolderId: activeFolderId,
    );
    final String label;
    if (isConsolidation) {
      label = mocCount > 0
          ? 'Auto-MOC · ${patch.ops.length} ${patch.ops.length == 1 ? 'op' : 'ops'}'
          : 'KB Consolidated';
    } else if (reason.startsWith('stage2_insitu_distill')) {
      label = atomicCount == 1
          ? 'Distilled · 1 card'
          : 'Distilled · $atomicCount cards';
    } else if (primaryCard != null && primaryCard.title.trim().isNotEmpty) {
      label = primaryCard.title.trim();
    } else {
      label = headline;
    }

    return KnowledgeCardActivityNotice(
      patchId: patch.patchId,
      rev: patch.rev ?? currentRev,
      label: label,
      detail: headline,
      isConsolidation: isConsolidation,
      canUndo: store.getUndoSnapshot(patch.patchId) != null,
      primaryCardId: primaryCard != null && !primaryCard.isDeleted
          ? primaryCard.id
          : null,
      actor: patch.actor,
    );
  }
  return null;
}

bool _isStage2PatchEndpointIsolationSafe({
  required KnowledgeStore store,
  required CurationPatch patch,
  required String? callerFolderId,
  required Map<String, TopicFolder> foldersById,
}) {
  final normCaller = KnowledgeKbOperations.normalizeWriteFolderId(
    callerFolderId,
  );
  for (final op in patch.ops) {
    if (op.op == 'delete_edge') {
      final edgeId = (op['edgeId'] as String?)?.trim() ?? '';
      if (edgeId.isEmpty) return false;
      final edge = store.getEdge(edgeId);
      if (edge == null) return false;
      for (final cardId in <String>[edge.fromId, edge.toId]) {
        final card = store.getCard(cardId);
        if (card == null) return false;
        if (!areFolderIsolationScopesCompatible(
          sourceFolderId: normCaller,
          targetFolderId: card.folderId,
          foldersById: foldersById,
        )) {
          return false;
        }
      }
    } else if (op.op == 'delete_card') {
      final cid =
          ((op['id'] as String?) ?? (op['cardId'] as String?))?.trim() ?? '';
      if (cid.isEmpty) return false;
      final card = store.getCard(cid);
      if (card == null) {
        final rawFolder = (op['folderId'] as String?)?.trim() ?? '';
        if (rawFolder.isEmpty) return false;
      }
    } else if (op.op == 'upsert_card') {
      final cid = (op['id'] as String?)?.trim() ?? '';
      final hasExplicitFolder =
          op.fields.containsKey('folderId') && op['folderId'] is String;
      if (cid.isNotEmpty && store.getCard(cid) == null && !hasExplicitFolder) {
        return false;
      }
    }
  }
  return true;
}

/// Thin human-actor mutation & read helpers delegating exclusively through
/// [KnowledgeService] (`ADR 0016`).
abstract final class KnowledgeUiActions {
  /// Files or updates a session overlay with `actor: CurationActor.user`.
  static KnowledgeCommitResult fileSession({
    required KnowledgeService service,
    required String sessionId,
    String? nodeId,
    String? folderId,
    required List<String> tags,
    String? digestSummary,
    required bool userPinned,
  }) {
    final existing = service.findOverlayForSession(sessionId, nodeId: nodeId);
    final resolvedNodeId = existing?.anchor.nodeId.isNotEmpty == true
        ? existing!.anchor.nodeId
        : nodeId;
    return service
        .fileSession(
          sessionId: sessionId,
          nodeId: resolvedNodeId,
          updateFolder: true,
          folderId: folderId?.trim() ?? '',
          tags: tags.take(KnowledgeGuardrails.maxTagsPerItem).toList(),
          replaceTags: true,
          updateDigest: true,
          digestSummary: digestSummary?.trim() ?? '',
          userPinned: userPinned,
          actor: CurationActor.user,
          reason: 'ui_file_session',
        )
        .result;
  }

  /// Toggles `userPinned` on a session overlay without changing its folder/tags.
  static KnowledgeCommitResult toggleSessionPin({
    required KnowledgeService service,
    required String sessionId,
    String? nodeId,
  }) {
    final existing = service.findOverlayForSession(sessionId, nodeId: nodeId);
    return fileSession(
      service: service,
      sessionId: sessionId,
      nodeId: existing?.anchor.nodeId ?? nodeId,
      folderId: existing?.folderId,
      tags: existing?.topicTags ?? const <String>[],
      digestSummary: existing?.digestSummary,
      userPinned: !(existing?.userPinned ?? false),
    );
  }

  /// Creates or updates a [TopicFolder] with `actor: CurationActor.user`.
  static ({KnowledgeCommitResult result, TopicFolder? folder}) upsertFolder({
    required KnowledgeService service,
    String? existingFolderId,
    required String name,
    required FolderScope scope,
    required RetentionState retention,
    required bool radarEligible,
    required bool autoFile,
    required bool userPinned,
    required List<String> anchorTags,
  }) {
    final effectiveRadar = scope == FolderScope.personalMesh && radarEligible;
    final shouldArchive = retention == RetentionState.archived;
    final outcome = service.upsertFolder(
      folderId: existingFolderId,
      name: name,
      scope: scope.wireValue,
      retention: retention.wireValue,
      autoFile: autoFile,
      radarEligible: effectiveRadar,
      userPinned: userPinned,
      anchorTags: anchorTags,
      archive: shouldArchive,
      actor: CurationActor.user,
      reason: shouldArchive ? 'ui_archive_folder' : 'ui_upsert_folder',
    );
    return (result: outcome.result, folder: outcome.folder);
  }

  /// Lists the most recent committed patches newest-first for the Undo drawer.
  static List<KnowledgePatchEntry> listRecentPatches(
    KnowledgeService service, {
    int limit = 25,
  }) {
    final clamped = limit.clamp(1, 100);
    final current = service.currentRev;
    if (current <= 0) return const <KnowledgePatchEntry>[];
    final afterRev = current > clamped ? current - clamped : 0;
    final ascending = service.store.listPatchesAfter(afterRev, limit: clamped);
    final revertedIds = ascending
        .where((p) => p.revertsPatchId != null && p.revertsPatchId!.isNotEmpty)
        .map((p) => p.revertsPatchId!)
        .toSet();

    return ascending.reversed
        .map(
          (patch) => KnowledgePatchEntry(
            patch: patch,
            headline: formatCurationPatchHeadline(patch, service.store),
            canUndo: service.store.getUndoSnapshot(patch.patchId) != null,
            alreadyReverted: revertedIds.contains(patch.patchId),
          ),
        )
        .toList(growable: false);
  }
}
