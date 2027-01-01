import 'package:material_ui/material_ui.dart';

import '../../../../l10n/l10n.dart';
import '../../../../session/transcript_models.dart';
import '../../../design/polyglot_icons.dart';
import '../../../design/polyglot_theme.dart';
import '../../../design/primitives.dart';
import '../../../design/telemetry_format.dart';

final class CompactionBoundaryDivider extends StatefulWidget {
  const CompactionBoundaryDivider({super.key, required this.entry});

  final CompactionEntry entry;

  @override
  State<CompactionBoundaryDivider> createState() =>
      _CompactionBoundaryDividerState();
}

final class _CompactionBoundaryDividerState
    extends State<CompactionBoundaryDivider> {
  bool _expanded = false;
  bool _summaryHovered = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final l10n = context.l10n;
    final entry = widget.entry;
    final isRunning = entry.status == CompactionStatus.inProgress;
    final isFailed = entry.status == CompactionStatus.failed;
    final isCancelled = entry.status == CompactionStatus.cancelled;
    final accent = isFailed
        ? colors.statusDanger
        : (isRunning
              ? colors.accentPrimary
              : (isCancelled ? colors.textMuted : colors.accentSecondary));
    final bg = isFailed
        ? colors.statusDanger.withValues(alpha: 0.08)
        : colors.bgSubtle.withValues(alpha: 0.72);
    final hasSummary =
        entry.summary != null && entry.summary!.trim().isNotEmpty;

    final triggerLabel = switch (entry.trigger) {
      CompactionTrigger.auto => l10n.compactionTriggerAuto,
      CompactionTrigger.manual => l10n.compactionTriggerManual,
      CompactionTrigger.idle => l10n.compactionTriggerIdle,
      CompactionTrigger.unknown => '',
    };
    final statusLabel = switch (entry.status) {
      CompactionStatus.inProgress => l10n.compactionStatusRunning,
      CompactionStatus.completed => l10n.compactionStatusCompleted,
      CompactionStatus.failed => l10n.compactionStatusFailed,
      CompactionStatus.cancelled => l10n.compactionStatusCancelled,
    };
    final deltaLabel = (entry.tokensBefore != null && entry.tokensAfter != null)
        ? '${formatCompactTokens(entry.tokensBefore!)} → ${formatCompactTokens(entry.tokensAfter!)}'
        : (entry.tokensBefore != null && isRunning
              ? '${formatCompactTokens(entry.tokensBefore!)} → …'
              : null);

    final trimmedError = entry.error?.trim() ?? '';
    return SelectionContainer.disabled(
      child: Container(
        margin: const EdgeInsets.symmetric(vertical: 4),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                if (isRunning)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 3),
                    child: StatusDot(color: accent, size: 6.5, pulsing: true),
                  )
                else
                  Icon(
                    isFailed ? PolyglotIcons.alert : PolyglotIcons.compact,
                    size: 13.5,
                    color: accent,
                  ),
                const SizedBox(width: 7),
                Text(
                  statusLabel,
                  style: PolyglotTypography.uiLabel(
                    isFailed ? colors.statusDanger : colors.textPrimary,
                    size: 11.5,
                    weight: FontWeight.w500,
                  ),
                ),
                if (triggerLabel.isNotEmpty) ...[
                  const SizedBox(width: 6),
                  Text(
                    '· $triggerLabel',
                    style: PolyglotTypography.uiLabel(
                      colors.textMuted,
                      size: 11,
                      weight: FontWeight.w400,
                    ),
                  ),
                ],
                if (deltaLabel != null) ...[
                  const SizedBox(width: 8),
                  Text(
                    deltaLabel,
                    style: PolyglotTypography.mono(
                      colors.textSecondary,
                      size: 10.5,
                    ),
                  ),
                ],
                const Spacer(),
                if (hasSummary)
                  MouseRegion(
                    cursor: SystemMouseCursors.click,
                    onEnter: (_) => setState(() => _summaryHovered = true),
                    onExit: (_) => setState(() => _summaryHovered = false),
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () => setState(() => _expanded = !_expanded),
                      child: Stack(
                        fit: StackFit.passthrough,
                        children: [
                          Positioned.fill(
                            child: AnimatedOpacity(
                              opacity: _summaryHovered ? 1.0 : 0.0,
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
                                  _expanded
                                      ? l10n.compactionHideSummary
                                      : l10n.compactionShowSummary,
                                  style: PolyglotTypography.uiLabel(
                                    _summaryHovered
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
                                  color: _summaryHovered
                                      ? colors.textPrimary
                                      : colors.textMuted,
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
            if (isFailed && trimmedError.isNotEmpty) ...[
              const SizedBox(height: 5),
              Text(
                trimmedError,
                style: PolyglotTypography.body(colors.statusDanger, size: 11.5),
              ),
            ],
            AnimatedSize(
              duration: PolyglotMotion.normal(context),
              curve: PolyglotMotion.easeOut,
              alignment: Alignment.topCenter,
              child: (_expanded && hasSummary)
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
                        child: SelectableText(
                          entry.summary!,
                          style: PolyglotTypography.body(
                            colors.textSecondary,
                            size: 11.5,
                          ),
                        ),
                      ),
                    )
                  : const SizedBox.shrink(),
            ),
          ],
        ),
      ),
    );
  }
}

