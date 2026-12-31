import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../../../infra/desktop_window.dart';
import '../../../infra/file_preview_loader.dart';
import '../../../infra/safe_uri.dart';
import '../../../services/app_settings.dart';
import '../../../session/transcript_models.dart';
import '../../design/file_icon_theme.dart';
import '../../design/polyglot_icons.dart';
import '../../design/polyglot_theme.dart';
import '../../design/primitives.dart';
import '../preview/file_preview_pane.dart';
import '../preview/plugins/code_diff_preview_plugin.dart';
import '../preview/plugins/image_media_preview_plugin.dart';
import '../preview/preview_plugin.dart';

/// Unified **Review & Preview** workspace inside the right Context Panel.
///
/// Hosts deduplicated session diff tabs alongside user-opened `file://` links,
/// images, SVGs, and Changes previews inside a single tabbed [FilePreviewPane]
/// with full tab management (close, middle-click close, inline tab finder,
/// bulk actions, live deletion status, and automatic reopen on new agent edits).
final class ReviewTab extends StatefulWidget {
  const ReviewTab({
    super.key,
    required this.diffs,
    required this.workspacePath,
    this.previewRequest,
    this.previewRequestRevision = 0,
    this.focusedToolCallId,
    this.focusRevision = 0,
    this.externalRefreshToken = 0,
    this.onOpenFileLink,
    this.onOpenImageLightbox,
    this.settings,
    this.remoteFileReader,
    this.remoteFileWriter,
    this.remoteNodeId,
    this.remoteNodeName,
  });

  final List<SessionDiffEntry> diffs;
  final String? workspacePath;
  final FilePreviewRequest? previewRequest;
  final int previewRequestRevision;
  final String? focusedToolCallId;
  final int focusRevision;
  final int externalRefreshToken;
  final ValueChanged<FileLinkTarget>? onOpenFileLink;
  final void Function(String pathOrUrl, {Uint8List? bytes, String? displayName})?
  onOpenImageLightbox;
  final AppSettings? settings;
  final RemoteFilePreviewReader? remoteFileReader;
  final RemoteFilePreviewWriter? remoteFileWriter;
  final String? remoteNodeId;
  final String? remoteNodeName;

  @override
  State<ReviewTab> createState() => _ReviewTabState();
}

final class _ReviewTabState extends State<ReviewTab> {
  final List<FilePreviewRequest> _openedPreviewTabs = <FilePreviewRequest>[];
  final Set<String> _closedTabKeys = <String>{};
  final Map<String, ({int editCount, String toolCallId, bool isDeleted})>
  _closedDiffSignatures =
      <String, ({int editCount, String toolCallId, bool isDeleted})>{};
  final Map<String, bool> _diffModeByKey = <String, bool>{};
  final Map<String, GlobalKey> _tabItemKeys = <String, GlobalKey>{};

  final ScrollController _tabScrollController = ScrollController();
  final GlobalKey _tabActionsButtonKey = GlobalKey();
  final TextEditingController _findController = TextEditingController();
  final FocusNode _findFocusNode = FocusNode(debugLabel: 'review-tab-finder');

  String? _activeTabKey;
  bool _showFindBar = false;
  String _findQuery = '';

  String _tabKey(
    String rawPath, {
    String? workspacePath,
    String? remoteNodeId,
  }) {
    final trimmed = rawPath.trim();
    if (PolyglotImageCodec.isDataUri(trimmed) ||
        PolyglotImageCodec.isRemoteUrl(trimmed)) {
      return trimmed;
    }
    final ws = workspacePath ?? widget.workspacePath;
    final effectiveNodeId = remoteNodeId ?? widget.remoteNodeId;
    final resolved = DesktopWindow.resolveLocalPath(trimmed, workspacePath: ws);
    if (effectiveNodeId != null && effectiveNodeId.isNotEmpty) {
      final isWin = DesktopWindow.isWindowsStylePath(resolved);
      final normalized = isWin ? resolved.toLowerCase() : resolved;
      return 'remote::$effectiveNodeId::$normalized';
    }
    return canonicalFileKey(resolved);
  }

  @override
  void initState() {
    super.initState();
    final initialPreview = widget.previewRequest;
    String? initialPreviewKey;
    if (initialPreview != null) {
      initialPreviewKey = _upsertPreviewTab(initialPreview);
      _diffModeByKey[initialPreviewKey] = initialPreview.initialDiffMode;
    }

    String? focusedDiffKey;
    if (widget.focusedToolCallId != null) {
      final matched = _findDiffByToolCallId(widget.focusedToolCallId!);
      if (matched != null) {
        focusedDiffKey = _tabKey(matched.path);
        _diffModeByKey[focusedDiffKey] = true;
      }
    }

    if (focusedDiffKey != null &&
        (initialPreviewKey == null ||
            widget.focusRevision > widget.previewRequestRevision)) {
      _activeTabKey = focusedDiffKey;
    } else if (initialPreviewKey != null) {
      _activeTabKey = initialPreviewKey;
    } else if (widget.diffs.isNotEmpty) {
      final newestKey = _tabKey(widget.diffs.last.path);
      _activeTabKey = newestKey;
      _diffModeByKey.putIfAbsent(newestKey, () => true);
    }
  }

  @override
  void didUpdateWidget(covariant ReviewTab oldWidget) {
    super.didUpdateWidget(oldWidget);

    // Auto-reopen any previously closed session-diff file when the agent
    // modifies or deletes/recreates it again.
    for (final diff in widget.diffs) {
      final key = _tabKey(diff.path);
      final closedSig = _closedDiffSignatures[key];
      if (closedSig != null &&
          (diff.editCount > closedSig.editCount ||
              diff.toolCallId != closedSig.toolCallId ||
              diff.isDeleted != closedSig.isDeleted)) {
        _closedTabKeys.remove(key);
        _closedDiffSignatures.remove(key);
        _diffModeByKey.putIfAbsent(key, () => true);
      }
    }

    final focusChanged =
        widget.focusedToolCallId != null &&
        (widget.focusedToolCallId != oldWidget.focusedToolCallId ||
            widget.focusRevision != oldWidget.focusRevision);
    if (focusChanged) {
      final matched = _findDiffByToolCallId(widget.focusedToolCallId!);
      if (matched != null) {
        final key = _tabKey(matched.path);
        _closedTabKeys.remove(key);
        _closedDiffSignatures.remove(key);
        _activeTabKey = key;
        _diffModeByKey[key] = true;
        _scrollTabIntoView(key);
      }
    }

    final previewChanged =
        widget.previewRequest != null &&
        (widget.previewRequest != oldWidget.previewRequest ||
            widget.previewRequestRevision != oldWidget.previewRequestRevision);
    if (previewChanged) {
      final req = widget.previewRequest!;
      final key = _upsertPreviewTab(req);
      _closedTabKeys.remove(key);
      _closedDiffSignatures.remove(key);
      _activeTabKey = key;
      _diffModeByKey[key] = req.initialDiffMode;
      _scrollTabIntoView(key);
    }
  }

  @override
  void dispose() {
    _tabScrollController.dispose();
    _findController.dispose();
    _findFocusNode.dispose();
    super.dispose();
  }

  SessionDiffEntry? _findDiffByToolCallId(String toolCallId) {
    for (var i = widget.diffs.length - 1; i >= 0; i--) {
      if (widget.diffs[i].toolCallId == toolCallId) {
        return widget.diffs[i];
      }
    }
    return null;
  }

  String _upsertPreviewTab(FilePreviewRequest req) {
    final key = _tabKey(
      req.path,
      workspacePath: req.workspacePath,
      remoteNodeId: req.remoteNodeId,
    );
    final existingIdx = _openedPreviewTabs.indexWhere(
      (item) =>
          _tabKey(
            item.path,
            workspacePath: item.workspacePath,
            remoteNodeId: item.remoteNodeId,
          ) ==
          key,
    );
    if (existingIdx >= 0) {
      _openedPreviewTabs[existingIdx] = req;
    } else {
      _openedPreviewTabs.insert(0, req);
    }
    return key;
  }

  void _openLocalPreviewRequest(FilePreviewRequest req) {
    final key = _upsertPreviewTab(req);
    setState(() {
      _closedTabKeys.remove(key);
      _closedDiffSignatures.remove(key);
      _activeTabKey = key;
      _diffModeByKey[key] = req.initialDiffMode;
    });
    _scrollTabIntoView(key);
  }

  void _scrollTabIntoView(String key) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final tabCtx = _tabItemKeys[key]?.currentContext;
      if (tabCtx != null) {
        unawaited(
          Scrollable.ensureVisible(
            tabCtx,
            duration: PolyglotMotion.fast(context),
            curve: PolyglotMotion.easeOut,
            alignment: 0.35,
          ),
        );
      }
    });
  }

  ({
    List<_UnifiedReviewTab> openTabs,
    List<({String key, SessionDiffEntry diff})> closedDiffs,
  })
  _computeTabs() {
    // Deduplicate diffs newest-first by canonical key.
    final dedupDiffs = <({String key, SessionDiffEntry diff})>[];
    final diffKeys = <String>{};
    for (var i = widget.diffs.length - 1; i >= 0; i--) {
      final diff = widget.diffs[i];
      final key = _tabKey(diff.path);
      if (key.isEmpty || !diffKeys.add(key)) continue;
      dedupDiffs.add((key: key, diff: diff));
    }

    // Index opened preview requests by canonical key.
    final previewByKey = <String, FilePreviewRequest>{};
    final purePreviewEntries = <({String key, FilePreviewRequest preview})>[];
    final seenPreviewKeys = <String>{};
    for (final req in _openedPreviewTabs) {
      final key = _tabKey(
        req.path,
        workspacePath: req.workspacePath,
        remoteNodeId: req.remoteNodeId,
      );
      if (key.isEmpty || !seenPreviewKeys.add(key)) continue;
      previewByKey[key] = req;
      if (!diffKeys.contains(key) && !_closedTabKeys.contains(key)) {
        purePreviewEntries.add((key: key, preview: req));
      }
    }

    final openTabs = <_UnifiedReviewTab>[];
    final closedDiffs = <({String key, SessionDiffEntry diff})>[];

    // Show pure preview tabs first so newly clicked links/images are
    // immediately visible at narrow widths (280px), followed by unified
    // session diff tabs newest-first.
    for (final item in purePreviewEntries) {
      openTabs.add(
        _UnifiedReviewTab(
          key: item.key,
          preview: item.preview,
          workspacePath: widget.workspacePath,
        ),
      );
    }

    for (final entry in dedupDiffs) {
      if (_closedTabKeys.contains(entry.key)) {
        closedDiffs.add(entry);
      } else {
        openTabs.add(
          _UnifiedReviewTab(
            key: entry.key,
            diff: entry.diff,
            preview: previewByKey[entry.key],
            workspacePath: widget.workspacePath,
          ),
        );
      }
    }

    return (openTabs: openTabs, closedDiffs: closedDiffs);
  }

  _UnifiedReviewTab? _resolveActiveTab(List<_UnifiedReviewTab> openTabs) {
    if (openTabs.isEmpty) return null;
    if (_activeTabKey != null) {
      for (final tab in openTabs) {
        if (tab.key == _activeTabKey) return tab;
      }
    }
    return openTabs.first;
  }

  FilePreviewRequest _buildPreviewRequest(_UnifiedReviewTab tab) {
    final diff = tab.diff;
    final preview = tab.preview;
    if (diff != null) {
      final ws = preview?.workspacePath ?? widget.workspacePath;
      final wantDiffMode = _diffModeByKey[tab.key] ?? true;
      final rawPath = preview?.path ?? diff.path;
      final effectiveRemoteNodeId =
          preview?.remoteNodeId ?? widget.remoteNodeId;
      final isRemote =
          effectiveRemoteNodeId != null && effectiveRemoteNodeId.isNotEmpty;
      final resolvedPath =
          isRemote ||
              PolyglotImageCodec.isDataUri(rawPath) ||
              PolyglotImageCodec.isRemoteUrl(rawPath)
          ? rawPath
          : DesktopWindow.resolveLocalPath(rawPath, workspacePath: ws);
      return FilePreviewRequest(
        path: resolvedPath,
        workspacePath: ws,
        startLine: preview?.startLine,
        endLine: preview?.endLine,
        preferredPluginId: wantDiffMode
            ? CodeDiffPreviewPlugin.pluginId
            : preview?.preferredPluginId,
        initialDiffMode: wantDiffMode,
        inlineText: diff.isPending
            ? diff.newText
            : (diff.isDeleted ? '' : null),
        diffOldText: diff.oldText,
        inlineBytes: preview?.inlineBytes,
        mimeType: preview?.mimeType,
        remoteNodeId: effectiveRemoteNodeId,
        remoteNodeName: preview?.remoteNodeName ?? widget.remoteNodeName,
        isPendingReview: diff.isPending,
        addedLines: diff.addedLines,
        removedLines: diff.removedLines,
        displayNameOverride: preview?.displayNameOverride,
      );
    }
    return preview!;
  }

  void _selectTab(String key) {
    setState(() => _activeTabKey = key);
    _scrollTabIntoView(key);
  }

  void _recordClosedTab(_UnifiedReviewTab tab) {
    _closedTabKeys.add(tab.key);
    _tabItemKeys.remove(tab.key);
    if (tab.diff != null) {
      _closedDiffSignatures[tab.key] = (
        editCount: tab.diff!.editCount,
        toolCallId: tab.diff!.toolCallId,
        isDeleted: tab.diff!.isDeleted,
      );
    }
    _openedPreviewTabs.removeWhere(
      (req) =>
          _tabKey(
            req.path,
            workspacePath: req.workspacePath,
            remoteNodeId: req.remoteNodeId,
          ) ==
          tab.key,
    );
  }

  void _closeTab(_UnifiedReviewTab tab, List<_UnifiedReviewTab> openTabs) {
    final closingIdx = openTabs.indexWhere((t) => t.key == tab.key);
    final isClosingActive =
        _activeTabKey == tab.key ||
        (_activeTabKey == null && closingIdx == 0);

    String? nextActive = _activeTabKey;
    if (isClosingActive) {
      if (openTabs.length <= 1) {
        nextActive = null;
      } else if (closingIdx >= 0 && closingIdx < openTabs.length - 1) {
        nextActive = openTabs[closingIdx + 1].key;
      } else if (closingIdx > 0) {
        nextActive = openTabs[closingIdx - 1].key;
      } else {
        nextActive = openTabs.first.key;
      }
    }

    setState(() {
      _recordClosedTab(tab);
      _activeTabKey = nextActive;
    });
  }

  void _closeOtherTabs(
    _UnifiedReviewTab keepTab,
    List<_UnifiedReviewTab> openTabs,
  ) {
    setState(() {
      for (final tab in openTabs) {
        if (tab.key != keepTab.key) {
          _recordClosedTab(tab);
        }
      }
      _activeTabKey = keepTab.key;
    });
  }

  void _closeDeletedTabs(
    List<_UnifiedReviewTab> openTabs,
    _UnifiedReviewTab? activeTab,
  ) {
    final remaining = <_UnifiedReviewTab>[];
    setState(() {
      for (final tab in openTabs) {
        if (tab.isDeleted) {
          _recordClosedTab(tab);
        } else {
          remaining.add(tab);
        }
      }
      if (activeTab != null && activeTab.isDeleted) {
        _activeTabKey = remaining.isNotEmpty ? remaining.first.key : null;
      }
    });
  }

  void _closeAllTabs(List<_UnifiedReviewTab> openTabs) {
    setState(() {
      for (final tab in openTabs) {
        _recordClosedTab(tab);
      }
      _activeTabKey = null;
      _showFindBar = false;
      _findController.clear();
      _findQuery = '';
    });
  }

  void _reopenClosedDiff(String key) {
    setState(() {
      _closedTabKeys.remove(key);
      _closedDiffSignatures.remove(key);
      _activeTabKey = key;
      _diffModeByKey.putIfAbsent(key, () => true);
      _showFindBar = false;
      _findController.clear();
      _findQuery = '';
    });
    _scrollTabIntoView(key);
  }

  void _reopenAllClosedSessionDiffs(
    List<({String key, SessionDiffEntry diff})> closedDiffs,
  ) {
    if (closedDiffs.isEmpty) return;
    setState(() {
      for (final entry in closedDiffs) {
        _closedTabKeys.remove(entry.key);
        _closedDiffSignatures.remove(entry.key);
        _diffModeByKey.putIfAbsent(entry.key, () => true);
      }
      _activeTabKey ??= closedDiffs.first.key;
    });
    if (_activeTabKey != null) {
      _scrollTabIntoView(_activeTabKey!);
    }
  }

  void _toggleFindBar() {
    if (_showFindBar) {
      _closeFindBar();
    } else {
      _openFindBar();
    }
  }

  void _openFindBar() {
    setState(() => _showFindBar = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _findFocusNode.requestFocus();
    });
  }

  void _closeFindBar() {
    if (!_showFindBar) return;
    setState(() {
      _showFindBar = false;
      _findController.clear();
      _findQuery = '';
    });
  }

  Future<void> _openTabActionsMenu(
    List<_UnifiedReviewTab> openTabs,
    _UnifiedReviewTab? activeTab,
    List<({String key, SessionDiffEntry diff})> closedDiffs,
  ) async {
    final triggerBox =
        _tabActionsButtonKey.currentContext?.findRenderObject() as RenderBox?;
    if (triggerBox == null) return;

    final overlay = Overlay.of(context).context.findRenderObject()! as RenderBox;
    final topLeft = triggerBox.localToGlobal(Offset.zero, ancestor: overlay);
    final triggerRect = topLeft & triggerBox.size;
    final screenSize = overlay.size;
    const menuWidth = 236.0;
    const edgeMargin = 12.0;
    final left = (triggerRect.right - menuWidth).clamp(
      edgeMargin,
      (screenSize.width - menuWidth - edgeMargin).clamp(
        edgeMargin,
        double.infinity,
      ),
    );
    final hasOtherTabs = openTabs.length > 1 && activeTab != null;
    final hasDeletedTabs = openTabs.any((t) => t.isDeleted);
    final hasAnyTabs = openTabs.isNotEmpty;
    final hasClosedDiffs = closedDiffs.isNotEmpty;

    final chosen = await showGeneralDialog<_TabMenuAction>(
      context: context,
      barrierDismissible: true,
      barrierLabel: 'Dismiss tab actions',
      barrierColor: Colors.transparent,
      transitionDuration: PolyglotMotion.fast(context),
      pageBuilder: (dialogContext, _, _) {
        final colors = dialogContext.colors;
        final isDark = dialogContext.isDark;
        return Stack(
          children: [
            Positioned(
              left: left,
              top: triggerRect.bottom + 6,
              child: Material(
                color: Colors.transparent,
                child: Container(
                  width: menuWidth,
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  decoration: BoxDecoration(
                    color: colors.bgElevated,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: colors.borderSubtle.withValues(alpha: 0.55),
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(
                          alpha: isDark ? 0.48 : 0.14,
                        ),
                        offset: const Offset(0, 10),
                        blurRadius: 28,
                        spreadRadius: -4,
                      ),
                    ],
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _TabMenuRow(
                        icon: PolyglotIcons.search,
                        label: 'Find tab…',
                        enabled: true,
                        onTap: () => Navigator.of(
                          dialogContext,
                        ).pop(_TabMenuAction.findTab),
                      ),
                      Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 4,
                        ),
                        child: Divider(
                          height: 1,
                          thickness: 1,
                          color: colors.borderSubtle.withValues(alpha: 0.4),
                        ),
                      ),
                      _TabMenuRow(
                        icon: PolyglotIcons.close,
                        label: 'Close other tabs',
                        enabled: hasOtherTabs,
                        onTap: () => Navigator.of(
                          dialogContext,
                        ).pop(_TabMenuAction.closeOthers),
                      ),
                      _TabMenuRow(
                        icon: PolyglotIcons.clear,
                        label: 'Close deleted tabs',
                        enabled: hasDeletedTabs,
                        danger: hasDeletedTabs,
                        onTap: () => Navigator.of(
                          dialogContext,
                        ).pop(_TabMenuAction.closeDeleted),
                      ),
                      _TabMenuRow(
                        icon: Icons.tab_unselected_rounded,
                        label: 'Close all tabs',
                        enabled: hasAnyTabs,
                        onTap: () => Navigator.of(
                          dialogContext,
                        ).pop(_TabMenuAction.closeAll),
                      ),
                      if (hasClosedDiffs) ...[
                        Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 4,
                          ),
                          child: Divider(
                            height: 1,
                            thickness: 1,
                            color: colors.borderSubtle.withValues(alpha: 0.4),
                          ),
                        ),
                        _TabMenuRow(
                          icon: PolyglotIcons.refresh,
                          label:
                              'Reopen closed session files (${closedDiffs.length})',
                          enabled: true,
                          accent: true,
                          onTap: () => Navigator.of(
                            dialogContext,
                          ).pop(_TabMenuAction.reopenClosed),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ],
        );
      },
      transitionBuilder: (_, animation, _, child) {
        final curved = CurvedAnimation(
          parent: animation,
          curve: PolyglotMotion.easeOut,
        );
        return FadeTransition(
          opacity: curved,
          child: AnimatedBuilder(
            animation: curved,
            builder: (context, inner) => Transform.translate(
              offset: Offset(0, -5 * (1 - curved.value)),
              child: inner,
            ),
            child: child,
          ),
        );
      },
    );

    if (!mounted || chosen == null) return;
    switch (chosen) {
      case _TabMenuAction.findTab:
        _openFindBar();
      case _TabMenuAction.closeOthers:
        if (activeTab != null) _closeOtherTabs(activeTab, openTabs);
      case _TabMenuAction.closeDeleted:
        _closeDeletedTabs(openTabs, activeTab);
      case _TabMenuAction.closeAll:
        _closeAllTabs(openTabs);
      case _TabMenuAction.reopenClosed:
        _reopenAllClosedSessionDiffs(closedDiffs);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final (:openTabs, :closedDiffs) = _computeTabs();
    final activeTab = _resolveActiveTab(openTabs);

    if (openTabs.isEmpty && !_showFindBar) {
      return _buildEmptyState(colors, closedDiffs);
    }

    final activeRequest = activeTab != null
        ? _buildPreviewRequest(activeTab)
        : null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Unified deduplicated tab strip + pinned Find & Tab Actions controls
        Container(
          height: 36,
          color: colors.bgSubtle,
          child: Row(
            children: [
              Expanded(
                child: openTabs.isEmpty
                    ? Padding(
                        padding: const EdgeInsets.only(left: 12),
                        child: Text(
                          'No open tabs',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: PolyglotTypography.uiLabel(
                            colors.textMuted,
                            size: 11,
                            weight: FontWeight.w400,
                          ),
                        ),
                      )
                    : Listener(
                        onPointerSignal: (event) {
                          if (event is PointerScrollEvent &&
                              _tabScrollController.hasClients) {
                            final delta = event.scrollDelta.dx != 0
                                ? event.scrollDelta.dx
                                : event.scrollDelta.dy;
                            if (delta != 0) {
                              final pos = _tabScrollController.position;
                              final target = (pos.pixels + delta).clamp(
                                pos.minScrollExtent,
                                pos.maxScrollExtent,
                              );
                              if (target != pos.pixels) {
                                _tabScrollController.jumpTo(target);
                              }
                            }
                          }
                        },
                        child: SingleChildScrollView(
                          controller: _tabScrollController,
                          scrollDirection: Axis.horizontal,
                          padding: const EdgeInsets.fromLTRB(10, 0, 6, 0),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.center,
                            children: [
                              for (var i = 0; i < openTabs.length; i++) ...[
                                if (i > 0) const SizedBox(width: 4),
                                _ReviewTabPill(
                                  key: _tabItemKeys.putIfAbsent(
                                    openTabs[i].key,
                                    GlobalKey.new,
                                  ),
                                  tab: openTabs[i],
                                  selected: openTabs[i].key == activeTab?.key,
                                  onSelect: () => _selectTab(openTabs[i].key),
                                  onClose: () =>
                                      _closeTab(openTabs[i], openTabs),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
              ),
              Container(
                width: 1,
                height: 16,
                color: colors.borderSubtle.withValues(alpha: 0.45),
              ),
              const SizedBox(width: 4),
              PolyglotIconButton(
                key: const ValueKey<String>('review-find-tab-btn'),
                icon: PolyglotIcons.search,
                tooltip: 'Find or reopen tab',
                active: _showFindBar,
                size: 13.5,
                padding: const EdgeInsets.all(5),
                onPressed: _toggleFindBar,
              ),
              const SizedBox(width: 2),
              PolyglotIconButton(
                key: _tabActionsButtonKey,
                icon: Icons.more_horiz_rounded,
                tooltip: 'Tab actions',
                size: 14,
                padding: const EdgeInsets.all(5),
                onPressed: () => unawaited(
                  _openTabActionsMenu(openTabs, activeTab, closedDiffs),
                ),
              ),
              const SizedBox(width: 8),
            ],
          ),
        ),
        Divider(
          height: 1,
          thickness: 1,
          color: colors.borderSubtle.withValues(alpha: 0.35),
        ),
        if (_showFindBar)
          _buildInlineFinder(colors, openTabs, activeTab, closedDiffs),
        Expanded(
          child: activeRequest != null
              ? FilePreviewPane(
                  request: activeRequest,
                  settings: widget.settings,
                  remoteFileReader: widget.remoteFileReader,
                  remoteFileWriter: widget.remoteFileWriter,
                  externalRefreshToken: widget.externalRefreshToken,
                  onOpenFileLink: (target) {
                    if (widget.onOpenFileLink != null) {
                      widget.onOpenFileLink!(target);
                    } else {
                      _openLocalPreviewRequest(
                        FilePreviewRequest(
                          path: target.path,
                          workspacePath: widget.workspacePath,
                          startLine: target.startLine,
                          endLine: target.endLine,
                          remoteNodeId:
                              activeRequest.remoteNodeId ?? widget.remoteNodeId,
                          remoteNodeName:
                              activeRequest.remoteNodeName ??
                              widget.remoteNodeName,
                        ),
                      );
                    }
                  },
                  onOpenImageLightbox: (pathOrUrl, {bytes, displayName}) =>
                      widget.onOpenImageLightbox?.call(
                        pathOrUrl,
                        bytes: bytes,
                        displayName: displayName,
                      ),
                )
              : _buildEmptyState(colors, closedDiffs),
        ),
      ],
    );
  }

  Widget _buildInlineFinder(
    PolyglotColors colors,
    List<_UnifiedReviewTab> openTabs,
    _UnifiedReviewTab? activeTab,
    List<({String key, SessionDiffEntry diff})> closedDiffs,
  ) {
    final q = _findQuery.trim().toLowerCase();
    final matchedOpen = openTabs
        .where(
          (tab) =>
              q.isEmpty ||
              tab.fileName.toLowerCase().contains(q) ||
              tab.displayPath.toLowerCase().contains(q),
        )
        .toList(growable: false);
    final matchedClosed = closedDiffs
        .where(
          (entry) =>
              q.isEmpty ||
              entry.diff.fileName.toLowerCase().contains(q) ||
              entry.diff.displayPath.toLowerCase().contains(q),
        )
        .toList(growable: false);

    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.escape): _closeFindBar,
      },
      child: Container(
        decoration: BoxDecoration(
          color: colors.bgCanvas.withValues(alpha: 0.72),
          border: Border(
            bottom: BorderSide(
              color: colors.borderSubtle.withValues(alpha: 0.4),
            ),
          ),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 7, 8, 7),
              child: Row(
                children: [
                  Icon(PolyglotIcons.search, size: 13.5, color: colors.textMuted),
                  const SizedBox(width: 7),
                  Expanded(
                    child: TextField(
                      controller: _findController,
                      focusNode: _findFocusNode,
                      onChanged: (value) => setState(() => _findQuery = value),
                      onSubmitted: (_) {
                        if (matchedOpen.isNotEmpty) {
                          _selectTab(matchedOpen.first.key);
                          _closeFindBar();
                        } else if (matchedClosed.isNotEmpty) {
                          _reopenClosedDiff(matchedClosed.first.key);
                        }
                      },
                      style: PolyglotTypography.uiLabel(
                        colors.textPrimary,
                        size: 12,
                        weight: FontWeight.w400,
                      ),
                      decoration: InputDecoration(
                        isDense: true,
                        contentPadding: const EdgeInsets.symmetric(vertical: 4),
                        border: InputBorder.none,
                        hintText: 'Filter open or closed tabs…',
                        hintStyle: PolyglotTypography.uiLabel(
                          colors.textMuted,
                          size: 11.5,
                          weight: FontWeight.w400,
                        ),
                      ),
                    ),
                  ),
                  if (_findQuery.isNotEmpty)
                    PolyglotIconButton(
                      icon: PolyglotIcons.close,
                      tooltip: 'Clear filter',
                      size: 12.5,
                      padding: const EdgeInsets.all(3),
                      onPressed: () {
                        _findController.clear();
                        setState(() => _findQuery = '');
                      },
                    )
                  else
                    PolyglotIconButton(
                      icon: PolyglotIcons.close,
                      tooltip: 'Close tab finder',
                      size: 12.5,
                      padding: const EdgeInsets.all(3),
                      onPressed: _closeFindBar,
                    ),
                ],
              ),
            ),
            Divider(
              height: 1,
              thickness: 1,
              color: colors.borderSubtle.withValues(alpha: 0.25),
            ),
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 200),
              child: (matchedOpen.isEmpty && matchedClosed.isEmpty)
                  ? Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 14,
                      ),
                      child: Text(
                        'No matching tabs',
                        textAlign: TextAlign.center,
                        style: PolyglotTypography.uiLabel(
                          colors.textMuted,
                          size: 11.5,
                          weight: FontWeight.w400,
                        ),
                      ),
                    )
                  : ListView(
                      shrinkWrap: true,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 5,
                      ),
                      children: [
                        if (matchedOpen.isNotEmpty) ...[
                          Padding(
                            padding: const EdgeInsets.fromLTRB(6, 2, 6, 4),
                            child: Text(
                              'OPEN TABS (${matchedOpen.length})',
                              style: PolyglotTypography.mono(
                                colors.textMuted,
                                size: 9.5,
                                weight: FontWeight.w500,
                              ),
                            ),
                          ),
                          for (final tab in matchedOpen)
                            _FinderResultRow(
                              key: ValueKey<String>('find-open-${tab.key}'),
                              iconPath: tab.iconPath,
                              fileName: tab.fileName,
                              displayPath: tab.displayPath,
                              selected: tab.key == activeTab?.key,
                              isDeleted: tab.isDeleted,
                              trailingText: tab.isDeleted
                                  ? 'Deleted'
                                  : (tab.addedLines > 0 || tab.removedLines > 0
                                        ? '+${tab.addedLines}/-${tab.removedLines}'
                                        : tab.lineRangeLabel),
                              onTap: () {
                                _selectTab(tab.key);
                                _closeFindBar();
                              },
                              onClose: () => _closeTab(tab, openTabs),
                            ),
                        ],
                        if (matchedClosed.isNotEmpty) ...[
                          Padding(
                            padding: EdgeInsets.fromLTRB(
                              6,
                              matchedOpen.isNotEmpty ? 8 : 2,
                              6,
                              4,
                            ),
                            child: Text(
                              'CLOSED SESSION FILES (${matchedClosed.length})',
                              style: PolyglotTypography.mono(
                                colors.textMuted,
                                size: 9.5,
                                weight: FontWeight.w500,
                              ),
                            ),
                          ),
                          for (final entry in matchedClosed)
                            _FinderResultRow(
                              key: ValueKey<String>('find-closed-${entry.key}'),
                              iconPath: entry.diff.path,
                              fileName: entry.diff.fileName,
                              displayPath: entry.diff.displayPath,
                              selected: false,
                              isDeleted: entry.diff.isDeleted,
                              trailingText: 'Reopen',
                              trailingAccent: true,
                              onTap: () => _reopenClosedDiff(entry.key),
                            ),
                        ],
                      ],
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildEmptyState(
    PolyglotColors colors,
    List<({String key, SessionDiffEntry diff})> closedDiffs,
  ) {
    final closedCount = closedDiffs.length;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(PolyglotIcons.diff, size: 22, color: colors.textMuted),
            const SizedBox(height: 10),
            Text(
              closedCount > 0
                  ? 'All review tabs closed.'
                  : 'No files open for review.',
              style: PolyglotTypography.uiLabel(
                colors.textSecondary,
                size: 12.5,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              closedCount > 0
                  ? 'Reopen closed session files or click any file:// link to inspect.'
                  : 'File edits, approval diffs, and clicked file:// links or images will appear here.',
              textAlign: TextAlign.center,
              style: PolyglotTypography.uiLabel(
                colors.textMuted,
                size: 11.5,
                weight: FontWeight.w400,
              ),
            ),
            if (closedCount > 0) ...[
              const SizedBox(height: 14),
              PolyglotChip(
                onTap: () => _reopenAllClosedSessionDiffs(closedDiffs),
                padding: const EdgeInsets.symmetric(
                  horizontal: 11,
                  vertical: 6,
                ),
                borderRadius: 7,
                backgroundColor: colors.bgAccentSubtle,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      PolyglotIcons.refresh,
                      size: 13,
                      color: colors.accentPrimary,
                    ),
                    const SizedBox(width: 6),
                    Text(
                      'Reopen $closedCount session ${closedCount == 1 ? 'file' : 'files'}',
                      style: PolyglotTypography.uiLabel(
                        colors.accentPrimary,
                        size: 11.5,
                        weight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

enum _TabMenuAction {
  findTab,
  closeOthers,
  closeDeleted,
  closeAll,
  reopenClosed,
}

final class _UnifiedReviewTab {
  const _UnifiedReviewTab({
    required this.key,
    required this.workspacePath,
    this.diff,
    this.preview,
  });

  final String key;
  final String? workspacePath;
  final SessionDiffEntry? diff;
  final FilePreviewRequest? preview;

  bool get isDeleted => diff?.isDeleted ?? false;
  bool get isPending => diff?.isPending ?? (preview?.isPendingReview ?? false);
  int get addedLines => diff?.addedLines ?? (preview?.addedLines ?? 0);
  int get removedLines => diff?.removedLines ?? (preview?.removedLines ?? 0);
  String? get lineRangeLabel => preview?.lineRangeLabel;

  String get rawPath => preview?.path ?? diff?.path ?? '';

  String get fileName {
    final override = preview?.displayNameOverride?.trim();
    if (override != null && override.isNotEmpty) return override;
    if (diff != null) return diff!.fileName;
    final raw = rawPath.trim();
    if (PolyglotImageCodec.isDataUri(raw)) {
      return PolyglotImageCodec.displayNameForDataUri(raw);
    }
    if (PolyglotImageCodec.isRemoteUrl(raw)) {
      final uri = Uri.tryParse(raw);
      final segments = uri != null ? safeUriPathSegments(uri) : const <String>[];
      if (segments.isNotEmpty) {
        final seg = segments.lastWhere(
          (s) => s.trim().isNotEmpty,
          orElse: () => '',
        );
        if (seg.isNotEmpty) return seg;
      }
      return uri?.host.isNotEmpty == true ? uri!.host : 'remote-image';
    }
    final base = p.posix.basename(normalizeAcpPath(raw));
    return base.isNotEmpty ? base : raw;
  }

  String get displayPath {
    if (diff != null) return diff!.displayPath;
    final raw = rawPath.trim();
    if (PolyglotImageCodec.isDataUri(raw)) return fileName;
    if (PolyglotImageCodec.isRemoteUrl(raw)) return raw;
    final ws = preview?.workspacePath ?? workspacePath ?? '';
    return displayRelativePath(raw, ws);
  }

  String get iconPath {
    final raw = rawPath.trim();
    if (PolyglotImageCodec.isDataUri(raw) ||
        PolyglotImageCodec.isRemoteUrl(raw)) {
      return fileName;
    }
    return raw;
  }
}

final class _ReviewTabPill extends StatefulWidget {
  const _ReviewTabPill({
    super.key,
    required this.tab,
    required this.selected,
    required this.onSelect,
    required this.onClose,
  });

  final _UnifiedReviewTab tab;
  final bool selected;
  final VoidCallback onSelect;
  final VoidCallback onClose;

  @override
  State<_ReviewTabPill> createState() => _ReviewTabPillState();
}

final class _ReviewTabPillState extends State<_ReviewTabPill> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final isDark = context.isDark;
    final tab = widget.tab;
    final isDeleted = tab.isDeleted;
    final radius = BorderRadius.circular(6);
    final showClose = _hovered || widget.selected;
    final tooltipText = isDeleted
        ? '${tab.displayPath} (Deleted)'
        : tab.displayPath;

    final Color titleColor;
    if (isDeleted) {
      titleColor = widget.selected
          ? colors.statusDanger
          : colors.textMuted;
    } else {
      titleColor = widget.selected
          ? colors.accentPrimary
          : (_hovered ? colors.textPrimary : colors.textSecondary);
    }

    return Tooltip(
      message: tooltipText,
      waitDuration: const Duration(milliseconds: 650),
      child: Listener(
        onPointerDown: (event) {
          if ((event.buttons & kMiddleMouseButton) != 0) {
            widget.onClose();
          }
        },
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          onEnter: (_) => setState(() => _hovered = true),
          onExit: (_) => setState(() => _hovered = false),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: widget.onSelect,
            child: Stack(
              fit: StackFit.passthrough,
              children: [
                Positioned.fill(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: widget.selected
                          ? colors.bgAccentSubtle
                          : colors.bgHover.withValues(alpha: 0.42),
                      borderRadius: radius,
                    ),
                  ),
                ),
                Positioned.fill(
                  child: AnimatedOpacity(
                    opacity: _hovered && !widget.selected ? 1.0 : 0.0,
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
                  padding: const EdgeInsets.fromLTRB(7, 4, 4, 4),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      Opacity(
                        opacity: isDeleted ? 0.55 : 1.0,
                        child: PolyglotFileIcon(
                          filePath: tab.iconPath,
                          size: 12.5,
                        ),
                      ),
                      const SizedBox(width: 5),
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 148),
                        child: Text(
                          tab.fileName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: isDeleted
                              ? PolyglotTypography.uiLabel(
                                  titleColor,
                                  size: 11,
                                  weight: widget.selected
                                      ? FontWeight.w600
                                      : FontWeight.w500,
                                ).copyWith(
                                  decoration: TextDecoration.lineThrough,
                                  decorationColor: colors.statusDanger
                                      .withValues(alpha: 0.72),
                                )
                              : PolyglotTypography.uiLabel(
                                  titleColor,
                                  size: 11,
                                  weight: widget.selected
                                      ? FontWeight.w600
                                      : FontWeight.w500,
                                ),
                        ),
                      ),
                      if (isDeleted) ...[
                        const SizedBox(width: 5),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 4,
                            vertical: 1,
                          ),
                          decoration: BoxDecoration(
                            color: colors.statusDanger.withValues(
                              alpha: isDark ? 0.16 : 0.11,
                            ),
                            borderRadius: BorderRadius.circular(4),
                          ),
                          child: Text(
                            'Deleted',
                            style: PolyglotTypography.monoBadge(
                              colors.statusDanger,
                              size: 9,
                            ),
                          ),
                        ),
                      ] else ...[
                        if (tab.isPending) ...[
                          const SizedBox(width: 5),
                          StatusDot(color: colors.accentSecondary, size: 5),
                        ],
                        if (tab.addedLines > 0 || tab.removedLines > 0) ...[
                          const SizedBox(width: 5),
                          Text(
                            '+${tab.addedLines}/-${tab.removedLines}',
                            style: PolyglotTypography.monoBadge(
                              colors.textMuted,
                              size: 9.5,
                              weight: FontWeight.w400,
                            ),
                          ),
                        ] else if (tab.lineRangeLabel != null) ...[
                          const SizedBox(width: 5),
                          Text(
                            tab.lineRangeLabel!,
                            style: PolyglotTypography.monoBadge(
                              colors.accentPrimary,
                              size: 9.5,
                              weight: FontWeight.w500,
                            ),
                          ),
                        ],
                      ],
                      const SizedBox(width: 4),
                      AnimatedOpacity(
                        opacity: showClose ? 1.0 : 0.0,
                        duration: PolyglotMotion.fast(context),
                        curve: PolyglotMotion.easeOut,
                        child: _TabCloseButton(
                          tooltip: 'Close tab',
                          onTap: widget.onClose,
                        ),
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

final class _TabCloseButton extends StatefulWidget {
  const _TabCloseButton({required this.tooltip, required this.onTap});

  final String tooltip;
  final VoidCallback onTap;

  @override
  State<_TabCloseButton> createState() => _TabCloseButtonState();
}

final class _TabCloseButtonState extends State<_TabCloseButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final radius = BorderRadius.circular(4);
    return Tooltip(
      message: widget.tooltip,
      waitDuration: const Duration(milliseconds: 700),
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
                child: AnimatedOpacity(
                  opacity: _hovered ? 1.0 : 0.0,
                  duration: PolyglotMotion.fast(context),
                  curve: PolyglotMotion.easeOut,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: colors.textPrimary.withValues(alpha: 0.11),
                      borderRadius: radius,
                    ),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.all(2.5),
                child: Icon(
                  PolyglotIcons.close,
                  size: 11,
                  color: _hovered ? colors.textPrimary : colors.textMuted,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

final class _FinderResultRow extends StatefulWidget {
  const _FinderResultRow({
    super.key,
    required this.iconPath,
    required this.fileName,
    required this.displayPath,
    required this.selected,
    required this.isDeleted,
    required this.onTap,
    this.trailingText,
    this.trailingAccent = false,
    this.onClose,
  });

  final String iconPath;
  final String fileName;
  final String displayPath;
  final bool selected;
  final bool isDeleted;
  final String? trailingText;
  final bool trailingAccent;
  final VoidCallback onTap;
  final VoidCallback? onClose;

  @override
  State<_FinderResultRow> createState() => _FinderResultRowState();
}

final class _FinderResultRowState extends State<_FinderResultRow> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final radius = BorderRadius.circular(6);
    final dir = p.posix.dirname(widget.displayPath.replaceAll(r'\', '/'));
    final showDir =
        dir.isNotEmpty &&
        dir != '.' &&
        !PolyglotImageCodec.isRemoteUrl(widget.displayPath);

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
                  color: widget.selected
                      ? colors.bgAccentSubtle.withValues(alpha: 0.55)
                      : Colors.transparent,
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
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 5),
              child: Row(
                children: [
                  Opacity(
                    opacity: widget.isDeleted ? 0.55 : 1.0,
                    child: PolyglotFileIcon(
                      filePath: widget.iconPath,
                      size: 13.5,
                    ),
                  ),
                  const SizedBox(width: 7),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          widget.fileName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: widget.isDeleted
                              ? PolyglotTypography.uiLabel(
                                  colors.textMuted,
                                  size: 11.5,
                                ).copyWith(
                                  decoration: TextDecoration.lineThrough,
                                  decorationColor: colors.textMuted,
                                )
                              : PolyglotTypography.uiLabel(
                                  widget.selected
                                      ? colors.accentPrimary
                                      : colors.textPrimary,
                                  size: 11.5,
                                  weight: widget.selected
                                      ? FontWeight.w600
                                      : FontWeight.w500,
                                ),
                        ),
                        if (showDir)
                          Text(
                            dir,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: PolyglotTypography.mono(
                              colors.textMuted,
                              size: 9.5,
                            ),
                          ),
                      ],
                    ),
                  ),
                  if (widget.trailingText != null) ...[
                    const SizedBox(width: 6),
                    Text(
                      widget.trailingText!,
                      style: PolyglotTypography.monoBadge(
                        widget.isDeleted
                            ? colors.statusDanger
                            : (widget.trailingAccent
                                  ? colors.accentPrimary
                                  : colors.textMuted),
                        size: 9.5,
                      ),
                    ),
                  ],
                  if (widget.onClose != null) ...[
                    const SizedBox(width: 4),
                    _TabCloseButton(
                      tooltip: 'Close tab',
                      onTap: widget.onClose!,
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

final class _TabMenuRow extends StatefulWidget {
  const _TabMenuRow({
    required this.icon,
    required this.label,
    required this.enabled,
    required this.onTap,
    this.danger = false,
    this.accent = false,
  });

  final IconData icon;
  final String label;
  final bool enabled;
  final bool danger;
  final bool accent;
  final VoidCallback onTap;

  @override
  State<_TabMenuRow> createState() => _TabMenuRowState();
}

final class _TabMenuRowState extends State<_TabMenuRow> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final radius = BorderRadius.circular(8);
    final Color fg;
    if (!widget.enabled) {
      fg = colors.textMuted.withValues(alpha: 0.45);
    } else if (widget.danger) {
      fg = colors.statusDanger;
    } else if (widget.accent) {
      fg = colors.accentPrimary;
    } else {
      fg = colors.textPrimary;
    }

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
      child: MouseRegion(
        cursor: widget.enabled
            ? SystemMouseCursors.click
            : SystemMouseCursors.basic,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.enabled ? widget.onTap : null,
          child: Stack(
            fit: StackFit.passthrough,
            children: [
              Positioned.fill(
                child: AnimatedOpacity(
                  opacity: (_hovered && widget.enabled) ? 1.0 : 0.0,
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
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 7),
                child: Row(
                  children: [
                    Icon(widget.icon, size: 14, color: fg),
                    const SizedBox(width: 9),
                    Expanded(
                      child: Text(
                        widget.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: PolyglotTypography.uiLabel(
                          fg,
                          size: 12,
                          weight: widget.accent
                              ? FontWeight.w600
                              : FontWeight.w500,
                        ),
                      ),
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
