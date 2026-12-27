import 'package:flutter/foundation.dart';
import 'package:polyglot_core/polyglot_core.dart';

import '../../agents/agent_profile.dart';
import '../../knowledge/knowledge_service.dart';
import '../../services/hub_relay_service.dart';
import '../../session/session_controller.dart';

/// Top-level projection mode for the desktop left sidebar (`ADR 0016` N5).
///
/// `projects` preserves the existing Git repository / worktree workflow
/// untouched; `topics` and `time` project the decoupled Knowledge substrate.
enum SidebarViewMode {
  projects,
  topics,
  time,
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
  final tagsById = <String, TagEntry>{
    for (final t in store.listTags(includePruned: true)) t.id: t,
  };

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
    final folder = overlay?.folderId != null
        ? foldersById[overlay!.folderId!]
        : null;
    final tagIds = overlay?.topicTags ?? const <String>[];
    final tagLabels = tagIds
        .map((id) => displayTagLabel(id, tagsById))
        .toList(growable: false);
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
        folder: folder,
        canonicalTagIds: tagIds,
        canonicalTagLabels: tagLabels,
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
      final folder = overlay?.folderId != null
          ? foldersById[overlay!.folderId!]
          : null;
      final tagIds = overlay?.topicTags ?? const <String>[];
      final tagLabels = tagIds
          .map((id) => displayTagLabel(id, tagsById))
          .toList(growable: false);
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
          folder: folder,
          canonicalTagIds: tagIds,
          canonicalTagLabels: tagLabels,
        ),
      );
    }
  }

  // 3. Cross-node overlays whose source session is currently offline/unmounted.
  for (final overlay in store.listOverlays()) {
    if (matchedOverlayKeys.contains(overlay.anchor.sessionKey)) continue;
    if (seenSessionIds.contains(overlay.anchor.sessionId)) continue;
    final folder = overlay.folderId != null
        ? foldersById[overlay.folderId!]
        : null;
    final tagLabels = overlay.topicTags
        .map((id) => displayTagLabel(id, tagsById))
        .toList(growable: false);
    final digest = overlay.digestSummary?.trim() ?? '';
    final fallbackTitle = digest.isNotEmpty
        ? digest
        : (folder != null ? '${folder.name} thread' : 'Synced session');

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
        folder: folder,
        canonicalTagIds: overlay.topicTags,
        canonicalTagLabels: tagLabels,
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
String formatCurationPatchHeadline(CurationPatch patch, KnowledgeStore store) {
  if (patch.revertsPatchId != null && patch.revertsPatchId!.isNotEmpty) {
    return 'Reverted prior curation';
  }
  if (patch.reason == 'counter_triggered_compaction') {
    final count = patch.ops.length;
    return 'Taxonomy compaction ($count ${count == 1 ? 'change' : 'changes'})';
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
        final folderId = (op['folderId'] ?? op['id']) as String?;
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
      default:
        return 'Curation update';
    }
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
    final anchor =
        existing?.anchor ??
        SourceAnchor(
          nodeId: (nodeId != null && nodeId.trim().isNotEmpty)
              ? nodeId.trim()
              : service.authorityNodeId,
          sessionId: sessionId.trim(),
        );
    final trimmedFolderId = folderId?.trim() ?? '';
    final trimmedDigest = digestSummary?.trim() ?? '';
    final nowMs = DateTime.now().toUtc().millisecondsSinceEpoch;

    final patch = CurationPatch(
      patchId: service.generateId('patch-ui-file'),
      clientOpId: service.generateId('op-ui-file'),
      baseRev: service.currentRev,
      actor: CurationActor.user,
      deviceId: service.authorityNodeId,
      ops: <CurationOp>[
        CurationOp(
          op: 'file_session',
          fields: <String, Object?>{
            'anchor': anchor.toJson(),
            'folderId': trimmedFolderId,
            'tags': tags.take(KnowledgeGuardrails.maxTagsPerItem).toList(),
            'replaceTags': true,
            'digestSummary': trimmedDigest,
            'userPinned': userPinned,
          },
        ),
      ],
      reason: 'ui_file_session',
      createdAtMs: nowMs,
    );
    return service.commitPatch(patch);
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
    final folderId =
        existingFolderId != null && existingFolderId.trim().isNotEmpty
        ? existingFolderId.trim()
        : service.generateId('fld');
    final effectiveRadar = scope == FolderScope.personalMesh && radarEligible;
    final shouldArchive = retention == RetentionState.archived;
    final nowMs = DateTime.now().toUtc().millisecondsSinceEpoch;

    final ops = <CurationOp>[
      CurationOp(
        op: 'upsert_folder',
        fields: <String, Object?>{
          'folderId': folderId,
          'name': name.trim(),
          'scope': scope.wireValue,
          'retention': retention.wireValue,
          'autoFile': autoFile,
          'radarEligible': effectiveRadar,
          'userPinned': userPinned,
          'anchorTags': anchorTags,
        },
      ),
      if (shouldArchive)
        CurationOp(
          op: 'archive_folder',
          fields: <String, Object?>{'folderId': folderId},
        ),
    ];

    final patch = CurationPatch(
      patchId: service.generateId('patch-ui-folder'),
      clientOpId: service.generateId('op-ui-folder'),
      baseRev: service.currentRev,
      actor: CurationActor.user,
      deviceId: service.authorityNodeId,
      ops: ops,
      reason: shouldArchive ? 'ui_archive_folder' : 'ui_upsert_folder',
      createdAtMs: nowMs,
    );
    final result = service.commitPatch(patch);
    return (result: result, folder: service.store.getFolder(folderId));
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
