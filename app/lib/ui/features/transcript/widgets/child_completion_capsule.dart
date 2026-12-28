import 'package:material_ui/material_ui.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart'
    show PolyglotSessionPortalTarget, formatPolyglotShortId;

import '../../../../l10n/l10n.dart';
import '../../../../session/transcript_models.dart';
import '../../../design/polyglot_icons.dart';
import '../../../design/polyglot_theme.dart';

/// Compact structured capsule rendered in the parent timeline for persisted
/// `TranscriptEntry::ChildCompletion` (`type: "child_completion"`, `TD-002a`).
///
/// Displays settlement status, child session portal link (`childTitle ??
/// childSessionId`), resolved originating node badge, and an expandable detail
/// drawer for `summary` / `error`.
final class ChildCompletionCapsule extends StatefulWidget {
  const ChildCompletionCapsule({
    super.key,
    required this.entry,
    this.resolvedNodeName,
    this.onOpenSessionPortal,
    this.initialExpanded = false,
    this.onExpandedChanged,
  });

  final ChildCompletionEntry entry;
  final String? resolvedNodeName;
  final ValueChanged<PolyglotSessionPortalTarget>? onOpenSessionPortal;
  final bool initialExpanded;
  final ValueChanged<bool>? onExpandedChanged;

  @override
  State<ChildCompletionCapsule> createState() => _ChildCompletionCapsuleState();
}

final class _ChildCompletionCapsuleState extends State<ChildCompletionCapsule> {
  late bool _expanded = widget.initialExpanded;
  bool _portalHovered = false;
  bool _toggleHovered = false;

  @override
  void didUpdateWidget(covariant ChildCompletionCapsule oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.entry.id != widget.entry.id ||
        oldWidget.initialExpanded != widget.initialExpanded) {
      _expanded = widget.initialExpanded;
    }
  }

  void _toggleExpanded() {
    final next = !_expanded;
    setState(() => _expanded = next);
    widget.onExpandedChanged?.call(next);
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final l10n = context.l10n;
    final entry = widget.entry;
    final isDark = context.isDark;

    final (
      IconData statusIcon,
      Color accent,
      Color bgColor,
      Color borderColor,
      String statusLabel,
    ) = switch (entry.status) {
      ChildCompletionStatus.completed => (
        Icons.check_circle_outline_rounded,
        colors.statusOk,
        colors.bgSubtle.withValues(alpha: 0.72),
        colors.statusOk.withValues(alpha: isDark ? 0.28 : 0.22),
        l10n.childCompletionStatusCompleted,
      ),
      ChildCompletionStatus.failed => (
        PolyglotIcons.alert,
        colors.statusDanger,
        colors.statusDanger.withValues(alpha: isDark ? 0.12 : 0.07),
        colors.statusDanger.withValues(alpha: isDark ? 0.34 : 0.24),
        l10n.childCompletionStatusFailed,
      ),
      ChildCompletionStatus.cancelled => (
        Icons.cancel_outlined,
        colors.textMuted,
        colors.bgSubtle.withValues(alpha: 0.72),
        colors.borderSubtle.withValues(alpha: 0.75),
        l10n.childCompletionStatusCancelled,
      ),
    };

    final trimmedTitle = entry.childTitle?.trim();
    final hasExplicitTitle = trimmedTitle != null && trimmedTitle.isNotEmpty;
    final sessionId = entry.childSessionId.trim();
    final displayTitle = hasExplicitTitle
        ? trimmedTitle
        : (sessionId.isNotEmpty ? formatPolyglotShortId(sessionId) : 'Session');

    final rawNodeId = entry.sourceNodeId.trim();
    final trimmedResolvedNode = widget.resolvedNodeName?.trim();
    final nodeLabel =
        (trimmedResolvedNode != null && trimmedResolvedNode.isNotEmpty)
        ? trimmedResolvedNode
        : (rawNodeId.isNotEmpty ? formatPolyglotShortId(rawNodeId) : null);

    final trimmedSummary = entry.summary?.trim() ?? '';
    final trimmedError = entry.error?.trim() ?? '';
    final hasSummary = trimmedSummary.isNotEmpty;
    final hasError = trimmedError.isNotEmpty;
    final hasDetail = hasSummary || hasError;

    final canNavigate =
        widget.onOpenSessionPortal != null && sessionId.isNotEmpty;
    final portalTarget = canNavigate
        ? PolyglotSessionPortalTarget(
            sessionId: sessionId,
            nodeId: rawNodeId.isNotEmpty ? rawNodeId : null,
            nodeLabel: nodeLabel,
            displayTitle: hasExplicitTitle ? trimmedTitle : null,
          )
        : null;

    final toggleLabel = hasError && !hasSummary
        ? (_expanded
              ? l10n.childCompletionHideError
              : l10n.childCompletionShowError)
        : (_expanded
              ? l10n.childCompletionHideSummary
              : l10n.childCompletionShowSummary);

    final portalWidget = canNavigate
        ? Tooltip(
            message: l10n.childCompletionOpenSessionTooltip,
            child: MouseRegion(
              cursor: SystemMouseCursors.click,
              onEnter: (_) => setState(() => _portalHovered = true),
              onExit: (_) => setState(() => _portalHovered = false),
              child: GestureDetector(
                key: ValueKey<String>('child-completion-portal-${entry.id}'),
                behavior: HitTestBehavior.opaque,
                onTap: () => widget.onOpenSessionPortal!(portalTarget!),
                child: AnimatedContainer(
                  duration: PolyglotMotion.fast(context),
                  curve: PolyglotMotion.easeOut,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 7,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: _portalHovered
                        ? colors.accentPrimary.withValues(
                            alpha: isDark ? 0.22 : 0.14,
                          )
                        : colors.bgElevated.withValues(alpha: 0.85),
                    borderRadius: BorderRadius.circular(5),
                    border: Border.all(
                      color: _portalHovered
                          ? colors.accentPrimary.withValues(alpha: 0.45)
                          : colors.borderSubtle.withValues(alpha: 0.7),
                      width: 0.75,
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Flexible(
                        child: Text(
                          displayTitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          softWrap: false,
                          style: PolyglotTypography.uiLabel(
                            _portalHovered
                                ? colors.accentPrimary
                                : colors.textPrimary,
                            size: 11.5,
                            weight: FontWeight.w500,
                          ),
                        ),
                      ),
                      const SizedBox(width: 4),
                      Icon(
                        Icons.north_east_rounded,
                        size: 11,
                        color: _portalHovered
                            ? colors.accentPrimary
                            : colors.textMuted,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          )
        : Text(
            displayTitle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            softWrap: false,
            style: PolyglotTypography.uiLabel(
              colors.textPrimary,
              size: 11.5,
              weight: FontWeight.w500,
            ),
          );

    final nodeBadge = nodeLabel != null
        ? ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 140),
            child: Container(
              padding: const EdgeInsets.symmetric(
                horizontal: 5.5,
                vertical: 1.5,
              ),
              decoration: BoxDecoration(
                color: colors.bgElevated.withValues(alpha: 0.75),
                borderRadius: BorderRadius.circular(4),
              ),
              child: Text(
                '@$nodeLabel',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                softWrap: false,
                style: PolyglotTypography.monoBadge(
                  colors.textMuted,
                  size: 9.5,
                ),
              ),
            ),
          )
        : null;

    final toggleWidget = hasDetail
        ? MouseRegion(
            cursor: SystemMouseCursors.click,
            onEnter: (_) => setState(() => _toggleHovered = true),
            onExit: (_) => setState(() => _toggleHovered = false),
            child: GestureDetector(
              key: ValueKey<String>('child-completion-toggle-${entry.id}'),
              behavior: HitTestBehavior.opaque,
              onTap: _toggleExpanded,
              child: Stack(
                fit: StackFit.passthrough,
                children: [
                  Positioned.fill(
                    child: AnimatedOpacity(
                      opacity: _toggleHovered ? 1.0 : 0.0,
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
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 2,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          toggleLabel,
                          style: PolyglotTypography.uiLabel(
                            _toggleHovered
                                ? colors.textPrimary
                                : colors.textMuted,
                            size: 10.5,
                            weight: FontWeight.w500,
                          ),
                        ),
                        const SizedBox(width: 2),
                        Icon(
                          _expanded
                              ? PolyglotIcons.chevronUp
                              : PolyglotIcons.chevronDown,
                          size: 13.5,
                          color: _toggleHovered
                              ? colors.textPrimary
                              : colors.textMuted,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          )
        : null;

    Widget buildMetadataRow() => Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(flex: 3, child: portalWidget),
        if (nodeBadge != null) ...[
          const SizedBox(width: 6),
          Flexible(flex: 2, child: nodeBadge),
        ],
      ],
    );

    return SelectionContainer.disabled(
      child: LayoutBuilder(
        builder: (context, constraints) {
          final isCompactHeader = constraints.maxWidth < 400;
          return Container(
            margin: const EdgeInsets.symmetric(vertical: 4),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: bgColor,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: borderColor, width: 0.8),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (isCompactHeader) ...[
                  Row(
                    children: [
                      Icon(statusIcon, size: 14, color: accent),
                      const SizedBox(width: 7),
                      Expanded(
                        child: Text(
                          statusLabel,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: PolyglotTypography.uiLabel(
                            accent,
                            size: 11.5,
                            weight: FontWeight.w600,
                          ),
                        ),
                      ),
                      if (toggleWidget != null) ...[
                        const SizedBox(width: 6),
                        toggleWidget,
                      ],
                    ],
                  ),
                  const SizedBox(height: 6),
                  buildMetadataRow(),
                ] else
                  Row(
                    children: [
                      Icon(statusIcon, size: 14, color: accent),
                      const SizedBox(width: 7),
                      Text(
                        statusLabel,
                        style: PolyglotTypography.uiLabel(
                          accent,
                          size: 11.5,
                          weight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(child: buildMetadataRow()),
                      if (toggleWidget != null) ...[
                        const SizedBox(width: 6),
                        toggleWidget,
                      ],
                    ],
                  ),
                AnimatedSize(
                  duration: PolyglotMotion.normal(context),
                  curve: PolyglotMotion.easeOut,
                  alignment: Alignment.topCenter,
                  child: (_expanded && hasDetail)
                      ? Padding(
                          padding: const EdgeInsets.only(top: 8),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 8,
                            ),
                            decoration: BoxDecoration(
                              color: colors.bgElevated.withValues(alpha: 0.8),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (hasError)
                                  SelectableText(
                                    trimmedError,
                                    style: PolyglotTypography.body(
                                      colors.statusDanger,
                                      size: 11.5,
                                    ),
                                  ),
                                if (hasError && hasSummary)
                                  const SizedBox(height: 6),
                                if (hasSummary)
                                  SelectableText(
                                    trimmedSummary,
                                    style: PolyglotTypography.body(
                                      colors.textSecondary,
                                      size: 11.5,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        )
                      : const SizedBox.shrink(),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}
