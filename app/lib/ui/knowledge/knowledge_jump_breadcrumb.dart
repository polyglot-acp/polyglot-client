import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';

import '../../knowledge/knowledge_service.dart';
import '../../session/session_controller.dart';
import '../design/polyglot_icons.dart';
import '../design/polyglot_theme.dart';
import '../shell/remote_shell_coordinator.dart';
import '../shell/shell_layout_coordinator.dart';

/// Recorded origin point pushed onto [KnowledgeJumpBreadcrumbController] before
/// jumping to a Knowledge Card [SourceAnchor] (`ADR 0016 Stage 2`).
@immutable
final class KnowledgeJumpOrigin {
  const KnowledgeJumpOrigin({
    required this.nodeId,
    required this.sessionId,
    required this.sessionTitle,
    this.entryId,
    this.isRemote = false,
    this.jumpedToLabel,
  });

  final String nodeId;
  final String sessionId;
  final String sessionTitle;
  final String? entryId;
  final bool isRemote;
  final String? jumpedToLabel;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is KnowledgeJumpOrigin &&
          nodeId == other.nodeId &&
          sessionId == other.sessionId &&
          entryId == other.entryId &&
          isRemote == other.isRemote;

  @override
  int get hashCode => Object.hash(nodeId, sessionId, entryId, isRemote);
}

/// Strictly bounded LIFO return stack backing the Stage 2 Jump Breadcrumb
/// portal (`ADR 0016 Stage 2`).
///
/// Zero static state, zero timers/polling; enforces [maxDepth] so repeated
/// jumps can never leak memory (`ADR 0015`).
final class KnowledgeJumpBreadcrumbController extends ChangeNotifier {
  KnowledgeJumpBreadcrumbController({this.maxDepth = defaultMaxDepth})
    : assert(maxDepth > 0);

  /// Default bounded depth for the cross-session jump return stack.
  static const int defaultMaxDepth = 16;

  final int maxDepth;
  final List<KnowledgeJumpOrigin> _stack = <KnowledgeJumpOrigin>[];

  bool get isEmpty => _stack.isEmpty;
  bool get isNotEmpty => _stack.isNotEmpty;
  int get depth => _stack.length;

  /// Topmost return destination (`null` when no jump is active).
  KnowledgeJumpOrigin? get currentOrigin =>
      _stack.isEmpty ? null : _stack.last;

  /// Pushes [origin] onto the bounded return stack, coalescing consecutive
  /// duplicate entries and evicting the oldest entry if [maxDepth] is exceeded.
  void pushOrigin(KnowledgeJumpOrigin origin) {
    if (origin.sessionId.trim().isEmpty) return;
    if (_stack.isNotEmpty && _stack.last == origin) return;
    _stack.add(origin);
    while (_stack.length > maxDepth) {
      _stack.removeAt(0);
    }
    notifyListeners();
  }

  /// Pops and returns the topmost [KnowledgeJumpOrigin], or `null` when empty.
  KnowledgeJumpOrigin? popOrigin() {
    if (_stack.isEmpty) return null;
    final top = _stack.removeLast();
    notifyListeners();
    return top;
  }

  /// Clears the entire return stack cleanly.
  void clear() {
    if (_stack.isEmpty) return;
    _stack.clear();
    notifyListeners();
  }
}

/// Compact non-chat `↩ Back to <Session>` Jump Breadcrumb pill rendered in the
/// title bar whenever a user jumps via a Knowledge Card [SourceAnchor].
final class KnowledgeJumpBreadcrumb extends StatefulWidget {
  const KnowledgeJumpBreadcrumb({
    super.key,
    required this.controller,
    required this.onReturnToOrigin,
  });

  final KnowledgeJumpBreadcrumbController controller;
  final ValueChanged<KnowledgeJumpOrigin> onReturnToOrigin;

  @override
  State<KnowledgeJumpBreadcrumb> createState() =>
      _KnowledgeJumpBreadcrumbState();
}

final class _KnowledgeJumpBreadcrumbState extends State<KnowledgeJumpBreadcrumb> {
  bool _hovered = false;

  String _formatEntrySuffix(String? entryId) {
    final trimmed = entryId?.trim() ?? '';
    if (trimmed.isEmpty) return '';
    final short = trimmed.length > 10 ? trimmed.substring(0, 10) : trimmed;
    return ' · #$short';
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        final origin = widget.controller.currentOrigin;
        if (origin == null) return const SizedBox.shrink();

        final label =
            'Back to ${origin.sessionTitle}${_formatEntrySuffix(origin.entryId)}';
        final extraDepth = widget.controller.depth - 1;

        return LayoutBuilder(
          builder: (context, constraints) {
            final maxWidth = constraints.maxWidth;
            final compact = maxWidth.isFinite && maxWidth < 52;
            final showLabel = !maxWidth.isFinite || maxWidth >= 82;
            final showDepthBadge =
                extraDepth > 0 && (!maxWidth.isFinite || maxWidth >= 126);
            final showDismiss = !maxWidth.isFinite || maxWidth >= 52;

            return Tooltip(
              message: origin.jumpedToLabel != null
                  ? 'Return to ${origin.sessionTitle} (jumped from ${origin.jumpedToLabel})'
                  : 'Return to ${origin.sessionTitle}',
              child: MouseRegion(
                cursor: SystemMouseCursors.click,
                onEnter: (_) => setState(() => _hovered = true),
                onExit: (_) => setState(() => _hovered = false),
                child: AnimatedContainer(
                  key: const ValueKey<String>('kb-jump-breadcrumb-pill'),
                  duration: PolyglotMotion.fast(context),
                  curve: PolyglotMotion.easeOut,
                  padding: compact
                      ? const EdgeInsets.symmetric(horizontal: 5, vertical: 3)
                      : const EdgeInsets.fromLTRB(7.5, 3, 4, 3),
                  decoration: BoxDecoration(
                    color: _hovered
                        ? colors.bgAccentSubtle.withValues(alpha: 0.85)
                        : colors.bgAccentSubtle.withValues(
                            alpha: context.isDark ? 0.52 : 0.68,
                          ),
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(
                      color: colors.accentPrimary.withValues(alpha: 0.42),
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Flexible(
                        child: GestureDetector(
                          key: const ValueKey<String>(
                            'kb-jump-breadcrumb-back-btn',
                          ),
                          behavior: HitTestBehavior.opaque,
                          onTap: () {
                            final popped = widget.controller.popOrigin();
                            if (popped != null) {
                              widget.onReturnToOrigin(popped);
                            }
                          },
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.keyboard_return_rounded,
                                size: 12,
                                color: colors.accentPrimary,
                              ),
                              if (showLabel) ...[
                                const SizedBox(width: 4),
                                Flexible(
                                  child: ConstrainedBox(
                                    constraints: const BoxConstraints(
                                      maxWidth: 168,
                                    ),
                                    child: Text(
                                      label,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: PolyglotTypography.uiLabel(
                                        colors.textPrimary,
                                        size: 10.5,
                                        weight: FontWeight.w500,
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                              if (showDepthBadge) ...[
                                const SizedBox(width: 4),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 4.5,
                                    vertical: 0.5,
                                  ),
                                  decoration: BoxDecoration(
                                    color: colors.bgCanvas.withValues(
                                      alpha: 0.65,
                                    ),
                                    borderRadius: BorderRadius.circular(999),
                                  ),
                                  child: Text(
                                    '+$extraDepth',
                                    style: PolyglotTypography.monoBadge(
                                      colors.accentPrimary,
                                      size: 9,
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                      if (showDismiss) ...[
                        const SizedBox(width: 3),
                        GestureDetector(
                          key: const ValueKey<String>(
                            'kb-jump-breadcrumb-dismiss-btn',
                          ),
                          behavior: HitTestBehavior.opaque,
                          onTap: widget.controller.clear,
                          child: Padding(
                            padding: const EdgeInsets.all(2),
                            child: Icon(
                              PolyglotIcons.close,
                              size: 11,
                              color: colors.textMuted,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }
}

/// Navigates the Desktop shell to [anchor] while pushing the caller's previous
/// active session/entry onto [breadcrumbs] for 1-click return.
void _performKnowledgeAnchorJump({
  required SourceAnchor anchor,
  String? sourceLabel,
  required KnowledgeJumpBreadcrumbController breadcrumbs,
  required SessionManager sessionManager,
  required RemoteShellCoordinator remoteCoordinator,
  required ShellLayoutCoordinator layout,
  KnowledgeService? knowledgeService,
  String? currentEntryId,
  required VoidCallback onClearRemote,
  required void Function(String nodeId, String sessionId) onSelectRemote,
  bool closeFloatingSidebar = false,
}) {
  final targetSessionId = anchor.sessionId.trim();
  if (targetSessionId.isEmpty || targetSessionId == 'manual-note') return;

  // Verify the target session is actually reachable before mutating return
  // breadcrumbs or jumping transcript scroll state.
  final hasLocal = sessionManager.sessions.any(
    (s) => s.state.id == targetSessionId,
  );
  final anchorNodeId = anchor.nodeId.trim();
  final authorityNodeId = knowledgeService?.authorityNodeId ?? '';
  final isRemoteTarget =
      !hasLocal &&
      anchorNodeId.isNotEmpty &&
      anchorNodeId != authorityNodeId &&
      remoteCoordinator.isConnected;
  if (!hasLocal && !isRemoteTarget) return;

  // Record previous session context before navigating away.
  final activeRemote = remoteCoordinator.activeSession;
  final activeLocal = sessionManager.activeSession;
  if (activeRemote != null && remoteCoordinator.isConnected) {
    final title =
        remoteCoordinator.activeMirror?.header?.title.trim().isNotEmpty == true
        ? remoteCoordinator.activeMirror!.header!.title.trim()
        : 'Remote session';
    final sameTarget =
        activeRemote.nodeId == anchor.nodeId &&
        activeRemote.sessionId == targetSessionId &&
        (anchor.entryId == null || anchor.entryId == currentEntryId);
    if (!sameTarget) {
      breadcrumbs.pushOrigin(
        KnowledgeJumpOrigin(
          nodeId: activeRemote.nodeId,
          sessionId: activeRemote.sessionId,
          sessionTitle: title,
          entryId: currentEntryId,
          isRemote: true,
          jumpedToLabel: sourceLabel,
        ),
      );
    }
  } else if (activeLocal != null) {
    final localTitle = (activeLocal.state.title?.trim().isNotEmpty ?? false)
        ? activeLocal.state.title!.trim()
        : 'Session';
    final localNodeId = knowledgeService?.authorityNodeId ?? '';
    final sameTarget =
        activeLocal.state.id == targetSessionId &&
        (anchor.entryId == null || anchor.entryId == currentEntryId);
    if (!sameTarget) {
      breadcrumbs.pushOrigin(
        KnowledgeJumpOrigin(
          nodeId: localNodeId,
          sessionId: activeLocal.state.id,
          sessionTitle: localTitle,
          entryId: currentEntryId,
          isRemote: false,
          jumpedToLabel: sourceLabel,
        ),
      );
    }
  }

  if (isRemoteTarget) {
    onSelectRemote(anchorNodeId, targetSessionId);
  } else {
    onClearRemote();
    sessionManager.selectSession(targetSessionId);
    if (closeFloatingSidebar) {
      layout.closeSidebar();
    }
  }

  final entryId = anchor.entryId?.trim() ?? '';
  if (entryId.isNotEmpty) {
    layout.jumpToTranscriptEntry(entryId);
  }
}

/// Restores a previously recorded [KnowledgeJumpOrigin] popped from
/// [KnowledgeJumpBreadcrumbController].
void _performKnowledgeBreadcrumbReturn({
  required KnowledgeJumpOrigin origin,
  required SessionManager sessionManager,
  required ShellLayoutCoordinator layout,
  required VoidCallback onClearRemote,
  required void Function(String nodeId, String sessionId) onSelectRemote,
}) {
  if (origin.isRemote) {
    onSelectRemote(origin.nodeId, origin.sessionId);
  } else {
    onClearRemote();
    sessionManager.selectSession(origin.sessionId);
  }
  final entryId = origin.entryId?.trim() ?? '';
  if (entryId.isNotEmpty) {
    layout.jumpToTranscriptEntry(entryId);
  }
}

/// Binds both anchor-jump and breadcrumb-return callbacks for the Desktop shell
/// so `AppShell` stays concise and strictly below the ADR 0010 LOC ratchet.
({
  void Function(SourceAnchor anchor, {String? sourceLabel}) onJumpToAnchor,
  ValueChanged<KnowledgeJumpOrigin> onReturnToOrigin,
})
bindShellKnowledgeNavigation({
  required KnowledgeJumpBreadcrumbController breadcrumbs,
  required SessionManager sessionManager,
  required RemoteShellCoordinator remoteCoordinator,
  required ShellLayoutCoordinator layout,
  KnowledgeService? knowledgeService,
  String? currentEntryId,
  required VoidCallback onClearRemote,
  required void Function(String nodeId, String sessionId) onSelectRemote,
  bool closeFloatingSidebar = false,
}) => (
  onJumpToAnchor: (anchor, {sourceLabel}) => _performKnowledgeAnchorJump(
    anchor: anchor,
    sourceLabel: sourceLabel,
    breadcrumbs: breadcrumbs,
    sessionManager: sessionManager,
    remoteCoordinator: remoteCoordinator,
    layout: layout,
    knowledgeService: knowledgeService,
    currentEntryId: currentEntryId,
    onClearRemote: onClearRemote,
    onSelectRemote: onSelectRemote,
    closeFloatingSidebar: closeFloatingSidebar,
  ),
  onReturnToOrigin: (origin) => _performKnowledgeBreadcrumbReturn(
    origin: origin,
    sessionManager: sessionManager,
    layout: layout,
    onClearRemote: onClearRemote,
    onSelectRemote: onSelectRemote,
  ),
);
