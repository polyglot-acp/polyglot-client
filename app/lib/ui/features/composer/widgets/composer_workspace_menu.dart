import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../../../infra/desktop_window.dart';
import '../../../../infra/hub_protocol.dart';
import '../../../../l10n/l10n.dart';
import '../../../../services/workspace_service.dart';
import '../../../design/polyglot_icons.dart';
import '../../../design/polyglot_theme.dart';
import '../../../shell/remote_nodes_dialog.dart';
import 'composer_menu_primitives.dart';

/// Searchable, device-aware workspace & project picker rendered inside
/// [showComposerAnchoredMenu] so users can search folders and switch between
/// this device and online remote nodes in one gesture without bloating the
/// toolbar.
final class ComposerSearchableWorkspaceMenuBody extends StatefulWidget {
  const ComposerSearchableWorkspaceMenuBody({
    super.key,
    required this.remoteNodes,
    required this.initialNodeId,
    required this.currentWorkspacePath,
    required this.recentWorkspaces,
    required this.canSwitchDevice,
    required this.onSelect,
  });

  final List<HubNodeInfo> remoteNodes;
  final String? initialNodeId;
  final String? currentWorkspacePath;
  final List<WorkspaceEntry> recentWorkspaces;
  final bool canSwitchDevice;
  final ValueChanged<({String? nodeId, String path, bool browse})> onSelect;

  @override
  State<ComposerSearchableWorkspaceMenuBody> createState() =>
      _ComposerSearchableWorkspaceMenuBodyState();
}

final class _ComposerSearchableWorkspaceMenuBodyState
    extends State<ComposerSearchableWorkspaceMenuBody> {
  static const int _kMaxInlineDeviceChips = 3;
  static const int _kMaxQuickSearchDevices = 6;
  static const double _kDeviceRowHeight = 42;

  final TextEditingController _searchController = TextEditingController();
  String? _activeNodeId;
  String _query = '';
  bool _browsingDevices = false;

  @override
  void initState() {
    super.initState();
    _activeNodeId = widget.initialNodeId;
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  HubNodeInfo? get _activeRemoteNode {
    final id = _activeNodeId;
    if (id == null || id.isEmpty) return null;
    for (final node in widget.remoteNodes) {
      if (node.nodeId == id) return node;
    }
    return null;
  }

  List<String> _queryTokens() => _query
      .trim()
      .toLowerCase()
      .split(RegExp(r'\s+'))
      .where((t) => t.isNotEmpty)
      .toList(growable: false);

  bool _matchesQuery(String name, String path) {
    final tokens = _queryTokens();
    if (tokens.isEmpty) return true;
    final haystack = '$name $path'.toLowerCase();
    return tokens.every(haystack.contains);
  }

  void _switchToDevice(String? nodeId) {
    _searchController.clear();
    setState(() {
      _activeNodeId = nodeId;
      _browsingDevices = false;
      _query = '';
    });
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final l10n = context.l10n;
    final uplinkAccent = composerDeepSpaceAccent(context);
    final sortedNodes = sortRemoteNodesForDisplay(
      widget.remoteNodes,
      selectedNodeId: _activeNodeId,
    );
    final activeNode = _activeRemoteNode;
    final isRemoteTab = activeNode != null;
    final isSameDeviceAsSelected = _activeNodeId == widget.initialNodeId;
    final isFolderless =
        isSameDeviceAsSelected &&
        (widget.currentWorkspacePath == null ||
            widget.currentWorkspacePath!.trim().isEmpty);

    final tokens = _queryTokens();
    final hasQuery = tokens.isNotEmpty;
    final matchingNodes = widget.canSwitchDevice && sortedNodes.isNotEmpty
        ? (hasQuery
              ? sortedNodes
                    .where((n) => matchesRemoteNodeTokens(n, tokens))
                    .toList(growable: false)
              : sortedNodes)
        : const <HubNodeInfo>[];
    final filteredLocal = widget.recentWorkspaces
        .where((ws) => _matchesQuery(ws.displayName, ws.path))
        .toList(growable: false);
    final filteredRemoteProjects =
        (activeNode?.projects ?? const <HubRemoteProject>[])
            .where((proj) => _matchesQuery(proj.displayName, proj.rootPath))
            .toList(growable: false);
    final useCompactDeviceBar = sortedNodes.length > _kMaxInlineDeviceChips;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Live search input (searches devices, projects, and folders)
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 2, 8, 6),
          child: Container(
            height: 30,
            padding: const EdgeInsets.symmetric(horizontal: 8),
            decoration: BoxDecoration(
              color: colors.bgSubtle,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(
                color: colors.borderSubtle.withValues(alpha: 0.7),
              ),
            ),
            child: Row(
              children: [
                Icon(PolyglotIcons.search, size: 13.5, color: colors.textMuted),
                const SizedBox(width: 6),
                Expanded(
                  child: TextField(
                    key: const ValueKey<String>('workspace-menu-search'),
                    controller: _searchController,
                    autofocus: true,
                    onChanged: (v) => setState(() => _query = v),
                    style: PolyglotTypography.uiLabel(
                      colors.textPrimary,
                      size: 12,
                    ),
                    decoration: InputDecoration(
                      isDense: true,
                      border: InputBorder.none,
                      contentPadding: EdgeInsets.zero,
                      hintText: _browsingDevices
                          ? l10n.remoteNodesSearchHint
                          : l10n.composerSearchWorkspaceHint,
                      hintStyle: PolyglotTypography.uiLabel(
                        colors.textMuted,
                        size: 12,
                        weight: FontWeight.w400,
                      ),
                    ),
                  ),
                ),
                if (_query.isNotEmpty)
                  GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () {
                      _searchController.clear();
                      setState(() => _query = '');
                    },
                    child: Padding(
                      padding: const EdgeInsets.only(left: 4),
                      child: Icon(
                        PolyglotIcons.close,
                        size: 12,
                        color: colors.textMuted,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
        // Device selector strip when remote nodes are online
        if (widget.canSwitchDevice && sortedNodes.isNotEmpty) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 0, 8, 6),
            child: useCompactDeviceBar
                ? Wrap(
                    spacing: 5,
                    runSpacing: 5,
                    children: [
                      _buildDeviceTabChip(
                        colors: colors,
                        label: l10n.composerLocalDevice,
                        icon: Icons.laptop_mac_rounded,
                        selected: !_browsingDevices && _activeNodeId == null,
                        accent: colors.accentPrimary,
                        onTap: () => setState(() {
                          _activeNodeId = null;
                          _browsingDevices = false;
                        }),
                      ),
                      if (activeNode != null)
                        _buildDeviceTabChip(
                          colors: colors,
                          label: activeNode.name,
                          icon: Icons.satellite_alt_rounded,
                          selected: !_browsingDevices,
                          accent: uplinkAccent,
                          onTap: () => setState(() => _browsingDevices = false),
                        ),
                      _buildDeviceTabChip(
                        key: const ValueKey<String>(
                          'workspace-menu-all-devices',
                        ),
                        colors: colors,
                        label: l10n.composerAllDevicesButton(
                          sortedNodes.length,
                        ),
                        icon: _browsingDevices
                            ? Icons.keyboard_arrow_up_rounded
                            : Icons.keyboard_arrow_down_rounded,
                        selected: _browsingDevices,
                        accent: uplinkAccent,
                        onTap: () => setState(
                          () => _browsingDevices = !_browsingDevices,
                        ),
                      ),
                    ],
                  )
                : SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        _buildDeviceTabChip(
                          colors: colors,
                          label: l10n.composerLocalDevice,
                          icon: Icons.laptop_mac_rounded,
                          selected: _activeNodeId == null,
                          accent: colors.accentPrimary,
                          onTap: () => setState(() => _activeNodeId = null),
                        ),
                        for (final node in sortedNodes) ...[
                          const SizedBox(width: 5),
                          _buildDeviceTabChip(
                            colors: colors,
                            label: node.name,
                            icon: Icons.satellite_alt_rounded,
                            selected: _activeNodeId == node.nodeId,
                            accent: uplinkAccent,
                            onTap: () =>
                                setState(() => _activeNodeId = node.nodeId),
                          ),
                        ],
                      ],
                    ),
                  ),
          ),
          Divider(
            height: 1,
            thickness: 1,
            color: colors.borderSubtle.withValues(alpha: 0.45),
          ),
          const SizedBox(height: 4),
        ],
        // Virtualized inline device picker when browsing 100+ devices
        if (_browsingDevices && widget.canSwitchDevice) ...[
          if (matchingNodes.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
              child: Text(
                l10n.remoteNodesNoMatches,
                style: PolyglotTypography.uiLabel(colors.textMuted, size: 11.5),
              ),
            )
          else
            SizedBox(
              height: math.min(240.0, matchingNodes.length * _kDeviceRowHeight),
              child: ListView.builder(
                padding: EdgeInsets.zero,
                itemExtent: _kDeviceRowHeight,
                itemCount: matchingNodes.length,
                itemBuilder: (context, index) => _buildDeviceSearchRow(
                  colors: colors,
                  l10n: l10n,
                  node: matchingNodes[index],
                  selected: matchingNodes[index].nodeId == _activeNodeId,
                  accent: uplinkAccent,
                  onTap: () => _switchToDevice(matchingNodes[index].nodeId),
                ),
              ),
            ),
        ] else ...[
          // Unified search: matching devices surface right above folders
          if (hasQuery && matchingNodes.isNotEmpty) ...[
            ComposerMenuSectionHeader(
              label: l10n.composerMatchingDevicesHeading,
              trailing: '${matchingNodes.length}',
            ),
            for (final node in matchingNodes.take(_kMaxQuickSearchDevices))
              _buildDeviceSearchRow(
                colors: colors,
                l10n: l10n,
                node: node,
                selected: node.nodeId == _activeNodeId,
                accent: uplinkAccent,
                onTap: () => _switchToDevice(node.nodeId),
              ),
            if (matchingNodes.length > _kMaxQuickSearchDevices)
              ComposerAnchoredMenuItem(
                onTap: () => setState(() => _browsingDevices = true),
                child: Row(
                  children: [
                    Icon(
                      Icons.satellite_alt_rounded,
                      size: 13,
                      color: uplinkAccent,
                    ),
                    const SizedBox(width: 8),
                    Text(
                      l10n.composerAllDevicesButton(matchingNodes.length),
                      style: PolyglotTypography.uiLabel(
                        uplinkAccent,
                        size: 11.5,
                        weight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Divider(
                height: 1,
                thickness: 1,
                color: colors.borderSubtle.withValues(alpha: 0.45),
              ),
            ),
          ],
          // Folderless option
          if (!hasQuery) ...[
            ComposerAnchoredMenuItem(
              selected: isFolderless,
              onTap: () => widget.onSelect((
                nodeId: _activeNodeId,
                path: '',
                browse: false,
              )),
              child: Row(
                children: [
                  Icon(
                    PolyglotIcons.folderOff,
                    size: 14,
                    color: isFolderless
                        ? (isRemoteTab ? uplinkAccent : colors.accentPrimary)
                        : colors.textMuted,
                  ),
                  const SizedBox(width: 9),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          l10n.composerNoFolder,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: PolyglotTypography.uiLabel(
                            colors.textPrimary,
                            size: 12.5,
                            weight: isFolderless
                                ? FontWeight.w600
                                : FontWeight.w400,
                          ),
                        ),
                        Text(
                          l10n.composerNoFolderSubtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: PolyglotTypography.uiLabel(
                            colors.textMuted,
                            size: 10.5,
                            weight: FontWeight.w400,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (isFolderless)
                    Padding(
                      padding: const EdgeInsets.only(left: 8),
                      child: Icon(
                        PolyglotIcons.check,
                        size: 14,
                        color: isRemoteTab
                            ? uplinkAccent
                            : colors.accentPrimary,
                      ),
                    ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Divider(
                height: 1,
                thickness: 1,
                color: colors.borderSubtle.withValues(alpha: 0.45),
              ),
            ),
          ],
          // Local workspaces OR Remote projects
          if (!isRemoteTab) ...[
            if (filteredLocal.isNotEmpty) ...[
              ComposerMenuSectionHeader(label: l10n.composerRecentWorkspaces),
              for (final ws in filteredLocal)
                _buildFolderRow(
                  colors: colors,
                  displayName: ws.displayName,
                  fullPath: ws.path,
                  isSelected:
                      isSameDeviceAsSelected &&
                      _samePath(ws.path, widget.currentWorkspacePath),
                  selectedAccent: colors.accentPrimary,
                  onTap: () => widget.onSelect((
                    nodeId: null,
                    path: ws.path,
                    browse: false,
                  )),
                ),
            ] else if (hasQuery && matchingNodes.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 10,
                ),
                child: Text(
                  l10n.composerNoMatchingWorkspaces,
                  style: PolyglotTypography.uiLabel(
                    colors.textMuted,
                    size: 11.5,
                  ),
                ),
              ),
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Divider(
                height: 1,
                thickness: 1,
                color: colors.borderSubtle.withValues(alpha: 0.45),
              ),
            ),
            ComposerAnchoredMenuItem(
              onTap: () =>
                  widget.onSelect((nodeId: null, path: '', browse: true)),
              child: Row(
                children: [
                  Icon(
                    PolyglotIcons.newSession,
                    size: 14,
                    color: colors.textSecondary,
                  ),
                  const SizedBox(width: 9),
                  Text(
                    l10n.composerOpenAnotherFolder,
                    style: PolyglotTypography.uiLabel(
                      colors.textPrimary,
                      size: 12.5,
                    ),
                  ),
                ],
              ),
            ),
          ] else ...[
            ComposerMenuSectionHeader(
              label: l10n.composerRemoteProjectsHeading,
              trailing: activeNode.name,
            ),
            if (filteredRemoteProjects.isNotEmpty)
              for (final proj in filteredRemoteProjects)
                _buildFolderRow(
                  colors: colors,
                  displayName: proj.displayName,
                  fullPath: proj.rootPath,
                  isSelected:
                      isSameDeviceAsSelected &&
                      _samePath(proj.rootPath, widget.currentWorkspacePath),
                  selectedAccent: uplinkAccent,
                  onTap: () => widget.onSelect((
                    nodeId: activeNode.nodeId,
                    path: proj.rootPath,
                    browse: false,
                  )),
                )
            else if (!hasQuery || matchingNodes.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 10,
                ),
                child: Text(
                  hasQuery
                      ? l10n.composerNoMatchingWorkspaces
                      : l10n.composerRemoteNoProjects,
                  style: PolyglotTypography.uiLabel(
                    colors.textMuted,
                    size: 11.5,
                  ),
                ),
              ),
          ],
        ],
      ],
    );
  }

  Widget _buildDeviceSearchRow({
    required PolyglotColors colors,
    required AppLocalizations l10n,
    required HubNodeInfo node,
    required bool selected,
    required Color accent,
    required VoidCallback onTap,
  }) {
    final meta = <String>[
      if (node.platform.isNotEmpty) node.platform,
      if (node.projects.isNotEmpty)
        l10n.remoteNodesProjectsCount(node.projects.length),
    ];
    return ComposerAnchoredMenuItem(
      selected: selected,
      onTap: onTap,
      child: Row(
        children: [
          Container(
            width: 6,
            height: 6,
            decoration: BoxDecoration(
              color: node.online ? colors.statusOk : colors.textMuted,
              shape: BoxShape.circle,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  node.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: PolyglotTypography.uiLabel(
                    selected ? accent : colors.textPrimary,
                    size: 12,
                    weight: selected ? FontWeight.w600 : FontWeight.w500,
                  ),
                ),
                if (meta.isNotEmpty)
                  Text(
                    meta.join(' · '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: PolyglotTypography.monoBadge(
                      colors.textMuted,
                      size: 9.5,
                      weight: FontWeight.w400,
                    ),
                  ),
              ],
            ),
          ),
          if (selected)
            Padding(
              padding: const EdgeInsets.only(left: 6),
              child: Icon(PolyglotIcons.check, size: 13.5, color: accent),
            ),
        ],
      ),
    );
  }

  Widget _buildDeviceTabChip({
    Key? key,
    required PolyglotColors colors,
    required String label,
    required IconData icon,
    required bool selected,
    required Color accent,
    required VoidCallback onTap,
  }) => MouseRegion(
    key: key,
    cursor: SystemMouseCursors.click,
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          color: selected
              ? accent.withValues(alpha: context.isDark ? 0.18 : 0.12)
              : colors.bgSubtle,
          borderRadius: BorderRadius.circular(6),
          border: Border.all(
            color: selected
                ? accent.withValues(alpha: 0.42)
                : colors.borderSubtle.withValues(alpha: 0.5),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 11.5, color: selected ? accent : colors.textMuted),
            const SizedBox(width: 5),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 110),
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: PolyglotTypography.uiLabel(
                  selected ? accent : colors.textSecondary,
                  size: 11,
                  weight: selected ? FontWeight.w600 : FontWeight.w500,
                ),
              ),
            ),
          ],
        ),
      ),
    ),
  );

  Widget _buildFolderRow({
    required PolyglotColors colors,
    required String displayName,
    required String fullPath,
    required bool isSelected,
    required Color selectedAccent,
    required VoidCallback onTap,
  }) => ComposerAnchoredMenuItem(
    selected: isSelected,
    onTap: onTap,
    child: Row(
      children: [
        Icon(
          PolyglotIcons.folder,
          size: 14,
          color: isSelected ? selectedAccent : colors.accentSecondary,
        ),
        const SizedBox(width: 9),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                displayName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: PolyglotTypography.uiLabel(
                  colors.textPrimary,
                  size: 12.5,
                  weight: isSelected ? FontWeight.w600 : FontWeight.w400,
                ),
              ),
              Text(
                fullPath,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: PolyglotTypography.mono(colors.textMuted, size: 10),
              ),
            ],
          ),
        ),
        if (isSelected)
          Padding(
            padding: const EdgeInsets.only(left: 8),
            child: Icon(PolyglotIcons.check, size: 14, color: selectedAccent),
          ),
      ],
    ),
  );

  static bool _samePath(String a, String? b) {
    if (b == null || b.isEmpty) return false;
    final ctx = DesktopWindow.pathContextFor(a, workspacePath: b);
    final na = ctx.normalize(a);
    final nb = ctx.normalize(b);
    return DesktopWindow.isWindowsStylePath(na)
        ? na.toLowerCase() == nb.toLowerCase()
        : na == nb;
  }
}
