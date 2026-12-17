import 'dart:async';

import 'package:acp/acp.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../l10n/l10n.dart';
import '../../design/polyglot_icons.dart';
import '../../design/polyglot_theme.dart';
import '../../design/primitives.dart';
import '../usage/usage_widgets.dart';

/// Formats an assistant turn duration in milliseconds for Aerospace telemetry
/// footers (`420ms`, `3.4s`, `2m 15s`, `1h 5m`).
String formatTurnDuration(int ms) {
  if (ms < 1000) return '${ms}ms';
  if (ms < 59950) {
    return '${(ms / 1000.0).toStringAsFixed(1)}s';
  }
  final totalSeconds = (ms / 1000).round();
  final minutes = totalSeconds ~/ 60;
  final seconds = totalSeconds % 60;
  if (minutes < 60) {
    return seconds == 0 ? '${minutes}m' : '${minutes}m ${seconds}s';
  }
  final hours = minutes ~/ 60;
  final remMinutes = minutes % 60;
  return remMinutes == 0 ? '${hours}h' : '${hours}h ${remMinutes}m';
}

/// Canonical Aerospace assistant telemetry footer shared across mainline
/// transcript turns, merged branch group panels, inline side-branch cards,
/// and Turn Graph Branch Inspector (ADR 0007 v2 `#13`).
final class TurnStatsFooter extends StatefulWidget {
  const TurnStatsFooter({
    super.key,
    required this.hasCopyableText,
    required this.buildCopyText,
    this.onQuoteTurn,
    this.usage,
    this.durationMs,
    this.modelLabel,
    this.compact = false,
  });

  final TokenUsage? usage;
  final int? durationMs;
  final String? modelLabel;
  final bool hasCopyableText;
  final String Function() buildCopyText;
  final VoidCallback? onQuoteTurn;
  final bool compact;

  @override
  State<TurnStatsFooter> createState() => _TurnStatsFooterState();
}

final class _TurnStatsFooterState extends State<TurnStatsFooter> {
  bool _copied = false;
  Timer? _copiedResetTimer;

  @override
  void dispose() {
    _copiedResetTimer?.cancel();
    super.dispose();
  }

  Future<void> _copyTurnOutput() async {
    final text = widget.buildCopyText();
    if (text.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    _copiedResetTimer?.cancel();
    setState(() => _copied = true);
    _copiedResetTimer = Timer(const Duration(milliseconds: 1400), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final l10n = context.l10n;
    final isDark = context.isDark;
    final turn = widget.usage;
    final durationMs = widget.durationMs;
    final modelLabel = widget.modelLabel?.trim();
    final fontSize = widget.compact ? 9.5 : 10.5;

    int nonNeg(int? v) => (v == null || v <= 0) ? 0 : v;

    final statWidgets = <Widget>[];
    if (turn != null) {
      final rawInput = nonNeg(turn.inputTokens);
      final cached =
          nonNeg(turn.cachedReadTokens) + nonNeg(turn.cachedWriteTokens);
      final thought = nonNeg(turn.thoughtTokens);
      final output = nonNeg(turn.outputTokens);
      final reportedTotal = nonNeg(turn.totalTokens);

      final sumIfExclusive = rawInput + cached + thought + output;
      final sumIfInclusive = rawInput + thought + output;
      final inputIncludesCached =
          reportedTotal > 0 &&
          cached > 0 &&
          rawInput >= cached &&
          (sumIfInclusive - reportedTotal).abs() <
              (sumIfExclusive - reportedTotal).abs();
      final uncachedInput = inputIncludesCached ? rawInput - cached : rawInput;

      if (turn.inputTokens != null) {
        statWidgets.add(
          _TurnStatItem(
            dotColor: TokenMakeupColors.input(isDark),
            text: l10n.transcriptStatIn(formatCompactTokens(uncachedInput)),
            fontSize: fontSize,
          ),
        );
      }
      if (turn.outputTokens != null) {
        statWidgets.add(
          _TurnStatItem(
            dotColor: TokenMakeupColors.output(isDark),
            text: l10n.transcriptStatOut(formatCompactTokens(output)),
            fontSize: fontSize,
          ),
        );
      }
      if (cached > 0) {
        statWidgets.add(
          _TurnStatItem(
            dotColor: TokenMakeupColors.cached(isDark),
            text: l10n.transcriptStatCached(formatCompactTokens(cached)),
            fontSize: fontSize,
          ),
        );
      }
      if (thought > 0) {
        statWidgets.add(
          _TurnStatItem(
            dotColor: TokenMakeupColors.thought(isDark),
            text: l10n.transcriptStatThought(formatCompactTokens(thought)),
            fontSize: fontSize,
          ),
        );
      }
      if (turn.inputTokens == null &&
          turn.outputTokens == null &&
          reportedTotal > 0) {
        statWidgets.add(
          _TurnStatItem(
            text: l10n.transcriptStatTok(formatCompactTokens(reportedTotal)),
            fontSize: fontSize,
          ),
        );
      }
    }

    if (durationMs != null && durationMs > 0) {
      statWidgets.add(
        _TurnStatItem(
          text: formatTurnDuration(durationMs),
          fontSize: fontSize,
        ),
      );
    }

    if (modelLabel != null && modelLabel.isNotEmpty) {
      statWidgets.add(
        Container(
          padding: EdgeInsets.symmetric(
            horizontal: widget.compact ? 5 : 6,
            vertical: 1.5,
          ),
          decoration: BoxDecoration(
            color: colors.bgSubtle.withValues(alpha: isDark ? 0.85 : 0.92),
            borderRadius: BorderRadius.circular(4),
          ),
          child: Text(
            modelLabel,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: PolyglotTypography.monoBadge(
              colors.textMuted,
              size: widget.compact ? 9.5 : 10,
              weight: FontWeight.w400,
            ),
          ),
        ),
      );
    }

    if (statWidgets.isEmpty && !widget.hasCopyableText) {
      return const SizedBox.shrink();
    }

    return SelectionContainer.disabled(
      child: Padding(
        padding: EdgeInsets.only(top: widget.compact ? 7 : 10),
        child: Container(
          padding: EdgeInsets.only(top: widget.compact ? 5 : 7),
          decoration: BoxDecoration(
            border: Border(
              top: BorderSide(
                color: colors.borderSubtle.withValues(
                  alpha: isDark ? 0.48 : 0.62,
                ),
              ),
            ),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(
                child: statWidgets.isEmpty
                    ? const SizedBox.shrink()
                    : Wrap(
                        spacing: widget.compact ? 8 : 10,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: statWidgets,
                      ),
              ),
              if (widget.onQuoteTurn != null) ...[
                const SizedBox(width: 6),
                PolyglotIconButton(
                  icon: Icons.format_quote_rounded,
                  size: widget.compact ? 13 : 14,
                  padding: const EdgeInsets.all(4),
                  tooltip: l10n.transcriptQuoteTurnTooltip,
                  color: colors.textMuted,
                  onPressed: widget.onQuoteTurn!,
                ),
              ],
              if (widget.hasCopyableText) ...[
                const SizedBox(width: 4),
                PolyglotIconButton(
                  icon: _copied ? PolyglotIcons.check : PolyglotIcons.copy,
                  size: widget.compact ? 12.5 : 13.5,
                  padding: const EdgeInsets.all(4),
                  tooltip: _copied
                      ? l10n.commonCopied
                      : l10n.transcriptCopyTurnTooltip,
                  color: _copied ? colors.statusOk : colors.textMuted,
                  onPressed: _copyTurnOutput,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

final class _TurnStatItem extends StatelessWidget {
  const _TurnStatItem({
    required this.text,
    this.dotColor,
    this.fontSize = 10.5,
  });

  final String text;
  final Color? dotColor;
  final double fontSize;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (dotColor != null) ...[
          Container(
            width: 5.5,
            height: 5.5,
            decoration: BoxDecoration(color: dotColor, shape: BoxShape.circle),
          ),
          const SizedBox(width: 4.5),
        ],
        Flexible(
          child: Text(
            text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: PolyglotTypography.monoBadge(
              colors.textMuted,
              size: fontSize,
              weight: FontWeight.w500,
            ),
          ),
        ),
      ],
    );
  }
}
