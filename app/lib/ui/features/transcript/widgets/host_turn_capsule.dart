import 'package:acp/acp.dart';
import 'package:material_ui/material_ui.dart';

import '../../../../session/transcript_models.dart';
import '../../../design/polyglot_icons.dart';
import '../../../design/polyglot_theme.dart';
import 'transcript_entry_primitives.dart';

/// Compact single-line expandable capsule projecting all contiguous entries of
/// a host-initiated maintenance turn (`ADR 0019`, `presentation == pill`).
///
/// Maps optional `pillMeta.icon` tokens via an open fallback table so unknown
/// host icon tokens always degrade gracefully without business-type enums.
final class HostTurnCapsule extends StatefulWidget {
  const HostTurnCapsule({
    super.key,
    required this.group,
    required this.buildEntry,
    this.initialExpanded = false,
    this.onExpandedChanged,
  });

  final HostTurnGroupDisplayRow group;
  final Widget Function(TranscriptEntry entry, int entryIndex) buildEntry;
  final bool initialExpanded;
  final ValueChanged<bool>? onExpandedChanged;

  @override
  State<HostTurnCapsule> createState() => _HostTurnCapsuleState();
}

final class _HostTurnCapsuleState extends State<HostTurnCapsule> {
  late bool _expanded = widget.initialExpanded;
  bool _hovered = false;

  @override
  void didUpdateWidget(covariant HostTurnCapsule oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.group.hostTurnId != widget.group.hostTurnId ||
        oldWidget.initialExpanded != widget.initialExpanded) {
      _expanded = widget.initialExpanded;
    }
  }

  void _toggleExpanded() {
    final next = !_expanded;
    setState(() => _expanded = next);
    widget.onExpandedChanged?.call(next);
  }

  bool get _isRunning => widget.group.entries.any(
    (entry) => switch (entry) {
      final AssistantMessageEntry m => m.isStreaming,
      final ThoughtEntry t => !t.isCompleted,
      final ToolCallEntry tc =>
        tc.status == ToolCallStatus.pending ||
            tc.status == ToolCallStatus.inProgress,
      _ => false,
    },
  );

  static IconData _resolveIcon(String? token) =>
      switch (token?.trim().toLowerCase()) {
        'sparkle' || 'sparkles' || 'distill' || 'auto_awesome' =>
          Icons.auto_awesome_outlined,
        'tag' || 'folder' || 'taxonomy' => Icons.label_outline_rounded,
        'sync' || 'refresh' => Icons.sync_rounded,
        'title' || 'edit' => Icons.title_rounded,
        'summary' || 'handoff' => Icons.summarize_outlined,
        _ => Icons.tune_rounded,
      };

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final isDark = context.isDark;
    final pillMeta = widget.group.turnMeta.pillMeta;
    final label = (pillMeta != null && pillMeta.label.trim().isNotEmpty)
        ? pillMeta.label.trim()
        : 'Host maintenance';
    final running = _isRunning;
    final icon = _resolveIcon(pillMeta?.icon);
    final accent = running ? colors.accentPrimary : colors.textMuted;

    return SelectionContainer.disabled(
      child: Container(
        margin: const EdgeInsets.symmetric(vertical: 4),
        decoration: BoxDecoration(
          color: colors.bgSubtle.withValues(alpha: isDark ? 0.56 : 0.72),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: _hovered
                ? colors.accentPrimary.withValues(alpha: 0.45)
                : colors.borderSubtle.withValues(alpha: 0.7),
            width: 0.8,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            MouseRegion(
              cursor: SystemMouseCursors.click,
              onEnter: (_) => setState(() => _hovered = true),
              onExit: (_) => setState(() => _hovered = false),
              child: GestureDetector(
                key: ValueKey<String>(
                  'host-turn-toggle-${widget.group.hostTurnId}',
                ),
                behavior: HitTestBehavior.opaque,
                onTap: _toggleExpanded,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 11,
                    vertical: 7,
                  ),
                  child: Row(
                    children: [
                      Icon(icon, size: 13.5, color: accent),
                      const SizedBox(width: 7),
                      Expanded(
                        child: Text(
                          label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: PolyglotTypography.uiLabel(
                            colors.textSecondary,
                            size: 11.5,
                            weight: FontWeight.w500,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        running
                            ? 'Running…'
                            : '${widget.group.entries.length} steps',
                        style: PolyglotTypography.monoBadge(
                          running ? colors.accentPrimary : colors.textMuted,
                          size: 10,
                        ),
                      ),
                      const SizedBox(width: 4),
                      Icon(
                        _expanded
                            ? PolyglotIcons.chevronUp
                            : PolyglotIcons.chevronDown,
                        size: 13.5,
                        color: colors.textMuted,
                      ),
                    ],
                  ),
                ),
              ),
            ),
            AnimatedSize(
              duration: PolyglotMotion.normal(context),
              curve: PolyglotMotion.easeOut,
              alignment: Alignment.topCenter,
              child: _expanded
                  ? Padding(
                      padding: const EdgeInsets.fromLTRB(10, 0, 10, 10),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 8,
                        ),
                        decoration: BoxDecoration(
                          color: colors.bgElevated.withValues(alpha: 0.72),
                          borderRadius: BorderRadius.circular(6),
                          border: Border.all(
                            color: colors.borderSubtle.withValues(alpha: 0.5),
                            width: 0.75,
                          ),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            for (
                              var i = 0;
                              i < widget.group.entries.length;
                              i++
                            ) ...[
                              if (i > 0) const SizedBox(height: 8),
                              widget.buildEntry(
                                widget.group.entries[i],
                                widget.group.firstEntryIndex + i,
                              ),
                            ],
                          ],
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
