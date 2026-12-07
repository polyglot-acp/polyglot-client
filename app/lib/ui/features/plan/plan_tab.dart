import 'package:acp/acp.dart';
import 'package:material_ui/material_ui.dart';

import '../../../l10n/l10n.dart';
import '../../../session/transcript_models.dart';
import '../../design/aerospace_icons.dart';
import '../../design/polyglot_theme.dart';
import '../../design/primitives.dart';

/// Space-themed Mission Trajectory Plan view inside the right Context Panel.
///
/// Features a smoothly animated segmented orbital burn gauge and vertical
/// trajectory rail with choreographed transitions as waypoints advance from
/// pending → `IN ORBIT` (minimal 3-primitive animated fake-3D star + planet)
/// → completed (animated Soyuz-teal check draw-in).
final class PlanTab extends StatelessWidget {
  const PlanTab({
    super.key,
    required this.entries,
    required this.progress,
  });

  final List<PlanEntry> entries;
  final PlanProgress progress;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final l10n = context.l10n;
    if (entries.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              PlanRouteIcon(color: colors.textMuted, size: 22),
              const SizedBox(height: 10),
              Text(
                l10n.planEmptyTitle,
                style: PolyglotTypography.uiLabel(
                  colors.textSecondary,
                  size: 12.5,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                l10n.planEmptySubtitle,
                textAlign: TextAlign.center,
                style: PolyglotTypography.uiLabel(
                  colors.textMuted,
                  size: 11.5,
                  weight: FontWeight.w400,
                ),
              ),
            ],
          ),
        ),
      );
    }

    final allDone = progress.completed == progress.total;
    final donePad = progress.completed.toString().padLeft(2, '0');
    final totalPad = progress.total.toString().padLeft(2, '0');
    final statusSuffix = allDone
        ? l10n.planMissionComplete
        : (progress.hasActiveWork ? l10n.planActiveBurn : l10n.planStandby);
    final telemetryHeader = '$donePad / $totalPad · $statusSuffix';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 14, 14, 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Text(
                    l10n.planMissionTrajectory,
                    style: PolyglotTypography.monoBadge(
                      colors.textMuted,
                      size: 9.5,
                    ),
                  ),
                  const Spacer(),
                  AnimatedSwitcher(
                    duration: PolyglotMotion.normal(context),
                    switchInCurve: PolyglotMotion.easeOut,
                    switchOutCurve: Curves.easeInCubic,
                    transitionBuilder: (child, animation) => FadeTransition(
                      opacity: animation,
                      child: SlideTransition(
                        position: Tween<Offset>(
                          begin: const Offset(0, 0.22),
                          end: Offset.zero,
                        ).animate(animation),
                        child: child,
                      ),
                    ),
                    child: Text(
                      telemetryHeader,
                      key: ValueKey<String>(telemetryHeader),
                      style: PolyglotTypography.monoBadge(
                        allDone ? colors.statusOk : colors.accentPrimary,
                        size: 9.5,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  for (var i = 0; i < entries.length; i++) ...[
                    if (i > 0) const SizedBox(width: 4),
                    Expanded(
                      child: _BurnGaugeSegment(
                        key: ValueKey<int>(i),
                        status: entries[i].status,
                      ),
                    ),
                  ],
                ],
              ),
            ],
          ),
        ),
        Expanded(
          child: ListView.builder(
            padding: const EdgeInsets.fromLTRB(10, 4, 10, 16),
            itemCount: entries.length,
            itemBuilder: (context, index) => _TrajectoryWaypointRow(
              key: ValueKey<int>(index),
              index: index + 1,
              isLast: index == entries.length - 1,
              entry: entries[index],
            ),
          ),
        ),
      ],
    );
  }
}

/// One segment of the orbital burn progress bar with smooth left-to-right fill
/// sweep when a stage ignites and smooth color morph to teal upon completion.
final class _BurnGaugeSegment extends StatelessWidget {
  const _BurnGaugeSegment({super.key, required this.status});

  final String status;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final disableAnim = MediaQuery.disableAnimationsOf(context);
    final isDone = status == 'completed' || status == 'done';
    final isActive = status == 'in_progress';
    final isFailed = status == 'failed';

    final targetFill = (isDone || isActive || isFailed) ? 1.0 : 0.0;
    final fillColor = isDone
        ? colors.statusOk
        : (isFailed ? colors.statusDanger : colors.accentPrimary);

    return Container(
      height: 3.5,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: colors.borderStrong.withValues(alpha: 0.28),
        borderRadius: BorderRadius.circular(999),
      ),
      child: TweenAnimationBuilder<double>(
        tween: Tween<double>(end: targetFill),
        duration: disableAnim
            ? Duration.zero
            : const Duration(milliseconds: 360),
        curve: Curves.easeOutCubic,
        builder: (context, fill, _) => Align(
          alignment: Alignment.centerLeft,
          child: FractionallySizedBox(
            widthFactor: fill.clamp(0.0, 1.0),
            heightFactor: 1.0,
            child: AnimatedContainer(
              duration: disableAnim
                  ? Duration.zero
                  : const Duration(milliseconds: 300),
              curve: Curves.easeOutCubic,
              decoration: BoxDecoration(
                color: fillColor,
                borderRadius: BorderRadius.circular(999),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

final class _TrajectoryWaypointRow extends StatefulWidget {
  const _TrajectoryWaypointRow({
    super.key,
    required this.index,
    required this.isLast,
    required this.entry,
  });

  final int index;
  final bool isLast;
  final PlanEntry entry;

  @override
  State<_TrajectoryWaypointRow> createState() => _TrajectoryWaypointRowState();
}

final class _TrajectoryWaypointRowState extends State<_TrajectoryWaypointRow> {
  bool _animateCheckDraw = false;

  static bool _isDoneStatus(String status) =>
      status == 'completed' || status == 'done';

  @override
  void didUpdateWidget(covariant _TrajectoryWaypointRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    final wasDone = _isDoneStatus(oldWidget.entry.status);
    final nowDone = _isDoneStatus(widget.entry.status);
    if (!wasDone && nowDone) {
      _animateCheckDraw = true;
    } else if (!nowDone) {
      _animateCheckDraw = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final isDark = context.isDark;
    final disableAnim = MediaQuery.disableAnimationsOf(context);
    final entry = widget.entry;
    final isDone = _isDoneStatus(entry.status);
    final isActive = entry.status == 'in_progress';
    final isSkipped = entry.status == 'skipped';
    final isFailed = entry.status == 'failed';
    final isHigh = entry.priority == 'high';
    final indexLabel = widget.index.toString().padLeft(2, '0');

    final telemetryTag = isActive
        ? (isHigh ? 'IN ORBIT · HIGH' : 'IN ORBIT')
        : (isFailed
              ? 'FAILED'
              : (isSkipped ? 'SKIPPED' : (isHigh ? 'HIGH' : null)));

    final transitionDuration = disableAnim
        ? Duration.zero
        : const Duration(milliseconds: 300);
    final fastDuration = disableAnim
        ? Duration.zero
        : const Duration(milliseconds: 240);

    final nodeKey = isDone
        ? 'done'
        : (isActive ? 'active' : (isFailed ? 'failed' : 'pending'));
    final nodeWidget = switch (nodeKey) {
      'done' => CompletedPlanNode(
        key: const ValueKey<String>('done'),
        size: 16,
        animateDraw: _animateCheckDraw,
      ),
      'active' => const OrbitingPlanNode(
        key: ValueKey<String>('active'),
        size: 21,
      ),
      'failed' => StatusDot(
        key: const ValueKey<String>('failed'),
        color: colors.statusDanger,
        size: 9,
      ),
      _ => const PendingPlanNode(
        key: ValueKey<String>('pending'),
        size: 16,
      ),
    };

    final railColor = isDone
        ? colors.statusOk.withValues(alpha: 0.48)
        : (isActive
              ? colors.accentPrimary.withValues(alpha: 0.40)
              : (isFailed
                    ? colors.statusDanger.withValues(alpha: 0.40)
                    : colors.borderStrong.withValues(alpha: 0.35)));

    return AnimatedContainer(
      duration: transitionDuration,
      curve: Curves.easeOutCubic,
      padding: EdgeInsets.fromLTRB(10, 10, 10, widget.isLast ? 10 : 12),
      decoration: BoxDecoration(
        color: isActive
            ? colors.bgAccentSubtle.withValues(alpha: isDark ? 0.72 : 0.88)
            : colors.bgAccentSubtle.withValues(alpha: 0.0),
        borderRadius: BorderRadius.circular(9),
      ),
      child: IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              width: 22,
              child: Column(
                children: [
                  const SizedBox(height: 1),
                  SizedBox(
                    width: 22,
                    height: 20,
                    child: Center(
                      child: AnimatedSwitcher(
                        duration: fastDuration,
                        switchInCurve: Curves.easeOutBack,
                        switchOutCurve: Curves.easeInCubic,
                        transitionBuilder: (child, animation) => FadeTransition(
                          opacity: animation,
                          child: ScaleTransition(
                            scale: Tween<double>(
                              begin: 0.72,
                              end: 1.0,
                            ).animate(animation),
                            child: child,
                          ),
                        ),
                        child: nodeWidget,
                      ),
                    ),
                  ),
                  if (!widget.isLast) ...[
                    const SizedBox(height: 5),
                    Expanded(
                      child: Center(
                        child: AnimatedContainer(
                          duration: transitionDuration,
                          curve: Curves.easeOutCubic,
                          width: 1.5,
                          constraints: const BoxConstraints(minHeight: 16),
                          decoration: BoxDecoration(
                            color: railColor,
                            borderRadius: BorderRadius.circular(1),
                          ),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: AnimatedDefaultTextStyle(
                          duration: fastDuration,
                          curve: Curves.easeOutCubic,
                          style: PolyglotTypography.uiLabel(
                            (isDone || isSkipped)
                                ? colors.textMuted
                                : (isFailed
                                      ? colors.statusDanger
                                      : colors.textPrimary),
                            size: 12.5,
                            weight: isActive
                                ? FontWeight.w600
                                : FontWeight.w400,
                          ).copyWith(
                            decoration: (isDone || isSkipped)
                                ? TextDecoration.lineThrough
                                : TextDecoration.none,
                          ),
                          child: Text(entry.content),
                        ),
                      ),
                      const SizedBox(width: 8),
                      AnimatedDefaultTextStyle(
                        duration: fastDuration,
                        curve: Curves.easeOutCubic,
                        style: PolyglotTypography.monoBadge(
                          isActive
                              ? colors.accentPrimary
                              : colors.textMuted.withValues(alpha: 0.7),
                          size: 10,
                          weight: FontWeight.w500,
                        ),
                        child: Text(indexLabel),
                      ),
                    ],
                  ),
                  AnimatedSize(
                    duration: transitionDuration,
                    curve: Curves.easeOutCubic,
                    alignment: Alignment.topLeft,
                    child: AnimatedSwitcher(
                      duration: fastDuration,
                      switchInCurve: Curves.easeOutCubic,
                      switchOutCurve: Curves.easeInCubic,
                      child: telemetryTag == null
                          ? const SizedBox.shrink(
                              key: ValueKey<String>('__none__'),
                            )
                          : Padding(
                              key: ValueKey<String>(telemetryTag),
                              padding: const EdgeInsets.only(top: 4),
                              child: Text(
                                telemetryTag,
                                style: PolyglotTypography.monoBadge(
                                  isActive
                                      ? colors.accentPrimary
                                      : (isFailed
                                            ? colors.statusDanger
                                            : (isSkipped
                                                  ? colors.textMuted
                                                  : colors.accentSecondary
                                                        .withValues(
                                                          alpha: isDone
                                                              ? 0.75
                                                              : 1.0,
                                                        ))),
                                  size: 9.5,
                                ),
                              ),
                            ),
                    ),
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
