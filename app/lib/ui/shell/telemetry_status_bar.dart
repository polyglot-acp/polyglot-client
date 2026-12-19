import 'package:material_ui/material_ui.dart';

import '../../infra/desktop_window.dart';
import '../../l10n/l10n.dart';
import '../../session/transcript_models.dart';
import '../design/aerospace_icons.dart';
import '../design/polyglot_icons.dart';
import '../design/polyglot_theme.dart';
import '../design/primitives.dart';
import '../features/transcript/turn_stats_footer.dart';
import '../features/usage/usage_widgets.dart';

/// Extensible slot position inside [TelemetryStatusBar] (KDE Panel model, ADR 0009).
enum TelemetryBarSlot { left, center, right }

/// Pluggable status item registered into a [TelemetryStatusBar] slot.
///
/// Future telemetry providers (MCP health, scheduled tasks, background subagents,
/// relay latency) can append items without modifying status-bar layout code.
final class TelemetryBarItem {
  const TelemetryBarItem({
    required this.id,
    required this.slot,
    required this.builder,
    this.minWidth = 0,
  });

  final String id;
  final TelemetryBarSlot slot;

  /// Minimum status-bar width required before displaying this item (graceful fold).
  final double minWidth;
  final Widget Function(BuildContext context, PolyglotColors colors) builder;
}

/// Full-width 26px desktop bottom status dock (KDE Panel three-slot model, ADR 0009).
///
/// Houses ambient environment metadata on the left, transient compaction notices
/// in the center, and real-time session telemetry (context budget ring, cache hit
/// rate, segment-level TPS, and unified Compact action) in the right tray.
final class TelemetryStatusBar extends StatelessWidget {
  const TelemetryStatusBar({
    super.key,
    required this.session,
    this.remoteNodeLabel,
    this.onOpenUsage,
    this.onCompact,
    this.onSelectWorkspace,
    this.extraItems = const <TelemetryBarItem>[],
  });

  final SessionSnapshot? session;
  final String? remoteNodeLabel;
  final VoidCallback? onOpenUsage;
  final VoidCallback? onCompact;
  final VoidCallback? onSelectWorkspace;
  final List<TelemetryBarItem> extraItems;

  static const double barHeight = 26;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final isDark = context.isDark;
    final snap = session;
    final usage = snap?.usage ?? const SessionUsage();

    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final builtInItems = <TelemetryBarItem>[
          if (snap != null)
            TelemetryBarItem(
              id: 'workspace',
              slot: TelemetryBarSlot.left,
              builder: (ctx, c) => _WorkspaceBadge(
                workspacePath: snap.workspacePath,
                remoteNodeLabel: remoteNodeLabel,
                onTap: onSelectWorkspace,
              ),
            ),
          if (usage.compactionInProgress)
            TelemetryBarItem(
              id: 'compaction-active',
              slot: TelemetryBarSlot.center,
              builder: (ctx, c) => _CompactingIndicator(colors: c),
            ),
          if (snap != null) ...[
            TelemetryBarItem(
              id: 'context-meter',
              slot: TelemetryBarSlot.right,
              builder: (ctx, c) => _ContextMeterItem(
                usage: usage,
                showBudgetText: width >= 540,
                onTap: onOpenUsage,
              ),
            ),
            TelemetryBarItem(
              id: 'cache-hit',
              slot: TelemetryBarSlot.right,
              minWidth: 620,
              builder: (ctx, c) =>
                  _CacheHitItem(usage: usage, onTap: onOpenUsage),
            ),
            TelemetryBarItem(
              id: 'tps',
              slot: TelemetryBarSlot.right,
              minWidth: 500,
              builder: (ctx, c) => _TpsItem(usage: usage, onTap: onOpenUsage),
            ),
            TelemetryBarItem(
              id: 'compact-action',
              slot: TelemetryBarSlot.right,
              builder: (ctx, c) => _CompactTriggerItem(
                enabled:
                    onCompact != null &&
                    !snap.isBusy &&
                    !usage.compactionInProgress,
                compacting: usage.compactionInProgress,
                onTap: onCompact,
              ),
            ),
          ],
          ...extraItems,
        ];

        List<Widget> buildSlot(TelemetryBarSlot slot) {
          final visible = builtInItems
              .where((item) => item.slot == slot && width >= item.minWidth)
              .toList(growable: false);
          if (visible.isEmpty) return const <Widget>[];
          final out = <Widget>[];
          for (var i = 0; i < visible.length; i++) {
            if (i > 0) {
              out.add(
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: Container(
                    width: 1,
                    height: 11,
                    color: colors.borderSubtle.withValues(alpha: 0.45),
                  ),
                ),
              );
            }
            out.add(visible[i].builder(context, colors));
          }
          return out;
        }

        final leftWidgets = buildSlot(TelemetryBarSlot.left);
        final centerWidgets = buildSlot(TelemetryBarSlot.center);
        final rightWidgets = buildSlot(TelemetryBarSlot.right);

        return SelectionContainer.disabled(
          child: Container(
            key: const ValueKey<String>('telemetry-status-bar'),
            height: barHeight,
            decoration: BoxDecoration(
              color: colors.bgSubtle.withValues(alpha: isDark ? 0.56 : 0.52),
              border: Border(
                top: BorderSide(
                  color: colors.borderSubtle.withValues(alpha: 0.45),
                ),
              ),
            ),
            padding: const EdgeInsets.symmetric(horizontal: 10),
            child: Row(
              children: [
                if (leftWidgets.isNotEmpty)
                  Expanded(
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        physics: const NeverScrollableScrollPhysics(),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: leftWidgets,
                        ),
                      ),
                    ),
                  )
                else
                  const Spacer(),
                if (centerWidgets.isNotEmpty) ...[
                  const SizedBox(width: 8),
                  Row(mainAxisSize: MainAxisSize.min, children: centerWidgets),
                  const SizedBox(width: 8),
                ],
                if (rightWidgets.isNotEmpty)
                  Row(mainAxisSize: MainAxisSize.min, children: rightWidgets),
              ],
            ),
          ),
        );
      },
    );
  }
}

final class _StatusBarButton extends StatefulWidget {
  const _StatusBarButton({
    super.key,
    required this.child,
    this.tooltip,
    this.onTap,
  });

  final Widget child;
  final String? tooltip;
  final VoidCallback? onTap;

  @override
  State<_StatusBarButton> createState() => _StatusBarButtonState();
}

final class _StatusBarButtonState extends State<_StatusBarButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final interactive = widget.onTap != null;
    final radius = BorderRadius.circular(5);
    Widget content = MouseRegion(
      cursor: interactive ? SystemMouseCursors.click : SystemMouseCursors.basic,
      onEnter: (_) {
        if (interactive && !_hovered) setState(() => _hovered = true);
      },
      onExit: (_) {
        if (_hovered) setState(() => _hovered = false);
      },
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: Stack(
          fit: StackFit.passthrough,
          children: [
            Positioned.fill(
              child: AnimatedOpacity(
                opacity: _hovered && interactive ? 1.0 : 0.0,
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
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              child: widget.child,
            ),
          ],
        ),
      ),
    );
    if (widget.tooltip != null && widget.tooltip!.isNotEmpty) {
      content = Tooltip(
        message: widget.tooltip!,
        waitDuration: const Duration(milliseconds: 280),
        child: content,
      );
    }
    return content;
  }
}

final class _WorkspaceBadge extends StatelessWidget {
  const _WorkspaceBadge({
    required this.workspacePath,
    this.remoteNodeLabel,
    this.onTap,
  });

  final String workspacePath;
  final String? remoteNodeLabel;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final l10n = context.l10n;
    final hasWs = workspacePath.trim().isNotEmpty;
    final label = hasWs
        ? DesktopWindow.crossOsBasename(workspacePath)
        : l10n.statusBarNoWorkspace;
    final isRemote = remoteNodeLabel != null && remoteNodeLabel!.isNotEmpty;
    final tooltip = isRemote
        ? '$remoteNodeLabel · ${hasWs ? workspacePath : l10n.statusBarNoWorkspace}'
        : (hasWs ? workspacePath : l10n.statusBarSelectWorkspace);

    return _StatusBarButton(
      key: const ValueKey<String>('status-bar-workspace'),
      tooltip: tooltip,
      onTap: onTap,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            isRemote ? PolyglotIcons.remoteNode : PolyglotIcons.folder,
            size: 12,
            color: isRemote ? colors.accentSecondary : colors.textMuted,
          ),
          const SizedBox(width: 5),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 220),
            child: Text(
              isRemote ? '$remoteNodeLabel · $label' : label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: PolyglotTypography.monoBadge(
                colors.textSecondary,
                size: 10.5,
                weight: FontWeight.w400,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

final class _CompactingIndicator extends StatelessWidget {
  const _CompactingIndicator({required this.colors});

  final PolyglotColors colors;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Container(
      key: const ValueKey<String>('status-bar-compacting'),
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: colors.bgAccentSubtle,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          StatusDot(color: colors.accentPrimary, size: 6, pulsing: true),
          const SizedBox(width: 5),
          Text(
            l10n.statusBarCompacting,
            style: PolyglotTypography.monoBadge(
              colors.accentPrimary,
              size: 10,
              weight: FontWeight.w500,
            ),
          ),
        ],
      ),
    );
  }
}

final class _ContextMeterItem extends StatelessWidget {
  const _ContextMeterItem({
    required this.usage,
    required this.showBudgetText,
    this.onTap,
  });

  final SessionUsage usage;
  final bool showBudgetText;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final l10n = context.l10n;
    final denom = usage.effectiveDenominator;
    final hasDenom = denom > 0;
    final pendingRefresh = usage.contextUsagePendingRefresh;
    final fraction = (hasDenom && !pendingRefresh)
        ? (usage.contextUsed / denom).clamp(0.0, 1.0)
        : 0.0;
    final usedText = pendingRefresh
        ? '--'
        : formatCompactTokens(usage.contextUsed);
    final denomText = hasDenom ? formatCompactTokens(denom) : '--';
    final rawText = usage.contextSize > 0
        ? formatCompactTokens(usage.contextSize)
        : '--';

    final pct = (fraction * 100).toStringAsFixed(fraction < 0.1 ? 1 : 0);
    final tooltipLines = <String>[
      if (pendingRefresh) l10n.statusBarCompactedPendingRefresh,
      if (usage.hasEffectiveCompactLimit)
        pendingRefresh
            ? 'Auto-compact budget: $denomText'
            : 'Auto-compact budget: $usedText / $denomText ($pct%)',
      if (usage.contextSize > 0)
        pendingRefresh
            ? 'Model capacity: $rawText'
            : 'Model capacity: $usedText / $rawText (${((usage.contextUsed / usage.contextSize).clamp(0.0, 1.0) * 100).toStringAsFixed(1)}%)',
      if (!hasDenom) 'Context window: awaiting usage report',
      if (usage.costAmount != null)
        'Session cost: ${usage.costCurrency ?? 'USD'} ${usage.costAmount!.toStringAsFixed(4)}',
      if (onTap != null) 'Click to open Usage panel',
    ];

    final label = !hasDenom
        ? '--'
        : (usage.hasEffectiveCompactLimit && showBudgetText
              ? '$usedText / $denomText'
              : usedText);

    return _StatusBarButton(
      key: const ValueKey<String>('status-bar-context'),
      tooltip: tooltipLines.join('\n'),
      onTap: onTap,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          OrbitalContextRing(fraction: fraction, size: 12.5),
          const SizedBox(width: 5),
          Text(
            label,
            style: PolyglotTypography.monoBadge(
              pendingRefresh
                  ? colors.textSecondary
                  : (fraction >= 0.9
                        ? colors.statusDanger
                        : (fraction >= 0.7
                              ? colors.accentSecondary
                              : colors.textSecondary)),
              size: 10.5,
              weight: FontWeight.w500,
            ),
          ),
        ],
      ),
    );
  }
}

final class _CacheHitItem extends StatelessWidget {
  const _CacheHitItem({required this.usage, this.onTap});

  final SessionUsage usage;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final isDark = context.isDark;
    final ratio = usage.displayCacheHitRatio;
    final pctText = ratio != null ? '${(ratio * 100).round()}%' : '--';

    final tooltipLines = <String>[
      if (usage.lastTurnCacheHitRatio != null)
        'Last turn cache hit: ${(usage.lastTurnCacheHitRatio! * 100).toStringAsFixed(1)}%',
      if (usage.sessionCacheHitRatio != null)
        'Session cache hit: ${(usage.sessionCacheHitRatio! * 100).toStringAsFixed(1)}% '
            '(${formatCompactTokens(usage.sessionCacheReadTokens)} / ${formatCompactTokens(usage.sessionPromptTokens)})',
      if (ratio == null) 'Prompt cache hit rate: not reported by provider yet',
    ];

    return _StatusBarButton(
      key: const ValueKey<String>('status-bar-cache'),
      tooltip: tooltipLines.join('\n'),
      onTap: onTap,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 5.5,
            height: 5.5,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: ratio != null
                  ? TokenMakeupColors.cached(isDark)
                  : colors.textMuted.withValues(alpha: 0.45),
            ),
          ),
          const SizedBox(width: 4.5),
          Text(
            context.l10n.statusBarCacheLabel(pctText),
            style: PolyglotTypography.monoBadge(
              ratio != null ? colors.textSecondary : colors.textMuted,
              size: 10.5,
              weight: FontWeight.w400,
            ),
          ),
        ],
      ),
    );
  }
}

final class _TpsItem extends StatelessWidget {
  const _TpsItem({required this.usage, this.onTap});

  final SessionUsage usage;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final tps = usage.displayTps;
    final isLive = usage.isLiveTpsEstimate;
    final text = tps == null
        ? '-- tok/s'
        : '${isLive ? '~' : ''}${tps >= 100 ? tps.round().toString() : tps.toStringAsFixed(1)} tok/s';

    final tooltipLines = <String>[
      if (isLive)
        'Live streaming estimate (excluding tool-call pauses)'
      else if (tps != null)
        'Last turn decode throughput (excluding TTFT & tool waits)'
      else
        'Output throughput: awaiting generation turn',
      if (usage.lastTurnTtftMs != null)
        'TTFT: ${formatTurnDuration(usage.lastTurnTtftMs!)}',
      if (usage.lastTurnGenerationMs != null)
        'Generation time: ${formatTurnDuration(usage.lastTurnGenerationMs!)}',
    ];

    return _StatusBarButton(
      key: const ValueKey<String>('status-bar-tps'),
      tooltip: tooltipLines.join('\n'),
      onTap: onTap,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            PolyglotIcons.speed,
            size: 11.5,
            color: isLive
                ? colors.accentPrimary
                : (tps != null
                      ? colors.textMuted
                      : colors.textMuted.withValues(alpha: 0.5)),
          ),
          const SizedBox(width: 4),
          Text(
            text,
            style: PolyglotTypography.monoBadge(
              isLive
                  ? colors.accentPrimary
                  : (tps != null ? colors.textSecondary : colors.textMuted),
              size: 10.5,
              weight: isLive ? FontWeight.w500 : FontWeight.w400,
            ),
          ),
        ],
      ),
    );
  }
}

final class _CompactTriggerItem extends StatelessWidget {
  const _CompactTriggerItem({
    required this.enabled,
    required this.compacting,
    this.onTap,
  });

  final bool enabled;
  final bool compacting;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final l10n = context.l10n;
    return _StatusBarButton(
      key: const ValueKey<String>('status-bar-compact-button'),
      tooltip: compacting
          ? l10n.statusBarCompactTooltipRunning
          : (enabled
                ? l10n.statusBarCompactTooltipReady
                : l10n.statusBarCompactTooltipBusy),
      onTap: enabled ? onTap : null,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            PolyglotIcons.compact,
            size: 12,
            color: compacting
                ? colors.accentPrimary
                : (enabled
                      ? colors.textSecondary
                      : colors.textMuted.withValues(alpha: 0.45)),
          ),
          const SizedBox(width: 4),
          Text(
            l10n.statusBarCompactAction,
            style: PolyglotTypography.monoBadge(
              compacting
                  ? colors.accentPrimary
                  : (enabled
                        ? colors.textSecondary
                        : colors.textMuted.withValues(alpha: 0.45)),
              size: 10.5,
              weight: FontWeight.w500,
            ),
          ),
        ],
      ),
    );
  }
}
