import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';

import '../../knowledge/knowledge_service.dart';
import '../../session/session_controller.dart';
import '../design/polyglot_icons.dart';
import '../design/polyglot_theme.dart';
import 'compaction_undo_drawer.dart';
import 'knowledge_card_action_dialogs.dart';
import 'knowledge_card_inspector.dart';
import 'knowledge_shared_widgets.dart';
import 'knowledge_ui_models.dart';

/// Stage 2 Desktop Knowledge Base Explorer (`ADR 0016 Stage 2`).
///
/// Renders Atomic [KnowledgeCard]s and synthesized **Auto-MOC** topic hubs
/// backed by instant local SQLite FTS5 search (`KnowledgeService.searchCards`),
/// kind filter chips (`All` / `Atomic` / `Auto-MOC`), folder/tag filters,
/// explicit `FolderScope.isolated` badges, and quick actions (**Crystallize**,
/// **Distill Session → KB**, **Consolidate / Auto-MOC**).
///
/// Zero background polling or idle timers: rebuilds strictly on
/// [KnowledgeService] notifications and direct user input.
final class KnowledgeCardsBrowser extends StatefulWidget {
  const KnowledgeCardsBrowser({
    super.key,
    required this.knowledgeService,
    this.sessionManager,
    this.externalSearchQuery = '',
    this.activeSessionId,
    this.activeNodeId,
    this.onJumpToAnchor,
  });

  final KnowledgeService knowledgeService;
  final SessionManager? sessionManager;
  final String externalSearchQuery;
  final String? activeSessionId;
  final String? activeNodeId;
  final void Function(SourceAnchor anchor, {String? sourceLabel})?
  onJumpToAnchor;

  @override
  State<KnowledgeCardsBrowser> createState() => _KnowledgeCardsBrowserState();
}

final class _KnowledgeCardsBrowserState extends State<KnowledgeCardsBrowser> {
  final TextEditingController _searchCtrl = TextEditingController();
  KnowledgeCardKindFilter _kindFilter = KnowledgeCardKindFilter.all;
  String? _selectedFolderFilter;
  String? _selectedTagFilter;
  bool _distilling = false;
  String? _inlineNotice;

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  String get _effectiveQuery {
    final local = _searchCtrl.text.trim();
    if (local.isNotEmpty) return local;
    return widget.externalSearchQuery.trim();
  }

  String? get _resolvedActiveSessionId {
    final explicit = widget.activeSessionId?.trim();
    if (explicit != null && explicit.isNotEmpty) return explicit;
    return widget.sessionManager?.activeSessionId;
  }

  String? get _effectiveFolderArg =>
      isInboxFolderId(_selectedFolderFilter) ? null : _selectedFolderFilter;

  Future<void> _openCrystallize() async {
    await CrystallizeCardDialog.show(
      context,
      knowledgeService: widget.knowledgeService,
      initialFolderId: _effectiveFolderArg,
      activeSessionId: _resolvedActiveSessionId,
      activeNodeId: widget.activeNodeId,
    );
  }

  Future<void> _distillActiveSession() async {
    setState(() {
      _distilling = true;
      _inlineNotice = null;
    });
    try {
      final result = await runDistillSessionOrCrystallize(
        context,
        knowledgeService: widget.knowledgeService,
        activeSessionId: _resolvedActiveSessionId,
        activeNodeId: widget.activeNodeId,
        folderId: _effectiveFolderArg,
      );
      if (!mounted) return;
      setState(() => _inlineNotice = result.message);
    } finally {
      if (mounted) {
        setState(() => _distilling = false);
      }
    }
  }

  Future<void> _openConsolidate() async {
    await KnowledgeConsolidateDialog.show(
      context,
      knowledgeService: widget.knowledgeService,
      folderId: _effectiveFolderArg,
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;

    return ListenableBuilder(
      listenable: widget.knowledgeService,
      builder: (context, _) {
        final store = widget.knowledgeService.store;
        final allFolders = store.listFolders(includeArchived: true);
        final foldersById = <String, TopicFolder>{
          for (final f in allFolders) f.id: f,
        };
        final activeFolders = allFolders
            .where((f) => !f.isArchived)
            .toList(growable: false);
        final activeTags = List<TagEntry>.of(
          store.listTags(includePruned: false),
        )..sort((a, b) {
            final usageCmp = b.usageCount.compareTo(a.usageCount);
            return usageCmp != 0
                ? usageCmp
                : a.canonicalName.compareTo(b.canonicalName);
          });
        final tagsById = widget.knowledgeService.tagsById;

        // If user selected a folder that was archived/deleted, fall back cleanly
        // to All Mesh so archiving the last folder never traps the filter.
        final rawSelectedFolder = _effectiveFolderArg != null
            ? foldersById[_effectiveFolderArg!]
            : null;
        final selectedFolderObj =
            rawSelectedFolder != null && !rawSelectedFolder.isArchived
            ? rawSelectedFolder
            : null;
        final effectiveFolderFilter =
            _selectedFolderFilter != null &&
                !isInboxFolderId(_selectedFolderFilter) &&
                selectedFolderObj == null
            ? null
            : _selectedFolderFilter;
        final isViewingIsolatedFolder =
            selectedFolderObj != null &&
            selectedFolderObj.policy.scope == FolderScope.isolated;

        // Respect FolderScope.isolated strictly:
        // - Unscoped ("All") omits isolated folders fail-closed.
        // - Explicitly selecting an isolated folder scopes callerFolderId to
        //   that folder so its cards are inspectable inside its own boundary
        //   without ever mixing with non-isolated folders.
        final cards = widget.knowledgeService.searchCards(
          query: _effectiveQuery,
          folderId: effectiveFolderFilter,
          kind: _kindFilter.kind,
          tags: _selectedTagFilter != null
              ? <String>[_selectedTagFilter!]
              : null,
          callerFolderId: isViewingIsolatedFolder ? selectedFolderObj.id : null,
          enforceCallerIsolation: true,
          limit: 50,
        );

        final isolatedCount = activeFolders
            .where((f) => f.policy.scope == FolderScope.isolated)
            .length;

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Header + Quick Actions
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 4, 10, 4),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      'KNOWLEDGE BASE (${cards.length})',
                      style: PolyglotTypography.monoBadge(
                        colors.textMuted,
                        size: 10,
                        weight: FontWeight.w600,
                      ),
                    ),
                  ),
                  _BrowserActionIcon(
                    key: const ValueKey<String>('kb-browser-crystallize-btn'),
                    icon: Icons.add_card_outlined,
                    tooltip: 'Crystallize knowledge card',
                    onTap: () => unawaited(_openCrystallize()),
                  ),
                  const SizedBox(width: 2),
                  _BrowserActionIcon(
                    key: const ValueKey<String>('kb-browser-distill-btn'),
                    icon: Icons.auto_awesome_outlined,
                    tooltip: 'Distill active session → KB',
                    active: _distilling,
                    onTap: _distilling
                        ? null
                        : () => unawaited(_distillActiveSession()),
                  ),
                  const SizedBox(width: 2),
                  _BrowserActionIcon(
                    key: const ValueKey<String>('kb-browser-consolidate-btn'),
                    icon: Icons.hub_outlined,
                    tooltip: 'Consolidate & synthesize Auto-MOC',
                    onTap: () => unawaited(_openConsolidate()),
                  ),
                  const SizedBox(width: 2),
                  _BrowserActionIcon(
                    key: const ValueKey<String>('kb-browser-history-btn'),
                    icon: Icons.history_rounded,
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

            // Instant Local FTS5 Search Input
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 2, 10, 6),
              child: Container(
                height: 28,
                padding: const EdgeInsets.symmetric(horizontal: 8),
                decoration: BoxDecoration(
                  color: colors.bgCanvas.withValues(alpha: 0.72),
                  borderRadius: BorderRadius.circular(7),
                  border: Border.all(
                    color: colors.borderSubtle.withValues(alpha: 0.55),
                  ),
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.search_rounded,
                      size: 13,
                      color: colors.textMuted,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: TextField(
                        key: const ValueKey<String>('kb-cards-search-input'),
                        controller: _searchCtrl,
                        onChanged: (_) => setState(() {}),
                        style: PolyglotTypography.uiLabel(
                          colors.textPrimary,
                          size: 11.5,
                          weight: FontWeight.w400,
                        ),
                        decoration: InputDecoration(
                          isDense: true,
                          border: InputBorder.none,
                          contentPadding: EdgeInsets.zero,
                          hintText: 'FTS5 search cards, entities, MOCs…',
                          hintStyle: PolyglotTypography.uiLabel(
                            colors.textMuted,
                            size: 11,
                            weight: FontWeight.w400,
                          ),
                        ),
                      ),
                    ),
                    if (_searchCtrl.text.isNotEmpty)
                      GestureDetector(
                        key: const ValueKey<String>('kb-cards-search-clear'),
                        behavior: HitTestBehavior.opaque,
                        onTap: () {
                          _searchCtrl.clear();
                          setState(() {});
                        },
                        child: Icon(
                          PolyglotIcons.close,
                          size: 12,
                          color: colors.textMuted,
                        ),
                      ),
                  ],
                ),
              ),
            ),

            // Kind Filter Chips (All / Atomic / Auto-MOC)
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 0, 10, 5),
              child: Wrap(
                spacing: 5,
                runSpacing: 4,
                children: [
                  for (final kindOpt in KnowledgeCardKindFilter.values)
                    KnowledgeTagChip(
                      key: ValueKey<String>('kb-kind-filter-${kindOpt.name}'),
                      label: kindOpt.label,
                      selected: _kindFilter == kindOpt,
                      fontSize: 10,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 7.5,
                        vertical: 3,
                      ),
                      onTap: () => setState(() => _kindFilter = kindOpt),
                    ),
                ],
              ),
            ),

            // Folder Scope Filter Strip
            if (activeFolders.isNotEmpty)
              SizedBox(
                height: 28,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.fromLTRB(10, 0, 10, 4),
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(right: 5),
                      child: KnowledgeTagChip(
                        key: const ValueKey<String>('kb-folder-filter-all'),
                        label: 'All Mesh',
                        selected: _selectedFolderFilter == null,
                        fontSize: 9.5,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 2.5,
                        ),
                        onTap: () =>
                            setState(() => _selectedFolderFilter = null),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.only(right: 5),
                      child: KnowledgeTagChip(
                        key: const ValueKey<String>(
                          'kb-folder-filter-__inbox__',
                        ),
                        label: 'Inbox',
                        selected: _selectedFolderFilter == '__inbox__',
                        fontSize: 9.5,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 2.5,
                        ),
                        onTap: () => setState(
                          () => _selectedFolderFilter =
                              _selectedFolderFilter == '__inbox__'
                              ? null
                              : '__inbox__',
                        ),
                      ),
                    ),
                    for (final folder in activeFolders)
                      Padding(
                        padding: const EdgeInsets.only(right: 5),
                        child: KnowledgeTagChip(
                          key: ValueKey<String>(
                            'kb-folder-filter-${folder.id}',
                          ),
                          label: folder.policy.scope == FolderScope.isolated
                              ? '🔒 ${folder.name}'
                              : folder.name,
                          selected: _selectedFolderFilter == folder.id,
                          accentColor:
                              folder.policy.scope == FolderScope.isolated
                              ? colors.accentSecondary
                              : colors.accentPrimary,
                          fontSize: 9.5,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 2.5,
                          ),
                          onTap: () => setState(
                            () => _selectedFolderFilter =
                                _selectedFolderFilter == folder.id
                                ? null
                                : folder.id,
                          ),
                        ),
                      ),
                  ],
                ),
              ),

            // Canonical Tag Filter Strip
            if (activeTags.isNotEmpty)
              SizedBox(
                height: 28,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.fromLTRB(10, 0, 10, 4),
                  children: [
                    if (_selectedTagFilter != null)
                      Padding(
                        padding: const EdgeInsets.only(right: 5),
                        child: KnowledgeTagChip(
                          key: const ValueKey<String>('kb-tag-filter-all'),
                          label: 'All tags',
                          selected: false,
                          fontSize: 9.5,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 2.5,
                          ),
                          onTap: () =>
                              setState(() => _selectedTagFilter = null),
                        ),
                      ),
                    for (final tag in activeTags.take(20))
                      Padding(
                        padding: const EdgeInsets.only(right: 5),
                        child: KnowledgeTagChip(
                          key: ValueKey<String>('kb-tag-filter-${tag.id}'),
                          label: '#${tag.canonicalName}',
                          selected: _selectedTagFilter == tag.id,
                          fontSize: 9.5,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 2.5,
                          ),
                          onTap: () => setState(() {
                            _selectedTagFilter = _selectedTagFilter == tag.id
                                ? null
                                : tag.id;
                          }),
                        ),
                      ),
                  ],
                ),
              ),

            // Isolated Vault Indicator Banner
            if (isViewingIsolatedFolder)
              Padding(
                padding: const EdgeInsets.fromLTRB(10, 0, 10, 6),
                child: Container(
                  key: const ValueKey<String>('kb-isolated-scope-banner'),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4.5,
                  ),
                  decoration: BoxDecoration(
                    color: colors.accentSecondary.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(
                      color: colors.accentSecondary.withValues(alpha: 0.35),
                    ),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        Icons.lock_outline_rounded,
                        size: 11.5,
                        color: colors.accentSecondary,
                      ),
                      const SizedBox(width: 5),
                      Expanded(
                        child: Text(
                          'Isolated scope · ${selectedFolderObj.name}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: PolyglotTypography.monoBadge(
                            colors.accentSecondary,
                            size: 9.5,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),

            if (_inlineNotice != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(10, 0, 10, 6),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4.5,
                  ),
                  decoration: BoxDecoration(
                    color: colors.bgAccentSubtle.withValues(alpha: 0.5),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          _inlineNotice!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: PolyglotTypography.uiLabel(
                            colors.textPrimary,
                            size: 10.5,
                            weight: FontWeight.w500,
                          ),
                        ),
                      ),
                      GestureDetector(
                        onTap: () => setState(() => _inlineNotice = null),
                        child: Icon(
                          PolyglotIcons.close,
                          size: 11,
                          color: colors.textMuted,
                        ),
                      ),
                    ],
                  ),
                ),
              ),

            // Cards & Auto-MOC List
            Expanded(
              child: cards.isEmpty
                  ? Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 14,
                      ),
                      child: Text(
                        _effectiveQuery.isNotEmpty ||
                                _selectedTagFilter != null ||
                                _kindFilter != KnowledgeCardKindFilter.all
                            ? 'No knowledge cards match this filter.'
                            : (isolatedCount > 0 &&
                                      _selectedFolderFilter == null
                                  ? 'No mesh cards yet. Select an isolated folder above to view isolated cards, or crystallize a note.'
                                  : 'No knowledge cards yet. Crystallize a note or distill a session to begin.'),
                        style: PolyglotTypography.uiLabel(
                          colors.textMuted,
                          size: 11.5,
                          weight: FontWeight.w400,
                        ),
                      ),
                    )
                  : ListView.builder(
                      key: const ValueKey<String>('kb-cards-list'),
                      padding: const EdgeInsets.fromLTRB(10, 2, 10, 10),
                      itemCount: cards.length,
                      itemBuilder: (context, index) {
                        final card = cards[index];
                        final folder = card.folderId != null
                            ? foldersById[card.folderId!]
                            : null;
                        final isIsolated = isCardInIsolatedFolder(
                          card,
                          foldersById,
                        );
                        return _KnowledgeCardRow(
                          card: card,
                          folder: folder,
                          isIsolated: isIsolated,
                          tagsById: tagsById,
                          onTap: () => unawaited(
                            KnowledgeCardInspector.show(
                              context,
                              knowledgeService: widget.knowledgeService,
                              cardId: card.id,
                              sessionManager: widget.sessionManager,
                              callerFolderId: isViewingIsolatedFolder
                                  ? selectedFolderObj.id
                                  : null,
                              activeSessionId: _resolvedActiveSessionId,
                              activeNodeId: widget.activeNodeId,
                              onJumpToAnchor: widget.onJumpToAnchor,
                            ),
                          ),
                        );
                      },
                    ),
            ),
          ],
        );
      },
    );
  }
}

final class _KnowledgeCardRow extends StatefulWidget {
  const _KnowledgeCardRow({
    required this.card,
    required this.folder,
    required this.isIsolated,
    required this.tagsById,
    required this.onTap,
  });

  final KnowledgeCard card;
  final TopicFolder? folder;
  final bool isIsolated;
  final Map<String, TagEntry> tagsById;
  final VoidCallback onTap;

  @override
  State<_KnowledgeCardRow> createState() => _KnowledgeCardRowState();
}

final class _KnowledgeCardRowState extends State<_KnowledgeCardRow> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final card = widget.card;
    final accent = card.isMoc ? colors.accentPrimary : colors.textSecondary;

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        key: ValueKey<String>('kb-card-row-${card.id}'),
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: Container(
          margin: const EdgeInsets.only(bottom: 5),
          padding: const EdgeInsets.fromLTRB(9, 7, 8, 7),
          decoration: BoxDecoration(
            color: _hovered
                ? colors.bgHover.withValues(alpha: 0.72)
                : colors.bgElevated.withValues(alpha: 0.62),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: card.isMoc
                  ? colors.accentPrimary.withValues(alpha: 0.34)
                  : colors.borderSubtle.withValues(alpha: 0.48),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 5,
                      vertical: 1,
                    ),
                    decoration: BoxDecoration(
                      color: accent.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: Text(
                      card.isMoc ? 'Auto-MOC' : 'Atomic',
                      style: PolyglotTypography.monoBadge(accent, size: 8.5),
                    ),
                  ),
                  if (widget.isIsolated) ...[
                    const SizedBox(width: 4),
                    Container(
                      key: ValueKey<String>('kb-card-isolated-${card.id}'),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 5,
                        vertical: 1,
                      ),
                      decoration: BoxDecoration(
                        color: colors.accentSecondary.withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: Text(
                        'Isolated',
                        style: PolyglotTypography.monoBadge(
                          colors.accentSecondary,
                          size: 8.5,
                        ),
                      ),
                    ),
                  ],
                  const Spacer(),
                  if (card.userPinned)
                    Icon(
                      Icons.lock_rounded,
                      size: 10.5,
                      color: colors.accentSecondary,
                    ),
                  if (card.anchors.isNotEmpty) ...[
                    const SizedBox(width: 4),
                    Icon(Icons.link_rounded, size: 10.5, color: colors.textMuted),
                    const SizedBox(width: 1.5),
                    Text(
                      '${card.anchors.length}',
                      style: PolyglotTypography.monoBadge(
                        colors.textMuted,
                        size: 9,
                      ),
                    ),
                  ],
                ],
              ),
              const SizedBox(height: 4),
              Text(
                card.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: PolyglotTypography.uiLabel(
                  colors.textPrimary,
                  size: 11.5,
                  weight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                card.summary,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: PolyglotTypography.uiLabel(
                  colors.textMuted,
                  size: 10.5,
                  weight: FontWeight.w400,
                ),
              ),
              if (card.entities.isNotEmpty ||
                  card.topicTags.isNotEmpty ||
                  widget.folder != null) ...[
                const SizedBox(height: 5),
                Wrap(
                  spacing: 4,
                  runSpacing: 3,
                  children: [
                    if (widget.folder != null)
                      _CardMetaPill(
                        label: widget.folder!.name,
                        accent: !widget.isIsolated,
                      ),
                    for (final entity in card.entities.take(2))
                      _CardMetaPill(label: entity, isEntity: true),
                    for (final tagId in card.topicTags.take(2))
                      _CardMetaPill(
                        label: '#${displayTagLabel(tagId, widget.tagsById)}',
                      ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

final class _CardMetaPill extends StatelessWidget {
  const _CardMetaPill({
    required this.label,
    this.accent = false,
    this.isEntity = false,
  });

  final String label;
  final bool accent;
  final bool isEntity;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
      decoration: BoxDecoration(
        color: isEntity
            ? colors.bgCanvas
            : (accent
                  ? colors.bgAccentSubtle.withValues(alpha: 0.55)
                  : colors.bgCanvas.withValues(alpha: 0.65)),
        borderRadius: BorderRadius.circular(4),
        border: isEntity
            ? Border.all(color: colors.borderSubtle.withValues(alpha: 0.5))
            : null,
      ),
      child: Text(
        label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: PolyglotTypography.monoBadge(
          accent
              ? colors.accentPrimary
              : (isEntity ? colors.textPrimary : colors.textSecondary),
          size: 8.5,
        ),
      ),
    );
  }
}

final class _BrowserActionIcon extends StatefulWidget {
  const _BrowserActionIcon({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onTap,
    this.active = false,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback? onTap;
  final bool active;

  @override
  State<_BrowserActionIcon> createState() => _BrowserActionIconState();
}

final class _BrowserActionIconState extends State<_BrowserActionIcon> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Tooltip(
      message: widget.tooltip,
      child: MouseRegion(
        cursor: widget.onTap != null
            ? SystemMouseCursors.click
            : SystemMouseCursors.basic,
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
