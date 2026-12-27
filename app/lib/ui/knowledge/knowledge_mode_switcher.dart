import 'package:material_ui/material_ui.dart';

import '../design/polyglot_theme.dart';
import 'knowledge_ui_models.dart';

/// Compact 4-segment mode switcher (`Projects | Topics | Time | KB`) placed
/// inside the desktop sidebar without disturbing existing Git project workflows.
final class KnowledgeModeSwitcher extends StatelessWidget {
  const KnowledgeModeSwitcher({
    super.key,
    required this.mode,
    required this.onChanged,
  });

  final SidebarViewMode mode;
  final ValueChanged<SidebarViewMode> onChanged;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Container(
      height: 28,
      padding: const EdgeInsets.all(2.5),
      decoration: BoxDecoration(
        color: colors.bgCanvas.withValues(alpha: context.isDark ? 0.55 : 0.72),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: colors.borderSubtle.withValues(alpha: 0.48),
        ),
      ),
      child: Row(
        children: [
          Expanded(
            child: _ModeSegment(
              key: const ValueKey<String>('sidebar-mode-projects'),
              label: 'Projects',
              selected: mode == SidebarViewMode.projects,
              onTap: () => onChanged(SidebarViewMode.projects),
            ),
          ),
          Expanded(
            child: _ModeSegment(
              key: const ValueKey<String>('sidebar-mode-topics'),
              label: 'Topics',
              selected: mode == SidebarViewMode.topics,
              onTap: () => onChanged(SidebarViewMode.topics),
            ),
          ),
          Expanded(
            child: _ModeSegment(
              key: const ValueKey<String>('sidebar-mode-time'),
              label: 'Time',
              selected: mode == SidebarViewMode.time,
              onTap: () => onChanged(SidebarViewMode.time),
            ),
          ),
          Expanded(
            child: _ModeSegment(
              key: const ValueKey<String>('sidebar-mode-cards'),
              label: 'KB',
              selected: mode == SidebarViewMode.cards,
              onTap: () => onChanged(SidebarViewMode.cards),
            ),
          ),
        ],
      ),
    );
  }
}

final class _ModeSegment extends StatefulWidget {
  const _ModeSegment({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  State<_ModeSegment> createState() => _ModeSegmentState();
}

final class _ModeSegmentState extends State<_ModeSegment> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final bg = widget.selected
        ? colors.bgElevated
        : (_hovered
              ? colors.bgHover.withValues(alpha: 0.55)
              : Colors.transparent);
    final fg = widget.selected
        ? colors.textPrimary
        : (_hovered ? colors.textPrimary : colors.textMuted);

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: PolyglotMotion.fast(context),
          curve: PolyglotMotion.easeOut,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(5.5),
            border: widget.selected
                ? Border.all(
                    color: colors.borderSubtle.withValues(alpha: 0.65),
                  )
                : null,
          ),
          child: Text(
            widget.label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: PolyglotTypography.uiLabel(
              fg,
              size: 10.5,
              weight: widget.selected ? FontWeight.w600 : FontWeight.w500,
            ),
          ),
        ),
      ),
    );
  }
}
