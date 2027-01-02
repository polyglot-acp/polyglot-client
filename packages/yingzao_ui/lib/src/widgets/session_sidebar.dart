import 'package:material_ui/material_ui.dart';

import '../model/chat_view_models.dart';
import 'theme/yingzao_theme.dart';

/// Four-tier attention-heat spatial sidebar (`S01`, `S03`, `S05`):
/// 1. LIVE: actively running / awaiting_hook sessions (auto-hidden when empty).
/// 2. RECENT: top 5 recently active sessions with subtle workspace tags.
/// 3. WORKSPACES: MRU workspaces — single ultra-light row with right-side `+`
///    for zero-form blank chat launch in that folder, click row to expand.
/// 4. ARCHIVE: collapsible long-tail + `Load more` pagination.
class SessionSidebar extends StatefulWidget {
  const SessionSidebar({
    super.key,
    required this.state,
    required this.onNewBlankChat,
    required this.onNewChatInWorkspace,
    required this.onAddWorkspace,
    required this.onSelectSession,
    required this.onRenameSession,
    required this.onDeleteSession,
    required this.onLoadMoreSessions,
    required this.onResizeDelta,
    required this.onResizeEnd,
    this.enableSecondaryTapMenu = false,
  });

  final ChatViewState state;
  final VoidCallback onNewBlankChat;
  final ValueChanged<String> onNewChatInWorkspace;
  final VoidCallback onAddWorkspace;
  final ValueChanged<String> onSelectSession;
  final ValueChanged<ChatSessionSummary> onRenameSession;
  final ValueChanged<ChatSessionSummary> onDeleteSession;
  final VoidCallback onLoadMoreSessions;
  final ValueChanged<double> onResizeDelta;
  final VoidCallback onResizeEnd;

  /// Platform shells (e.g. Desktop) opt into right-click context menus explicitly.
  final bool enableSecondaryTapMenu;

  @override
  State<SessionSidebar> createState() => _SessionSidebarState();
}

class _SessionSidebarState extends State<SessionSidebar> {
  final Set<String> _expandedWorkspaces = <String>{};
  bool _archiveExpanded = false;

  void _showSessionMenu(
    BuildContext context,
    Offset globalPosition,
    ChatSessionSummary item,
  ) {
    final palette = YingzaoPalette.of(context);
    final busy =
        item.status == ChatSessionStatus.running ||
        item.status == ChatSessionStatus.awaitingHook ||
        item.status == ChatSessionStatus.opening;

    showMenu<String>(
      context: context,
      color: palette.elevated,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(8),
        side: BorderSide(color: palette.hairline),
      ),
      position: RelativeRect.fromLTRB(
        globalPosition.dx,
        globalPosition.dy,
        globalPosition.dx + 1,
        globalPosition.dy + 1,
      ),
      items: <PopupMenuEntry<String>>[
        PopupMenuItem<String>(
          value: 'rename',
          height: 34,
          child: Row(
            children: <Widget>[
              Icon(Icons.edit_outlined, size: 14, color: palette.textSecondary),
              const SizedBox(width: 8),
              Text('Rename', style: palette.proseStyle(fontSize: 12.5)),
            ],
          ),
        ),
        PopupMenuItem<String>(
          value: 'delete',
          enabled: !busy,
          height: 34,
          child: Row(
            children: <Widget>[
              Icon(
                Icons.delete_outline_rounded,
                size: 14,
                color: busy ? palette.textMuted : palette.danger,
              ),
              const SizedBox(width: 8),
              Text(
                busy ? 'Delete (stop turn first)' : 'Delete',
                style: palette.proseStyle(
                  fontSize: 12.5,
                  color: busy ? palette.textMuted : palette.danger,
                ),
              ),
            ],
          ),
        ),
      ],
    ).then((choice) {
      if (!mounted || choice == null) return;
      if (choice == 'rename') {
        widget.onRenameSession(item);
      } else if (choice == 'delete') {
        widget.onDeleteSession(item);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final palette = YingzaoPalette.of(context);
    final sections = widget.state.sidebar;

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        SizedBox(
          width: widget.state.sidebarWidth,
          child: Container(
            color: palette.hull,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                // Minimal header: brand mark + lightweight Ctrl+N new blank chat.
                Padding(
                  padding: const EdgeInsets.fromLTRB(14, 12, 10, 8),
                  child: Row(
                    children: <Widget>[
                      Text(
                        'Yingzao',
                        style: palette.editorialStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w600,
                          color: palette.textPrimary,
                        ),
                      ),
                      const Spacer(),
                      Tooltip(
                        message: 'New blank chat (Ctrl+N)',
                        child: InkWell(
                          onTap: widget.onNewBlankChat,
                          borderRadius: BorderRadius.circular(6),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 4,
                            ),
                            decoration: BoxDecoration(
                              color: palette.deck,
                              borderRadius: BorderRadius.circular(6),
                              border: Border.all(color: palette.hairline),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: <Widget>[
                                Icon(
                                  Icons.add_rounded,
                                  size: 14,
                                  color: palette.textPrimary,
                                ),
                                const SizedBox(width: 3),
                                Text(
                                  'New',
                                  style: palette.monoStyle(
                                    fontSize: 11,
                                    color: palette.textPrimary,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),

                Expanded(
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(8, 2, 8, 12),
                    children: <Widget>[
                      // L1: LIVE (auto-hidden when empty).
                      if (sections.live.isNotEmpty) ...<Widget>[
                        const _SectionLabel(title: 'LIVE'),
                        for (final item in sections.live)
                          _SessionRow(
                            item: item,
                            selected:
                                item.sessionId == widget.state.activeSessionId,
                            showWorkspaceChip: true,
                            enableSecondaryTapMenu:
                                widget.enableSecondaryTapMenu,
                            onTap: () => widget.onSelectSession(item.sessionId),
                            onContextMenu: (pos) =>
                                _showSessionMenu(context, pos, item),
                          ),
                        const SizedBox(height: 10),
                      ],

                      // L2: RECENT (top 5 recently active).
                      if (sections.recent.isNotEmpty) ...<Widget>[
                        const _SectionLabel(title: 'RECENT'),
                        for (final item in sections.recent)
                          _SessionRow(
                            item: item,
                            selected:
                                item.sessionId == widget.state.activeSessionId,
                            showWorkspaceChip: true,
                            enableSecondaryTapMenu:
                                widget.enableSecondaryTapMenu,
                            onTap: () => widget.onSelectSession(item.sessionId),
                            onContextMenu: (pos) =>
                                _showSessionMenu(context, pos, item),
                          ),
                        const SizedBox(height: 10),
                      ],

                      // L3: WORKSPACES (MRU hot folders with one-click `+`).
                      _SectionLabel(
                        title: 'WORKSPACES',
                        trailing: Tooltip(
                          message: 'Open another workspace folder',
                          child: InkWell(
                            onTap: widget.onAddWorkspace,
                            borderRadius: BorderRadius.circular(4),
                            child: Padding(
                              padding: const EdgeInsets.all(2),
                              child: Icon(
                                Icons.create_new_folder_outlined,
                                size: 13.5,
                                color: palette.textMuted,
                              ),
                            ),
                          ),
                        ),
                      ),
                      if (sections.workspaces.isEmpty)
                        Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 6,
                          ),
                          child: Text(
                            'No recent workspaces yet',
                            style: palette.monoStyle(
                              fontSize: 11,
                              color: palette.textMuted,
                            ),
                          ),
                        )
                      else
                        for (final bucket in sections.workspaces) ...<Widget>[
                          _WorkspaceRow(
                            bucket: bucket,
                            expanded: _expandedWorkspaces.contains(
                              bucket.workspacePath,
                            ),
                            isActiveWorkspace:
                                widget.state.isBlankDraft &&
                                widget.state.workspacePath ==
                                    bucket.workspacePath,
                            onToggleExpand: () {
                              setState(() {
                                if (!_expandedWorkspaces.add(
                                  bucket.workspacePath,
                                )) {
                                  _expandedWorkspaces.remove(
                                    bucket.workspacePath,
                                  );
                                }
                              });
                            },
                            onNewChat: () =>
                                widget.onNewChatInWorkspace(bucket.workspacePath),
                          ),
                          if (_expandedWorkspaces.contains(bucket.workspacePath))
                            Padding(
                              padding: const EdgeInsets.only(left: 14),
                              child: Column(
                                children: bucket.sessions
                                    .map(
                                      (s) => _SessionRow(
                                        item: s,
                                        selected:
                                            s.sessionId ==
                                            widget.state.activeSessionId,
                                        showWorkspaceChip: false,
                                        enableSecondaryTapMenu:
                                            widget.enableSecondaryTapMenu,
                                        onTap: () => widget.onSelectSession(
                                          s.sessionId,
                                        ),
                                        onContextMenu: (pos) =>
                                            _showSessionMenu(context, pos, s),
                                      ),
                                    )
                                    .toList(growable: false),
                              ),
                            ),
                        ],

                      // L4: ARCHIVE (collapsible long-tail + pagination).
                      if (sections.archive.isNotEmpty ||
                          widget.state.hasMoreSessions) ...<Widget>[
                        const SizedBox(height: 10),
                        InkWell(
                          onTap: () => setState(
                            () => _archiveExpanded = !_archiveExpanded,
                          ),
                          borderRadius: BorderRadius.circular(5),
                          child: _SectionLabel(
                            title:
                                'ARCHIVE (${sections.archive.length}${widget.state.hasMoreSessions ? '+' : ''})',
                            trailing: Icon(
                              _archiveExpanded
                                  ? Icons.keyboard_arrow_down_rounded
                                  : Icons.keyboard_arrow_right_rounded,
                              size: 14,
                              color: palette.textMuted,
                            ),
                          ),
                        ),
                        if (_archiveExpanded) ...<Widget>[
                          for (final item in sections.archive)
                            _SessionRow(
                              item: item,
                              selected:
                                  item.sessionId ==
                                  widget.state.activeSessionId,
                              showWorkspaceChip: true,
                              enableSecondaryTapMenu:
                                  widget.enableSecondaryTapMenu,
                              onTap: () =>
                                  widget.onSelectSession(item.sessionId),
                              onContextMenu: (pos) =>
                                  _showSessionMenu(context, pos, item),
                            ),
                          if (widget.state.hasMoreSessions)
                            Padding(
                              padding: const EdgeInsets.only(top: 6),
                              child: OutlinedButton(
                                onPressed: widget.onLoadMoreSessions,
                                style: OutlinedButton.styleFrom(
                                  side: BorderSide(color: palette.hairline),
                                  minimumSize: const Size(double.infinity, 30),
                                  textStyle: palette.monoStyle(fontSize: 11),
                                ),
                                child: const Text('Load more'),
                              ),
                            ),
                        ],
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),

        // Draggable right resize handle (S01).
        MouseRegion(
          cursor: SystemMouseCursors.resizeColumn,
          child: GestureDetector(
            behavior: HitTestBehavior.translucent,
            onHorizontalDragUpdate: (details) =>
                widget.onResizeDelta(details.delta.dx),
            onHorizontalDragEnd: (_) => widget.onResizeEnd(),
            child: Container(
              width: 5,
              alignment: Alignment.centerLeft,
              child: Container(width: 1, color: palette.hairline),
            ),
          ),
        ),
      ],
    );
  }
}

class _SectionLabel extends StatelessWidget {
  const _SectionLabel({required this.title, this.trailing});

  final String title;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final palette = YingzaoPalette.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 4, 6, 4),
      child: Row(
        children: <Widget>[
          Text(
            title,
            style: palette.monoStyle(
              fontSize: 10,
              fontWeight: FontWeight.w500,
              color: palette.textMuted,
            ),
          ),
          const Spacer(),
          ?trailing,
        ],
      ),
    );
  }
}

class _WorkspaceRow extends StatelessWidget {
  const _WorkspaceRow({
    required this.bucket,
    required this.expanded,
    required this.isActiveWorkspace,
    required this.onToggleExpand,
    required this.onNewChat,
  });

  final WorkspaceBucketView bucket;
  final bool expanded;
  final bool isActiveWorkspace;
  final VoidCallback onToggleExpand;
  final VoidCallback onNewChat;

  @override
  Widget build(BuildContext context) {
    final palette = YingzaoPalette.of(context);
    return Container(
      margin: const EdgeInsets.only(bottom: 2),
      decoration: BoxDecoration(
        color: isActiveWorkspace ? palette.accentSubtle : Colors.transparent,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Row(
        children: <Widget>[
          Expanded(
            child: Tooltip(
              message: bucket.workspacePath,
              waitDuration: const Duration(milliseconds: 500),
              child: InkWell(
                onTap: onToggleExpand,
                borderRadius: BorderRadius.circular(6),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 7,
                    vertical: 6,
                  ),
                  child: Row(
                    children: <Widget>[
                      Icon(
                        expanded
                            ? Icons.keyboard_arrow_down_rounded
                            : Icons.keyboard_arrow_right_rounded,
                        size: 14,
                        color: palette.textMuted,
                      ),
                      const SizedBox(width: 4),
                      Expanded(
                        child: Text(
                          bucket.shortName,
                          overflow: TextOverflow.ellipsis,
                          style: palette.monoStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w500,
                            color: isActiveWorkspace
                                ? palette.accent
                                : palette.textPrimary,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          Tooltip(
            message: 'New chat in ${bucket.shortName}',
            child: InkWell(
              onTap: onNewChat,
              borderRadius: BorderRadius.circular(5),
              child: Padding(
                padding: const EdgeInsets.all(6),
                child: Icon(
                  Icons.add_rounded,
                  size: 14,
                  color: palette.textSecondary,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _SessionRow extends StatelessWidget {
  const _SessionRow({
    required this.item,
    required this.selected,
    required this.showWorkspaceChip,
    required this.enableSecondaryTapMenu,
    required this.onTap,
    required this.onContextMenu,
  });

  final ChatSessionSummary item;
  final bool selected;
  final bool showWorkspaceChip;
  final bool enableSecondaryTapMenu;
  final VoidCallback onTap;
  final ValueChanged<Offset> onContextMenu;

  @override
  Widget build(BuildContext context) {
    final palette = YingzaoPalette.of(context);
    final statusColor = switch (item.status) {
      ChatSessionStatus.running || ChatSessionStatus.opening => palette.accent,
      ChatSessionStatus.awaitingHook => palette.warning,
      ChatSessionStatus.error || ChatSessionStatus.unknown => palette.danger,
      _ => null,
    };

    return GestureDetector(
      onSecondaryTapDown: enableSecondaryTapMenu
          ? (d) => onContextMenu(d.globalPosition)
          : null,
      child: Container(
        margin: const EdgeInsets.only(bottom: 2),
        decoration: BoxDecoration(
          color: selected ? palette.deck : Colors.transparent,
          borderRadius: BorderRadius.circular(7),
          border: selected ? Border.all(color: palette.hairline) : null,
        ),
        child: Row(
          children: <Widget>[
            Expanded(
              child: InkWell(
                onTap: onTap,
                borderRadius: BorderRadius.circular(7),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(8, 6, 4, 6),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Row(
                        children: <Widget>[
                          YingzaoProviderMark(
                            providerId: item.providerId,
                            size: 12.5,
                          ),
                          const SizedBox(width: 7),
                          Expanded(
                            child: Text(
                              item.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: palette.proseStyle(
                                fontSize: 12.5,
                                fontWeight: selected
                                    ? FontWeight.w600
                                    : FontWeight.w400,
                                color: palette.textPrimary,
                                height: 1.25,
                              ),
                            ),
                          ),
                          if (statusColor != null) ...<Widget>[
                            const SizedBox(width: 6),
                            Container(
                              width: 6,
                              height: 6,
                              decoration: BoxDecoration(
                                color: statusColor,
                                shape: BoxShape.circle,
                              ),
                            ),
                          ],
                        ],
                      ),
                      if (showWorkspaceChip &&
                          item.workspaceShortName.isNotEmpty) ...<Widget>[
                        const SizedBox(height: 2),
                        Padding(
                          padding: const EdgeInsets.only(left: 19.5),
                          child: Text(
                            item.workspaceShortName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: palette.monoStyle(
                              fontSize: 10.5,
                              color: palette.textMuted,
                              height: 1.2,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
            Builder(
              builder: (btnCtx) => InkWell(
                onTap: () {
                  final box = btnCtx.findRenderObject() as RenderBox?;
                  if (box == null) return;
                  final pos = box.localToGlobal(
                    Offset(box.size.width, box.size.height),
                  );
                  onContextMenu(pos);
                },
                borderRadius: BorderRadius.circular(5),
                child: Padding(
                  padding: const EdgeInsets.all(5),
                  child: Icon(
                    Icons.more_horiz_rounded,
                    size: 13.5,
                    color: palette.textMuted,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
