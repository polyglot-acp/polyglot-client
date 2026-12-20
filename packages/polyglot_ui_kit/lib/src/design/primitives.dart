import 'package:material_ui/material_ui.dart';

import 'glow_layer.dart';
import 'polyglot_theme.dart';

/// Compact hoverable icon button matching Polyglot's quiet desktop chrome.
final class PolyglotIconButton extends StatefulWidget {
  const PolyglotIconButton({
    super.key,
    required this.icon,
    required this.onPressed,
    this.tooltip,
    this.active = false,
    this.size = 16,
    this.padding = const EdgeInsets.all(6),
    this.color,
  });

  final IconData icon;
  final VoidCallback? onPressed;
  final String? tooltip;
  final bool active;
  final double size;
  final EdgeInsets padding;
  final Color? color;

  @override
  State<PolyglotIconButton> createState() => _PolyglotIconButtonState();
}

final class _PolyglotIconButtonState extends State<PolyglotIconButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final fg =
        widget.color ??
        (widget.active
            ? colors.accentPrimary
            : (_hovered ? colors.textPrimary : colors.textSecondary));
    final radius = BorderRadius.circular(6);
    final showHoverTint = _hovered && !widget.active && widget.onPressed != null;

    final button = MouseRegion(
      cursor: widget.onPressed != null
          ? SystemMouseCursors.click
          : SystemMouseCursors.basic,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onPressed,
        child: Stack(
          fit: StackFit.passthrough,
          children: [
            Positioned.fill(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: widget.active
                      ? colors.bgAccentSubtle
                      : Colors.transparent,
                  borderRadius: radius,
                ),
              ),
            ),
            Positioned.fill(
              child: AnimatedOpacity(
                opacity: showHoverTint ? 1.0 : 0.0,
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
              padding: widget.padding,
              child: Icon(widget.icon, size: widget.size, color: fg),
            ),
          ],
        ),
      ),
    );

    if (widget.tooltip == null) return button;
    return Tooltip(message: widget.tooltip!, child: button);
  }
}

/// Quiet interactive chip used for `[agent · model]` and `[workspace ▾]`.
final class PolyglotChip extends StatefulWidget {
  const PolyglotChip({
    super.key,
    required this.child,
    this.onTap,
    this.backgroundColor,
    this.borderColor,
    this.padding = const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
    this.borderRadius = 9,
  });

  final Widget child;
  final VoidCallback? onTap;
  final Color? backgroundColor;
  final Color? borderColor;
  final EdgeInsets padding;
  final double borderRadius;

  @override
  State<PolyglotChip> createState() => _PolyglotChipState();
}

final class _PolyglotChipState extends State<PolyglotChip> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final baseBg = widget.backgroundColor ?? colors.bgHover;
    final radius = BorderRadius.circular(widget.borderRadius);
    final showHover = _hovered && widget.onTap != null;

    return MouseRegion(
      cursor: widget.onTap != null
          ? SystemMouseCursors.click
          : SystemMouseCursors.basic,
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
                  color: baseBg,
                  borderRadius: radius,
                  border: widget.borderColor != null
                      ? Border.all(color: widget.borderColor!)
                      : null,
                ),
              ),
            ),
            Positioned.fill(
              child: AnimatedOpacity(
                opacity: showHover ? 1.0 : 0.0,
                duration: PolyglotMotion.fast(context),
                curve: PolyglotMotion.easeOut,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: colors.textPrimary.withValues(alpha: 0.055),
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
  }
}

/// Monospace keyboard shortcut badge (`⌘K` / `Ctrl+K`).
final class KbdBadge extends StatelessWidget {
  const KbdBadge({super.key, required this.label, this.highlight = false});

  final String label;
  final bool highlight;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
      decoration: BoxDecoration(
        color: highlight ? colors.bgAccentSubtle : colors.bgHover,
        borderRadius: BorderRadius.circular(5),
        border: Border.all(
          color: highlight ? colors.accentPrimary : colors.borderSubtle,
        ),
      ),
      child: Text(
        label,
        style: PolyglotTypography.monoBadge(
          highlight ? colors.accentPrimary : colors.textMuted,
          size: 10.5,
        ),
      ),
    );
  }
}

/// Crisp status indicator dot with optional gentle pulse and delicate
/// toggleable pinpoint glow when the Glow Layer is enabled.
final class StatusDot extends StatefulWidget {
  const StatusDot({
    super.key,
    required this.color,
    this.size = 6.5,
    this.pulsing = false,
    this.glow = true,
  });

  final Color color;
  final double size;
  final bool pulsing;
  final bool glow;

  @override
  State<StatusDot> createState() => _StatusDotState();
}

final class _StatusDotState extends State<StatusDot>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final Animation<double> _pulseOpacity;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1100),
      value: 1.0,
    );
    _pulseOpacity = Tween<double>(begin: 0.4, end: 1.0).animate(_controller);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncAnimation();
  }

  @override
  void didUpdateWidget(covariant StatusDot oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.pulsing != widget.pulsing) {
      _syncAnimation();
    }
  }

  void _syncAnimation() {
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final windowFocused = PolyglotWindowScope.isFocusedOf(context);
    final shouldPulse = widget.pulsing && !reduceMotion && windowFocused;
    if (shouldPulse) {
      if (!_controller.isAnimating) {
        _controller.repeat(reverse: true);
      }
    } else {
      if (_controller.isAnimating) {
        _controller.stop();
      }
      if (_controller.value != 1.0) {
        _controller.value = 1.0;
      }
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final windowFocused = PolyglotWindowScope.isFocusedOf(context);
    final coreDot = Container(
      width: widget.size,
      height: widget.size,
      decoration: BoxDecoration(color: widget.color, shape: BoxShape.circle),
    );
    final dotWithGlow = PolyglotGlowLayer(
      color: widget.color,
      active: widget.glow,
      style: PolyglotGlowStyle.pinpoint,
      radius: widget.size * 1.15,
      darkOpacity: 0.30,
      lightOpacity: 0.17,
      child: coreDot,
    );
    if (!widget.pulsing || reduceMotion || !windowFocused) {
      return dotWithGlow;
    }
    return RepaintBoundary(
      child: FadeTransition(
        opacity: _pulseOpacity,
        child: dotWithGlow,
      ),
    );
  }
}
