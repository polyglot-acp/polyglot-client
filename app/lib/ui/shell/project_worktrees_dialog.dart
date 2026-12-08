import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../../infra/git_worktree_inspector.dart';
import '../../l10n/l10n.dart';
import '../../services/app_settings.dart';
import '../../services/workspace_service.dart';
import '../design/polyglot_icons.dart';
import '../design/polyglot_theme.dart';
import '../features/settings/settings_primitives.dart';

/// Calm Aerospace tonal searchable picker for all workspaces / Git worktrees
/// belonging to a [ProjectRecord].
///
/// Returns the selected workspace path, or `null` if cancelled.
final class ProjectWorktreesDialog extends StatefulWidget {
  const ProjectWorktreesDialog._({
    required this.project,
    required this.workspaceService,
    required this.sessionCountsByPath,
  });

  final ProjectRecord project;
  final WorkspaceService workspaceService;
  final Map<String, int> sessionCountsByPath;

  /// Opens the searchable worktree picker modal for [project].
  static Future<String?> show(
    BuildContext context, {
    required ProjectRecord project,
    required WorkspaceService workspaceService,
    Map<String, int> sessionCountsByPath = const <String, int>{},
  }) => showGeneralDialog<String>(
    context: context,
    barrierDismissible: true,
    barrierLabel: context.l10n.commonClose,
    barrierColor: Colors.black.withValues(alpha: 0.38),
    transitionDuration: PolyglotMotion.fast(context),
    pageBuilder: (_, _, _) => ProjectWorktreesDialog._(
      project: project,
      workspaceService: workspaceService,
      sessionCountsByPath: sessionCountsByPath,
    ),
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

  @override
  State<ProjectWorktreesDialog> createState() => _ProjectWorktreesDialogState();
}

final class _ProjectWorktreesDialogState extends State<ProjectWorktreesDialog> {
  final TextEditingController _queryCtrl = TextEditingController();
  final FocusNode _queryFocus = FocusNode();
  final ScrollController _scrollController = ScrollController();

  static const double _rowExtent = 54;

  String _query = '';
  int _highlightedIndex = 0;
  bool _refreshing = false;

  @override
  void initState() {
    super.initState();
    widget.workspaceService.addListener(_onWorkspaceServiceChanged);
    _queryCtrl.addListener(_onQueryChanged);
    if (widget.project.isGitRepo) {
      unawaited(_refreshWorktrees());
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _queryFocus.requestFocus();
    });
  }

  @override
  void dispose() {
    widget.workspaceService.removeListener(_onWorkspaceServiceChanged);
    _queryCtrl.removeListener(_onQueryChanged);
    _queryCtrl.dispose();
    _queryFocus.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _onWorkspaceServiceChanged() {
    if (mounted) setState(() {});
  }

  void _onQueryChanged() {
    final next = _queryCtrl.text;
    if (next == _query) return;
    setState(() {
      _query = next;
      _highlightedIndex = 0;
    });
  }

  List<GitWorktreeEntry> _allWorkspaces() =>
      widget.workspaceService.workspacesForProject(widget.project.id);

  List<GitWorktreeEntry> _filteredWorkspaces(List<GitWorktreeEntry> all) {
    final tokens = _query
        .trim()
        .toLowerCase()
        .split(RegExp(r'\s+'))
        .where((t) => t.isNotEmpty)
        .toList(growable: false);
    if (tokens.isEmpty) return all;
    return all
        .where((ws) {
          final haystack =
              '${ws.displayLabel} ${ws.branch ?? ''} ${p.basename(ws.path)} ${ws.path}'
                  .toLowerCase();
          return tokens.every(haystack.contains);
        })
        .toList(growable: false);
  }

  Future<void> _refreshWorktrees() async {
    if (_refreshing) return;
    setState(() => _refreshing = true);
    try {
      await widget.workspaceService.refreshProjectWorktrees(widget.project.id);
    } finally {
      if (mounted) {
        setState(() => _refreshing = false);
      }
    }
  }

  void _moveHighlight(int delta, int itemCount) {
    if (itemCount <= 0) return;
    final next = (_highlightedIndex + delta).clamp(0, itemCount - 1);
    if (next == _highlightedIndex) return;
    setState(() => _highlightedIndex = next);
    _ensureVisible(next);
  }

  void _ensureVisible(int index) {
    if (!_scrollController.hasClients) return;
    final targetTop = index * _rowExtent;
    final targetBottom = targetTop + _rowExtent;
    final offset = _scrollController.offset;
    final viewport = _scrollController.position.viewportDimension;
    if (targetTop < offset) {
      _scrollController.jumpTo(targetTop);
    } else if (targetBottom > offset + viewport) {
      _scrollController.jumpTo(targetBottom - viewport);
    }
  }

  void _selectHighlighted(List<GitWorktreeEntry> filtered) {
    if (filtered.isEmpty) return;
    final index = _highlightedIndex.clamp(0, filtered.length - 1);
    Navigator.of(context).pop(filtered[index].path);
  }

  KeyEventResult _handleSearchKeyEvent(
    FocusNode node,
    KeyEvent event,
    List<GitWorktreeEntry> filtered,
  ) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
      _moveHighlight(1, filtered.length);
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowUp) {
      _moveHighlight(-1, filtered.length);
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.enter) {
      _selectHighlighted(filtered);
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.escape) {
      Navigator.of(context).pop();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  int _sessionCountFor(String path) {
    for (final entry in widget.sessionCountsByPath.entries) {
      if (WorkspaceService.samePath(entry.key, path)) {
        return entry.value;
      }
    }
    return 0;
  }

  static String _shortenPath(String rawPath) {
    final home = Platform.environment['HOME'];
    if (home != null && home.isNotEmpty && rawPath.startsWith('$home/')) {
      return '~${rawPath.substring(home.length)}';
    }
    return rawPath;
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final l10n = context.l10n;
    final all = _allWorkspaces();
    final filtered = _filteredWorkspaces(all);
    final safeHighlight = filtered.isEmpty
        ? -1
        : _highlightedIndex.clamp(0, filtered.length - 1);
    final countLabel = _query.trim().isEmpty
        ? (all.length == 1
              ? l10n.worktreesCountOne(all.length)
              : l10n.worktreesCountMany(all.length))
        : l10n.worktreesCountMatching(filtered.length, all.length);

    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.escape): () =>
            Navigator.of(context).pop(),
      },
      child: Dialog(
        backgroundColor: Colors.transparent,
        elevation: 0,
        shadowColor: Colors.transparent,
        insetPadding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 540, maxHeight: 560),
          child: Container(
            decoration: BoxDecoration(
              color: colors.bgElevated,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: colors.borderStrong.withValues(alpha: 0.72),
              ),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(
                    alpha: context.isDark ? 0.55 : 0.18,
                  ),
                  blurRadius: 34,
                  offset: const Offset(0, 14),
                ),
              ],
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(14),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // Header
                  Padding(
                    padding: const EdgeInsets.fromLTRB(18, 16, 14, 12),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        Container(
                          width: 32,
                          height: 32,
                          decoration: BoxDecoration(
                            color: colors.bgAccentSubtle,
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(
                              color: colors.accentPrimary.withValues(
                                alpha: 0.25,
                              ),
                            ),
                          ),
                          child: Icon(
                            Icons.call_split_rounded,
                            size: 16,
                            color: colors.accentPrimary,
                          ),
                        ),
                        const SizedBox(width: 11),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                l10n.worktreesDialogTitle(
                                  widget.project.displayName,
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: PolyglotTypography.uiLabel(
                                  colors.textPrimary,
                                  size: 14,
                                  weight: FontWeight.w600,
                                ),
                              ),
                              const SizedBox(height: 1),
                              Text(
                                l10n.worktreesDialogSubtitle(countLabel),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: PolyglotTypography.uiLabel(
                                  colors.textMuted,
                                  size: 11.5,
                                  weight: FontWeight.w400,
                                ),
                              ),
                            ],
                          ),
                        ),
                        if (widget.project.isGitRepo) ...[
                          SettingsIconButton(
                            icon: PolyglotIcons.refresh,
                            tooltip: l10n.sidebarRefreshWorktrees,
                            onTap: _refreshing ? null : _refreshWorktrees,
                          ),
                          const SizedBox(width: 4),
                        ],
                        SettingsIconButton(
                          icon: PolyglotIcons.close,
                          tooltip: l10n.commonClose,
                          onTap: () => Navigator.of(context).pop(),
                        ),
                      ],
                    ),
                  ),
                  Divider(
                    height: 1,
                    color: colors.borderSubtle.withValues(alpha: 0.7),
                  ),
                  // Search input
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 10),
                    child: Focus(
                      onKeyEvent: (node, event) =>
                          _handleSearchKeyEvent(node, event, filtered),
                      child: Container(
                        height: 36,
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                        decoration: BoxDecoration(
                          color: colors.bgCanvas,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(
                            color: colors.borderSubtle.withValues(alpha: 0.9),
                          ),
                        ),
                        child: Row(
                          children: [
                            Icon(
                              PolyglotIcons.search,
                              size: 14,
                              color: colors.textMuted,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: TextField(
                                controller: _queryCtrl,
                                focusNode: _queryFocus,
                                style: PolyglotTypography.uiLabel(
                                  colors.textPrimary,
                                  size: 12.5,
                                  weight: FontWeight.w400,
                                ),
                                decoration: InputDecoration(
                                  isDense: true,
                                  border: InputBorder.none,
                                  contentPadding: EdgeInsets.zero,
                                  hintText: l10n.worktreesSearchHint,
                                  hintStyle: PolyglotTypography.uiLabel(
                                    colors.textMuted,
                                    size: 12.5,
                                    weight: FontWeight.w400,
                                  ),
                                ),
                              ),
                            ),
                            if (_query.isNotEmpty)
                              MouseRegion(
                                cursor: SystemMouseCursors.click,
                                child: GestureDetector(
                                  onTap: () => _queryCtrl.clear(),
                                  child: Padding(
                                    padding: const EdgeInsets.all(2),
                                    child: Icon(
                                      PolyglotIcons.close,
                                      size: 13,
                                      color: colors.textMuted,
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  // List body
                  Flexible(
                    child: filtered.isEmpty
                        ? Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 24,
                              vertical: 36,
                            ),
                            child: Center(
                              child: Text(
                                all.isEmpty
                                    ? l10n.worktreesEmptyNone
                                    : l10n.worktreesEmptyNoMatch(_query.trim()),
                                textAlign: TextAlign.center,
                                style: PolyglotTypography.uiLabel(
                                  colors.textMuted,
                                  size: 12.5,
                                  weight: FontWeight.w400,
                                ),
                              ),
                            ),
                          )
                        : ListView.builder(
                            controller: _scrollController,
                            padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
                            itemExtent: _rowExtent,
                            itemCount: filtered.length,
                            itemBuilder: (context, index) {
                              final ws = filtered[index];
                              final isRoot = WorkspaceService.samePath(
                                ws.path,
                                widget.project.rootPath,
                              );
                              final activePath =
                                  widget.workspaceService.activeWorkspacePath;
                              final isActive =
                                  activePath != null &&
                                  WorkspaceService.samePath(
                                    ws.path,
                                    activePath,
                                  );
                              return _WorktreeOptionRow(
                                entry: ws,
                                shortPath: _shortenPath(ws.path),
                                isRoot: isRoot,
                                isActive: isActive,
                                isHighlighted: index == safeHighlight,
                                sessionCount: _sessionCountFor(ws.path),
                                onHover: () {
                                  if (_highlightedIndex != index) {
                                    setState(() => _highlightedIndex = index);
                                  }
                                },
                                onTap: () => Navigator.of(context).pop(ws.path),
                              );
                            },
                          ),
                  ),
                  // Footer
                  Divider(
                    height: 1,
                    color: colors.borderSubtle.withValues(alpha: 0.7),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 10, 14, 10),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            l10n.worktreesFooterHint,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: PolyglotTypography.mono(
                              colors.textMuted,
                              size: 10.5,
                            ),
                          ),
                        ),
                        const SizedBox(width: 12),
                        SettingsButton(
                          label: l10n.commonClose,
                          variant: SettingsButtonVariant.quiet,
                          onTap: () => Navigator.of(context).pop(),
                        ),
                      ],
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

final class _WorktreeOptionRow extends StatelessWidget {
  const _WorktreeOptionRow({
    required this.entry,
    required this.shortPath,
    required this.isRoot,
    required this.isActive,
    required this.isHighlighted,
    required this.sessionCount,
    required this.onHover,
    required this.onTap,
  });

  final GitWorktreeEntry entry;
  final String shortPath;
  final bool isRoot;
  final bool isActive;
  final bool isHighlighted;
  final int sessionCount;
  final VoidCallback onHover;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final l10n = context.l10n;
    final radius = BorderRadius.circular(8);

    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => onHover(),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: Stack(
            fit: StackFit.expand,
            children: [
              if (isActive)
                DecoratedBox(
                  decoration: BoxDecoration(
                    color: colors.bgAccentSubtle.withValues(alpha: 0.45),
                    borderRadius: radius,
                  ),
                ),
              AnimatedOpacity(
                opacity: isHighlighted ? 1.0 : 0.0,
                duration: PolyglotMotion.fast(context),
                curve: PolyglotMotion.easeOut,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: colors.bgHover,
                    borderRadius: radius,
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 6,
                ),
                child: Row(
                  children: [
                    Icon(
                      entry.kind == WorkspaceKind.main
                          ? PolyglotIcons.folder
                          : Icons.call_split_rounded,
                      size: 14,
                      color: entry.kind == WorkspaceKind.main
                          ? colors.accentPrimary
                          : colors.accentSecondary,
                    ),
                    const SizedBox(width: 9),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Row(
                            children: [
                              Flexible(
                                child: Text(
                                  entry.displayLabel,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: PolyglotTypography.uiLabel(
                                    colors.textPrimary,
                                    size: 12.5,
                                    weight: FontWeight.w500,
                                  ),
                                ),
                              ),
                              if (entry.kind == WorkspaceKind.main) ...[
                                const SizedBox(width: 6),
                                _MiniBadge(
                                  label: l10n.worktreesBadgeMain,
                                  bg: colors.bgAccentSubtle,
                                  fg: colors.accentPrimary,
                                ),
                              ] else if (isRoot) ...[
                                const SizedBox(width: 6),
                                _MiniBadge(
                                  label: l10n.worktreesBadgeRoot,
                                  bg: colors.bgSubtle,
                                  fg: colors.textSecondary,
                                ),
                              ],
                              if (entry.isDetached) ...[
                                const SizedBox(width: 6),
                                _MiniBadge(
                                  label: l10n.worktreesBadgeDetached,
                                  bg: colors.bgSubtle,
                                  fg: colors.textMuted,
                                ),
                              ],
                            ],
                          ),
                          const SizedBox(height: 1),
                          Text(
                            shortPath,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: PolyglotTypography.mono(
                              colors.textMuted,
                              size: 10.5,
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (sessionCount > 0) ...[
                      const SizedBox(width: 8),
                      _MiniBadge(
                        label: '$sessionCount',
                        bg: colors.bgSubtle,
                        fg: colors.textMuted,
                      ),
                    ],
                    const SizedBox(width: 6),
                    Icon(
                      PolyglotIcons.newSession,
                      size: 13.5,
                      color: isHighlighted
                          ? colors.accentPrimary
                          : colors.textMuted.withValues(alpha: 0.65),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

final class _MiniBadge extends StatelessWidget {
  const _MiniBadge({required this.label, required this.bg, required this.fg});

  final String label;
  final Color bg;
  final Color fg;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
    decoration: BoxDecoration(
      color: bg,
      borderRadius: BorderRadius.circular(4),
    ),
    child: Text(
      label,
      style: PolyglotTypography.monoBadge(fg, size: 9, weight: FontWeight.w500),
    ),
  );
}
