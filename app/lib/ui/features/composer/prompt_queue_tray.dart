import 'package:material_ui/material_ui.dart';
import 'package:polyglot_ui_kit/polyglot_ui_kit.dart'
    show formatPolyglotShortId;

import '../../../l10n/l10n.dart';
import '../../../session/transcript_models.dart';
import '../../design/polyglot_icons.dart';
import '../../design/polyglot_theme.dart';

/// Docked Aerospace tray shown above `ComposerBar` whenever the active session
/// has staged strict-FIFO prompts waiting for the current turn to complete
/// (ADR-0002).
final class PromptQueueTray extends StatefulWidget {
  const PromptQueueTray({
    super.key,
    required this.items,
    required this.isPaused,
    required this.pauseReason,
    required this.isBlockedByPendingPrompt,
    required this.onEditItem,
    required this.onRemoveItem,
    required this.onClearAll,
    required this.onPauseQueue,
    required this.onResumeQueue,
  });

  final List<QueuedPromptItem> items;
  final bool isPaused;
  final PromptQueuePauseReason pauseReason;
  final bool isBlockedByPendingPrompt;
  final ValueChanged<QueuedPromptItem> onEditItem;
  final ValueChanged<String> onRemoveItem;
  final VoidCallback onClearAll;
  final VoidCallback onPauseQueue;
  final VoidCallback onResumeQueue;

  @override
  State<PromptQueueTray> createState() => _PromptQueueTrayState();
}

final class _PromptQueueTrayState extends State<PromptQueueTray> {
  bool _collapsed = false;

  @override
  Widget build(BuildContext context) {
    if (widget.items.isEmpty) return const SizedBox.shrink();
    final colors = context.colors;
    final l10n = context.l10n;
    final pausedTint = context.isDark
        ? const Color(0xFFF59E0B)
        : const Color(0xFFD97706);
    final count = widget.items.length;
    final pausedLabel = switch (widget.pauseReason) {
      PromptQueuePauseReason.none => '',
      PromptQueuePauseReason.cancelled => l10n.promptQueueReasonCancelled,
      PromptQueuePauseReason.error => l10n.promptQueueReasonError,
      PromptQueuePauseReason.pendingPermission =>
        l10n.promptQueueReasonPermission,
      PromptQueuePauseReason.pendingQuestion => l10n.promptQueueReasonQuestion,
      PromptQueuePauseReason.restored => l10n.promptQueueReasonRestored,
      PromptQueuePauseReason.manual => l10n.promptQueuePaused,
    };

    return Padding(
      padding: const EdgeInsets.only(bottom: 7),
      child: Container(
        key: const ValueKey<String>('prompt-queue-tray'),
        decoration: BoxDecoration(
          color: colors.bgSubtle,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: widget.isPaused
                ? pausedTint.withValues(alpha: 0.45)
                : colors.borderSubtle.withValues(alpha: 0.72),
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Header row
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 6, 8, 6),
              child: Row(
                children: [
                  MouseRegion(
                    cursor: SystemMouseCursors.click,
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () => setState(() => _collapsed = !_collapsed),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            _collapsed
                                ? PolyglotIcons.chevronRight
                                : PolyglotIcons.chevronDown,
                            size: 13.5,
                            color: colors.textMuted,
                          ),
                          const SizedBox(width: 4),
                          Icon(
                            Icons.queue_play_next_rounded,
                            size: 13,
                            color: widget.isPaused
                                ? pausedTint
                                : colors.accentPrimary,
                          ),
                          const SizedBox(width: 6),
                          Text(
                            l10n.promptQueueCount(count),
                            style: PolyglotTypography.uiLabel(
                              colors.textPrimary,
                              size: 11.5,
                              weight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  if (widget.isPaused) ...[
                    const SizedBox(width: 8),
                    Flexible(
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 1.5,
                        ),
                        decoration: BoxDecoration(
                          color: pausedTint.withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Text(
                          pausedLabel.isNotEmpty
                              ? l10n.promptQueuePausedWithReason(pausedLabel)
                              : l10n.promptQueuePaused,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: PolyglotTypography.monoBadge(
                            pausedTint,
                            size: 9.5,
                            weight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ),
                  ] else ...[
                    const SizedBox(width: 8),
                    Flexible(
                      child: Text(
                        l10n.promptQueueAutoSendsHint,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: PolyglotTypography.uiLabel(
                          colors.textMuted,
                          size: 10.5,
                          weight: FontWeight.w400,
                        ),
                      ),
                    ),
                  ],
                  const Spacer(),
                  if (widget.isPaused && !widget.isBlockedByPendingPrompt)
                    _TrayHeaderButton(
                      key: const ValueKey<String>('queue-resume-button'),
                      label: l10n.promptQueueResume,
                      icon: Icons.play_arrow_rounded,
                      accent: true,
                      onTap: widget.onResumeQueue,
                    )
                  else if (!widget.isPaused)
                    _TrayHeaderButton(
                      key: const ValueKey<String>('queue-pause-button'),
                      label: l10n.commonPause,
                      icon: Icons.pause_rounded,
                      onTap: widget.onPauseQueue,
                    ),
                  const SizedBox(width: 4),
                  _TrayHeaderButton(
                    key: const ValueKey<String>('queue-clear-button'),
                    label: l10n.commonClear,
                    onTap: widget.onClearAll,
                  ),
                ],
              ),
            ),
            if (!_collapsed) ...[
              Divider(
                height: 1,
                thickness: 1,
                color: colors.borderSubtle.withValues(alpha: 0.4),
              ),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 168),
                child: ListView.separated(
                  shrinkWrap: true,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 4,
                  ),
                  itemCount: widget.items.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 2),
                  itemBuilder: (context, index) {
                    final item = widget.items[index];
                    return _QueuedPromptRow(
                      key: ValueKey<String>('queued-item-${item.id}'),
                      index: index,
                      item: item,
                      onEdit: () => widget.onEditItem(item),
                      onRemove: () => widget.onRemoveItem(item.id),
                    );
                  },
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Docked status banner shown above `ComposerBar` when a Tier-2 graceful steer
/// is buffered awaiting the current foreground tool boundary or cancelling
/// (ADR-0002). Lets the user escalate to an immediate hard interrupt on demand.
final class SteerBufferStrip extends StatelessWidget {
  const SteerBufferStrip({
    super.key,
    required this.phase,
    required this.bufferedPrompts,
    this.onForceInterrupt,
  });

  final SteerPhase phase;
  final List<QueuedPromptItem> bufferedPrompts;
  final VoidCallback? onForceInterrupt;

  @override
  Widget build(BuildContext context) {
    if (phase == SteerPhase.idle && bufferedPrompts.isEmpty) {
      return const SizedBox.shrink();
    }
    final colors = context.colors;
    final isZh = Localizations.localeOf(context).languageCode == 'zh';
    final isAwaiting = phase == SteerPhase.awaitingToolBoundary;
    final tint = isAwaiting
        ? (context.isDark ? const Color(0xFFF59E0B) : const Color(0xFFD97706))
        : colors.accentPrimary;
    final preview = bufferedPrompts.isNotEmpty
        ? bufferedPrompts.first.text.replaceAll(RegExp(r'\s+'), ' ').trim()
        : '';
    final statusLabel = isAwaiting
        ? (isZh ? '当前步骤完成后发送' : 'Sending after current step')
        : (isZh ? '正在发送' : 'Sending now');
    final sendNowLabel = isZh ? '立即发送' : 'Send now';
    final sendNowTooltip = isZh
        ? '中断当前步骤并立即发送'
        : 'Interrupt current step and send now';

    return Padding(
      padding: const EdgeInsets.only(bottom: 7),
      child: Container(
        key: const ValueKey<String>('steer-buffer-strip'),
        padding: const EdgeInsets.fromLTRB(10, 6, 8, 6),
        decoration: BoxDecoration(
          color: colors.bgSubtle,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: tint.withValues(alpha: 0.48)),
        ),
        child: Row(
          children: [
            Icon(Icons.keyboard_return_rounded, color: tint, size: 13.5),
            const SizedBox(width: 7),
            Text(
              statusLabel,
              style: PolyglotTypography.uiLabel(
                tint,
                size: 11.5,
                weight: FontWeight.w600,
              ),
            ),
            if (preview.isNotEmpty) ...[
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  preview,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: PolyglotTypography.uiLabel(
                    colors.textSecondary,
                    size: 11.5,
                    weight: FontWeight.w400,
                  ),
                ),
              ),
            ] else
              const Spacer(),
            if (bufferedPrompts.length > 1) ...[
              const SizedBox(width: 6),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                decoration: BoxDecoration(
                  color: colors.bgElevated,
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Text(
                  '+${bufferedPrompts.length - 1}',
                  style: PolyglotTypography.monoBadge(
                    colors.textMuted,
                    size: 9.5,
                    weight: FontWeight.w600,
                  ),
                ),
              ),
            ],
            if (isAwaiting && onForceInterrupt != null) ...[
              const SizedBox(width: 8),
              Tooltip(
                message: sendNowTooltip,
                waitDuration: const Duration(milliseconds: 350),
                child: _TrayHeaderButton(
                  key: const ValueKey<String>('steer-force-interrupt-button'),
                  label: sendNowLabel,
                  icon: Icons.keyboard_return_rounded,
                  accent: true,
                  onTap: onForceInterrupt!,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Non-blocking subtle strip listing detached background/scheduled/monitoring
/// tasks running independently of the foreground turn (ADR-0002).
final class BackgroundTasksStrip extends StatelessWidget {
  const BackgroundTasksStrip({
    super.key,
    required this.tasks,
    this.onCancelTask,
  });

  final List<BackgroundTaskItem> tasks;
  final ValueChanged<String>? onCancelTask;

  @override
  Widget build(BuildContext context) {
    final running = tasks.where((t) => t.isRunning).toList(growable: false);
    if (running.isEmpty) return const SizedBox.shrink();
    final colors = context.colors;
    final isZh = Localizations.localeOf(context).languageCode == 'zh';
    final cancelTooltip = isZh ? '停止后台任务' : 'Stop background task';

    return Padding(
      key: const ValueKey<String>('background-tasks-strip'),
      padding: const EdgeInsets.only(bottom: 6),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final maxPillWidth = constraints.hasBoundedWidth
              ? constraints.maxWidth
              : double.infinity;
          return Wrap(
            spacing: 6,
            runSpacing: 4,
            children: [
              for (final task in running)
                Builder(
                  builder: (context) {
                    final rawLabel =
                        task.detail != null && task.detail!.isNotEmpty
                        ? '${task.title} · ${task.detail}'
                        : '${isZh ? '后台' : 'BG'} · ${task.title}';
                    final label = rawLabel
                        .replaceAll(RegExp(r'\s+'), ' ')
                        .trim();
                    return Tooltip(
                      message: label,
                      waitDuration: const Duration(milliseconds: 400),
                      child: ConstrainedBox(
                        constraints: BoxConstraints(maxWidth: maxPillWidth),
                        child: Container(
                          key: ValueKey<String>('bg-task-${task.id}'),
                          padding: EdgeInsets.fromLTRB(
                            8,
                            3,
                            onCancelTask != null ? 4 : 8,
                            3,
                          ),
                          decoration: BoxDecoration(
                            color: colors.bgSubtle,
                            borderRadius: BorderRadius.circular(7),
                            border: Border.all(
                              color: colors.borderSubtle.withValues(
                                alpha: 0.65,
                              ),
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                switch (task.kind) {
                                  BackgroundTaskKind.cron =>
                                    Icons.update_rounded,
                                  BackgroundTaskKind.timer =>
                                    Icons.timer_outlined,
                                  BackgroundTaskKind.monitor =>
                                    Icons.monitor_heart_outlined,
                                  _ => Icons.schedule_rounded,
                                },
                                size: 11.5,
                                color: colors.textMuted,
                              ),
                              const SizedBox(width: 5),
                              Flexible(
                                child: Text(
                                  label,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  softWrap: false,
                                  style: PolyglotTypography.monoBadge(
                                    colors.textSecondary,
                                    size: 10,
                                    weight: FontWeight.w500,
                                  ),
                                ),
                              ),
                              if (onCancelTask != null) ...[
                                const SizedBox(width: 4),
                                _BgTaskCancelButton(
                                  key: ValueKey<String>(
                                    'bg-task-cancel-${task.id}',
                                  ),
                                  tooltip: cancelTooltip,
                                  onTap: () => onCancelTask!(task.id),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
            ],
          );
        },
      ),
    );
  }
}

final class _BgTaskCancelButton extends StatefulWidget {
  const _BgTaskCancelButton({
    super.key,
    required this.tooltip,
    required this.onTap,
  });

  final String tooltip;
  final VoidCallback onTap;

  @override
  State<_BgTaskCancelButton> createState() => _BgTaskCancelButtonState();
}

final class _BgTaskCancelButtonState extends State<_BgTaskCancelButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Semantics(
      button: true,
      label: widget.tooltip,
      child: Tooltip(
        message: widget.tooltip,
        waitDuration: const Duration(milliseconds: 350),
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          onEnter: (_) => setState(() => _hovered = true),
          onExit: (_) => setState(() => _hovered = false),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: widget.onTap,
            child: Container(
              padding: const EdgeInsets.all(2),
              decoration: BoxDecoration(
                color: _hovered
                    ? colors.statusDanger.withValues(alpha: 0.14)
                    : Colors.transparent,
                borderRadius: BorderRadius.circular(4),
              ),
              child: Icon(
                PolyglotIcons.close,
                size: 10.5,
                color: _hovered ? colors.statusDanger : colors.textMuted,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

final class _QueuedPromptRow extends StatefulWidget {
  const _QueuedPromptRow({
    super.key,
    required this.index,
    required this.item,
    required this.onEdit,
    required this.onRemove,
  });

  final int index;
  final QueuedPromptItem item;
  final VoidCallback onEdit;
  final VoidCallback onRemove;

  @override
  State<_QueuedPromptRow> createState() => _QueuedPromptRowState();
}

final class _QueuedPromptRowState extends State<_QueuedPromptRow> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final l10n = context.l10n;
    final item = widget.item;
    final preview = item.text.replaceAll(RegExp(r'\s+'), ' ').trim();
    final attCount = item.attachments.length;
    final childLabel = item.isChildCompletionNotification
        ? (() {
            final title = item.sourceSessionTitle?.trim();
            if (title != null && title.isNotEmpty) return title;
            final sid = item.sourceSessionId?.trim();
            if (sid != null && sid.isNotEmpty) {
              return formatPolyglotShortId(sid);
            }
            return 'Session';
          })()
        : null;
    final displayText = childLabel != null
        ? l10n.promptQueueChildWakeupLabel(childLabel)
        : (preview.isNotEmpty
              ? preview
              : (attCount == 1
                    ? l10n.promptQueueAttachedOne(
                        item.attachments.first.displayName,
                      )
                    : l10n.promptQueueAttachedMany(attCount)));

    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 5),
        decoration: BoxDecoration(
          color: _hovered
              ? colors.bgHover.withValues(alpha: 0.72)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(7),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Container(
              width: 18,
              height: 18,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: colors.bgElevated,
                borderRadius: BorderRadius.circular(5),
              ),
              child: Text(
                '${widget.index + 1}',
                style: PolyglotTypography.monoBadge(
                  colors.textMuted,
                  size: 10,
                  weight: FontWeight.w600,
                ),
              ),
            ),
            const SizedBox(width: 7),
            if (item.workflowModeName != null) ...[
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
                decoration: BoxDecoration(
                  color: colors.bgAccentSubtle,
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Text(
                  '/${item.workflowModeName}',
                  style: PolyglotTypography.monoBadge(
                    colors.accentPrimary,
                    size: 9.5,
                    weight: FontWeight.w600,
                  ),
                ),
              ),
              const SizedBox(width: 6),
            ],
            Expanded(
              child: Text(
                displayText,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: PolyglotTypography.uiLabel(
                  colors.textPrimary,
                  size: 12,
                  weight: FontWeight.w400,
                ),
              ),
            ),
            if (item.configOverrides.containsKey('model')) ...[
              const SizedBox(width: 6),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
                decoration: BoxDecoration(
                  color: colors.bgAccentSubtle,
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Text(
                  item.configOverrides['model']!,
                  style: PolyglotTypography.monoBadge(
                    colors.accentPrimary,
                    size: 9.5,
                    weight: FontWeight.w500,
                  ),
                ),
              ),
            ],
            if (attCount > 0) ...[
              const SizedBox(width: 6),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
                decoration: BoxDecoration(
                  color: colors.bgElevated,
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Text(
                  attCount == 1
                      ? l10n.promptQueueFileCountOne(attCount)
                      : l10n.promptQueueFileCountMany(attCount),
                  style: PolyglotTypography.monoBadge(
                    colors.textMuted,
                    size: 9.5,
                    weight: FontWeight.w500,
                  ),
                ),
              ),
            ],
            const SizedBox(width: 6),
            if (!item.isChildCompletionNotification)
              _RowIconAction(
                icon: PolyglotIcons.edit,
                tooltip: l10n.promptQueueEditTooltip,
                onTap: widget.onEdit,
              ),
            _RowIconAction(
              icon: PolyglotIcons.close,
              tooltip: l10n.promptQueueRemoveTooltip,
              onTap: widget.onRemove,
            ),
          ],
        ),
      ),
    );
  }
}

final class _TrayHeaderButton extends StatefulWidget {
  const _TrayHeaderButton({
    super.key,
    required this.label,
    required this.onTap,
    this.icon,
    this.accent = false,
  });

  final String label;
  final IconData? icon;
  final bool accent;
  final VoidCallback onTap;

  @override
  State<_TrayHeaderButton> createState() => _TrayHeaderButtonState();
}

final class _TrayHeaderButtonState extends State<_TrayHeaderButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
          decoration: BoxDecoration(
            color: widget.accent
                ? (_hovered
                      ? colors.accentPrimary.withValues(alpha: 0.2)
                      : colors.bgAccentSubtle)
                : (_hovered ? colors.bgHover : Colors.transparent),
            borderRadius: BorderRadius.circular(5),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (widget.icon != null) ...[
                Icon(
                  widget.icon,
                  size: 12,
                  color: widget.accent
                      ? colors.accentPrimary
                      : colors.textSecondary,
                ),
                const SizedBox(width: 3),
              ],
              Text(
                widget.label,
                style: PolyglotTypography.uiLabel(
                  widget.accent ? colors.accentPrimary : colors.textSecondary,
                  size: 10.5,
                  weight: widget.accent ? FontWeight.w600 : FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

final class _RowIconAction extends StatefulWidget {
  const _RowIconAction({
    required this.tooltip,
    required this.onTap,
    required this.icon,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback? onTap;

  @override
  State<_RowIconAction> createState() => _RowIconActionState();
}

final class _RowIconActionState extends State<_RowIconAction> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final enabled = widget.onTap != null;
    return Tooltip(
      message: widget.tooltip,
      waitDuration: const Duration(milliseconds: 350),
      child: MouseRegion(
        cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: Opacity(
            opacity: enabled ? 1.0 : 0.32,
            child: Container(
              padding: const EdgeInsets.all(4),
              decoration: BoxDecoration(
                color: _hovered && enabled
                    ? colors.bgElevated
                    : Colors.transparent,
                borderRadius: BorderRadius.circular(5),
              ),
              child: Icon(
                widget.icon,
                size: 12.5,
                color: _hovered && enabled
                    ? colors.textPrimary
                    : colors.textMuted,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
