import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:polyglot_core/polyglot_core.dart';

import '../../knowledge/knowledge_service.dart';
import '../../session/session_controller.dart';
import '../design/polyglot_icons.dart';
import '../design/polyglot_theme.dart';
import 'compaction_undo_drawer.dart';
import 'knowledge_card_inspector.dart';
import 'knowledge_ui_models.dart';

/// Compact, non-chat Knowledge Card & Auto-MOC activity pill rendered alongside
/// [SessionCurationPill] (`ADR 0016 Stage 2` — zero chat bubble injection).
///
/// Reacts strictly to [KnowledgeService] notifications (zero timers/polling,
/// zero static caches). Surfaces the latest non-reverted, isolation-compatible
/// card capture, distillation, or Auto-MOC consolidation patch with 1-tap
/// **Undo**, **Inspect**, and **Dismiss**.
final class KnowledgeCardPill extends StatefulWidget {
  const KnowledgeCardPill({
    super.key,
    required this.knowledgeService,
    this.sessionManager,
    this.activeSessionId,
    this.activeNodeId,
    this.onJumpToAnchor,
  });

  final KnowledgeService knowledgeService;
  final SessionManager? sessionManager;
  final String? activeSessionId;
  final String? activeNodeId;
  final void Function(SourceAnchor anchor, {String? sourceLabel})?
  onJumpToAnchor;

  @override
  State<KnowledgeCardPill> createState() => _KnowledgeCardPillState();
}

final class _KnowledgeCardPillState extends State<KnowledgeCardPill> {
  static const int _maxDismissedIds = 32;

  final List<String> _dismissedOrder = <String>[];
  final Set<String> _dismissedPatchIds = <String>{};

  void _dismiss(String patchId) {
    setState(() {
      if (_dismissedPatchIds.add(patchId)) {
        _dismissedOrder.add(patchId);
        while (_dismissedOrder.length > _maxDismissedIds) {
          final evicted = _dismissedOrder.removeAt(0);
          _dismissedPatchIds.remove(evicted);
        }
      }
    });
  }

  void _undo(KnowledgeCardActivityNotice notice) {
    final result = widget.knowledgeService.undoPatch(
      notice.patchId,
      actor: CurationActor.user,
    );
    if (!result.ok) {
      _dismiss(notice.patchId);
    }
  }

  void _inspect(
    BuildContext context,
    KnowledgeCardActivityNotice notice, {
    required String? activeFolderId,
  }) {
    final cardId = notice.primaryCardId;
    if (cardId != null) {
      unawaited(
        KnowledgeCardInspector.show(
          context,
          knowledgeService: widget.knowledgeService,
          cardId: cardId,
          sessionManager: widget.sessionManager,
          callerFolderId: activeFolderId,
          activeSessionId: widget.activeSessionId,
          activeNodeId: widget.activeNodeId,
          onJumpToAnchor: widget.onJumpToAnchor,
        ),
      );
      return;
    }
    unawaited(
      CompactionUndoDrawer.show(
        context,
        knowledgeService: widget.knowledgeService,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;

    return ListenableBuilder(
      listenable: widget.knowledgeService,
      builder: (context, _) {
        final activeOverlay =
            (widget.activeSessionId?.trim().isNotEmpty ?? false)
            ? widget.knowledgeService.findOverlayForSession(
                widget.activeSessionId!,
                nodeId: widget.activeNodeId,
              )
            : null;
        final activeFolderId = activeOverlay?.folderId;

        final notice = findLatestKnowledgeCardActivity(
          knowledgeService: widget.knowledgeService,
          activeFolderId: activeFolderId,
          dismissedPatchIds: _dismissedPatchIds,
        );
        if (notice == null) return const SizedBox.shrink();

        final accent = notice.isConsolidation
            ? colors.accentSecondary
            : colors.accentPrimary;

        return LayoutBuilder(
          builder: (context, constraints) {
            final maxWidth = constraints.maxWidth;
            final compact = maxWidth.isFinite && maxWidth < 52;
            final showTitle = !maxWidth.isFinite || maxWidth >= 200;
            final showInspectText = !maxWidth.isFinite || maxWidth >= 156;
            final showUndo =
                notice.canUndo && (!maxWidth.isFinite || maxWidth >= 98);
            final showDismiss = !maxWidth.isFinite || maxWidth >= 52;

            return Tooltip(
              message: notice.detail,
              child: Container(
                key: const ValueKey<String>('kb-activity-pill'),
                padding: compact
                    ? const EdgeInsets.symmetric(horizontal: 5, vertical: 3)
                    : const EdgeInsets.fromLTRB(7.5, 3, 4.5, 3),
                decoration: BoxDecoration(
                  color: colors.bgElevated.withValues(
                    alpha: context.isDark ? 0.84 : 0.90,
                  ),
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(
                    color: accent.withValues(alpha: 0.38),
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    GestureDetector(
                      key: showInspectText
                          ? null
                          : const ValueKey<String>('kb-pill-inspect-btn'),
                      behavior: HitTestBehavior.opaque,
                      onTap: () => _inspect(
                        context,
                        notice,
                        activeFolderId: activeFolderId,
                      ),
                      child: Icon(
                        notice.isConsolidation
                            ? Icons.hub_outlined
                            : Icons.style_outlined,
                        size: 12,
                        color: accent,
                      ),
                    ),
                    if (showTitle) ...[
                      const SizedBox(width: 4.5),
                      Flexible(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 126),
                          child: Text(
                            notice.label,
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
                    if (showInspectText) ...[
                      const SizedBox(width: 5),
                      _PillActionText(
                        key: const ValueKey<String>('kb-pill-inspect-btn'),
                        label: 'Inspect',
                        color: colors.accentPrimary,
                        onTap: () => _inspect(
                          context,
                          notice,
                          activeFolderId: activeFolderId,
                        ),
                      ),
                    ],
                    if (showUndo) ...[
                      const SizedBox(width: 4),
                      _PillActionText(
                        key: const ValueKey<String>('kb-pill-undo-btn'),
                        label: 'Undo',
                        color: colors.accentSecondary,
                        onTap: () => _undo(notice),
                      ),
                    ],
                    if (showDismiss) ...[
                      const SizedBox(width: 3),
                      MouseRegion(
                        cursor: SystemMouseCursors.click,
                        child: GestureDetector(
                          key: const ValueKey<String>('kb-pill-dismiss-btn'),
                          behavior: HitTestBehavior.opaque,
                          onTap: () => _dismiss(notice.patchId),
                          child: Padding(
                            padding: const EdgeInsets.all(2),
                            child: Icon(
                              PolyglotIcons.close,
                              size: 11,
                              color: colors.textMuted,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }
}

final class _PillActionText extends StatefulWidget {
  const _PillActionText({
    super.key,
    required this.label,
    required this.color,
    required this.onTap,
  });

  final String label;
  final Color color;
  final VoidCallback onTap;

  @override
  State<_PillActionText> createState() => _PillActionTextState();
}

final class _PillActionTextState extends State<_PillActionText> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
          decoration: BoxDecoration(
            color: widget.color.withValues(alpha: _hovered ? 0.22 : 0.12),
            borderRadius: BorderRadius.circular(999),
          ),
          child: Text(
            widget.label,
            style: PolyglotTypography.monoBadge(
              widget.color,
              size: 9.5,
              weight: FontWeight.w600,
            ),
          ),
        ),
      ),
    );
  }
}
