import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';

import '../../knowledge/knowledge_service.dart';
import '../../services/hub_relay_service.dart';
import '../../session/session_controller.dart';
import '../design/polyglot_icons.dart';
import '../design/polyglot_theme.dart';
import '../design/primitives.dart';
import 'compaction_undo_drawer.dart';
import 'knowledge_ui_models.dart';
import 'session_curation_pill.dart';
import 'topic_folder_dialog.dart';

/// Thin reactive Desktop sidebar projection for ADR 0016 Session Taxonomy.
///
/// Renders either:
/// - **Topic Folders view** (`SidebarViewMode.topics`): active folders with
///   `scope` badge (`Isolated` / `Mesh`), Inbox (`__inbox__`), parked/archived
///   toggle, canonical tag filter chips (transparent alias folding), 1-line
///   session digests, and `userPinned` lock indicators.
/// - **Dynamic Time view** (`SidebarViewMode.time`): `Today / This Week / This
///   Month / Earlier` grouping over sessions without baking dates into paths.
///
/// Zero background polling or idle timers: rebuilds strictly from
/// [KnowledgeService], [SessionManager], and optional [HubRelayService]
/// notifications.
final class KnowledgeSidebarPanel extends StatefulWidget {
  const KnowledgeSidebarPanel({
    super.key,
    required this.mode,
    required this.knowledgeService,
    required this.sessionManager,
    required this.onSelectLocalSession,
    this.hubRelayService,
    this.selectedRemoteSession,
    this.onSelectRemoteSession,
    this.searchQuery = '',
    this.clock,
  });

  final SidebarViewMode mode;
  final KnowledgeService knowledgeService;
  final SessionManager sessionManager;
  final ValueChanged<String> onSelectLocalSession;
  final HubRelayService? hubRelayService;
  final ({String nodeId, String sessionId})? selectedRemoteSession;
  final void Function(String nodeId, String sessionId)? onSelectRemoteSession;
  final String searchQuery;
  final DateTime Function()? clock;

  @override
  State<KnowledgeSidebarPanel> createState() => _KnowledgeSidebarPanelState();
}

final class _KnowledgeSidebarPanelState extends State<KnowledgeSidebarPanel> {
  final Set<String> _collapsedFolderIds = <String>{};
  String? _selectedTagFilter;
  bool _showParkedAndArchived = false;

  void _toggleFolderExpanded(String folderId) {
    setState(() {
      if (!_collapsedFolderIds.remove(folderId)) {
        _collapsedFolderIds.add(folderId);
      }
    });
  }

  void _selectSession(KnowledgeSessionItem item) {
    if (item.hasOverlayOnly) {
      unawaited(
        SessionCurationPopover.show(
          context,
          knowledgeService: widget.knowledgeService,
          sessionId: item.sessionId,
          nodeId: item.nodeId,
          sessionTitle: item.title,
        ),
      );
      return;
    }
    if (item.isRemote) {
      widget.onSelectRemoteSession?.call(item.nodeId, item.sessionId);
    } else {
      widget.onSelectLocalSession(item.sessionId);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;

    return ListenableBuilder(
      listenable: Listenable.merge(<Listenable>[
        widget.knowledgeService,
        widget.sessionManager,
        ?widget.hubRelayService,
      ]),
      builder: (context, _) {
        final now = (widget.clock ?? DateTime.now)();
        final store = widget.knowledgeService.store;
        final allFolders = store.listFolders(includeArchived: true);
        final activeFolders = allFolders
            .where(
              (f) =>
                  !f.isArchived && f.policy.retention == RetentionState.active,
            )
            .toList(growable: false);
        final parkedOrArchivedFolders = allFolders
            .where(
              (f) =>
                  f.isArchived || f.policy.retention != RetentionState.active,
            )
            .toList(growable: false);

        final activeTags = List<TagEntry>.of(
          store.listTags(includePruned: false),
        )..sort((a, b) {
            final usageCmp = b.usageCount.compareTo(a.usageCount);
            return usageCmp != 0
                ? usageCmp
                : a.canonicalName.compareTo(b.canonicalName);
          });

        final allItems = buildKnowledgeSessionItems(
          knowledgeService: widget.knowledgeService,
          sessionManager: widget.sessionManager,
          hubRelayService: widget.hubRelayService,
          selectedRemoteSession: widget.selectedRemoteSession,
          now: now,
        );

        final filteredItems = filterKnowledgeSessionItems(
          items: allItems,
          knowledgeService: widget.knowledgeService,
          selectedTagOrAlias: _selectedTagFilter,
          searchQuery: widget.searchQuery,
        );

        final isTopicsMode = widget.mode == SidebarViewMode.topics;

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 4, 10, 4),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      isTopicsMode ? 'TOPICS' : 'TIMELINE',
                      style: PolyglotTypography.monoBadge(
                        colors.textMuted,
                        size: 10,
                        weight: FontWeight.w600,
                      ),
                    ),
                  ),
                  if (isTopicsMode) ...[
                    _HeaderActionIcon(
                      key: const ValueKey<String>(
                        'knowledge-toggle-parked-archived',
                      ),
                      icon: _showParkedAndArchived
                          ? Icons.inventory_2_rounded
                          : Icons.inventory_2_outlined,
                      tooltip: _showParkedAndArchived
                          ? 'Hide parked & archived folders'
                          : 'Show parked & archived folders (${parkedOrArchivedFolders.length})',
                      active: _showParkedAndArchived,
                      onTap: () => setState(
                        () => _showParkedAndArchived = !_showParkedAndArchived,
                      ),
                    ),
                    const SizedBox(width: 2),
                    _HeaderActionIcon(
                      key: const ValueKey<String>('knowledge-new-folder-btn'),
                      icon: PolyglotIcons.newSession,
                      tooltip: 'New topic folder',
                      onTap: () => unawaited(
                        TopicFolderDialog.showCreate(
                          context,
                          knowledgeService: widget.knowledgeService,
                        ),
                      ),
                    ),
                    const SizedBox(width: 2),
                  ],
                  _HeaderActionIcon(
                    key: const ValueKey<String>(
                      'knowledge-open-compaction-drawer',
                    ),
                    icon: Icons.auto_fix_high_outlined,
                    tooltip: 'Compaction & Undo history',
                    onTap: () => unawaited(
                      CompactionUndoDrawer.show(
                        context,
                        knowledgeService: widget.knowledgeService,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            if (activeTags.isNotEmpty)
              _CanonicalTagFilterStrip(
                tags: activeTags,
                selectedTagId: _selectedTagFilter,
                onSelectTag: (tagId) => setState(() {
                  _selectedTagFilter = _selectedTagFilter == tagId
                      ? null
                      : tagId;
                }),
                onClear: () => setState(() => _selectedTagFilter = null),
              ),
            Expanded(
              child: isTopicsMode
                  ? _buildTopicsList(
                      context,
                      activeFolders: activeFolders,
                      parkedOrArchivedFolders: parkedOrArchivedFolders,
                      items: filteredItems,
                    )
                  : _buildTimeList(
                      context,
                      items: filteredItems,
                      now: now,
                    ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildTopicsList(
    BuildContext context, {
    required List<TopicFolder> activeFolders,
    required List<TopicFolder> parkedOrArchivedFolders,
    required List<KnowledgeSessionItem> items,
  }) {
    final colors = context.colors;
    final byFolderId = <String, List<KnowledgeSessionItem>>{};
    final inboxItems = <KnowledgeSessionItem>[];

    for (final item in items) {
      final fid = item.folderId;
      if (fid == null || fid.isEmpty || item.folder == null) {
        inboxItems.add(item);
      } else {
        byFolderId.putIfAbsent(fid, () => <KnowledgeSessionItem>[]).add(item);
      }
    }

    final hasFilter =
        _selectedTagFilter != null || widget.searchQuery.trim().isNotEmpty;

    return ListView(
      key: const ValueKey<String>('knowledge-topics-list'),
      padding: const EdgeInsets.fromLTRB(10, 2, 10, 8),
      children: [
        for (final folder in activeFolders) ...[
          _TopicFolderHeaderRow(
            folder: folder,
            sessionCount: byFolderId[folder.id]?.length ?? 0,
            isExpanded: !_collapsedFolderIds.contains(folder.id),
            onToggleExpand: () => _toggleFolderExpanded(folder.id),
            onEdit: () => unawaited(
              TopicFolderDialog.showEdit(
                context,
                knowledgeService: widget.knowledgeService,
                folder: folder,
              ),
            ),
          ),
          if (!_collapsedFolderIds.contains(folder.id))
            for (final item
                in byFolderId[folder.id] ?? const <KnowledgeSessionItem>[])
              Padding(
                padding: const EdgeInsets.only(left: 10),
                child: _KnowledgeSessionRow(
                  item: item,
                  showFolderBadge: false,
                  knowledgeService: widget.knowledgeService,
                  onTap: () => _selectSession(item),
                ),
              ),
        ],
        _InboxSectionHeaderRow(
          sessionCount: inboxItems.length,
          isExpanded: !_collapsedFolderIds.contains('__inbox__'),
          onToggleExpand: () => _toggleFolderExpanded('__inbox__'),
        ),
        if (!_collapsedFolderIds.contains('__inbox__')) ...[
          if (inboxItems.isEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 2, 10, 8),
              child: Text(
                hasFilter ? 'No matching unfiled sessions' : 'Inbox is clear',
                style: PolyglotTypography.uiLabel(
                  colors.textMuted,
                  size: 11,
                  weight: FontWeight.w400,
                ),
              ),
            )
          else
            for (final item in inboxItems)
              Padding(
                padding: const EdgeInsets.only(left: 10),
                child: _KnowledgeSessionRow(
                  item: item,
                  showFolderBadge: false,
                  knowledgeService: widget.knowledgeService,
                  onTap: () => _selectSession(item),
                ),
              ),
        ],
        if (_showParkedAndArchived && parkedOrArchivedFolders.isNotEmpty) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 10, 8, 4),
            child: Text(
              'PARKED & ARCHIVED',
              style: PolyglotTypography.monoBadge(
                colors.textMuted,
                size: 9.5,
                weight: FontWeight.w600,
              ),
            ),
          ),
          for (final folder in parkedOrArchivedFolders) ...[
            _TopicFolderHeaderRow(
              folder: folder,
              sessionCount: byFolderId[folder.id]?.length ?? 0,
              isExpanded: !_collapsedFolderIds.contains(folder.id),
              onToggleExpand: () => _toggleFolderExpanded(folder.id),
              onEdit: () => unawaited(
                TopicFolderDialog.showEdit(
                  context,
                  knowledgeService: widget.knowledgeService,
                  folder: folder,
                ),
              ),
            ),
            if (!_collapsedFolderIds.contains(folder.id))
              for (final item
                  in byFolderId[folder.id] ?? const <KnowledgeSessionItem>[])
                Padding(
                  padding: const EdgeInsets.only(left: 10),
                  child: _KnowledgeSessionRow(
                    item: item,
                    showFolderBadge: false,
                    knowledgeService: widget.knowledgeService,
                    onTap: () => _selectSession(item),
                  ),
                ),
          ],
        ],
      ],
    );
  }

  Widget _buildTimeList(
    BuildContext context, {
    required List<KnowledgeSessionItem> items,
    required DateTime now,
  }) {
    final colors = context.colors;
    if (items.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        child: Text(
          'No sessions match the current filter.',
          style: PolyglotTypography.uiLabel(
            colors.textMuted,
            size: 11.5,
            weight: FontWeight.w400,
          ),
        ),
      );
    }

    final grouped = groupKnowledgeSessionItemsByTime(items, now: now);

    return ListView(
      key: const ValueKey<String>('knowledge-time-list'),
      padding: const EdgeInsets.fromLTRB(10, 2, 10, 8),
      children: [
        for (final bucket in KnowledgeTimeBucket.values)
          if (grouped[bucket]!.isNotEmpty) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 8, 8, 4),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      bucket.label.toUpperCase(),
                      style: PolyglotTypography.monoBadge(
                        colors.textMuted,
                        size: 10,
                        weight: FontWeight.w600,
                      ),
                    ),
                  ),
                  Text(
                    '${grouped[bucket]!.length}',
                    style: PolyglotTypography.monoBadge(
                      colors.textMuted,
                      size: 9.5,
                    ),
                  ),
                ],
              ),
            ),
            for (final item in grouped[bucket]!)
              _KnowledgeSessionRow(
                item: item,
                showFolderBadge: true,
                knowledgeService: widget.knowledgeService,
                onTap: () => _selectSession(item),
              ),
          ],
      ],
    );
  }
}

final class _CanonicalTagFilterStrip extends StatelessWidget {
  const _CanonicalTagFilterStrip({
    required this.tags,
    required this.selectedTagId,
    required this.onSelectTag,
    required this.onClear,
  });

  final List<TagEntry> tags;
  final String? selectedTagId;
  final ValueChanged<String> onSelectTag;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return SizedBox(
      height: 30,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(10, 2, 10, 4),
        children: [
          if (selectedTagId != null)
            Padding(
              padding: const EdgeInsets.only(right: 5),
              child: _TagFilterChip(
                key: const ValueKey<String>('knowledge-tag-filter-all'),
                label: 'All',
                selected: false,
                onTap: onClear,
              ),
            ),
          for (final tag in tags.take(24))
            Padding(
              padding: const EdgeInsets.only(right: 5),
              child: _TagFilterChip(
                key: ValueKey<String>('knowledge-tag-filter-${tag.id}'),
                label: '#${tag.canonicalName}',
                selected: selectedTagId == tag.id,
                accentColor: colors.accentPrimary,
                onTap: () => onSelectTag(tag.id),
              ),
            ),
        ],
      ),
    );
  }
}

final class _TagFilterChip extends StatelessWidget {
  const _TagFilterChip({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
    this.accentColor,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;
  final Color? accentColor;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 7.5, vertical: 3),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: selected
                ? colors.bgAccentSubtle.withValues(alpha: 0.72)
                : colors.bgElevated.withValues(alpha: 0.72),
            borderRadius: BorderRadius.circular(999),
            border: Border.all(
              color: selected
                  ? (accentColor ?? colors.accentPrimary).withValues(alpha: 0.6)
                  : colors.borderSubtle.withValues(alpha: 0.45),
            ),
          ),
          child: Text(
            label,
            style: PolyglotTypography.monoBadge(
              selected ? colors.accentPrimary : colors.textSecondary,
              size: 10,
            ),
          ),
        ),
      ),
    );
  }
}

final class _TopicFolderHeaderRow extends StatefulWidget {
  const _TopicFolderHeaderRow({
    required this.folder,
    required this.sessionCount,
    required this.isExpanded,
    required this.onToggleExpand,
    required this.onEdit,
  });

  final TopicFolder folder;
  final int sessionCount;
  final bool isExpanded;
  final VoidCallback onToggleExpand;
  final VoidCallback onEdit;

  @override
  State<_TopicFolderHeaderRow> createState() => _TopicFolderHeaderRowState();
}

final class _TopicFolderHeaderRowState extends State<_TopicFolderHeaderRow> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final folder = widget.folder;
    final isMesh = folder.policy.scope == FolderScope.personalMesh;
    final isArchived = folder.isArchived;
    final isParked =
        !isArchived && folder.policy.retention == RetentionState.parked;

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        key: ValueKey<String>('knowledge-folder-row-${folder.id}'),
        behavior: HitTestBehavior.opaque,
        onTap: widget.onToggleExpand,
        child: Container(
          margin: const EdgeInsets.only(bottom: 2),
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 5),
          decoration: BoxDecoration(
            color: _hovered
                ? colors.bgHover.withValues(alpha: 0.65)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(7),
          ),
          child: Row(
            children: [
              Icon(
                widget.isExpanded
                    ? PolyglotIcons.chevronDown
                    : PolyglotIcons.chevronRight,
                size: 13,
                color: colors.textMuted,
              ),
              const SizedBox(width: 4),
              Icon(
                isArchived
                    ? Icons.archive_outlined
                    : (isMesh
                          ? Icons.hub_outlined
                          : Icons.folder_outlined),
                size: 13.5,
                color: isArchived
                    ? colors.textMuted
                    : (isMesh ? colors.accentPrimary : colors.textSecondary),
              ),
              const SizedBox(width: 5.5),
              Expanded(
                child: Text(
                  folder.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: PolyglotTypography.uiLabel(
                    isArchived ? colors.textMuted : colors.textPrimary,
                    size: 12,
                    weight: FontWeight.w500,
                  ),
                ),
              ),
              if (folder.userPinned) ...[
                const SizedBox(width: 3),
                Icon(
                  Icons.lock_rounded,
                  size: 10.5,
                  color: colors.accentSecondary,
                ),
              ],
              const SizedBox(width: 4),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 4.5, vertical: 1),
                decoration: BoxDecoration(
                  color: (isMesh ? colors.accentPrimary : colors.textMuted)
                      .withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Text(
                  isArchived
                      ? 'Archived'
                      : (isParked
                            ? 'Parked'
                            : (isMesh ? 'Mesh' : 'Isolated')),
                  style: PolyglotTypography.monoBadge(
                    isMesh && !isArchived && !isParked
                        ? colors.accentPrimary
                        : colors.textMuted,
                    size: 8.5,
                  ),
                ),
              ),
              const SizedBox(width: 4),
              Text(
                '${widget.sessionCount}',
                style: PolyglotTypography.monoBadge(
                  colors.textMuted,
                  size: 9.5,
                ),
              ),
              const SizedBox(width: 2),
              Tooltip(
                message: 'Edit folder',
                child: GestureDetector(
                  key: ValueKey<String>('knowledge-edit-folder-${folder.id}'),
                  behavior: HitTestBehavior.opaque,
                  onTap: widget.onEdit,
                  child: Padding(
                    padding: const EdgeInsets.all(2.5),
                    child: Icon(
                      Icons.edit_outlined,
                      size: 12,
                      color: _hovered
                          ? colors.textPrimary
                          : colors.textMuted.withValues(alpha: 0.65),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

final class _InboxSectionHeaderRow extends StatefulWidget {
  const _InboxSectionHeaderRow({
    required this.sessionCount,
    required this.isExpanded,
    required this.onToggleExpand,
  });

  final int sessionCount;
  final bool isExpanded;
  final VoidCallback onToggleExpand;

  @override
  State<_InboxSectionHeaderRow> createState() => _InboxSectionHeaderRowState();
}

final class _InboxSectionHeaderRowState extends State<_InboxSectionHeaderRow> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        key: const ValueKey<String>('knowledge-folder-row-__inbox__'),
        behavior: HitTestBehavior.opaque,
        onTap: widget.onToggleExpand,
        child: Container(
          margin: const EdgeInsets.only(top: 4, bottom: 2),
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 5),
          decoration: BoxDecoration(
            color: _hovered
                ? colors.bgHover.withValues(alpha: 0.65)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(7),
          ),
          child: Row(
            children: [
              Icon(
                widget.isExpanded
                    ? PolyglotIcons.chevronDown
                    : PolyglotIcons.chevronRight,
                size: 13,
                color: colors.textMuted,
              ),
              const SizedBox(width: 4),
              Icon(
                Icons.inbox_outlined,
                size: 13.5,
                color: colors.textSecondary,
              ),
              const SizedBox(width: 5.5),
              Expanded(
                child: Text(
                  'Inbox',
                  style: PolyglotTypography.uiLabel(
                    colors.textPrimary,
                    size: 12,
                    weight: FontWeight.w500,
                  ),
                ),
              ),
              Text(
                '${widget.sessionCount}',
                style: PolyglotTypography.monoBadge(
                  colors.textMuted,
                  size: 9.5,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

final class _KnowledgeSessionRow extends StatefulWidget {
  const _KnowledgeSessionRow({
    required this.item,
    required this.showFolderBadge,
    required this.knowledgeService,
    required this.onTap,
  });

  final KnowledgeSessionItem item;
  final bool showFolderBadge;
  final KnowledgeService knowledgeService;
  final VoidCallback onTap;

  @override
  State<_KnowledgeSessionRow> createState() => _KnowledgeSessionRowState();
}

final class _KnowledgeSessionRowState extends State<_KnowledgeSessionRow> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final item = widget.item;
    final digest = item.digestSummary?.trim() ?? '';
    final dotColor = item.isBusy ? colors.accentPrimary : colors.statusOk;

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        key: ValueKey<String>('knowledge-session-row-${item.sessionId}'),
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: Container(
          margin: const EdgeInsets.only(bottom: 3),
          padding: const EdgeInsets.fromLTRB(8, 6, 6, 6),
          decoration: BoxDecoration(
            color: item.isSelected
                ? colors.bgAccentSubtle.withValues(alpha: 0.65)
                : (_hovered
                      ? colors.bgHover.withValues(alpha: 0.58)
                      : Colors.transparent),
            borderRadius: BorderRadius.circular(7),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  StatusDot(
                    color: item.isColdRestored ? colors.textMuted : dotColor,
                    size: 5.5,
                    pulsing: item.isBusy,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      item.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: PolyglotTypography.uiLabel(
                        colors.textPrimary,
                        size: 11.5,
                        weight: item.isSelected
                            ? FontWeight.w600
                            : FontWeight.w500,
                      ),
                    ),
                  ),
                  if (item.userPinned) ...[
                    const SizedBox(width: 4),
                    Tooltip(
                      message: 'Pinned filing (protected from auto-refile)',
                      child: Icon(
                        Icons.lock_rounded,
                        key: ValueKey<String>(
                          'knowledge-pin-lock-${item.sessionId}',
                        ),
                        size: 11,
                        color: colors.accentSecondary,
                      ),
                    ),
                  ],
                  const SizedBox(width: 3),
                  Tooltip(
                    message: 'Curate session (folder, tags, digest)',
                    child: GestureDetector(
                      key: ValueKey<String>(
                        'knowledge-curate-session-${item.sessionId}',
                      ),
                      behavior: HitTestBehavior.opaque,
                      onTap: () => unawaited(
                        SessionCurationPopover.show(
                          context,
                          knowledgeService: widget.knowledgeService,
                          sessionId: item.sessionId,
                          nodeId: item.nodeId,
                          sessionTitle: item.title,
                        ),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.all(2.5),
                        child: Icon(
                          Icons.tune_rounded,
                          size: 12,
                          color: _hovered
                              ? colors.accentPrimary
                              : colors.textMuted.withValues(alpha: 0.7),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              if (digest.isNotEmpty) ...[
                const SizedBox(height: 2.5),
                Padding(
                  padding: const EdgeInsets.only(left: 11.5),
                  child: Text(
                    digest,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: PolyglotTypography.uiLabel(
                      colors.textMuted,
                      size: 10.5,
                      weight: FontWeight.w400,
                    ),
                  ),
                ),
              ],
              if (widget.showFolderBadge ||
                  item.canonicalTagLabels.isNotEmpty ||
                  item.remoteNodeName != null) ...[
                const SizedBox(height: 4),
                Padding(
                  padding: const EdgeInsets.only(left: 11.5),
                  child: Wrap(
                    spacing: 4,
                    runSpacing: 3,
                    children: [
                      if (widget.showFolderBadge)
                        _MiniBadge(
                          label: item.folderLabel,
                          accent: !item.isUnfiled,
                        ),
                      if (item.remoteNodeName != null)
                        _MiniBadge(
                          label: item.remoteNodeName!,
                          accent: false,
                        ),
                      for (final tag in item.canonicalTagLabels.take(3))
                        _MiniBadge(label: '#$tag', accent: false),
                      if (item.canonicalTagLabels.length > 3)
                        _MiniBadge(
                          label: '+${item.canonicalTagLabels.length - 3}',
                          accent: false,
                        ),
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

final class _MiniBadge extends StatelessWidget {
  const _MiniBadge({required this.label, required this.accent});
  final String label;
  final bool accent;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
      decoration: BoxDecoration(
        color: accent
            ? colors.bgAccentSubtle.withValues(alpha: 0.55)
            : colors.bgElevated.withValues(alpha: 0.78),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(
        label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: PolyglotTypography.monoBadge(
          accent ? colors.accentPrimary : colors.textSecondary,
          size: 9,
        ),
      ),
    );
  }
}

final class _HeaderActionIcon extends StatefulWidget {
  const _HeaderActionIcon({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onTap,
    this.active = false,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;
  final bool active;

  @override
  State<_HeaderActionIcon> createState() => _HeaderActionIconState();
}

final class _HeaderActionIconState extends State<_HeaderActionIcon> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Tooltip(
      message: widget.tooltip,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: Container(
            width: 22,
            height: 22,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: widget.active
                  ? colors.bgAccentSubtle.withValues(alpha: 0.65)
                  : (_hovered ? colors.bgHover : Colors.transparent),
              borderRadius: BorderRadius.circular(5),
            ),
            child: Icon(
              widget.icon,
              size: 13.5,
              color: widget.active
                  ? colors.accentPrimary
                  : (_hovered ? colors.textPrimary : colors.textMuted),
            ),
          ),
        ),
      ),
    );
  }
}
