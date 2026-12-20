import 'package:material_ui/material_ui.dart';

import '../../../design/polyglot_theme.dart';

/// Shared remote-uplink accent color used across composer pills, chips, and
/// action buttons when targeting an online Relay peer node.
Color composerDeepSpaceAccent(BuildContext context) =>
    context.isDark ? const Color(0xFF38BDF8) : const Color(0xFF0284C7);

/// Compact pill switch rendered inside composer popovers (e.g. Fast mode,
/// Codex Plan workflow toggle).
final class ComposerMiniToggleSwitch extends StatelessWidget {
  const ComposerMiniToggleSwitch({
    super.key,
    required this.value,
    required this.activeColor,
  });

  final bool value;
  final Color activeColor;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return AnimatedContainer(
      duration: PolyglotMotion.fast(context),
      width: 30,
      height: 17,
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(
        color: value ? activeColor : colors.bgHover,
        borderRadius: BorderRadius.circular(99),
      ),
      alignment: value ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        width: 13,
        height: 13,
        decoration: BoxDecoration(
          color: value ? colors.accentOnPrimary : colors.textMuted,
          shape: BoxShape.circle,
        ),
      ),
    );
  }
}

/// Subtle 2.5px separator dot between composer inline toolbar controls.
final class ComposerMicroDot extends StatelessWidget {
  const ComposerMicroDot({super.key, required this.color});

  final Color color;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 2),
    child: Container(
      width: 2.5,
      height: 2.5,
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.4),
        shape: BoxShape.circle,
      ),
    ),
  );
}

/// Borderless hover-elevated inline button used throughout the composer toolbar.
final class ComposerGhostInlineTrigger extends StatefulWidget {
  const ComposerGhostInlineTrigger({
    super.key,
    required this.child,
    this.onTap,
    this.tooltip,
    this.restingBackground,
    this.padding = const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
  });

  final Widget child;
  final VoidCallback? onTap;
  final String? tooltip;
  final Color? restingBackground;
  final EdgeInsetsGeometry padding;

  @override
  State<ComposerGhostInlineTrigger> createState() =>
      _ComposerGhostInlineTriggerState();
}

final class _ComposerGhostInlineTriggerState
    extends State<ComposerGhostInlineTrigger> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final interactive = widget.onTap != null;
    final radius = BorderRadius.circular(6);
    final trigger = MouseRegion(
      cursor: interactive ? SystemMouseCursors.click : SystemMouseCursors.basic,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: Stack(
          fit: StackFit.passthrough,
          children: [
            Positioned.fill(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: widget.restingBackground ?? Colors.transparent,
                  borderRadius: radius,
                ),
              ),
            ),
            Positioned.fill(
              child: AnimatedOpacity(
                opacity: (_hovered && interactive) ? 1.0 : 0.0,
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
            Padding(padding: widget.padding, child: widget.child),
          ],
        ),
      ),
    );
    if (widget.tooltip == null) return trigger;
    return Tooltip(message: widget.tooltip!, child: trigger);
  }
}

/// Displays a floating popover menu anchored cleanly above or below
/// [triggerBox], clamped inside the nearest [Overlay] viewport bounds.
Future<T?> showComposerAnchoredMenu<T>({
  required BuildContext context,
  required RenderBox triggerBox,
  required bool preferAbove,
  required double minWidth,
  required double maxWidth,
  required List<Widget> children,
}) {
  final overlay = Overlay.of(context).context.findRenderObject()! as RenderBox;
  final triggerTopLeft = triggerBox.localToGlobal(
    Offset.zero,
    ancestor: overlay,
  );
  final triggerRect = triggerTopLeft & triggerBox.size;
  final screenSize = overlay.size;
  const edgeMargin = 12.0;
  const gap = 8.0;

  final openAbove =
      preferAbove || (screenSize.height - triggerRect.bottom < 220);
  final left = triggerRect.left.clamp(
    edgeMargin,
    (screenSize.width - maxWidth - edgeMargin).clamp(
      edgeMargin,
      double.infinity,
    ),
  );
  final availableHeight = openAbove
      ? (triggerRect.top - gap - edgeMargin).clamp(120.0, 420.0)
      : (screenSize.height - triggerRect.bottom - gap - edgeMargin).clamp(
          120.0,
          420.0,
        );

  final duration = PolyglotMotion.fast(context);
  return showGeneralDialog<T>(
    context: context,
    barrierDismissible: true,
    barrierLabel: 'Dismiss menu',
    barrierColor: Colors.transparent,
    transitionDuration: duration,
    pageBuilder: (dialogContext, _, _) {
      final colors = dialogContext.colors;
      final isDark = dialogContext.isDark;
      return Stack(
        children: [
          Positioned(
            left: left,
            top: openAbove ? null : triggerRect.bottom + gap,
            bottom: openAbove
                ? screenSize.height - triggerRect.top + gap
                : null,
            child: Material(
              color: Colors.transparent,
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  minWidth: minWidth,
                  maxWidth: maxWidth,
                  maxHeight: availableHeight,
                ),
                child: Container(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  decoration: BoxDecoration(
                    color: colors.bgElevated,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: colors.borderSubtle.withValues(alpha: 0.6),
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(
                          alpha: isDark ? 0.48 : 0.14,
                        ),
                        offset: Offset(0, openAbove ? -8 : 10),
                        blurRadius: 28,
                        spreadRadius: -4,
                      ),
                    ],
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: SingleChildScrollView(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: children,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      );
    },
    transitionBuilder: (dialogContext, animation, _, child) {
      final curved = CurvedAnimation(
        parent: animation,
        curve: PolyglotMotion.easeOut,
      );
      final slideStart = openAbove ? const Offset(0, 6) : const Offset(0, -6);
      return FadeTransition(
        opacity: curved,
        child: AnimatedBuilder(
          animation: curved,
          builder: (context, inner) {
            final dy = slideStart.dy * (1 - curved.value);
            return Transform.translate(offset: Offset(0, dy), child: inner);
          },
          child: child,
        ),
      );
    },
  );
}

/// Monospace section heading rendered inside anchored composer popover menus.
final class ComposerMenuSectionHeader extends StatelessWidget {
  const ComposerMenuSectionHeader({
    super.key,
    required this.label,
    this.trailing,
  });

  final String label;
  final String? trailing;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
    child: Row(
      children: [
        Expanded(
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: PolyglotTypography.mono(
              context.colors.textMuted,
              size: 10,
              weight: FontWeight.w500,
            ),
          ),
        ),
        if (trailing != null) ...[
          const SizedBox(width: 8),
          Text(
            trailing!,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: PolyglotTypography.mono(
              context.colors.textMuted.withValues(alpha: 0.8),
              size: 10,
            ),
          ),
        ],
      ],
    ),
  );
}

/// Hover-highlighted row rendered inside [showComposerAnchoredMenu].
final class ComposerAnchoredMenuItem extends StatefulWidget {
  const ComposerAnchoredMenuItem({
    super.key,
    required this.child,
    required this.onTap,
    this.selected = false,
  });

  final Widget child;
  final VoidCallback? onTap;
  final bool selected;

  @override
  State<ComposerAnchoredMenuItem> createState() =>
      _ComposerAnchoredMenuItemState();
}

final class _ComposerAnchoredMenuItemState
    extends State<ComposerAnchoredMenuItem> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final enabled = widget.onTap != null;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
      child: MouseRegion(
        cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
        onEnter: enabled ? (_) => setState(() => _hovered = true) : null,
        onExit: enabled ? (_) => setState(() => _hovered = false) : null,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 7),
            decoration: BoxDecoration(
              color: enabled && _hovered
                  ? colors.bgHover
                  : (widget.selected
                        ? colors.bgAccentSubtle.withValues(alpha: 0.65)
                        : Colors.transparent),
              borderRadius: BorderRadius.circular(8),
            ),
            child: widget.child,
          ),
        ),
      ),
    );
  }
}
