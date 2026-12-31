import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../../l10n/l10n.dart';
import '../../../../session/transcript_models.dart';
import '../../../design/polyglot_icons.dart';
import '../../../design/polyglot_theme.dart';
import '../ansi_text.dart';
import '../transcript_selection.dart';
import 'remote_catalog_detail_widgets.dart';

final class LocalShellCard extends StatefulWidget {
  const LocalShellCard({
    super.key,
    required this.entry,
    this.initialExpanded,
    this.onExpandedChanged,
    this.onCancel,
    this.onQuoteOutput,
    this.remoteCatalog,
  });

  final LocalShellEntry entry;
  final bool? initialExpanded;
  final ValueChanged<bool>? onExpandedChanged;
  final VoidCallback? onCancel;
  final ValueChanged<String>? onQuoteOutput;
  final RemoteCatalogEntryBinding? remoteCatalog;

  @override
  State<LocalShellCard> createState() => _LocalShellCardState();
}

final class _LocalShellCardState extends State<LocalShellCard> {
  late bool _expanded;
  bool _copied = false;
  Timer? _copiedTimer;

  @override
  void initState() {
    super.initState();
    _expanded = widget.initialExpanded ?? (widget.remoteCatalog == null);
  }

  @override
  void didUpdateWidget(covariant LocalShellCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.entry.id != widget.entry.id ||
        oldWidget.initialExpanded != widget.initialExpanded) {
      _expanded = widget.initialExpanded ?? (widget.remoteCatalog == null);
    }
  }

  void _toggleExpanded() {
    final next = !_expanded;
    setState(() => _expanded = next);
    widget.onExpandedChanged?.call(next);
  }

  @override
  void dispose() {
    _copiedTimer?.cancel();
    super.dispose();
  }

  Future<void> _copyOutput() async {
    final text = widget.entry.combinedOutput.isNotEmpty
        ? AnsiText.stripAllAnsi(widget.entry.combinedOutput)
        : widget.entry.command;
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    _copiedTimer?.cancel();
    setState(() => _copied = true);
    _copiedTimer = Timer(const Duration(milliseconds: 1400), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final l10n = context.l10n;
    final isDark = context.isDark;
    final e = widget.entry;
    final isShared = e.sharedWithAgent;
    final accent = isShared ? colors.accentPrimary : colors.accentSecondary;
    final output = e.combinedOutput;
    final hasOutput = output.isNotEmpty;
    final remoteMeta = widget.remoteCatalog?.meta;
    final canExpand =
        hasOutput ||
        (remoteMeta?.hasAnyDetails ?? false) ||
        (remoteMeta?.isDetailLoading ?? false) ||
        remoteMeta?.detailError != null ||
        (remoteMeta?.isDetailIncomplete ?? false);

    final statusLabel = e.isRunning
        ? l10n.transcriptShellRunning
        : l10n.transcriptShellExitCode('${e.exitCode ?? '?'}');
    final statusColor = e.isRunning
        ? accent
        : (e.exitCode == 0 ? colors.statusOk : colors.statusDanger);

    final visibilityLabel = !isShared
        ? l10n.transcriptShellLocalOnly
        : (e.contextDelivered
              ? l10n.transcriptShellShared
              : l10n.transcriptShellQueued);

    return Container(
      decoration: BoxDecoration(
        color: Color.alphaBlend(
          accent.withValues(alpha: isDark ? 0.06 : 0.035),
          colors.bgElevated,
        ),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: accent.withValues(alpha: isDark ? 0.30 : 0.28),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(11, 8, 9, 8),
            child: Row(
              children: [
                Icon(
                  isShared
                      ? Icons.terminal_rounded
                      : Icons.visibility_off_outlined,
                  size: 14,
                  color: accent,
                ),
                const SizedBox(width: 7),
                Expanded(
                  child: Text(
                    '\$ ${e.command}',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: PolyglotTypography.mono(
                      colors.textPrimary,
                      size: 12,
                      weight: FontWeight.w600,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: accent.withValues(alpha: isDark ? 0.16 : 0.11),
                    borderRadius: BorderRadius.circular(5),
                  ),
                  child: Text(
                    visibilityLabel,
                    style: PolyglotTypography.mono(
                      accent,
                      size: 10,
                      weight: FontWeight.w600,
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: statusColor.withValues(alpha: isDark ? 0.16 : 0.11),
                    borderRadius: BorderRadius.circular(5),
                  ),
                  child: Text(
                    e.durationMs != null && !e.isRunning
                        ? '$statusLabel · ${e.durationMs}ms'
                        : statusLabel,
                    style: PolyglotTypography.mono(
                      statusColor,
                      size: 10,
                      weight: FontWeight.w500,
                    ),
                  ),
                ),
                if (e.isRunning && widget.onCancel != null) ...[
                  const SizedBox(width: 6),
                  Tooltip(
                    message: l10n.transcriptShellStopTooltip,
                    child: MouseRegion(
                      cursor: SystemMouseCursors.click,
                      child: GestureDetector(
                        key: const ValueKey<String>('local-shell-stop-button'),
                        behavior: HitTestBehavior.opaque,
                        onTap: widget.onCancel,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 2.5,
                          ),
                          decoration: BoxDecoration(
                            color: colors.statusDanger.withValues(
                              alpha: isDark ? 0.18 : 0.12,
                            ),
                            borderRadius: BorderRadius.circular(5),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                PolyglotIcons.stop,
                                size: 10.5,
                                color: colors.statusDanger,
                              ),
                              const SizedBox(width: 4),
                              Text(
                                l10n.commonStop,
                                style: PolyglotTypography.mono(
                                  colors.statusDanger,
                                  size: 10,
                                  weight: FontWeight.w600,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
                if (hasOutput && widget.onQuoteOutput != null) ...[
                  const SizedBox(width: 4),
                  Tooltip(
                    message: l10n.transcriptShellQuoteTooltip,
                    child: MouseRegion(
                      cursor: SystemMouseCursors.click,
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () => widget.onQuoteOutput!(
                          '\$ ${e.command}\n${AnsiText.stripAllAnsi(output)}',
                        ),
                        child: Padding(
                          padding: const EdgeInsets.all(4),
                          child: Icon(
                            Icons.format_quote_rounded,
                            size: 14,
                            color: colors.textMuted,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
                const SizedBox(width: 2),
                Tooltip(
                  message: _copied
                      ? l10n.commonCopied
                      : l10n.toolCopyOutputTooltip,
                  child: MouseRegion(
                    cursor: SystemMouseCursors.click,
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () => unawaited(_copyOutput()),
                      child: Padding(
                        padding: const EdgeInsets.all(4),
                        child: Icon(
                          _copied ? PolyglotIcons.check : PolyglotIcons.copy,
                          size: 13,
                          color: _copied ? colors.statusOk : colors.textMuted,
                        ),
                      ),
                    ),
                  ),
                ),
                if (canExpand) ...[
                  const SizedBox(width: 2),
                  MouseRegion(
                    cursor: SystemMouseCursors.click,
                    child: GestureDetector(
                      key: ValueKey<String>('local-shell-toggle-${e.id}'),
                      behavior: HitTestBehavior.opaque,
                      onTap: _toggleExpanded,
                      child: Padding(
                        padding: const EdgeInsets.all(4),
                        child: Icon(
                          _expanded
                              ? Icons.keyboard_arrow_up_rounded
                              : Icons.keyboard_arrow_down_rounded,
                          size: 15,
                          color: colors.textMuted,
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
          if (_expanded &&
              widget.remoteCatalog?.meta != null &&
              (widget.remoteCatalog!.meta!.isDetailLoading ||
                  widget.remoteCatalog!.meta!.detailError != null ||
                  widget.remoteCatalog!.meta!.isDetailIncomplete))
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 0, 10, 8),
              child: RemoteCatalogDetailStatusBlock(
                binding: widget.remoteCatalog!,
                hasLoadedBody: hasOutput,
              ),
            ),
          if (hasOutput && _expanded)
            Container(
              width: double.infinity,
              constraints: const BoxConstraints(maxHeight: 280),
              decoration: BoxDecoration(
                color: isDark
                    ? colors.bgCanvas.withValues(alpha: 0.72)
                    : colors.bgSubtle.withValues(alpha: 0.75),
                borderRadius: const BorderRadius.vertical(
                  bottom: Radius.circular(9),
                ),
                border: Border(
                  top: BorderSide(
                    color: colors.borderSubtle.withValues(alpha: 0.45),
                  ),
                ),
              ),
              child: TranscriptSelectionScope.isInsideUnifiedArea(context)
                  ? SingleChildScrollView(
                      padding: const EdgeInsets.fromLTRB(12, 9, 12, 10),
                      child: AnsiText(
                        data: output,
                        fontSize: 11.5,
                        selectable: false,
                      ),
                    )
                  : SelectionArea(
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.fromLTRB(12, 9, 12, 10),
                        child: AnsiText(
                          data: output,
                          fontSize: 11.5,
                          selectable: false,
                        ),
                      ),
                    ),
            ),
        ],
      ),
    );
  }
}

