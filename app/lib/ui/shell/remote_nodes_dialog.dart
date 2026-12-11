import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../infra/hub_protocol.dart';
import '../../l10n/l10n.dart';
import '../design/polyglot_icons.dart';
import '../design/polyglot_theme.dart';
import '../features/settings/settings_primitives.dart';

/// Selection outcome returned by [RemoteNodesDialog.show].
///
/// A `null` Future result means the user dismissed the dialog without choosing.
/// A non-null [RemoteNodeSelection] with `nodeId == null` selects the local
/// device (`This device`).
@immutable
final class RemoteNodeSelection {
  const RemoteNodeSelection({required this.nodeId});

  final String? nodeId;
}

/// Orders remote Relay nodes deterministically so the active, online, and
/// session-bearing peers always surface first even when 100+ nodes are joined.
List<HubNodeInfo> sortRemoteNodesForDisplay(
  List<HubNodeInfo> nodes, {
  String? selectedNodeId,
}) {
  if (nodes.length <= 1) return nodes;
  final copy = List<HubNodeInfo>.of(nodes);
  copy.sort((a, b) {
    final aSel = selectedNodeId != null && a.nodeId == selectedNodeId;
    final bSel = selectedNodeId != null && b.nodeId == selectedNodeId;
    if (aSel != bSel) return aSel ? -1 : 1;

    if (a.online != b.online) return a.online ? -1 : 1;

    final aBusy = a.sessions.length + a.activeSessionCount;
    final bBusy = b.sessions.length + b.activeSessionCount;
    if (aBusy != bBusy) return bBusy.compareTo(aBusy);

    return a.name.toLowerCase().compareTo(b.name.toLowerCase());
  });
  return copy;
}

/// Returns whether [node] matches all whitespace-separated [tokens] against its
/// name, platform, architecture, ID, or shared project names/paths.
bool matchesRemoteNodeTokens(HubNodeInfo node, List<String> tokens) {
  if (tokens.isEmpty) return true;
  final buf = StringBuffer()
    ..write(node.name)
    ..write(' ')
    ..write(node.platform)
    ..write(' ')
    ..write(node.arch)
    ..write(' ')
    ..write(node.nodeId);
  for (final proj in node.projects) {
    buf
      ..write(' ')
      ..write(proj.displayName)
      ..write(' ')
      ..write(proj.rootPath);
  }
  final haystack = buf.toString().toLowerCase();
  return tokens.every(haystack.contains);
}

/// Calm Aerospace tonal searchable picker for selecting among many (100+)
/// paired Relay nodes, styled consistently with `ProjectWorktreesDialog`.
final class RemoteNodesDialog extends StatefulWidget {
  const RemoteNodesDialog._({
    required this.remoteNodes,
    this.selectedNodeId,
    this.includeLocalDevice = false,
    this.onRefreshNodes,
    this.actionIcon,
    this.actionTooltipBuilder,
  });

  final List<HubNodeInfo> remoteNodes;
  final String? selectedNodeId;
  final bool includeLocalDevice;
  final Future<void> Function()? onRefreshNodes;
  final IconData? actionIcon;
  final String Function(HubNodeInfo node)? actionTooltipBuilder;

  /// Opens the searchable remote device picker modal.
  static Future<RemoteNodeSelection?> show(
    BuildContext context, {
    required List<HubNodeInfo> remoteNodes,
    String? selectedNodeId,
    bool includeLocalDevice = false,
    Future<void> Function()? onRefreshNodes,
    IconData? actionIcon,
    String Function(HubNodeInfo node)? actionTooltipBuilder,
  }) => showGeneralDialog<RemoteNodeSelection>(
    context: context,
    barrierDismissible: true,
    barrierLabel: context.l10n.commonClose,
    barrierColor: Colors.black.withValues(alpha: 0.38),
    transitionDuration: PolyglotMotion.fast(context),
    pageBuilder: (_, _, _) => RemoteNodesDialog._(
      remoteNodes: remoteNodes,
      selectedNodeId: selectedNodeId,
      includeLocalDevice: includeLocalDevice,
      onRefreshNodes: onRefreshNodes,
      actionIcon: actionIcon,
      actionTooltipBuilder: actionTooltipBuilder,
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
  State<RemoteNodesDialog> createState() => _RemoteNodesDialogState();
}

final class _RemoteNodesDialogState extends State<RemoteNodesDialog> {
  final TextEditingController _queryCtrl = TextEditingController();
  final FocusNode _queryFocus = FocusNode();
  final ScrollController _scrollController = ScrollController();

  static const double _rowExtent = 56;

  String _query = '';
  int _highlightedIndex = 0;
  bool _refreshing = false;

  @override
  void initState() {
    super.initState();
    _queryCtrl.addListener(_onQueryChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _queryFocus.requestFocus();
    });
  }

  @override
  void dispose() {
    _queryCtrl.removeListener(_onQueryChanged);
    _queryCtrl.dispose();
    _queryFocus.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _onQueryChanged() {
    final next = _queryCtrl.text;
    if (next == _query) return;
    setState(() {
      _query = next;
      _highlightedIndex = 0;
    });
  }

  List<String> _queryTokens() => _query
      .trim()
      .toLowerCase()
      .split(RegExp(r'\s+'))
      .where((t) => t.isNotEmpty)
      .toList(growable: false);

  List<HubNodeInfo> _filteredNodes(List<HubNodeInfo> sorted) {
    final tokens = _queryTokens();
    if (tokens.isEmpty) return sorted;
    return sorted
        .where((node) => matchesRemoteNodeTokens(node, tokens))
        .toList(growable: false);
  }

  bool _includeLocalRow(AppLocalizations l10n) {
    if (!widget.includeLocalDevice) return false;
    final tokens = _queryTokens();
    if (tokens.isEmpty) return true;
    final haystack = '${l10n.composerLocalDevice} local this device'
        .toLowerCase();
    return tokens.every(haystack.contains);
  }

  Future<void> _refresh() async {
    final cb = widget.onRefreshNodes;
    if (cb == null || _refreshing) return;
    setState(() => _refreshing = true);
    try {
      await cb();
    } finally {
      if (mounted) setState(() => _refreshing = false);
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

  void _selectHighlighted(bool hasLocal, List<HubNodeInfo> filtered) {
    final total = (hasLocal ? 1 : 0) + filtered.length;
    if (total <= 0) return;
    final index = _highlightedIndex.clamp(0, total - 1);
    if (hasLocal && index == 0) {
      Navigator.of(context).pop(const RemoteNodeSelection(nodeId: null));
      return;
    }
    final node = filtered[hasLocal ? index - 1 : index];
    Navigator.of(context).pop(RemoteNodeSelection(nodeId: node.nodeId));
  }

  KeyEventResult _handleSearchKeyEvent(
    FocusNode node,
    KeyEvent event,
    bool hasLocal,
    List<HubNodeInfo> filtered,
  ) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final total = (hasLocal ? 1 : 0) + filtered.length;
    if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
      _moveHighlight(1, total);
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowUp) {
      _moveHighlight(-1, total);
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.enter) {
      _selectHighlighted(hasLocal, filtered);
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.escape) {
      Navigator.of(context).pop();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final l10n = context.l10n;
    final isDark = context.isDark;
    final remoteAccent = isDark
        ? const Color(0xFF38BDF8)
        : const Color(0xFF0284C7);

    final sorted = sortRemoteNodesForDisplay(
      widget.remoteNodes,
      selectedNodeId: widget.selectedNodeId,
    );
    final onlineCount = sorted.where((n) => n.online).length;
    final filtered = _filteredNodes(sorted);
    final showLocal = _includeLocalRow(l10n);
    final totalRows = (showLocal ? 1 : 0) + filtered.length;
    final safeHighlight = totalRows == 0
        ? -1
        : _highlightedIndex.clamp(0, totalRows - 1);

    final subtitle = _query.trim().isEmpty
        ? l10n.remoteNodesDialogSubtitle(onlineCount, sorted.length)
        : l10n.remoteNodesDialogMatching(filtered.length, sorted.length);

    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.escape): () =>
            Navigator.of(context).pop(),
      },
      child: Dialog(
        key: const ValueKey<String>('remote-nodes-dialog'),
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
                  color: Colors.black.withValues(alpha: isDark ? 0.55 : 0.18),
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
                            color: remoteAccent.withValues(
                              alpha: isDark ? 0.16 : 0.11,
                            ),
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(
                              color: remoteAccent.withValues(alpha: 0.28),
                            ),
                          ),
                          child: Icon(
                            Icons.satellite_alt_rounded,
                            size: 16,
                            color: remoteAccent,
                          ),
                        ),
                        const SizedBox(width: 11),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                l10n.remoteNodesDialogTitle,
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
                                subtitle,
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
                        if (widget.onRefreshNodes != null) ...[
                          SettingsIconButton(
                            icon: PolyglotIcons.refresh,
                            tooltip: l10n.relayRefreshNodesButton,
                            onTap: _refreshing ? null : _refresh,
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
                      onKeyEvent: (node, event) => _handleSearchKeyEvent(
                        node,
                        event,
                        showLocal,
                        filtered,
                      ),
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
                                key: const ValueKey<String>(
                                  'remote-nodes-dialog-search',
                                ),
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
                                  hintText: l10n.remoteNodesSearchHint,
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
                  // Virtualized list body
                  Flexible(
                    child: totalRows == 0
                        ? Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 24,
                              vertical: 36,
                            ),
                            child: Center(
                              child: Text(
                                sorted.isEmpty
                                    ? l10n.relayNoRemoteNodes
                                    : l10n.remoteNodesNoMatches,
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
                            shrinkWrap: true,
                            itemExtent: _rowExtent,
                            padding: const EdgeInsets.fromLTRB(10, 0, 10, 12),
                            itemCount: totalRows,
                            itemBuilder: (context, index) {
                              final highlighted = index == safeHighlight;
                              if (showLocal && index == 0) {
                                final isSelected =
                                    widget.selectedNodeId == null;
                                return _RemoteDeviceRow(
                                  title: l10n.composerLocalDevice,
                                  subtitle: l10n.composerTargetDeviceTooltip,
                                  icon: Icons.laptop_mac_rounded,
                                  accent: colors.accentPrimary,
                                  isOnline: true,
                                  showOnlineDot: false,
                                  isSelected: isSelected,
                                  isHighlighted: highlighted,
                                  onHover: () {
                                    if (_highlightedIndex != index) {
                                      setState(() => _highlightedIndex = index);
                                    }
                                  },
                                  onTap: () => Navigator.of(context).pop(
                                    const RemoteNodeSelection(nodeId: null),
                                  ),
                                );
                              }
                              final node = filtered[showLocal
                                  ? index - 1
                                  : index];
                              final isSelected =
                                  widget.selectedNodeId == node.nodeId;
                              final metaParts = <String>[
                                if (node.platform.isNotEmpty) node.platform,
                                if (node.arch.isNotEmpty) node.arch,
                                if (node.projects.isNotEmpty)
                                  l10n.remoteNodesProjectsCount(
                                    node.projects.length,
                                  ),
                                if (node.sessions.isNotEmpty)
                                  l10n.remoteNodesSessionsCount(
                                    node.sessions.length,
                                  ),
                              ];
                              return _RemoteDeviceRow(
                                title: node.name,
                                subtitle: metaParts.isNotEmpty
                                    ? metaParts.join(' · ')
                                    : node.nodeId,
                                icon: Icons.satellite_alt_rounded,
                                accent: remoteAccent,
                                isOnline: node.online,
                                showOnlineDot: true,
                                isSelected: isSelected,
                                isHighlighted: highlighted,
                                trailingIcon: widget.actionIcon,
                                trailingTooltip: widget.actionTooltipBuilder
                                    ?.call(node),
                                onHover: () {
                                  if (_highlightedIndex != index) {
                                    setState(() => _highlightedIndex = index);
                                  }
                                },
                                onTap: () => Navigator.of(context).pop(
                                  RemoteNodeSelection(nodeId: node.nodeId),
                                ),
                              );
                            },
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

final class _RemoteDeviceRow extends StatelessWidget {
  const _RemoteDeviceRow({
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.accent,
    required this.isOnline,
    required this.showOnlineDot,
    required this.isSelected,
    required this.isHighlighted,
    required this.onHover,
    required this.onTap,
    this.trailingIcon,
    this.trailingTooltip,
  });

  final String title;
  final String subtitle;
  final IconData icon;
  final Color accent;
  final bool isOnline;
  final bool showOnlineDot;
  final bool isSelected;
  final bool isHighlighted;
  final VoidCallback onHover;
  final VoidCallback onTap;
  final IconData? trailingIcon;
  final String? trailingTooltip;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final bg = isHighlighted
        ? colors.bgHover.withValues(alpha: 0.72)
        : (isSelected
              ? accent.withValues(alpha: context.isDark ? 0.12 : 0.08)
              : colors.bgElevated);

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => onHover(),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Container(
          margin: const EdgeInsets.symmetric(vertical: 2),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: isSelected
                  ? accent.withValues(alpha: 0.34)
                  : colors.bgElevated,
            ),
          ),
          child: Row(
            children: [
              SizedBox(
                width: 24,
                height: 24,
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    Icon(
                      icon,
                      size: 15,
                      color: isSelected ? accent : colors.textSecondary,
                    ),
                    if (showOnlineDot)
                      Positioned(
                        right: 1,
                        bottom: 1,
                        child: Container(
                          width: 6,
                          height: 6,
                          decoration: BoxDecoration(
                            color: isOnline
                                ? colors.statusOk
                                : colors.textMuted,
                            shape: BoxShape.circle,
                            border: Border.all(
                              color: colors.bgElevated,
                              width: 1,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: PolyglotTypography.uiLabel(
                        isSelected ? accent : colors.textPrimary,
                        size: 12.5,
                        weight: isSelected ? FontWeight.w600 : FontWeight.w500,
                      ),
                    ),
                    const SizedBox(height: 1),
                    Text(
                      subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: PolyglotTypography.monoBadge(
                        colors.textMuted,
                        size: 10.5,
                        weight: FontWeight.w400,
                      ),
                    ),
                  ],
                ),
              ),
              if (isSelected)
                Padding(
                  padding: const EdgeInsets.only(left: 8),
                  child: Icon(PolyglotIcons.check, size: 15, color: accent),
                )
              else if (trailingIcon != null)
                Padding(
                  padding: const EdgeInsets.only(left: 8),
                  child: trailingTooltip != null
                      ? Tooltip(
                          message: trailingTooltip!,
                          child: Icon(
                            trailingIcon,
                            size: 15,
                            color: colors.textMuted,
                          ),
                        )
                      : Icon(trailingIcon, size: 15, color: colors.textMuted),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
