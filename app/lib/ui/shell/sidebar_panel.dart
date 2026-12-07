import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../agents/agent_profile.dart';
import '../../agents/agent_registry.dart';
import '../../infra/polyglot_db.dart';
import '../../l10n/l10n.dart';
import '../../services/app_settings.dart';
import '../../services/command_registry.dart';
import '../../services/workspace_service.dart';
import '../../session/agent_state_event.dart';
import '../../session/session_controller.dart';
import '../../session/transcript_models.dart';
import '../design/polyglot_icons.dart';
import '../design/polyglot_theme.dart';
import '../design/primitives.dart';
import '../design/provider_icon.dart';
import '../features/transcript/transcript_search_bar.dart';

/// Collapsible left Sessions sidebar with calm tonal hierarchy:
/// - Compact cross-session FTS5 search filter with highlighted snippets
/// - `PINNED`, `TODAY`, `EARLIER` sections (zero SQLite dev strings, no `★`)
/// - Row 1: status dot ONLY (hollow ring for cold-restored sessions) + title
/// - Row 2: official provider icon(s) ONLY + relative time (exact model on hover)
final class SidebarPanel extends StatefulWidget {
  const SidebarPanel({
    super.key,
    required this.isOpen,
    required this.sessionManager,
    required this.onNewSession,
    required this.onSelectSession,
    required this.onCloseSession,
    required this.onOpenSettings,
    this.onSelectSearchHit,
    this.onTogglePinSession,
    this.workspaceService,
    this.onAddProjectFolder,
    this.onNewSessionInFolder,
    this.onRenameProjectFolder,
    this.onTogglePinProjectFolder,
    this.onRemoveProjectFolder,
    this.agentRegistry,
    this.newSessionShortcutLabel,
    this.width = expandedWidth,
    this.isResizing = false,
    this.elevatedOverlay = false,
  });

  static const double expandedWidth = 236;
  static const double minWidth = 180;
  static const double maxWidth = 420;

  final bool isOpen;
  final SessionManager sessionManager;
  final VoidCallback onNewSession;
  final ValueChanged<String> onSelectSession;
  final void Function(TranscriptSearchHit hit, String query)? onSelectSearchHit;
  final ValueChanged<String> onCloseSession;
  final ValueChanged<String>? onTogglePinSession;
  final WorkspaceService? workspaceService;
  final VoidCallback? onAddProjectFolder;
  final ValueChanged<String>? onNewSessionInFolder;
  final ValueChanged<ProjectFolder>? onRenameProjectFolder;
  final ValueChanged<ProjectFolder>? onTogglePinProjectFolder;
  final ValueChanged<ProjectFolder>? onRemoveProjectFolder;
  final VoidCallback onOpenSettings;
  final AgentRegistry? agentRegistry;
  final String? newSessionShortcutLabel;
  final double width;
  final bool isResizing;
  final bool elevatedOverlay;

  @override
  State<SidebarPanel> createState() => _SidebarPanelState();
}

final class _SidebarPanelState extends State<SidebarPanel> {
  final TextEditingController _searchController = TextEditingController();
  final Set<String> _collapsedProjectIds = <String>{};
  late bool _everOpened;

  @override
  void initState() {
    super.initState();
    _everOpened = widget.isOpen;
  }

  @override
  void didUpdateWidget(covariant SidebarPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isOpen && !_everOpened) {
      _everOpened = true;
    }
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final query = _searchController.text.trim();
    return AnimatedContainer(
      duration: widget.isResizing
          ? Duration.zero
          : PolyglotMotion.normal(context),
      curve: PolyglotMotion.easeOut,
      width: widget.isOpen ? widget.width : 0,
      decoration: BoxDecoration(
        boxShadow: widget.elevatedOverlay && widget.isOpen
            ? [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.28),
                  offset: const Offset(6, 0),
                  blurRadius: 24,
                  spreadRadius: -4,
                ),
              ]
            : null,
      ),
      child: ClipRect(
        child: OverflowBox(
          alignment: Alignment.topRight,
          minWidth: widget.width,
          maxWidth: widget.width,
          child: TickerMode(
            enabled: widget.isOpen,
            child: ExcludeFocus(
              excluding: !widget.isOpen,
              child: IgnorePointer(
                ignoring: !widget.isOpen,
                child: AnimatedOpacity(
                  opacity: widget.isOpen ? 1.0 : 0.0,
                  duration: PolyglotMotion.fast(context),
                  curve: PolyglotMotion.easeOut,
                  child: Container(
                    width: widget.width,
                    decoration: BoxDecoration(
                      color: colors.bgSubtle,
                      border: Border(
                        right: BorderSide(
                          color: colors.borderSubtle.withValues(alpha: 0.45),
                        ),
                      ),
                    ),
                    child: !_everOpened
                        ? const SizedBox.shrink()
                        : Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(10, 12, 10, 6),
                        child: _NewSessionButton(
                          shortcutLabel:
                              widget.newSessionShortcutLabel ??
                              DefaultShortcuts.newSession.platformLabel,
                          onTap: widget.onNewSession,
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(10, 0, 10, 8),
                        child: _SidebarSearchField(
                          controller: _searchController,
                          hasQuery: query.isNotEmpty,
                          onChanged: (_) => setState(() {}),
                          onClear: () {
                            _searchController.clear();
                            setState(() {});
                          },
                        ),
                      ),
                      Expanded(
                        child: ListenableBuilder(
                          listenable: widget.workspaceService != null
                              ? Listenable.merge(<Listenable>[
                                  widget.sessionManager,
                                  widget.workspaceService!,
                                ])
                              : widget.sessionManager,
                          builder: (context, _) {
                            final sessions = widget.sessionManager.sessions;
                            final projects =
                                widget.workspaceService?.projectFolders ??
                                const <ProjectFolder>[];

                            if (query.isNotEmpty) {
                              final hits = widget.sessionManager.searchSessions(
                                query,
                              );
                              if (hits.isEmpty) {
                                return Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 16,
                                    vertical: 14,
                                  ),
                                  child: Text(
                                    'No sessions matching "$query".',
                                    style: PolyglotTypography.uiLabel(
                                      colors.textMuted,
                                      size: 11.5,
                                      weight: FontWeight.w400,
                                    ),
                                  ),
                                );
                              }
                              return ListView(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 2,
                                ),
                                children: [
                                  _SidebarSectionHeader(
                                    label: 'MATCHES (${hits.length})',
                                  ),
                                  for (final hit in hits)
                                    _SidebarSearchHitRow(
                                      hit: hit,
                                      isSelected:
                                          hit.sessionId ==
                                          widget.sessionManager.activeSessionId,
                                      onTap: () {
                                        if (widget.onSelectSearchHit != null) {
                                          widget.onSelectSearchHit!(hit, query);
                                        } else {
                                          widget.onSelectSession(hit.sessionId);
                                        }
                                      },
                                    ),
                                ],
                              );
                            }

                            if (sessions.isEmpty &&
                                widget.workspaceService == null) {
                              return Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 20,
                                  vertical: 14,
                                ),
                                child: Text(
                                  context.l10n.sidebarNoSessions,
                                  style: PolyglotTypography.uiLabel(
                                    colors.textMuted,
                                    size: 12,
                                    weight: FontWeight.w400,
                                  ),
                                ),
                              );
                            }

                            final now = DateTime.now();
                            final startOfToday = DateTime(
                              now.year,
                              now.month,
                              now.day,
                            );

                            final pinned = <SessionController>[];
                            final sessionsByProjectId =
                                <String, List<SessionController>>{
                                  for (final folder in projects)
                                    folder.id: <SessionController>[],
                                };
                            final today = <SessionController>[];
                            final earlier = <SessionController>[];

                            for (final controller in sessions) {
                              final st = controller.state;
                              if (st.pinned) {
                                pinned.add(controller);
                                continue;
                              }
                              ProjectFolder? matchedProject;
                              if (st.hasWorkspace && projects.isNotEmpty) {
                                for (final folder in projects) {
                                  if (WorkspaceService.samePath(
                                    st.workspacePath,
                                    folder.path,
                                  )) {
                                    matchedProject = folder;
                                    break;
                                  }
                                }
                              }
                              if (matchedProject != null) {
                                sessionsByProjectId[matchedProject.id]!.add(
                                  controller,
                                );
                                continue;
                              }
                              final ts = st.updatedAt ?? st.createdAt ?? now;
                              if (!st.isColdRestored ||
                                  !ts.isBefore(startOfToday)) {
                                today.add(controller);
                              } else {
                                earlier.add(controller);
                              }
                            }

                            return ListView(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 4,
                              ),
                              children: [
                                if (pinned.isNotEmpty) ...[
                                  _SidebarSectionHeader(
                                    label: context.l10n.sidebarPinned,
                                  ),
                                  for (final c in pinned) _buildRow(c),
                                ],
                                if (widget.workspaceService != null) ...[
                                  _SidebarSectionHeader(
                                    label: 'PROJECTS',
                                    trailing: widget.onAddProjectFolder != null
                                        ? _SidebarHeaderIconButton(
                                            icon: PolyglotIcons.newSession,
                                            tooltip:
                                                'Add or create project folder',
                                            onTap: widget.onAddProjectFolder!,
                                          )
                                        : null,
                                  ),
                                  if (projects.isEmpty)
                                    Padding(
                                      padding: const EdgeInsets.fromLTRB(
                                        10,
                                        2,
                                        10,
                                        6,
                                      ),
                                      child: GestureDetector(
                                        onTap: widget.onAddProjectFolder,
                                        child: MouseRegion(
                                          cursor:
                                              widget.onAddProjectFolder != null
                                              ? SystemMouseCursors.click
                                              : MouseCursor.defer,
                                          child: Text(
                                            'No folders yet — click + to add or create one',
                                            style: PolyglotTypography.uiLabel(
                                              colors.textMuted,
                                              size: 11,
                                              weight: FontWeight.w400,
                                            ),
                                          ),
                                        ),
                                      ),
                                    )
                                  else
                                    for (final folder in projects) ...[
                                      _ProjectFolderRow(
                                        folder: folder,
                                        sessionCount:
                                            sessionsByProjectId[folder.id]!
                                                .length,
                                        isExpanded: !_collapsedProjectIds
                                            .contains(folder.id),
                                        isActiveWorkspace:
                                            widget
                                                    .workspaceService
                                                    ?.activeWorkspacePath !=
                                                null &&
                                            WorkspaceService.samePath(
                                              widget
                                                  .workspaceService!
                                                  .activeWorkspacePath!,
                                              folder.path,
                                            ),
                                        onToggleExpand: () {
                                          setState(() {
                                            if (_collapsedProjectIds.contains(
                                              folder.id,
                                            )) {
                                              _collapsedProjectIds.remove(
                                                folder.id,
                                              );
                                            } else {
                                              _collapsedProjectIds.add(
                                                folder.id,
                                              );
                                            }
                                          });
                                        },
                                        onNewSession:
                                            widget.onNewSessionInFolder != null
                                            ? () => widget.onNewSessionInFolder!(
                                                folder.path,
                                              )
                                            : null,
                                        onRename:
                                            widget.onRenameProjectFolder != null
                                            ? () => widget.onRenameProjectFolder!(
                                                folder,
                                              )
                                            : null,
                                        onTogglePin:
                                            widget.onTogglePinProjectFolder !=
                                                null
                                            ? () => widget
                                                  .onTogglePinProjectFolder!(
                                                folder,
                                              )
                                            : null,
                                        onRemove:
                                            widget.onRemoveProjectFolder != null
                                            ? () => widget.onRemoveProjectFolder!(
                                                folder,
                                              )
                                            : null,
                                      ),
                                      if (!_collapsedProjectIds.contains(
                                        folder.id,
                                      ))
                                        for (final c
                                            in sessionsByProjectId[folder.id]!)
                                          Padding(
                                            padding: const EdgeInsets.only(
                                              left: 12,
                                            ),
                                            child: _buildRow(c),
                                          ),
                                    ],
                                ],
                                if (today.isNotEmpty) ...[
                                  _SidebarSectionHeader(
                                    label: context.l10n.sidebarToday,
                                  ),
                                  for (final c in today) _buildRow(c),
                                ],
                                if (earlier.isNotEmpty) ...[
                                  _SidebarSectionHeader(
                                    label: context.l10n.sidebarEarlier,
                                  ),
                                  for (final c in earlier) _buildRow(c),
                                ],
                                if (sessions.isEmpty && projects.isEmpty)
                                  Padding(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 10,
                                      vertical: 12,
                                    ),
                                    child: Text(
                                      context.l10n.sidebarNoSessions,
                                      style: PolyglotTypography.uiLabel(
                                        colors.textMuted,
                                        size: 12,
                                        weight: FontWeight.w400,
                                      ),
                                    ),
                                  ),
                              ],
                            );
                          },
                        ),
                      ),
                      SizedBox(
                        height: 38,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 4,
                          ),
                          child: _SettingsFooterButton(
                            onTap: widget.onOpenSettings,
                          ),
                        ),
                      ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildRow(SessionController controller) => _SidebarSessionRow(
    controller: controller,
    agentRegistry: widget.agentRegistry,
    isPanelOpen: widget.isOpen,
    isSelected: controller.state.id == widget.sessionManager.activeSessionId,
    onTap: () => widget.onSelectSession(controller.state.id),
    onClose: () => widget.onCloseSession(controller.state.id),
    onTogglePin: widget.onTogglePinSession != null
        ? () => widget.onTogglePinSession!(controller.state.id)
        : null,
  );
}

final class _SidebarSearchField extends StatelessWidget {
  const _SidebarSearchField({
    required this.controller,
    required this.hasQuery,
    required this.onChanged,
    required this.onClear,
  });

  final TextEditingController controller;
  final bool hasQuery;
  final ValueChanged<String> onChanged;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Container(
      height: 28,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      decoration: BoxDecoration(
        color: colors.bgElevated.withValues(alpha: 0.7),
        borderRadius: BorderRadius.circular(7),
        border: Border.all(
          color: colors.borderSubtle.withValues(alpha: 0.65),
        ),
      ),
      child: Row(
        children: [
          Icon(PolyglotIcons.search, size: 12.5, color: colors.textMuted),
          const SizedBox(width: 6),
          Expanded(
            child: TextField(
              controller: controller,
              onChanged: onChanged,
              style: PolyglotTypography.uiLabel(
                colors.textPrimary,
                size: 11.5,
                weight: FontWeight.w400,
              ),
              decoration: InputDecoration(
                isDense: true,
                border: InputBorder.none,
                contentPadding: EdgeInsets.zero,
                hintText: 'Search sessions…',
                hintStyle: PolyglotTypography.uiLabel(
                  colors.textMuted,
                  size: 11.5,
                  weight: FontWeight.w400,
                ),
              ),
            ),
          ),
          if (hasQuery)
            MouseRegion(
              cursor: SystemMouseCursors.click,
              child: GestureDetector(
                onTap: onClear,
                child: Padding(
                  padding: const EdgeInsets.all(2),
                  child: Icon(
                    PolyglotIcons.close,
                    size: 12,
                    color: colors.textMuted,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

final class _SidebarSearchHitRow extends StatefulWidget {
  const _SidebarSearchHitRow({
    required this.hit,
    required this.isSelected,
    required this.onTap,
  });

  final TranscriptSearchHit hit;
  final bool isSelected;
  final VoidCallback onTap;

  @override
  State<_SidebarSearchHitRow> createState() => _SidebarSearchHitRowState();
}

final class _SidebarSearchHitRowState extends State<_SidebarSearchHitRow> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final hit = widget.hit;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: Container(
          margin: const EdgeInsets.only(bottom: 3),
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 7),
          decoration: BoxDecoration(
            color: widget.isSelected
                ? colors.bgAccentSubtle.withValues(alpha: 0.65)
                : _hovered
                ? colors.bgHover.withValues(alpha: 0.55)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(7),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  ProviderIcon.forAgentId(
                    hit.activeAgentId,
                    size: 11.5,
                    branded: true,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      hit.sessionTitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: PolyglotTypography.uiLabel(
                        colors.textPrimary,
                        size: 12,
                        weight: FontWeight.w500,
                      ),
                    ),
                  ),
                  if (hit.matchCount > 1) ...[
                    const SizedBox(width: 4),
                    Text(
                      '${hit.matchCount}',
                      style: PolyglotTypography.mono(
                        colors.textMuted,
                        size: 9.5,
                      ),
                    ),
                  ],
                ],
              ),
              if (hit.snippet.isNotEmpty) ...[
                const SizedBox(height: 3),
                HighlightedSnippetText(
                  snippet: hit.snippet,
                  maxLines: 2,
                  baseStyle: PolyglotTypography.uiLabel(
                    colors.textMuted,
                    size: 10.5,
                    weight: FontWeight.w400,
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

final class _SidebarSectionHeader extends StatelessWidget {
  const _SidebarSectionHeader({required this.label, this.trailing});
  final String label;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(10, 10, 6, 4),
    child: Row(
      children: [
        Expanded(
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: PolyglotTypography.monoBadge(
              context.colors.textMuted,
              size: 10,
              weight: FontWeight.w500,
            ),
          ),
        ),
        ?trailing,
      ],
    ),
  );
}

final class _SidebarHeaderIconButton extends StatefulWidget {
  const _SidebarHeaderIconButton({
    required this.icon,
    required this.tooltip,
    required this.onTap,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;

  @override
  State<_SidebarHeaderIconButton> createState() =>
      _SidebarHeaderIconButtonState();
}

final class _SidebarHeaderIconButtonState
    extends State<_SidebarHeaderIconButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Tooltip(
      message: widget.tooltip,
      waitDuration: const Duration(milliseconds: 400),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: SizedBox(
            width: 20,
            height: 20,
            child: Stack(
              alignment: Alignment.center,
              children: [
                Positioned.fill(
                  child: AnimatedOpacity(
                    opacity: _hovered ? 1.0 : 0.0,
                    duration: PolyglotMotion.fast(context),
                    curve: PolyglotMotion.easeOut,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: colors.bgHover,
                        borderRadius: BorderRadius.circular(5),
                      ),
                    ),
                  ),
                ),
                Icon(
                  widget.icon,
                  size: 13.5,
                  color: _hovered ? colors.textPrimary : colors.textMuted,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

final class _ProjectFolderRow extends StatefulWidget {
  const _ProjectFolderRow({
    required this.folder,
    required this.sessionCount,
    required this.isExpanded,
    required this.isActiveWorkspace,
    required this.onToggleExpand,
    this.onNewSession,
    this.onRename,
    this.onTogglePin,
    this.onRemove,
  });

  final ProjectFolder folder;
  final int sessionCount;
  final bool isExpanded;
  final bool isActiveWorkspace;
  final VoidCallback onToggleExpand;
  final VoidCallback? onNewSession;
  final VoidCallback? onRename;
  final VoidCallback? onTogglePin;
  final VoidCallback? onRemove;

  @override
  State<_ProjectFolderRow> createState() => _ProjectFolderRowState();
}

final class _ProjectFolderRowState extends State<_ProjectFolderRow> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final folder = widget.folder;
    final radius = BorderRadius.circular(7);
    final showActions = _hovered;

    return Tooltip(
      message: folder.path,
      waitDuration: const Duration(milliseconds: 650),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onToggleExpand,
          child: Padding(
            padding: const EdgeInsets.only(bottom: 2),
            child: Stack(
              fit: StackFit.passthrough,
              children: [
                if (widget.isActiveWorkspace)
                  Positioned.fill(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: colors.bgAccentSubtle.withValues(alpha: 0.35),
                        borderRadius: radius,
                      ),
                    ),
                  ),
                Positioned.fill(
                  child: AnimatedOpacity(
                    opacity: _hovered ? 1.0 : 0.0,
                    duration: PolyglotMotion.fast(context),
                    curve: PolyglotMotion.easeOut,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: colors.bgHover.withValues(alpha: 0.6),
                        borderRadius: radius,
                      ),
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 5,
                  ),
                  child: Row(
                    children: [
                      Icon(
                        widget.isExpanded
                            ? PolyglotIcons.chevronDown
                            : PolyglotIcons.chevronRight,
                        size: 14,
                        color: colors.textMuted,
                      ),
                      const SizedBox(width: 3),
                      Icon(
                        widget.isExpanded
                            ? PolyglotIcons.folderOpen
                            : PolyglotIcons.folder,
                        size: 13.5,
                        color: folder.pinned
                            ? colors.accentPrimary
                            : colors.accentSecondary,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          folder.displayName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: PolyglotTypography.uiLabel(
                            colors.textPrimary,
                            size: 12,
                            weight: FontWeight.w500,
                          ),
                        ),
                      ),
                      if (widget.sessionCount > 0 && !showActions)
                        Padding(
                          padding: const EdgeInsets.only(left: 4, right: 2),
                          child: Text(
                            '${widget.sessionCount}',
                            style: PolyglotTypography.monoBadge(
                              colors.textMuted,
                              size: 10,
                            ),
                          ),
                        ),
                      if (showActions && widget.onNewSession != null)
                        _SidebarHeaderIconButton(
                          icon: PolyglotIcons.newSession,
                          tooltip: 'New session in ${folder.displayName}',
                          onTap: widget.onNewSession!,
                        ),
                      if (showActions &&
                          (widget.onRename != null ||
                              widget.onTogglePin != null ||
                              widget.onRemove != null))
                        PopupMenuButton<String>(
                          tooltip: 'Folder actions',
                          padding: EdgeInsets.zero,
                          iconSize: 14,
                          splashRadius: 12,
                          constraints: const BoxConstraints(
                            minWidth: 20,
                            minHeight: 20,
                          ),
                          color: colors.bgElevated,
                          icon: Icon(
                            Icons.more_horiz_rounded,
                            size: 14,
                            color: colors.textMuted,
                          ),
                          onSelected: (action) {
                            switch (action) {
                              case 'new_session':
                                widget.onNewSession?.call();
                              case 'rename':
                                widget.onRename?.call();
                              case 'pin':
                                widget.onTogglePin?.call();
                              case 'remove':
                                widget.onRemove?.call();
                            }
                          },
                          itemBuilder: (context) => <PopupMenuEntry<String>>[
                            if (widget.onNewSession != null)
                              const PopupMenuItem<String>(
                                value: 'new_session',
                                height: 32,
                                child: Text('New session'),
                              ),
                            if (widget.onRename != null)
                              const PopupMenuItem<String>(
                                value: 'rename',
                                height: 32,
                                child: Text('Rename'),
                              ),
                            if (widget.onTogglePin != null)
                              PopupMenuItem<String>(
                                value: 'pin',
                                height: 32,
                                child: Text(folder.pinned ? 'Unpin' : 'Pin'),
                              ),
                            if (widget.onRemove != null)
                              const PopupMenuItem<String>(
                                value: 'remove',
                                height: 32,
                                child: Text('Remove from Projects'),
                              ),
                          ],
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

final class _NewSessionButton extends StatefulWidget {
  const _NewSessionButton({
    required this.shortcutLabel,
    required this.onTap,
  });
  final String shortcutLabel;
  final VoidCallback onTap;

  @override
  State<_NewSessionButton> createState() => _NewSessionButtonState();
}

final class _NewSessionButtonState extends State<_NewSessionButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final radius = BorderRadius.circular(8);
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: Stack(
          fit: StackFit.passthrough,
          children: [
            Positioned.fill(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: colors.bgElevated,
                  borderRadius: radius,
                ),
              ),
            ),
            Positioned.fill(
              child: AnimatedOpacity(
                opacity: _hovered ? 1.0 : 0.0,
                duration: PolyglotMotion.fast(context),
                curve: PolyglotMotion.easeOut,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: colors.bgHover,
                    borderRadius: radius,
                  ),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              child: Row(
                children: [
                  SizedBox(
                    width: 15,
                    child: Center(
                      child: Icon(
                        PolyglotIcons.newSession,
                        size: 14,
                        color: colors.accentPrimary,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      context.l10n.sidebarNewThread,
                      style: PolyglotTypography.uiLabel(
                        colors.textPrimary,
                        size: 12.5,
                      ),
                    ),
                  ),
                  Text(
                    widget.shortcutLabel,
                    style: PolyglotTypography.monoBadge(
                      colors.textMuted,
                      size: 10.5,
                      weight: FontWeight.w400,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

final class _SidebarSessionRow extends StatefulWidget {
  const _SidebarSessionRow({
    required this.controller,
    required this.isPanelOpen,
    required this.isSelected,
    required this.onTap,
    required this.onClose,
    this.onTogglePin,
    this.agentRegistry,
  });

  final SessionController controller;
  final AgentRegistry? agentRegistry;
  final bool isPanelOpen;
  final bool isSelected;
  final VoidCallback onTap;
  final VoidCallback onClose;
  final VoidCallback? onTogglePin;

  @override
  State<_SidebarSessionRow> createState() => _SidebarSessionRowState();
}

final class _SidebarSessionRowState extends State<_SidebarSessionRow> {
  bool _hovered = false;
  late Object _lastRenderSignature;

  static Object _signatureFor(SessionSnapshot s) => Object.hash(
    s.title,
    s.displayTitle,
    s.activityState,
    s.status,
    s.isColdRestored,
    s.pinned,
    s.pendingPermission != null,
    s.agentProfileId,
    s.currentModelLabel,
    s.participatingAgentIds.length,
    ((s.updatedAt ?? s.createdAt)?.millisecondsSinceEpoch ?? 0) ~/ 60000,
  );

  @override
  void initState() {
    super.initState();
    _lastRenderSignature = _signatureFor(widget.controller.state);
    if (widget.isPanelOpen) {
      widget.controller.addListener(_onControllerChanged);
    }
  }

  @override
  void didUpdateWidget(covariant _SidebarSessionRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      if (oldWidget.isPanelOpen) {
        oldWidget.controller.removeListener(_onControllerChanged);
      }
      _lastRenderSignature = _signatureFor(widget.controller.state);
      if (widget.isPanelOpen) {
        widget.controller.addListener(_onControllerChanged);
      }
      return;
    }
    if (oldWidget.isPanelOpen != widget.isPanelOpen) {
      if (widget.isPanelOpen) {
        widget.controller.addListener(_onControllerChanged);
        final nextSig = _signatureFor(widget.controller.state);
        if (nextSig != _lastRenderSignature) {
          _lastRenderSignature = nextSig;
          setState(() {});
        }
      } else {
        widget.controller.removeListener(_onControllerChanged);
      }
    }
  }

  void _onControllerChanged() {
    if (!mounted) return;
    final nextSig = _signatureFor(widget.controller.state);
    if (nextSig == _lastRenderSignature) return;
    _lastRenderSignature = nextSig;
    setState(() {});
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onControllerChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final isDark = context.isDark;
    final radius = BorderRadius.circular(8);
    final state = widget.controller.state;
    final title = state.title ?? _fallbackTitle(state);
    final participants = state.effectiveParticipatingAgentIds;
    final dotColor = switch (state.activityState) {
      AgentActivityState.thinking ||
      AgentActivityState.talking ||
      AgentActivityState.working => colors.accentPrimary,
      AgentActivityState.needsPermission => colors.accentSecondary,
      AgentActivityState.error => colors.statusDanger,
      AgentActivityState.done => colors.statusOk,
      AgentActivityState.idle => colors.textMuted,
    };

    final timeText = _formatRelativeTime(
      state.updatedAt ?? state.createdAt,
      isBusy: state.isBusy,
      needsPermission: state.pendingPermission != null,
    );
    final hoverTip = _buildTooltip(state, participants);
    final pinHoverBg = widget.isSelected
        ? colors.bgHover
        : colors.textPrimary.withValues(alpha: isDark ? 0.11 : 0.085);
    final deleteHoverBg = colors.statusDanger.withValues(
      alpha: isDark ? 0.22 : 0.14,
    );

    return Padding(
          padding: const EdgeInsets.only(bottom: 2),
          child: MouseRegion(
            cursor: SystemMouseCursors.click,
            onEnter: (_) => setState(() => _hovered = true),
            onExit: (_) => setState(() => _hovered = false),
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: widget.onTap,
              child: Stack(
                fit: StackFit.passthrough,
                children: [
                  Positioned.fill(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: widget.isSelected
                            ? colors.bgElevated
                            : Colors.transparent,
                        borderRadius: radius,
                      ),
                    ),
                  ),
                  Positioned.fill(
                    child: AnimatedOpacity(
                      opacity: _hovered && !widget.isSelected ? 1.0 : 0.0,
                      duration: PolyglotMotion.fast(context),
                      curve: PolyglotMotion.easeOut,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: colors.bgHover,
                          borderRadius: radius,
                        ),
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 9,
                      vertical: 7.5,
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        Expanded(
                          child: Tooltip(
                            message: hoverTip,
                            waitDuration: const Duration(milliseconds: 450),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                // Left slot: process status dot ONLY (hollow ring when cold!)
                                SizedBox(
                                  width: 14,
                                  height: 17,
                                  child: Center(
                                    child: state.isColdRestored && !state.isBusy
                                        ? Container(
                                            width: 6.5,
                                            height: 6.5,
                                            decoration: BoxDecoration(
                                              shape: BoxShape.circle,
                                              border: Border.all(
                                                color: colors.textMuted
                                                    .withValues(alpha: 0.72),
                                                width: 1.2,
                                              ),
                                            ),
                                          )
                                        : StatusDot(
                                            color: dotColor,
                                            size: 6.5,
                                            pulsing: state.isBusy,
                                          ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Text(
                                        title,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: PolyglotTypography.uiLabel(
                                          widget.isSelected
                                              ? colors.textPrimary
                                              : colors.textSecondary,
                                          size: 12,
                                          weight: widget.isSelected
                                              ? FontWeight.w600
                                              : FontWeight.w500,
                                        ),
                                      ),
                                      const SizedBox(height: 3),
                                      // Row 2: official provider icon(s) ONLY + time/status
                                      Row(
                                        children: [
                                          for (final aid
                                              in participants.take(3)) ...[
                                            ProviderIcon(
                                              kind: _providerKindFor(aid),
                                              size: 10.5,
                                              color: colors.textMuted,
                                            ),
                                            const SizedBox(width: 4),
                                          ],
                                          if (participants.length > 3) ...[
                                            Text(
                                              '+${participants.length - 3}',
                                              style: PolyglotTypography.mono(
                                                colors.textMuted,
                                                size: 9.5,
                                              ),
                                            ),
                                            const SizedBox(width: 4),
                                          ],
                                          Expanded(
                                            child: Text(
                                              '· $timeText',
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: PolyglotTypography.mono(
                                                state.pendingPermission != null
                                                    ? colors.accentSecondary
                                                    : colors.textMuted,
                                                size: 10,
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                        if (_hovered) ...[
                          const SizedBox(width: 4),
                          if (widget.onTogglePin != null) ...[
                            _SessionRowActionIcon(
                              icon: state.pinned
                                  ? Icons.push_pin_rounded
                                  : Icons.push_pin_outlined,
                              iconSize: 12.5,
                              tooltip: state.pinned
                                  ? 'Unpin thread'
                                  : 'Pin thread',
                              iconColor: state.pinned
                                  ? colors.accentSecondary
                                  : colors.textMuted,
                              hoverIconColor: state.pinned
                                  ? colors.textPrimary
                                  : colors.accentSecondary,
                              hoverBackgroundColor: pinHoverBg,
                              onTap: widget.onTogglePin!,
                            ),
                            const SizedBox(width: 2),
                          ],
                          _SessionRowActionIcon(
                            icon: PolyglotIcons.close,
                            iconSize: 13,
                            tooltip: 'Delete thread',
                            iconColor: colors.textMuted,
                            hoverIconColor: colors.statusDanger,
                            hoverBackgroundColor: deleteHoverBg,
                            onTap: () => _confirmAndDelete(title),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
  }

  Future<void> _confirmAndDelete(String title) async {
    final confirmed = await _showDeleteThreadConfirmDialog(
      context,
      title: title,
    );
    if (!mounted || !confirmed) return;
    widget.onClose();
  }

  AgentProviderKind _providerKindFor(String agentId) {
    final adapter = widget.agentRegistry?.adapterById(agentId);
    if (adapter != null) return adapter.providerKind;
    return AgentProviderKind.fromWire(agentId);
  }

  String _buildTooltip(SessionSnapshot state, List<String> participants) {
    final names = participants
        .map(
          (id) =>
              widget.agentRegistry?.adapterById(id)?.name ??
              switch (id) {
                'codex' => 'Codex',
                'grok' => 'Grok',
                'agy' => 'Antigravity',
                _ => id,
              },
        )
        .join(' + ');
    final model = state.currentModelLabel;
    if (model != null && model.isNotEmpty) {
      return '$names · $model';
    }
    return names;
  }

  String _fallbackTitle(SessionSnapshot state) {
    for (final entry in state.entries) {
      if (entry is UserPromptEntry) {
        return entry.text.replaceAll('\n', ' ');
      }
    }
    return 'New thread';
  }

  String _formatRelativeTime(
    DateTime? ts, {
    required bool isBusy,
    required bool needsPermission,
  }) {
    if (needsPermission) return 'approval';
    if (isBusy) return 'working';
    if (ts == null) return 'now';
    final diff = DateTime.now().difference(ts);
    if (diff.inMinutes < 1) return 'now';
    if (diff.inMinutes < 60) return '${diff.inMinutes}m';
    if (diff.inHours < 24) return '${diff.inHours}h';
    if (diff.inDays == 1) return 'Yesterday';
    return '${diff.inDays}d';
  }
}

final class _SessionRowActionIcon extends StatefulWidget {
  const _SessionRowActionIcon({
    required this.icon,
    required this.iconSize,
    required this.tooltip,
    required this.iconColor,
    required this.hoverIconColor,
    required this.hoverBackgroundColor,
    required this.onTap,
  });

  final IconData icon;
  final double iconSize;
  final String tooltip;
  final Color iconColor;
  final Color hoverIconColor;
  final Color hoverBackgroundColor;
  final VoidCallback onTap;

  @override
  State<_SessionRowActionIcon> createState() => _SessionRowActionIconState();
}

final class _SessionRowActionIconState extends State<_SessionRowActionIcon> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(6);
    return Semantics(
      button: true,
      label: widget.tooltip,
      child: Tooltip(
        message: widget.tooltip,
        waitDuration: const Duration(milliseconds: 350),
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          onEnter: (_) => setState(() => _hovered = true),
          onExit: (_) => setState(() => _hovered = false),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: widget.onTap,
            child: SizedBox(
              width: 22,
              height: 22,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  AnimatedOpacity(
                    opacity: _hovered ? 1.0 : 0.0,
                    duration: PolyglotMotion.fast(context),
                    curve: PolyglotMotion.easeOut,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: widget.hoverBackgroundColor,
                        borderRadius: radius,
                      ),
                    ),
                  ),
                  Center(
                    child: Icon(
                      widget.icon,
                      size: widget.iconSize,
                      color: _hovered
                          ? widget.hoverIconColor
                          : widget.iconColor,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

Future<bool> _showDeleteThreadConfirmDialog(
  BuildContext context, {
  required String title,
}) async {
  final result = await showGeneralDialog<bool>(
    context: context,
    barrierDismissible: true,
    barrierLabel: 'Dismiss delete thread confirmation',
    barrierColor: Colors.black.withValues(alpha: context.isDark ? 0.44 : 0.34),
    transitionDuration: PolyglotMotion.fast(context),
    pageBuilder: (_, _, _) => _DeleteThreadConfirmDialog(title: title),
    transitionBuilder: (_, animation, _, child) {
      final curved = CurvedAnimation(
        parent: animation,
        curve: PolyglotMotion.easeOut,
      );
      return FadeTransition(
        opacity: curved,
        child: ScaleTransition(
          scale: Tween<double>(begin: 0.97, end: 1.0).animate(curved),
          child: child,
        ),
      );
    },
  );
  return result ?? false;
}

final class _DeleteThreadConfirmDialog extends StatelessWidget {
  const _DeleteThreadConfirmDialog({required this.title});

  final String title;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final isDark = context.isDark;

    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.escape): () =>
            Navigator.of(context).pop(false),
      },
      child: FocusTraversalGroup(
        child: Dialog(
          backgroundColor: Colors.transparent,
          elevation: 0,
          shadowColor: Colors.transparent,
          insetPadding: const EdgeInsets.symmetric(
            horizontal: 16,
            vertical: 24,
          ),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 380),
            child: Container(
              padding: const EdgeInsets.fromLTRB(20, 18, 20, 18),
              decoration: BoxDecoration(
                color: colors.bgSubtle,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: colors.borderSubtle.withValues(alpha: 0.75),
                ),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: isDark ? 0.48 : 0.16),
                    offset: const Offset(0, 16),
                    blurRadius: 36,
                    spreadRadius: -6,
                  ),
                ],
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Container(
                        width: 26,
                        height: 26,
                        decoration: BoxDecoration(
                          color: colors.statusDanger.withValues(
                            alpha: isDark ? 0.16 : 0.10,
                          ),
                          borderRadius: BorderRadius.circular(7),
                        ),
                        child: Center(
                          child: Icon(
                            PolyglotIcons.alert,
                            size: 14.5,
                            color: colors.statusDanger,
                          ),
                        ),
                      ),
                      const SizedBox(width: 9),
                      Expanded(
                        child: Text(
                          'Delete thread?',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: PolyglotTypography.uiLabel(
                            colors.textPrimary,
                            size: 14,
                            weight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Text(
                    'Permanently delete "$title" and its local transcript history? This cannot be undone.',
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: PolyglotTypography.body(
                      colors.textSecondary,
                      size: 12.5,
                    ),
                  ),
                  const SizedBox(height: 18),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      _ConfirmDialogButton(
                        label: context.l10n.commonCancel,
                        backgroundColor: colors.bgHover,
                        hoverOverlayColor: colors.textPrimary.withValues(
                          alpha: isDark ? 0.08 : 0.06,
                        ),
                        textColor: colors.textPrimary,
                        fontWeight: FontWeight.w500,
                        focusBorderColor: colors.borderStrong,
                        autofocus: true,
                        onPressed: () => Navigator.of(context).pop(false),
                      ),
                      const SizedBox(width: 8),
                      _ConfirmDialogButton(
                        label: context.l10n.commonDelete,
                        backgroundColor: colors.statusDanger,
                        hoverOverlayColor: Colors.black.withValues(
                          alpha: isDark ? 0.16 : 0.12,
                        ),
                        textColor: Colors.white,
                        fontWeight: FontWeight.w600,
                        focusBorderColor: colors.textPrimary.withValues(
                          alpha: 0.75,
                        ),
                        onPressed: () => Navigator.of(context).pop(true),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

final class _ConfirmDialogButton extends StatefulWidget {
  const _ConfirmDialogButton({
    required this.label,
    required this.backgroundColor,
    required this.hoverOverlayColor,
    required this.textColor,
    required this.fontWeight,
    required this.focusBorderColor,
    required this.onPressed,
    this.autofocus = false,
  });

  final String label;
  final Color backgroundColor;
  final Color hoverOverlayColor;
  final Color textColor;
  final FontWeight fontWeight;
  final Color focusBorderColor;
  final VoidCallback onPressed;
  final bool autofocus;

  @override
  State<_ConfirmDialogButton> createState() => _ConfirmDialogButtonState();
}

final class _ConfirmDialogButtonState extends State<_ConfirmDialogButton> {
  bool _hovered = false;
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(8);
    return Semantics(
      button: true,
      label: widget.label,
      child: FocusableActionDetector(
        autofocus: widget.autofocus,
        mouseCursor: SystemMouseCursors.click,
        onShowHoverHighlight: (v) => setState(() => _hovered = v),
        onShowFocusHighlight: (v) => setState(() => _focused = v),
        actions: <Type, Action<Intent>>{
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (_) {
              widget.onPressed();
              return null;
            },
          ),
          ButtonActivateIntent: CallbackAction<ButtonActivateIntent>(
            onInvoke: (_) {
              widget.onPressed();
              return null;
            },
          ),
        },
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onPressed,
          child: Stack(
            fit: StackFit.passthrough,
            children: [
              Positioned.fill(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: widget.backgroundColor,
                    borderRadius: radius,
                    border: _focused
                        ? Border.all(color: widget.focusBorderColor, width: 1.5)
                        : null,
                  ),
                ),
              ),
              Positioned.fill(
                child: AnimatedOpacity(
                  opacity: _hovered ? 1.0 : 0.0,
                  duration: PolyglotMotion.fast(context),
                  curve: PolyglotMotion.easeOut,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: widget.hoverOverlayColor,
                      borderRadius: radius,
                    ),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 7.5,
                ),
                child: Text(
                  widget.label,
                  style: PolyglotTypography.uiLabel(
                    widget.textColor,
                    size: 12,
                    weight: widget.fontWeight,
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

final class _SettingsFooterButton extends StatefulWidget {
  const _SettingsFooterButton({required this.onTap});
  final VoidCallback onTap;

  @override
  State<_SettingsFooterButton> createState() => _SettingsFooterButtonState();
}

final class _SettingsFooterButtonState extends State<_SettingsFooterButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final radius = BorderRadius.circular(7);
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: Stack(
          fit: StackFit.passthrough,
          children: [
            Positioned.fill(
              child: AnimatedOpacity(
                opacity: _hovered ? 1.0 : 0.0,
                duration: PolyglotMotion.fast(context),
                curve: PolyglotMotion.easeOut,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: colors.bgHover,
                    borderRadius: radius,
                  ),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10),
              child: Row(
                children: [
                  SizedBox(
                    width: 15,
                    child: Center(
                      child: Icon(
                        PolyglotIcons.settings,
                        size: 15,
                        color: _hovered
                            ? colors.textPrimary
                            : colors.textSecondary,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    context.l10n.sidebarSettings,
                    style: PolyglotTypography.uiLabel(
                      _hovered ? colors.textPrimary : colors.textSecondary,
                      size: 12.5,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
