import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:polyglot_core/polyglot_core.dart' show SourceAnchor;

import '../../agents/agent_registry.dart';
import '../../agents/composer_attachment.dart';
import '../../infra/desktop_window.dart';
import '../../knowledge/knowledge_service.dart';
import '../../l10n/l10n.dart';
import '../../services/app_settings.dart';
import '../../services/command_registry.dart';
import '../../services/external_mcp_service.dart';
import '../../services/local_api_service.dart';
import '../../services/workspace_service.dart';
import '../../session/agent_state_event.dart';
import '../../session/session_controller.dart';
import '../../session/session_manager.dart';
import '../../session/transcript_models.dart';
import '../design/atmosphere_backdrop.dart';
import '../design/glow_layer.dart';
import '../design/polyglot_theme.dart';
import '../features/approval/cross_session_approval_bar.dart';
import '../features/quick_prompt/quick_prompt_window.dart';
import '../knowledge/knowledge_card_pill.dart';
import '../knowledge/knowledge_jump_breadcrumb.dart';
import '../knowledge/knowledge_ui_models.dart';
import '../knowledge/session_curation_pill.dart';
import 'remote_shell_coordinator.dart';
import 'shell_layout_coordinator.dart';
import 'telemetry_status_bar.dart';
import 'title_bar.dart';

/// Builds the integrated desktop [PolyglotTitleBar] for remote mirrors,
/// empty-state drafts, or local active sessions.
///
/// Origin: ADR 0010 (Wave 2d) — extracted from `AppShell._buildTitleBar`.
Widget buildShellTitleBar({
  required SessionController? activeSession,
  required PolyglotColors colors,
  required CommandRegistry commandRegistry,
  required AppSettings settings,
  required RemoteShellCoordinator remoteCoordinator,
  KnowledgeService? knowledgeService,
  SessionManager? sessionManager,
  KnowledgeJumpBreadcrumbController? jumpBreadcrumbs,
  void Function(SourceAnchor anchor, {String? sourceLabel})? onJumpToAnchor,
  ValueChanged<KnowledgeJumpOrigin>? onReturnToJumpOrigin,
  required bool isSidebarOpen,
  required bool isContextPanelOpen,
  required bool isPaletteOpen,
  required bool isMaximized,
  required VoidCallback onToggleSidebar,
  required VoidCallback onToggleContextPanel,
  required VoidCallback onOpenPalette,
  required VoidCallback onToggleChainOfThought,
  required VoidCallback onToggleQuickPromptMode,
  required VoidCallback onOpenPlanPanel,
  required Future<void> Function(SessionController session) onOpenForkReview,
}) {
  final sidebarShortcut = commandRegistry
      .effectiveShortcut('view.toggle_sidebar')
      ?.platformLabel;
  final contextShortcut = commandRegistry
      .effectiveShortcut('view.toggle_context_panel')
      ?.platformLabel;
  final paletteShortcut = commandRegistry
      .effectiveShortcut('palette.toggle')
      ?.platformLabel;
  final quickPromptShortcut = settings.quickPromptHotkey.platformLabel;
  final showQuickPromptButton = settings.quickPromptEnabled;

  Widget withKnowledgeChrome({
    String? activeSessionId,
    String? activeNodeId,
    required Widget Function(Widget? knowledgePill, Widget? jumpBreadcrumb)
    builder,
  }) {
    final listenables = <Listenable>[
      ?knowledgeService,
      ?jumpBreadcrumbs,
    ];
    Widget buildInner() {
      final activeFolderId =
          (knowledgeService != null &&
              activeSessionId != null &&
              activeSessionId.trim().isNotEmpty)
          ? knowledgeService
                .findOverlayForSession(activeSessionId, nodeId: activeNodeId)
                ?.folderId
          : null;
      final hasKbActivity =
          knowledgeService != null &&
          findLatestKnowledgeCardActivity(
                knowledgeService: knowledgeService,
                activeFolderId: activeFolderId,
              ) !=
              null;
      final kbPill = hasKbActivity
          ? KnowledgeCardPill(
              knowledgeService: knowledgeService,
              sessionManager: sessionManager,
              activeSessionId: activeSessionId,
              activeNodeId: activeNodeId,
              onJumpToAnchor: onJumpToAnchor,
            )
          : null;
      final breadcrumb =
          jumpBreadcrumbs != null &&
              onReturnToJumpOrigin != null &&
              jumpBreadcrumbs.isNotEmpty
          ? KnowledgeJumpBreadcrumb(
              controller: jumpBreadcrumbs,
              onReturnToOrigin: onReturnToJumpOrigin,
            )
          : null;
      return builder(kbPill, breadcrumb);
    }

    if (listenables.isEmpty) return buildInner();
    return ListenableBuilder(
      listenable: Listenable.merge(listenables),
      builder: (context, _) => buildInner(),
    );
  }

  final activeRemote = remoteCoordinator.activeSession;
  if (activeRemote != null && remoteCoordinator.isConnected) {
    final node = remoteCoordinator.activeNode;
    final mirror = remoteCoordinator.activeMirror;
    final header = mirror?.header;
    final wsPath = header?.workspacePath ?? '';
    final wsLabel = wsPath.isNotEmpty
        ? DesktopWindow.crossOsBasename(wsPath)
        : null;
    final isBusy =
        mirror?.status == 'running' || mirror?.status == 'connecting';
    final statusColor = switch (mirror?.status) {
      'running' || 'connecting' => colors.accentPrimary,
      'needsPermission' || 'needs_permission' => colors.accentSecondary,
      'error' => colors.statusDanger,
      _ => colors.statusOk,
    };
    return withKnowledgeChrome(
      activeSessionId: activeRemote.sessionId,
      activeNodeId: activeRemote.nodeId,
      builder: (kbPill, breadcrumb) => PolyglotTitleBar(
        isSidebarOpen: isSidebarOpen,
        isContextPanelOpen: isContextPanelOpen,
        isPaletteOpen: isPaletteOpen,
        isMaximized: isMaximized,
        onToggleSidebar: onToggleSidebar,
        onToggleContextPanel: onToggleContextPanel,
        onOpenPalette: onOpenPalette,
        showChainOfThought: settings.showChainOfThought,
        onToggleChainOfThought: onToggleChainOfThought,
        onOpenQuickPrompt: showQuickPromptButton
            ? onToggleQuickPromptMode
            : null,
        quickPromptShortcutLabel: quickPromptShortcut,
        sidebarShortcutLabel: sidebarShortcut,
        contextPanelShortcutLabel: contextShortcut,
        paletteShortcutLabel: paletteShortcut,
        remoteNodeLabel: node?.name ?? activeRemote.nodeId,
        workspaceLabel: wsLabel,
        sessionTitle: header?.title ?? activeRemote.sessionId,
        statusColor: statusColor,
        isBusy: isBusy,
        curationPill: knowledgeService != null
            ? SessionCurationPill(
                knowledgeService: knowledgeService,
                sessionId: activeRemote.sessionId,
                nodeId: activeRemote.nodeId,
                sessionTitle: header?.title,
              )
            : null,
        knowledgePill: kbPill,
        jumpBreadcrumb: breadcrumb,
      ),
    );
  }

  if (activeSession == null) {
    return withKnowledgeChrome(
      builder: (kbPill, breadcrumb) => PolyglotTitleBar(
        isSidebarOpen: isSidebarOpen,
        isContextPanelOpen: isContextPanelOpen,
        isPaletteOpen: isPaletteOpen,
        isMaximized: isMaximized,
        onToggleSidebar: onToggleSidebar,
        onToggleContextPanel: onToggleContextPanel,
        onOpenPalette: onOpenPalette,
        showChainOfThought: settings.showChainOfThought,
        onToggleChainOfThought: onToggleChainOfThought,
        onOpenQuickPrompt: showQuickPromptButton
            ? onToggleQuickPromptMode
            : null,
        quickPromptShortcutLabel: quickPromptShortcut,
        sidebarShortcutLabel: sidebarShortcut,
        contextPanelShortcutLabel: contextShortcut,
        paletteShortcutLabel: paletteShortcut,
        knowledgePill: kbPill,
        jumpBreadcrumb: breadcrumb,
      ),
    );
  }

  return SessionTitleBarBridge(
    session: activeSession,
    builder: (context, state) {
      final statusColor = switch (state.activityState) {
        AgentActivityState.thinking ||
        AgentActivityState.talking ||
        AgentActivityState.working => colors.accentPrimary,
        AgentActivityState.needsPermission => colors.accentSecondary,
        AgentActivityState.error => colors.statusDanger,
        AgentActivityState.done => colors.statusOk,
        AgentActivityState.idle => colors.statusOk,
      };
      final wsLabel = state.hasWorkspace
          ? (p.basename(p.normalize(state.workspacePath)).isNotEmpty
                ? p.basename(p.normalize(state.workspacePath))
                : state.workspacePath)
          : null;
      return withKnowledgeChrome(
        activeSessionId: state.id,
        builder: (kbPill, breadcrumb) => PolyglotTitleBar(
          isSidebarOpen: isSidebarOpen,
          isContextPanelOpen: isContextPanelOpen,
          isPaletteOpen: isPaletteOpen,
          isMaximized: isMaximized,
          onToggleSidebar: onToggleSidebar,
          onToggleContextPanel: onToggleContextPanel,
          onOpenPalette: onOpenPalette,
          showChainOfThought: settings.showChainOfThought,
          onToggleChainOfThought: onToggleChainOfThought,
          onOpenQuickPrompt: showQuickPromptButton
              ? onToggleQuickPromptMode
              : null,
          quickPromptShortcutLabel: quickPromptShortcut,
          sidebarShortcutLabel: sidebarShortcut,
          contextPanelShortcutLabel: contextShortcut,
          paletteShortcutLabel: paletteShortcut,
          workspaceLabel: wsLabel,
          sessionTitle: state.title ?? context.l10n.newSession,
          activeProviderKind: activeSession.profile.providerKind,
          statusColor: statusColor,
          isBusy: state.isBusy,
          planProgress: state.planProgress,
          onOpenPlan: onOpenPlanPanel,
          onForkReview: () => unawaited(onOpenForkReview(activeSession)),
          curationPill: knowledgeService != null
              ? SessionCurationPill(
                  knowledgeService: knowledgeService,
                  sessionId: state.id,
                  sessionTitle: state.title,
                )
              : null,
          knowledgePill: kbPill,
          jumpBreadcrumb: breadcrumb,
        ),
      );
    },
  );
}

/// Selective listener bridge for [PolyglotTitleBar] that ignores streaming
/// text/tool chunks and only triggers a titlebar rebuild when header-visible
/// fields (title, activity state, busy flag, workspace, provider, plan counts)
/// actually change.
final class SessionTitleBarBridge extends StatefulWidget {
  const SessionTitleBarBridge({
    super.key,
    required this.session,
    required this.builder,
  });

  final SessionController session;
  final Widget Function(BuildContext context, SessionSnapshot state) builder;

  @override
  State<SessionTitleBarBridge> createState() => _SessionTitleBarBridgeState();
}

final class _SessionTitleBarBridgeState extends State<SessionTitleBarBridge> {
  late Object _lastSignature;

  static Object _signatureFor(SessionController controller) {
    final s = controller.state;
    final p = s.planProgress;
    return Object.hash(
      s.id,
      s.title,
      s.workspacePath,
      s.activityState,
      s.isBusy,
      controller.profile.providerKind,
      p.completed,
      p.inProgress,
      p.total,
    );
  }

  @override
  void initState() {
    super.initState();
    _lastSignature = _signatureFor(widget.session);
    widget.session.addListener(_onChanged);
  }

  @override
  void didUpdateWidget(covariant SessionTitleBarBridge oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.session != widget.session) {
      oldWidget.session.removeListener(_onChanged);
      _lastSignature = _signatureFor(widget.session);
      widget.session.addListener(_onChanged);
    }
  }

  void _onChanged() {
    if (!mounted) return;
    final next = _signatureFor(widget.session);
    if (next == _lastSignature) return;
    _lastSignature = next;
    setState(() {});
  }

  @override
  void dispose() {
    widget.session.removeListener(_onChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      widget.builder(context, widget.session.state);
}

/// Bottom telemetry status footer tracking either the active local/remote
/// session or the idle workspace git branch.
final class ShellTelemetryFooter extends StatelessWidget {
  const ShellTelemetryFooter({
    super.key,
    required this.effectiveSession,
    required this.workspaceService,
    required this.remoteNodeName,
    required this.onOpenUsage,
    required this.onPickWorkspace,
  });

  final SessionController? effectiveSession;
  final WorkspaceService workspaceService;
  final String? remoteNodeName;
  final VoidCallback onOpenUsage;
  final Future<void> Function({SessionController? targetSession})
  onPickWorkspace;

  @override
  Widget build(BuildContext context) {
    final session = effectiveSession;
    if (session != null) {
      return RepaintBoundary(
        child: ListenableBuilder(
          listenable: Listenable.merge([session, workspaceService]),
          builder: (context, _) {
            final snap = session.state;
            final branch = session.isRemoteMirror
                ? null
                : workspaceService
                      .resolveWorkspaceInfo(snap.workspacePath)
                      ?.branch;
            return TelemetryStatusBar(
              session: snap,
              gitBranch: branch,
              remoteNodeLabel: session.isRemoteMirror ? remoteNodeName : null,
              onOpenUsage: onOpenUsage,
              onCompact: ({instructions}) =>
                  unawaited(session.compactSession(instructions: instructions)),
              onSelectWorkspace: session.isRemoteMirror
                  ? null
                  : () => unawaited(onPickWorkspace(targetSession: session)),
            );
          },
        ),
      );
    }

    return RepaintBoundary(
      child: ListenableBuilder(
        listenable: workspaceService,
        builder: (context, _) {
          final wsPath = workspaceService.activeWorkspacePath;
          final branch = wsPath != null
              ? workspaceService.resolveWorkspaceInfo(wsPath)?.branch
              : null;
          return TelemetryStatusBar(
            session: null,
            fallbackWorkspacePath: wsPath,
            gitBranch: branch,
            onSelectWorkspace: () => unawaited(onPickWorkspace()),
          );
        },
      ),
    );
  }
}

/// Floating bottom approval banner for pending cross-session local API
/// dispatches.
final class ShellCrossSessionApprovalOverlay extends StatelessWidget {
  const ShellCrossSessionApprovalOverlay({
    super.key,
    required this.localApiService,
    required this.onJumpToSession,
  });

  final PolyglotLocalApiService localApiService;
  final ValueChanged<String> onJumpToSession;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<List<PendingCrossSessionDispatch>>(
      valueListenable: localApiService.pendingDispatches,
      builder: (context, dispatches, _) {
        if (dispatches.isEmpty) {
          return const SizedBox.shrink();
        }
        final current = dispatches.first;
        return Positioned(
          left: 24,
          right: 24,
          bottom: 20,
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 680),
              child: CrossSessionApprovalBar(
                request: current,
                additionalPendingCount: dispatches.length - 1,
                onJumpToSession: onJumpToSession,
                onDecide: (decision) =>
                    localApiService.resolveDispatch(current.id, decision),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Floating bottom approval card for pending external MCP tool challenges
/// emitted by `polyglot-keyring` (`PLG-9`).
final class ShellExternalMcpApprovalOverlay extends StatelessWidget {
  const ShellExternalMcpApprovalOverlay({
    super.key,
    required this.externalMcpService,
  });

  final ExternalMcpService externalMcpService;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<List<PendingExternalMcpApproval>>(
      valueListenable: externalMcpService.pendingApprovals,
      builder: (context, approvals, _) {
        if (approvals.isEmpty) {
          return const SizedBox.shrink();
        }
        final current = approvals.first;
        final challenge = current.challenge;
        final colors = context.colors;
        final accent = challenge.destructive
            ? colors.statusDanger
            : colors.accentPrimary;

        return Positioned(
          left: 24,
          right: 24,
          bottom: 20,
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 660),
              child: Container(
                padding: const EdgeInsets.fromLTRB(16, 13, 16, 13),
                decoration: BoxDecoration(
                  color: colors.bgElevated,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: accent.withValues(alpha: 0.55)),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.28),
                      blurRadius: 24,
                      offset: const Offset(0, 10),
                    ),
                  ],
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        Icon(
                          challenge.destructive
                              ? Icons.warning_amber_rounded
                              : Icons.extension_outlined,
                          size: 16,
                          color: accent,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'External MCP Approval · ${challenge.connectorId}/${challenge.toolName}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: PolyglotTypography.uiLabel(
                              colors.textPrimary,
                              size: 13,
                              weight: FontWeight.w600,
                            ),
                          ),
                        ),
                        if (challenge.destructive) ...[
                          const SizedBox(width: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: colors.statusDanger.withValues(
                                alpha: 0.14,
                              ),
                              borderRadius: BorderRadius.circular(5),
                            ),
                            child: Text(
                              'DESTRUCTIVE',
                              style: PolyglotTypography.monoBadge(
                                colors.statusDanger,
                                size: 9.5,
                              ),
                            ),
                          ),
                        ],
                        if (approvals.length > 1) ...[
                          const SizedBox(width: 8),
                          Text(
                            '+${approvals.length - 1} more',
                            style: PolyglotTypography.mono(
                              colors.textMuted,
                              size: 10.5,
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(
                      challenge.summary,
                      style: PolyglotTypography.uiLabel(
                        colors.textSecondary,
                        size: 12,
                        weight: FontWeight.w400,
                      ).copyWith(height: 1.4),
                    ),
                    const SizedBox(height: 12),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        TextButton(
                          onPressed: () => externalMcpService.resolveApproval(
                            current.id,
                            false,
                          ),
                          child: Text(
                            'Deny',
                            style: PolyglotTypography.uiLabel(
                              colors.textSecondary,
                              size: 12,
                              weight: FontWeight.w500,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        FilledButton(
                          onPressed: () => externalMcpService.resolveApproval(
                            current.id,
                            true,
                          ),
                          style: FilledButton.styleFrom(
                            backgroundColor: accent,
                            foregroundColor: colors.accentOnPrimary,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 8,
                            ),
                          ),
                          child: const Text('Approve Once'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Non-blocking Aerospace overlay displayed while dragging files or images
/// from Explorer / Finder over the Polyglot window (M4-F).
final class ShellWindowDropOverlay extends StatelessWidget {
  const ShellWindowDropOverlay({super.key, required this.isDragging});

  final ValueNotifier<bool> isDragging;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: isDragging,
      builder: (context, active, _) {
        if (!active) return const SizedBox.shrink();
        final colors = context.colors;
        final l10n = context.l10n;
        return IgnorePointer(
          child: Container(
            color: colors.bgCanvas.withValues(
              alpha: context.isDark ? 0.78 : 0.82,
            ),
            padding: const EdgeInsets.all(24),
            child: Center(
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 28,
                  vertical: 22,
                ),
                decoration: BoxDecoration(
                  color: colors.bgElevated,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                    color: colors.accentPrimary.withValues(alpha: 0.75),
                    width: 1.5,
                  ),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.file_upload_outlined,
                      size: 28,
                      color: colors.accentPrimary,
                    ),
                    const SizedBox(height: 10),
                    Text(
                      l10n.composerDropOverlayTitle,
                      style: PolyglotTypography.uiLabel(
                        colors.textPrimary,
                        size: 14,
                        weight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      l10n.composerDropOverlaySubtitle,
                      style: PolyglotTypography.uiLabel(
                        colors.textMuted,
                        size: 12,
                        weight: FontWeight.w400,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Invisible 8px-wide drag handle straddling a panel seam that reveals a subtle
/// 2px aerospace accent hairline on hover/drag and resets width on double-click.
final class ShellPanelResizeHandle extends StatefulWidget {
  const ShellPanelResizeHandle({
    super.key,
    required this.tooltip,
    required this.onDragStart,
    required this.onDragUpdate,
    required this.onDragEnd,
    required this.onReset,
  });

  final String tooltip;
  final VoidCallback onDragStart;
  final ValueChanged<double> onDragUpdate;
  final VoidCallback onDragEnd;
  final VoidCallback onReset;

  @override
  State<ShellPanelResizeHandle> createState() => _ShellPanelResizeHandleState();
}

final class _ShellPanelResizeHandleState extends State<ShellPanelResizeHandle> {
  bool _hovered = false;
  bool _dragging = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final active = _hovered || _dragging;
    return Tooltip(
      message: widget.tooltip,
      waitDuration: const Duration(milliseconds: 900),
      child: MouseRegion(
        cursor: SystemMouseCursors.resizeColumn,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          behavior: HitTestBehavior.translucent,
          onDoubleTap: widget.onReset,
          onHorizontalDragStart: (_) {
            setState(() => _dragging = true);
            widget.onDragStart();
          },
          onHorizontalDragUpdate: (details) =>
              widget.onDragUpdate(details.delta.dx),
          onHorizontalDragEnd: (_) {
            setState(() => _dragging = false);
            widget.onDragEnd();
          },
          onHorizontalDragCancel: () {
            setState(() => _dragging = false);
            widget.onDragEnd();
          },
          child: SizedBox(
            width: 8,
            child: Center(
              child: AnimatedContainer(
                duration: PolyglotMotion.fast(context),
                width: active ? 2 : 0,
                color: active
                    ? colors.accentPrimary.withValues(
                        alpha: _dragging ? 0.85 : 0.45,
                      )
                    : colors.accentPrimary.withValues(alpha: 0.0),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Full-window fallback Quick-Prompt surface rendered when native isolated
/// Quick-Prompt window hosting is unavailable.
///
/// Origin: ADR 0010 (Wave 2d) — extracted from `AppShell.build`.
final class ShellQuickPromptFallbackView extends StatelessWidget {
  const ShellQuickPromptFallbackView({
    super.key,
    required this.isWindowFocused,
    required this.settings,
    required this.sessionManager,
    required this.agentRegistry,
    required this.settingsService,
    required this.initialTargetSessionId,
    required this.initialWindowHeight,
    required this.initialAttachmentPaths,
    required this.droppedFilesStream,
    required this.isDraggingOver,
    required this.autoDetectOnInit,
    required this.onSubmitPrompt,
    required this.onExpandToMain,
    required this.onDismiss,
  });

  final bool isWindowFocused;
  final AppSettings settings;
  final SessionManager sessionManager;
  final AgentRegistry agentRegistry;
  final SettingsService settingsService;
  final String? initialTargetSessionId;
  final double initialWindowHeight;
  final List<String> initialAttachmentPaths;
  final Stream<List<String>> droppedFilesStream;
  final ValueNotifier<bool> isDraggingOver;
  final bool autoDetectOnInit;
  final Future<SessionController?> Function({
    required String text,
    required List<ComposerAttachment> attachments,
    required String? targetSessionId,
    required String agentId,
  })
  onSubmitPrompt;
  final ValueChanged<String?> onExpandToMain;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    return PolyglotWindowScope(
      isWindowFocused: isWindowFocused,
      glowEnabled: settings.glowEffectsEnabled,
      fileIconThemeId: settings.fileIconThemeId,
      accentId: settings.accentColorId,
      child: Stack(
        fit: StackFit.expand,
        children: [
          QuickPromptWindow(
            sessionManager: sessionManager,
            agentRegistry: agentRegistry,
            settingsService: settingsService,
            initialTargetSessionId: initialTargetSessionId,
            initialWindowHeight: initialWindowHeight,
            initialAttachmentPaths: initialAttachmentPaths,
            droppedFilesStream: droppedFilesStream,
            onSubmitPrompt: onSubmitPrompt,
            onExpandToMain: onExpandToMain,
            onDismiss: onDismiss,
            onPreferredHeightChanged: (height) {
              if (autoDetectOnInit) {
                DesktopWindow.resizeQuickPromptWindow(height: height);
              }
            },
          ),
          ShellWindowDropOverlay(isDragging: isDraggingOver),
        ],
      ),
    );
  }
}

/// Three-pane desktop workbench scaffold wrapping the atmosphere backdrop,
/// title bar, animated center pane, docked/floating sidebars with resize
/// handles, and optional telemetry footer.
///
/// Origin: ADR 0010 (Wave 2d) — extracted from `AppShell.build` while keeping
/// every `ValueKey` (`shell-center`, `shell-backdrop`, `shell-sidebar`,
/// `shell-sidebar-handle`, `shell-context`, `shell-context-handle`) intact.
final class ShellWorkbenchStage extends StatelessWidget {
  const ShellWorkbenchStage({
    super.key,
    required this.isEmptyState,
    required this.remoteMode,
    required this.enableAmbientIdle,
    required this.settings,
    required this.settingsService,
    required this.layout,
    required this.metrics,
    required this.titleBar,
    required this.centerContent,
    required this.sidebar,
    required this.contextPanel,
    required this.footer,
  });

  final bool isEmptyState;
  final bool remoteMode;
  final bool enableAmbientIdle;
  final AppSettings settings;
  final SettingsService settingsService;
  final ShellLayoutCoordinator layout;
  final ShellPanelLayoutMetrics metrics;
  final Widget titleBar;
  final Widget centerContent;
  final Widget sidebar;
  final Widget contextPanel;
  final Widget? footer;

  @override
  Widget build(BuildContext context) {
    final anyFloatingOverlayOpen =
        metrics.floatPanels &&
        (metrics.effectiveSidebarOpen || metrics.effectiveContextOpen);

    final sidebarHandle = ShellPanelResizeHandle(
      tooltip: context.l10n.dragResizeSidebarTooltip,
      onDragStart: () => layout.startSidebarDrag(metrics.sidebarWidth),
      onDragUpdate: (dx) => layout.updateSidebarDrag(
        dx,
        fallbackWidth: metrics.sidebarWidth,
        maxWidth: metrics.sidebarMax,
      ),
      onDragEnd: () {
        final finalWidth = layout.endSidebarDrag();
        if (finalWidth != null) {
          unawaited(settingsService.setSidebarWidth(finalWidth));
        }
      },
      onReset: () {
        layout.resetSidebarDrag();
        unawaited(
          settingsService.setSidebarWidth(AppSettings.defaultSidebarWidth),
        );
      },
    );

    final contextHandle = ShellPanelResizeHandle(
      tooltip: context.l10n.dragResizePanelTooltip,
      onDragStart: () => layout.startContextDrag(metrics.contextPanelWidth),
      onDragUpdate: (dx) => layout.updateContextDrag(
        dx,
        fallbackWidth: metrics.contextPanelWidth,
        maxWidth: metrics.contextMax,
      ),
      onDragEnd: () {
        final finalWidth = layout.endContextDrag();
        if (finalWidth != null) {
          unawaited(settingsService.setContextPanelWidth(finalWidth));
        }
      },
      onReset: () {
        layout.resetContextDrag();
        unawaited(
          settingsService.setContextPanelWidth(
            AppSettings.defaultContextPanelWidth,
          ),
        );
      },
    );

    return AstrodynamicsBackdropStage(
      active: isEmptyState,
      remoteMode: remoteMode,
      pluginId: settings.atmospherePluginId,
      pluginOptions: settings.atmospherePluginOptions,
      enableAmbientIdle: enableAmbientIdle,
      dimChild: false,
      child: Column(
        children: [
          RepaintBoundary(child: titleBar),
          Expanded(
            child: Stack(
              fit: StackFit.expand,
              children: [
                Positioned.fill(
                  key: const ValueKey<String>('shell-center'),
                  child: AnimatedPadding(
                    duration: layout.isResizingAnyPanel
                        ? Duration.zero
                        : PolyglotMotion.normal(context),
                    curve: PolyglotMotion.easeOut,
                    padding: EdgeInsets.only(
                      left:
                          (!metrics.floatPanels && metrics.effectiveSidebarOpen)
                          ? metrics.sidebarWidth
                          : 0,
                      right:
                          (!metrics.floatPanels && metrics.effectiveContextOpen)
                          ? metrics.contextPanelWidth
                          : 0,
                    ),
                    child: RepaintBoundary(child: centerContent),
                  ),
                ),
                if (anyFloatingOverlayOpen)
                  Positioned.fill(
                    key: const ValueKey<String>('shell-backdrop'),
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: layout.dismissFloatingOverlays,
                      child: ColoredBox(
                        color: Colors.black.withValues(
                          alpha: context.isDark ? 0.34 : 0.14,
                        ),
                      ),
                    ),
                  ),
                Positioned(
                  key: const ValueKey<String>('shell-sidebar'),
                  top: 0,
                  bottom: 0,
                  left: 0,
                  child: RepaintBoundary(child: sidebar),
                ),
                if (metrics.effectiveSidebarOpen)
                  Positioned(
                    key: const ValueKey<String>('shell-sidebar-handle'),
                    top: 0,
                    bottom: 0,
                    left: metrics.sidebarWidth - 4,
                    child: sidebarHandle,
                  ),
                Positioned(
                  key: const ValueKey<String>('shell-context'),
                  top: 0,
                  bottom: 0,
                  right: 0,
                  child: RepaintBoundary(child: contextPanel),
                ),
                if (metrics.effectiveContextOpen)
                  Positioned(
                    key: const ValueKey<String>('shell-context-handle'),
                    top: 0,
                    bottom: 0,
                    right: metrics.contextPanelWidth - 4,
                    child: contextHandle,
                  ),
              ],
            ),
          ),
          ?footer,
        ],
      ),
    );
  }
}
