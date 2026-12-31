import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart' show WorkspacePathCatalog;
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart'
    show PolyglotSessionPortalTarget;

import '../../agents/agent_registry.dart';
import '../../infra/desktop_window.dart';
import '../../infra/file_preview_loader.dart';
import '../../infra/hub_protocol.dart';
import '../../infra/log_buffer.dart';
import '../../l10n/l10n.dart';
import '../../services/app_settings.dart';
import '../../services/built_in_browser_service.dart';
import '../../services/command_registry.dart';
import '../../session/session_controller.dart';
import '../../session/transcript_models.dart';
import '../design/aerospace_icons.dart';
import '../design/polyglot_icons.dart';
import '../design/polyglot_theme.dart';
import '../design/primitives.dart';
import '../design/provider_icon.dart';
import '../features/browser/docked_browser_tab.dart';
import '../features/changes/changes_tab.dart';
import '../features/composer/broadcast_config_tray.dart';
import '../features/graph/turn_graph_tab.dart';
import '../features/log/log_tab.dart';
import '../features/plan/plan_tab.dart';
import '../features/preview/preview_plugin.dart';
import '../features/review/review_tab.dart';
import '../features/subagents/subagents_tab.dart';
import '../features/transcript/widgets/remote_catalog_detail_widgets.dart';
import '../features/usage/usage_widgets.dart';

/// Views hosted inside the collapsible right Context Panel.
enum ContextPanelTab { review, plan, graph, subagents, changes, browser, usage, log }

/// Collapsible right Context Panel frame with a **progressive-exposure**
/// single-focus header: displays only the active view dropdown on the left
/// (`Review 1 ▾`, `Plan 2/4 ▾`, `Changes 3 ▾`, `Log ▾`) plus quiet icon-only
/// quick-jumps on the right strictly for other populated views.
final class ContextPanel extends StatefulWidget {
  const ContextPanel({
    super.key,
    required this.isOpen,
    required this.activeTab,
    required this.onSelectTab,
    required this.logBuffer,
    this.buildDiagnosticsBundle,
    this.agentRegistry,
    this.activeSession,
    this.workspacePathCatalog = WorkspacePathCatalog.empty,
    this.focusedReviewToolCallId,
    this.reviewFocusRevision = 0,
    this.focusedBranchId,
    this.branchFocusRevision = 0,
    this.mainlineReadingPosition,
    this.onSelectEntry,
    this.onRequestFork,
    this.onPrefillComposer,
    this.onOpenTurnGraph,
    this.onOpenSessionPortal,
    this.remoteAgents = const <HubRemoteAgent>[],
    this.onInspectDiff,
    this.previewRequest,
    this.previewRequestRevision = 0,
    this.onOpenFileLink,
    this.onOpenImageLightbox,
    this.settings,
    this.settingsService,
    this.browserService,
    this.remoteFileReader,
    this.remoteFileWriter,
    this.remoteNodeId,
    this.remoteNodeName,
    this.commandRegistry,
    this.nativeAutoCompactEnvVarFor,
    this.onOpenAllUsage,
    this.onOpenBrowserSettings,
    this.showLogTab = false,
    this.width = expandedWidth,
    this.isResizing = false,
    this.elevatedOverlay = false,
  });

  static const double expandedWidth = 420;
  static const double minWidth = 280;
  static const double maxWidth = 1200;

  final bool isOpen;
  final ContextPanelTab activeTab;
  final ValueChanged<ContextPanelTab> onSelectTab;
  final LogBuffer logBuffer;
  final String Function()? buildDiagnosticsBundle;
  final AgentRegistry? agentRegistry;
  final SessionController? activeSession;
  final WorkspacePathCatalog workspacePathCatalog;
  final String? focusedReviewToolCallId;
  final int reviewFocusRevision;
  final String? focusedBranchId;
  final int branchFocusRevision;
  final ValueListenable<({String? entryId, bool atBottom})>?
  mainlineReadingPosition;
  final ValueChanged<String>? onSelectEntry;
  final ValueChanged<ComposerForkAnchor>? onRequestFork;
  final ValueChanged<String>? onPrefillComposer;
  final void Function(String? targetSessionId, String? targetBranchId)?
  onOpenTurnGraph;
  final ValueChanged<PolyglotSessionPortalTarget>? onOpenSessionPortal;
  final List<HubRemoteAgent> remoteAgents;
  final ValueChanged<String>? onInspectDiff;
  final FilePreviewRequest? previewRequest;
  final int previewRequestRevision;
  final ValueChanged<FileLinkTarget>? onOpenFileLink;
  final void Function(
    String pathOrUrl, {
    Uint8List? bytes,
    String? displayName,
  })?
  onOpenImageLightbox;
  final AppSettings? settings;
  final SettingsService? settingsService;
  final BuiltInBrowserService? browserService;
  final RemoteFilePreviewReader? remoteFileReader;
  final RemoteFilePreviewWriter? remoteFileWriter;
  final String? remoteNodeId;
  final String? remoteNodeName;
  final CommandRegistry? commandRegistry;
  final String? Function(String agentId)? nativeAutoCompactEnvVarFor;
  final VoidCallback? onOpenAllUsage;
  final VoidCallback? onOpenBrowserSettings;

  /// Controlled by `Settings → Developer diagnostics` (OFF by default).
  final bool showLogTab;
  final double width;
  final bool isResizing;
  final bool elevatedOverlay;

  @override
  State<ContextPanel> createState() => _ContextPanelState();
}

final class _ContextPanelState extends State<ContextPanel> {
  final GlobalKey _focusSwitcherKey = GlobalKey();
  late bool _everOpened;
  late bool _everOpenedBrowser;

  @override
  void initState() {
    super.initState();
    _everOpened = widget.isOpen;
    _everOpenedBrowser =
        widget.isOpen && widget.activeTab == ContextPanelTab.browser;
    _maybeRefreshActiveQuota();
    _maybeRefreshTouchedFileStatuses();
  }

  @override
  void didUpdateWidget(covariant ContextPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isOpen && !_everOpened) {
      _everOpened = true;
    }
    if (widget.isOpen &&
        widget.activeTab == ContextPanelTab.browser &&
        !_everOpenedBrowser) {
      _everOpenedBrowser = true;
    }
    final openedUsage =
        widget.isOpen &&
        widget.activeTab == ContextPanelTab.usage &&
        (!oldWidget.isOpen ||
            oldWidget.activeTab != ContextPanelTab.usage ||
            oldWidget.activeSession?.state.agentProfileId !=
                widget.activeSession?.state.agentProfileId);
    if (openedUsage) {
      _maybeRefreshActiveQuota();
    }

    final isFileTab =
        widget.activeTab == ContextPanelTab.review ||
        widget.activeTab == ContextPanelTab.changes;
    final openedOrSwitchedToFileTab =
        widget.isOpen &&
        isFileTab &&
        (!oldWidget.isOpen ||
            oldWidget.activeTab != widget.activeTab ||
            oldWidget.activeSession != widget.activeSession);
    if (openedOrSwitchedToFileTab) {
      _maybeRefreshTouchedFileStatuses();
    }
  }

  void _maybeRefreshActiveQuota() {
    if (!widget.isOpen || widget.activeTab != ContextPanelTab.usage) return;
    final registry = widget.agentRegistry;
    if (registry == null) return;
    final agentId =
        widget.activeSession?.state.agentProfileId ?? registry.defaultAgentId;
    final ws = widget.activeSession?.state.workspacePath;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(registry.refreshQuota(agentId, workingDirectory: ws));
    });
  }

  void _maybeRefreshTouchedFileStatuses() {
    if (!widget.isOpen) return;
    if (widget.activeTab != ContextPanelTab.review &&
        widget.activeTab != ContextPanelTab.changes) {
      return;
    }
    final session = widget.activeSession;
    if (session == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(session.refreshTouchedFileStatuses());
      if (widget.activeTab == ContextPanelTab.review &&
          session.isRemoteMirror) {
        unawaited(session.loadRemoteSessionDiffs());
      }
    });
  }

  static int _computeExternalRefreshToken(
    SessionSnapshot? state,
    List<SessionDiffEntry> diffs,
    List<SessionFileChange> changes,
  ) {
    if (state == null) return 0;
    final latestDiff = diffs.isNotEmpty ? diffs.last : null;
    final latestDiffHash = latestDiff == null
        ? 0
        : Object.hash(
            latestDiff.toolCallId,
            latestDiff.editCount,
            latestDiff.isDeleted,
            latestDiff.newText.hashCode,
            latestDiff.oldText.hashCode,
          );
    var totalEdits = 0;
    for (final diff in diffs) {
      totalEdits += diff.editCount;
    }
    return Object.hash(
      state.id,
      diffs.length,
      totalEdits,
      changes.length,
      state.deletedFilePaths.length,
      state.isBusy,
      latestDiffHash,
    );
  }

  static String? _resolveFocusedReviewToolCallId(
    SessionSnapshot? state,
    List<SessionDiffEntry> consolidatedDiffs,
    String? requestedToolCallId,
  ) {
    if (requestedToolCallId == null) return null;
    for (final diff in consolidatedDiffs) {
      if (diff.toolCallId == requestedToolCallId) {
        return requestedToolCallId;
      }
    }
    if (state == null) return requestedToolCallId;
    final ws = state.workspacePath;
    for (final rawDiff in state.allDiffs.reversed) {
      if (rawDiff.toolCallId == requestedToolCallId) {
        final targetKey = canonicalFileKey(
          DesktopWindow.resolveLocalPath(rawDiff.path, workspacePath: ws),
        );
        for (final consolidated in consolidatedDiffs) {
          final key = canonicalFileKey(
            DesktopWindow.resolveLocalPath(
              consolidated.path,
              workspacePath: ws,
            ),
          );
          if (key == targetKey) return consolidated.toolCallId;
        }
        break;
      }
    }
    return requestedToolCallId;
  }

  Future<void> _openViewSwitcher({
    required String? reviewBadge,
    required PlanProgress progress,
    required int subagentCount,
    required int changeCount,
    required String? usageBadge,
    required int logCount,
  }) async {
    final triggerBox =
        _focusSwitcherKey.currentContext?.findRenderObject() as RenderBox?;
    if (triggerBox == null) return;

    final overlay =
        Overlay.of(context).context.findRenderObject()! as RenderBox;
    final topLeft = triggerBox.localToGlobal(Offset.zero, ancestor: overlay);
    final triggerRect = topLeft & triggerBox.size;
    final screenSize = overlay.size;
    const menuWidth = 248.0;
    const edgeMargin = 12.0;
    final left = triggerRect.left.clamp(
      edgeMargin,
      (screenSize.width - menuWidth - edgeMargin).clamp(
        edgeMargin,
        double.infinity,
      ),
    );
    final isMac = Platform.isMacOS;
    final mod = isMac ? '⌘' : 'Ctrl+';

    final reviewShortcut =
        widget.commandRegistry
            ?.effectiveShortcut('view.open_review')
            ?.platformLabel ??
        '${mod}1';
    final planShortcut =
        widget.commandRegistry
            ?.effectiveShortcut('view.open_plan')
            ?.platformLabel ??
        '${mod}2';
    final changesShortcut =
        widget.commandRegistry
            ?.effectiveShortcut('view.open_changes')
            ?.platformLabel ??
        '${mod}3';
    final usageShortcut =
        widget.commandRegistry
            ?.effectiveShortcut('view.open_usage')
            ?.platformLabel ??
        '${mod}4';
    final browserShortcut =
        widget.commandRegistry
            ?.effectiveShortcut('view.open_browser')
            ?.platformLabel ??
        '${mod}5';
    final graphShortcut =
        widget.commandRegistry
            ?.effectiveShortcut('view.open_turn_graph')
            ?.platformLabel ??
        (isMac ? '⇧⌘G' : 'Ctrl+Shift+G');
    final logShortcut =
        widget.commandRegistry
            ?.effectiveShortcut('view.open_log')
            ?.platformLabel ??
        (isMac ? '⌘⇧L' : 'Ctrl+Shift+L');
    final l10n = context.l10n;

    final chosen = await showGeneralDialog<ContextPanelTab>(
      context: context,
      barrierDismissible: true,
      barrierLabel: l10n.contextPanelDismissSwitcher,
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
                      Padding(
                        padding: const EdgeInsets.fromLTRB(12, 4, 12, 5),
                        child: Text(
                          l10n.contextPanelViewHeading,
                          style: PolyglotTypography.mono(
                            colors.textMuted,
                            size: 10,
                            weight: FontWeight.w500,
                          ),
                        ),
                      ),
                      _SwitcherRow(
                        tab: ContextPanelTab.review,
                        label: l10n.tabReview,
                        badge: reviewBadge,
                        shortcut: reviewShortcut,
                        selected: widget.activeTab == ContextPanelTab.review,
                        onTap: () =>
                            Navigator.of(dialogContext)
                                .pop(ContextPanelTab.review),
                      ),
                      _SwitcherRow(
                        tab: ContextPanelTab.plan,
                        label: l10n.tabPlan,
                        badge: progress.isNotEmpty
                            ? '${progress.completed}/${progress.total}'
                            : null,
                        shortcut: planShortcut,
                        selected: widget.activeTab == ContextPanelTab.plan,
                        onTap: () =>
                            Navigator.of(dialogContext)
                                .pop(ContextPanelTab.plan),
                      ),
                      _SwitcherRow(
                        tab: ContextPanelTab.graph,
                        label: l10n.turnGraphTabTitle,
                        badge:
                            widget.activeSession != null &&
                                widget
                                    .activeSession!
                                    .state
                                    .sideBranches
                                    .isNotEmpty
                            ? '${widget.activeSession!.state.sideBranches.where((SideBranch b) => b.status == SideBranchStatus.active).length}'
                            : null,
                        shortcut: graphShortcut,
                        selected: widget.activeTab == ContextPanelTab.graph,
                        onTap: () =>
                            Navigator.of(dialogContext)
                                .pop(ContextPanelTab.graph),
                      ),
                      if (subagentCount > 0 ||
                          widget.activeTab == ContextPanelTab.subagents)
                        _SwitcherRow(
                          tab: ContextPanelTab.subagents,
                          label: l10n.tabSubagents,
                          badge: subagentCount > 0 ? '$subagentCount' : null,
                          shortcut: '',
                          selected:
                              widget.activeTab == ContextPanelTab.subagents,
                          onTap: () =>
                              Navigator.of(dialogContext)
                                  .pop(ContextPanelTab.subagents),
                        ),
                      _SwitcherRow(
                        tab: ContextPanelTab.changes,
                        label: l10n.tabChanges,
                        badge: changeCount > 0 ? '$changeCount' : null,
                        shortcut: changesShortcut,
                        selected: widget.activeTab == ContextPanelTab.changes,
                        onTap: () =>
                            Navigator.of(dialogContext)
                                .pop(ContextPanelTab.changes),
                      ),
                      if (widget.browserService != null &&
                          widget.settingsService != null)
                        _SwitcherRow(
                          tab: ContextPanelTab.browser,
                          label: l10n.tabBrowser,
                          badge:
                              widget
                                  .browserService!
                                  .authenticatedDomains
                                  .isNotEmpty
                              ? '${widget.browserService!.authenticatedDomains.length}'
                              : null,
                          shortcut: browserShortcut,
                          selected: widget.activeTab == ContextPanelTab.browser,
                          onTap: () =>
                              Navigator.of(dialogContext)
                                  .pop(ContextPanelTab.browser),
                        ),
                      _SwitcherRow(
                        tab: ContextPanelTab.usage,
                        label: l10n.tabUsage,
                        badge: usageBadge,
                        shortcut: usageShortcut,
                        selected: widget.activeTab == ContextPanelTab.usage,
                        onTap: () =>
                            Navigator.of(dialogContext)
                                .pop(ContextPanelTab.usage),
                      ),
                      if (widget.showLogTab)
                        _SwitcherRow(
                          tab: ContextPanelTab.log,
                          label: l10n.tabLog,
                          badge: logCount > 0 ? '$logCount' : null,
                          shortcut: logShortcut,
                          selected: widget.activeTab == ContextPanelTab.log,
                          onTap: () =>
                              Navigator.of(dialogContext)
                                  .pop(ContextPanelTab.log),
                        ),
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

    if (chosen != null) {
      widget.onSelectTab(chosen);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final isDark = context.isDark;
    final surfaceAlpha = widget.elevatedOverlay
        ? (isDark ? 0.90 : 0.92)
        : (isDark ? 0.64 : 0.60);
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
                  offset: const Offset(-6, 0),
                  blurRadius: 24,
                  spreadRadius: -4,
                ),
              ]
            : null,
      ),
      child: ClipRect(
        child: OverflowBox(
          alignment: Alignment.topLeft,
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
                  child: () {
                    final panelSurface = Container(
                      width: widget.width,
                      decoration: BoxDecoration(
                        color: colors.bgSubtle.withValues(alpha: surfaceAlpha),
                        border: Border(
                          left: BorderSide(
                            color: colors.borderSubtle.withValues(alpha: 0.42),
                          ),
                        ),
                      ),
                      child: !_everOpened
                          ? const SizedBox.shrink()
                          : _GatedListenableBuilder(
                              enabled: widget.isOpen,
                              listenable: widget.activeSession,
                              builder: (context) => _buildBody(
                                context,
                                colors,
                                widget.activeSession?.state,
                              ),
                            ),
                    );
                    if (!widget.elevatedOverlay) return panelSurface;
                    return BackdropFilter(
                      filter: ImageFilter.blur(sigmaX: 10, sigmaY: 10),
                      child: panelSurface,
                    );
                  }(),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildBody(
    BuildContext context,
    PolyglotColors colors,
    SessionSnapshot? state,
  ) {
    final diffs = state?.consolidatedDiffs ?? const <SessionDiffEntry>[];
    final plan = state?.plan ?? const [];
    final progress =
        state?.planProgress ??
        const PlanProgress(completed: 0, inProgress: 0, total: 0);
    final subagents = state?.subagents ?? const <SubagentRecord>[];
    final changes = state?.touchedFiles ?? const <SessionFileChange>[];
    final usage = state?.usage ?? const SessionUsage();
    final activeAgentId =
        state?.agentProfileId ?? widget.agentRegistry?.defaultAgentId ?? 'agy';
    final activeQuota = widget.agentRegistry?.quotaFor(activeAgentId);
    final String? usageBadge = usage.hasContextWindow
        ? usage.formattedPercentLabel
        : (activeQuota != null &&
                  activeQuota.groups.isNotEmpty &&
                  activeQuota.groups.first.buckets.isNotEmpty
              ? '${activeQuota.groups.first.buckets.first.remainingPercent}%'
              : null);

    final effectiveTab =
        (!widget.showLogTab && widget.activeTab == ContextPanelTab.log)
        ? ContextPanelTab.plan
        : widget.activeTab;

    final hasRemoteReviewCandidates =
        (widget.activeSession?.isRemoteMirror ?? false) && changes.isNotEmpty;
    final String? reviewBadge = diffs.isNotEmpty
        ? '${diffs.length}'
        : (widget.previewRequest != null
              ? (widget.previewRequest!.lineRangeLabel ?? '1')
              : (hasRemoteReviewCandidates ? '${changes.length}' : null));

    final l10n = context.l10n;
    final (activeLabel, activeBadge) = switch (effectiveTab) {
      ContextPanelTab.review => (l10n.tabReview, reviewBadge),
      ContextPanelTab.plan => (
        l10n.tabPlan,
        progress.isNotEmpty ? '${progress.completed}/${progress.total}' : null,
      ),
      ContextPanelTab.graph => (
        l10n.turnGraphTabTitle,
        state != null &&
                state.sideBranches.any(
                  (b) => b.status == SideBranchStatus.active,
                )
            ? '${state.sideBranches.where((b) => b.status == SideBranchStatus.active).length}'
            : null,
      ),
      ContextPanelTab.subagents => (
        l10n.tabSubagents,
        subagents.isNotEmpty ? '${subagents.length}' : null,
      ),
      ContextPanelTab.changes => (
        l10n.tabChanges,
        changes.isNotEmpty ? '${changes.length}' : null,
      ),
      ContextPanelTab.browser => (
        l10n.tabBrowser,
        widget.browserService != null &&
                widget.browserService!.authenticatedDomains.isNotEmpty
            ? '${widget.browserService!.authenticatedDomains.length}'
            : null,
      ),
      ContextPanelTab.usage => (l10n.tabUsage, usageBadge),
      ContextPanelTab.log => (l10n.tabLog, null),
    };

    final externalRefreshToken = _computeExternalRefreshToken(
      state,
      diffs,
      changes,
    );
    final effectiveFocusedToolCallId = _resolveFocusedReviewToolCallId(
      state,
      diffs,
      widget.focusedReviewToolCallId,
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Progressive-exposure single-focus header: active view switcher on
        // the left, quiet icon-only quick-jumps for other populated views on right.
        SizedBox(
          height: 44,
          child: LayoutBuilder(
            builder: (context, constraints) {
              final maxWidth = constraints.maxWidth;
              final compact = maxWidth < 340;
              final showTrailingLabels = maxWidth >= 400;
              final hPad = compact ? 8.0 : 12.0;
              final gap = compact ? 2.0 : 4.0;
              final innerWidth = (maxWidth - (hPad * 2)).clamp(
                0.0,
                double.infinity,
              );
              final maxQuickJumpsWidth = (innerWidth - 116).clamp(
                0.0,
                double.infinity,
              );

              final quickJumps = <Widget>[
                if (effectiveTab != ContextPanelTab.review &&
                    (diffs.isNotEmpty ||
                        widget.previewRequest != null ||
                        hasRemoteReviewCandidates))
                  _QuickJumpButton(
                    key: const ValueKey<String>('qj-review'),
                    tooltip: diffs.isNotEmpty
                        ? (diffs.length == 1
                              ? l10n.contextPanelReviewCountOne(diffs.length)
                              : l10n.contextPanelReviewCountMany(diffs.length))
                        : l10n.contextPanelReviewAndPreview,
                    compact: compact,
                    icon: Icon(
                      PolyglotIcons.diff,
                      size: 13.5,
                      color: colors.textMuted,
                    ),
                    trailing: StatusDot(
                      color: diffs.isNotEmpty
                          ? (diffs.any((d) => d.isPending)
                                ? colors.accentSecondary
                                : colors.statusOk)
                          : colors.accentPrimary,
                      size: 5,
                    ),
                    onTap: () => widget.onSelectTab(ContextPanelTab.review),
                  ),
                if (effectiveTab != ContextPanelTab.plan && progress.isNotEmpty)
                  _QuickJumpButton(
                    key: const ValueKey<String>('qj-plan'),
                    tooltip: l10n.contextPanelPlanProgress(
                      progress.completed,
                      progress.total,
                    ),
                    compact: compact,
                    icon: PlanRouteIcon(color: colors.textMuted, size: 13.5),
                    trailing: showTrailingLabels
                        ? Text(
                            '${progress.completed}/${progress.total}',
                            style: PolyglotTypography.monoBadge(
                              colors.textMuted,
                              size: 10,
                              weight: FontWeight.w400,
                            ),
                          )
                        : null,
                    onTap: () => widget.onSelectTab(ContextPanelTab.plan),
                  ),
                if (effectiveTab != ContextPanelTab.graph &&
                    state != null &&
                    (state.sideBranches.isNotEmpty || state.mainlineEpoch > 0))
                  _QuickJumpButton(
                    key: const ValueKey<String>('qj-graph'),
                    tooltip: l10n.turnGraphTabTitle,
                    compact: compact,
                    icon: ForkBranchGlyph(size: 13.5, color: colors.textMuted),
                    trailing:
                        state.sideBranches.any(
                          (b) => b.status == SideBranchStatus.active,
                        )
                        ? StatusDot(
                            color: colors.accentPrimary,
                            size: 5,
                            pulsing: state.sideBranches.any(
                              (b) => b.turnStatus == BranchTurnStatus.running,
                            ),
                          )
                        : null,
                    onTap: () => widget.onSelectTab(ContextPanelTab.graph),
                  ),
                if (effectiveTab != ContextPanelTab.subagents &&
                    subagents.isNotEmpty)
                  _QuickJumpButton(
                    key: const ValueKey<String>('qj-subagents'),
                    tooltip: l10n.tabSubagents,
                    compact: compact,
                    icon: Icon(
                      Icons.hub_outlined,
                      size: 13.5,
                      color: colors.textMuted,
                    ),
                    trailing: subagents.any((s) => s.status.isRunning)
                        ? StatusDot(
                            color: colors.accentPrimary,
                            size: 5,
                            pulsing: true,
                          )
                        : (showTrailingLabels
                              ? Text(
                                  '${subagents.length}',
                                  style: PolyglotTypography.monoBadge(
                                    colors.textMuted,
                                    size: 10,
                                    weight: FontWeight.w400,
                                  ),
                                )
                              : null),
                    onTap: () => widget.onSelectTab(ContextPanelTab.subagents),
                  ),
                if (effectiveTab != ContextPanelTab.changes &&
                    changes.isNotEmpty)
                  _QuickJumpButton(
                    key: const ValueKey<String>('qj-changes'),
                    tooltip: l10n.contextPanelChangesCount(changes.length),
                    compact: compact,
                    icon: Icon(
                      PolyglotIcons.changes,
                      size: 13.5,
                      color: colors.textMuted,
                    ),
                    trailing: showTrailingLabels
                        ? Text(
                            '${changes.length}',
                            style: PolyglotTypography.monoBadge(
                              colors.textMuted,
                              size: 10,
                              weight: FontWeight.w400,
                            ),
                          )
                        : null,
                    onTap: () => widget.onSelectTab(ContextPanelTab.changes),
                  ),
                if (effectiveTab != ContextPanelTab.browser &&
                    widget.browserService != null &&
                    widget.settingsService != null)
                  _QuickJumpButton(
                    key: const ValueKey<String>('qj-browser'),
                    tooltip: l10n.contextPanelBuiltInBrowser,
                    compact: compact,
                    icon: Icon(
                      Icons.public_rounded,
                      size: 13.5,
                      color: colors.textMuted,
                    ),
                    trailing:
                        widget.browserService!.authenticatedDomains.isNotEmpty
                        ? StatusDot(
                            color: colors.statusOk,
                            size: 5,
                            glow: false,
                          )
                        : null,
                    onTap: () => widget.onSelectTab(ContextPanelTab.browser),
                  ),
                if (effectiveTab != ContextPanelTab.usage)
                  _QuickJumpButton(
                    key: const ValueKey<String>('qj-usage'),
                    tooltip: usageBadge != null
                        ? l10n.contextPanelUsageBadge(usageBadge)
                        : l10n.contextPanelUsageTooltip,
                    compact: compact,
                    icon: usage.hasContextWindow
                        ? OrbitalContextRing(
                            fraction: usage.effectiveFraction,
                            size: 13.5,
                          )
                        : Icon(
                            PolyglotIcons.usage,
                            size: 13.5,
                            color: colors.textMuted,
                          ),
                    trailing: showTrailingLabels && usageBadge != null
                        ? Text(
                            usageBadge,
                            style: PolyglotTypography.monoBadge(
                              colors.textMuted,
                              size: 10,
                              weight: FontWeight.w400,
                            ),
                          )
                        : null,
                    onTap: () => widget.onSelectTab(ContextPanelTab.usage),
                  ),
              ];

              return Padding(
                padding: EdgeInsets.symmetric(horizontal: hPad),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Flexible(
                      child: Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: _FocusViewTrigger(
                          key: _focusSwitcherKey,
                          tab: effectiveTab,
                          label: activeLabel,
                          badge: activeBadge,
                          compact: compact,
                          onTap: () => _openViewSwitcher(
                            reviewBadge: reviewBadge,
                            progress: progress,
                            subagentCount: subagents.length,
                            changeCount: changes.length,
                            usageBadge: usageBadge,
                            logCount: widget.logBuffer.entries.length,
                          ),
                        ),
                      ),
                    ),
                    if (quickJumps.isNotEmpty)
                      ConstrainedBox(
                        constraints: BoxConstraints(
                          maxWidth: maxQuickJumpsWidth,
                        ),
                        child: SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              for (var i = 0; i < quickJumps.length; i++) ...[
                                if (i > 0) SizedBox(width: gap),
                                quickJumps[i],
                              ],
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
              );
            },
          ),
        ),
        Divider(
          height: 1,
          thickness: 1,
          color: colors.borderSubtle.withValues(alpha: 0.35),
        ),
        Expanded(
          child: Stack(
            fit: StackFit.expand,
            children: [
              if (effectiveTab != ContextPanelTab.review &&
                  effectiveTab != ContextPanelTab.browser)
                switch (effectiveTab) {
                  ContextPanelTab.plan => PlanTab(
                    entries: plan,
                    progress: progress,
                  ),
                  ContextPanelTab.graph => () {
                    TurnGraphTab buildGraph({
                      String? entryId,
                      bool atBottom = true,
                    }) => TurnGraphTab(
                      key: ValueKey<String>(
                        'turn-graph-${widget.activeSession?.state.id ?? 'none'}',
                      ),
                      session: widget.activeSession,
                      workspacePathCatalog: widget.workspacePathCatalog,
                      agentRegistry: widget.agentRegistry,
                      remoteAgents: widget.remoteAgents,
                      settings: widget.settings,
                      onSavedBroadcastTargetsChanged:
                          widget.settingsService != null
                          ? (slots) => unawaited(
                              widget.settingsService!.setSavedBroadcastTargets(
                                slots,
                              ),
                            )
                          : null,
                      requireBranchBypassConsent:
                          !(widget.settings?.branchBypassConsentDismissed ??
                              false),
                      onDismissBranchBypassConsent:
                          widget.settingsService != null
                          ? () => unawaited(
                              widget.settingsService!
                                  .setBranchBypassConsentDismissed(true),
                            )
                          : null,
                      focusedBranchId: widget.focusedBranchId,
                      focusRevision: widget.branchFocusRevision,
                      activeMainlineEntryId: entryId,
                      transcriptAtBottom: atBottom,
                      onSelectEntry: widget.onSelectEntry,
                      onRequestFork: widget.onRequestFork,
                      onPrefillComposer: widget.onPrefillComposer,
                      onOpenTurnGraph: widget.onOpenTurnGraph,
                      onOpenSessionPortal: widget.onOpenSessionPortal,
                      onOpenFileLink: widget.onOpenFileLink,
                      onOpenDiffInReview: widget.onInspectDiff,
                      onOpenImage: widget.onOpenImageLightbox != null
                          ? (pathOrUrl) =>
                                widget.onOpenImageLightbox!(pathOrUrl)
                          : null,
                    );
                    return widget.mainlineReadingPosition != null
                        ? ValueListenableBuilder<
                            ({String? entryId, bool atBottom})
                          >(
                            valueListenable: widget.mainlineReadingPosition!,
                            builder: (context, pos, _) => buildGraph(
                              entryId: pos.entryId,
                              atBottom: pos.atBottom,
                            ),
                          )
                        : buildGraph();
                  }(),
                  ContextPanelTab.subagents => SubagentsTab(
                    key: ValueKey<String>(
                      'subagents-${widget.activeSession?.state.id ?? 'none'}',
                    ),
                    session: widget.activeSession,
                    subagents: subagents,
                    entries: state?.entries ?? const <TranscriptEntry>[],
                    workspacePath: state?.workspacePath ?? '',
                    onOpenDiffInReview: widget.onInspectDiff,
                    onOpenFileLink: widget.onOpenFileLink,
                    onOpenImage: widget.onOpenImageLightbox != null
                        ? (pathOrUrl) => widget.onOpenImageLightbox!(pathOrUrl)
                        : null,
                  ),
                  ContextPanelTab.changes => ChangesTab(
                    changes: changes,
                    workspacePath: state?.workspacePath,
                    settings: widget.settings,
                    onInspectDiff: (toolCallId) =>
                        widget.onInspectDiff?.call(toolCallId),
                    onPreviewFile: (path) => widget.onOpenFileLink?.call(
                      FileLinkTarget(
                        path: DesktopWindow.resolveLocalPath(
                          path,
                          workspacePath: state?.workspacePath,
                        ),
                      ),
                    ),
                  ),
                  ContextPanelTab.usage => ContextUsageTab(
                    agentRegistry: widget.agentRegistry,
                    session: state,
                    settingsService: widget.settingsService,
                    isRemoteMirror:
                        widget.activeSession?.isRemoteMirror ?? false,
                    nativeAutoCompactEnvVarFor:
                        widget.nativeAutoCompactEnvVarFor,
                    onCompact: widget.activeSession != null
                        ? ({instructions}) => unawaited(
                            widget.activeSession!.compactSession(
                              instructions: instructions,
                            ),
                          )
                        : null,
                    onOpenAllUsage: widget.onOpenAllUsage,
                  ),
                  ContextPanelTab.log => LogTab(
                    logBuffer: widget.logBuffer,
                    showHeader: false,
                    buildDiagnosticsBundle: widget.buildDiagnosticsBundle,
                  ),
                  ContextPanelTab.review ||
                  ContextPanelTab.browser => const SizedBox.shrink(),
                },
              if (_everOpenedBrowser &&
                  widget.browserService != null &&
                  widget.settingsService != null)
                Offstage(
                  key: const ValueKey<String>('context-browser-pane'),
                  offstage: effectiveTab != ContextPanelTab.browser,
                  child: ExcludeFocus(
                    excluding: effectiveTab != ContextPanelTab.browser,
                    child: DockedBrowserTab(
                      browserService: widget.browserService!,
                      settingsService: widget.settingsService!,
                      onOpenSettings: widget.onOpenBrowserSettings,
                      isVisible:
                          widget.isOpen &&
                          effectiveTab == ContextPanelTab.browser,
                    ),
                  ),
                ),
              Offstage(
                key: const ValueKey<String>('context-review-pane'),
                offstage: effectiveTab != ContextPanelTab.review,
                child: ExcludeFocus(
                  excluding: effectiveTab != ContextPanelTab.review,
                  child: (diffs.isEmpty &&
                          widget.previewRequest == null &&
                          state?.remoteCatalog != null &&
                          (state!.remoteCatalog!.diffsLoading ||
                              state.remoteCatalog!.diffsError != null))
                      ? RemoteReviewDiffsStatusBanner(
                          isLoading: state.remoteCatalog!.diffsLoading,
                          error: state.remoteCatalog!.diffsError,
                          onRetry: widget.activeSession != null
                              ? () => unawaited(
                                  widget.activeSession!.loadRemoteSessionDiffs(),
                                )
                              : null,
                        )
                      : ReviewTab(
                          diffs: diffs,
                          workspacePath: state?.workspacePath,
                          previewRequest: widget.previewRequest,
                          previewRequestRevision: widget.previewRequestRevision,
                          focusedToolCallId: effectiveFocusedToolCallId,
                          focusRevision: widget.reviewFocusRevision,
                          externalRefreshToken: externalRefreshToken,
                          onOpenFileLink: widget.onOpenFileLink,
                          onOpenImageLightbox: widget.onOpenImageLightbox,
                          settings: widget.settings,
                          remoteFileReader: widget.remoteFileReader,
                          remoteFileWriter: widget.remoteFileWriter,
                          remoteNodeId: widget.remoteNodeId,
                          remoteNodeName: widget.remoteNodeName,
                        ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

Widget _tabIcon(ContextPanelTab tab, Color color, double size) => switch (tab) {
  ContextPanelTab.review => Icon(PolyglotIcons.diff, size: size, color: color),
  ContextPanelTab.plan => PlanRouteIcon(color: color, size: size),
  ContextPanelTab.graph => ForkBranchGlyph(size: size, color: color),
  ContextPanelTab.subagents => Icon(
    Icons.hub_outlined,
    size: size,
    color: color,
  ),
  ContextPanelTab.changes => Icon(
    PolyglotIcons.changes,
    size: size,
    color: color,
  ),
  ContextPanelTab.browser => Icon(
    Icons.public_rounded,
    size: size,
    color: color,
  ),
  ContextPanelTab.usage => Icon(PolyglotIcons.usage, size: size, color: color),
  ContextPanelTab.log => Icon(PolyglotIcons.terminal, size: size, color: color),
};

final class _FocusViewTrigger extends StatefulWidget {
  const _FocusViewTrigger({
    super.key,
    required this.tab,
    required this.label,
    required this.onTap,
    this.badge,
    this.compact = false,
  });

  final ContextPanelTab tab;
  final String label;
  final String? badge;
  final VoidCallback onTap;
  final bool compact;

  @override
  State<_FocusViewTrigger> createState() => _FocusViewTriggerState();
}

final class _FocusViewTriggerState extends State<_FocusViewTrigger> {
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
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: colors.bgHover.withValues(alpha: 0.5),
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
              padding: EdgeInsets.symmetric(
                horizontal: widget.compact ? 6 : 8,
                vertical: 5,
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  _tabIcon(widget.tab, colors.accentPrimary, 13.5),
                  SizedBox(width: widget.compact ? 5 : 7),
                  Flexible(
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.baseline,
                      textBaseline: TextBaseline.alphabetic,
                      children: [
                        Flexible(
                          child: Text(
                            widget.label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: PolyglotTypography.uiLabel(
                              colors.textPrimary,
                              size: 12.5,
                              weight: FontWeight.w600,
                            ),
                          ),
                        ),
                        if (widget.badge != null) ...[
                          SizedBox(width: widget.compact ? 4 : 6),
                          ConstrainedBox(
                            constraints: BoxConstraints(
                              maxWidth: widget.compact ? 46 : 72,
                            ),
                            child: Text(
                              widget.badge!,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: PolyglotTypography.monoBadge(
                                colors.accentPrimary,
                                size: 11,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(width: 4),
                  Icon(
                    PolyglotIcons.chevronDown,
                    size: 13.5,
                    color: colors.textMuted,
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

final class _QuickJumpButton extends StatefulWidget {
  const _QuickJumpButton({
    super.key,
    required this.tooltip,
    required this.icon,
    this.trailing,
    this.compact = false,
    required this.onTap,
  });

  final String tooltip;
  final Widget icon;
  final Widget? trailing;
  final bool compact;
  final VoidCallback onTap;

  @override
  State<_QuickJumpButton> createState() => _QuickJumpButtonState();
}

final class _QuickJumpButtonState extends State<_QuickJumpButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final radius = BorderRadius.circular(6);
    return Tooltip(
      message: widget.tooltip,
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
                      color: colors.bgHover,
                      borderRadius: radius,
                    ),
                  ),
                ),
              ),
              Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: widget.compact ? 4 : 6,
                  vertical: 4,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    widget.icon,
                    if (widget.trailing != null) ...[
                      SizedBox(width: widget.compact ? 3 : 4),
                      widget.trailing!,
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
}

final class _SwitcherRow extends StatefulWidget {
  const _SwitcherRow({
    required this.tab,
    required this.label,
    required this.shortcut,
    required this.selected,
    required this.onTap,
    this.badge,
  });

  final ContextPanelTab tab;
  final String label;
  final String? badge;
  final String shortcut;
  final bool selected;
  final VoidCallback onTap;

  @override
  State<_SwitcherRow> createState() => _SwitcherRowState();
}

final class _SwitcherRowState extends State<_SwitcherRow> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final radius = BorderRadius.circular(8);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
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
                    color: widget.selected
                        ? colors.bgAccentSubtle.withValues(alpha: 0.65)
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
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 7),
                child: Row(
                  children: [
                    _tabIcon(
                      widget.tab,
                      widget.selected
                          ? colors.accentPrimary
                          : colors.textSecondary,
                      14,
                    ),
                    const SizedBox(width: 9),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.baseline,
                      textBaseline: TextBaseline.alphabetic,
                      children: [
                        Text(
                          widget.label,
                          style: PolyglotTypography.uiLabel(
                            colors.textPrimary,
                            size: 12.5,
                            weight: widget.selected
                                ? FontWeight.w600
                                : FontWeight.w500,
                          ),
                        ),
                        if (widget.badge != null) ...[
                          const SizedBox(width: 6),
                          Text(
                            widget.badge!,
                            style: PolyglotTypography.monoBadge(
                              widget.selected
                                  ? colors.accentPrimary
                                  : colors.textMuted,
                              size: 11,
                            ),
                          ),
                        ],
                      ],
                    ),
                    const Spacer(),
                    Text(
                      widget.shortcut,
                      style: PolyglotTypography.monoBadge(
                        colors.textMuted,
                        size: 10,
                        weight: FontWeight.w400,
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

/// Subscribes to [listenable] strictly while [enabled] is true so a collapsed
/// [ContextPanel] incurs zero listener callbacks or subtree rebuilds during
/// high-frequency transcript streaming, while preserving mounted tab state.
final class _GatedListenableBuilder extends StatefulWidget {
  const _GatedListenableBuilder({
    required this.enabled,
    required this.listenable,
    required this.builder,
  });

  final bool enabled;
  final Listenable? listenable;
  final WidgetBuilder builder;

  @override
  State<_GatedListenableBuilder> createState() =>
      _GatedListenableBuilderState();
}

final class _GatedListenableBuilderState
    extends State<_GatedListenableBuilder> {
  @override
  void initState() {
    super.initState();
    if (widget.enabled) {
      widget.listenable?.addListener(_handleChange);
    }
  }

  @override
  void didUpdateWidget(covariant _GatedListenableBuilder oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.listenable != widget.listenable ||
        oldWidget.enabled != widget.enabled) {
      if (oldWidget.enabled) {
        oldWidget.listenable?.removeListener(_handleChange);
      }
      if (widget.enabled) {
        widget.listenable?.addListener(_handleChange);
      }
    }
  }

  void _handleChange() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    if (widget.enabled) {
      widget.listenable?.removeListener(_handleChange);
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context);
}
