import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import 'polyglot_theme.dart';

/// Inherited desktop presentation state shared across interactive icons and
/// optional atmospheric glow layers (window focus, glow toggle, file icon pack).
final class PolyglotWindowScope extends InheritedWidget {
  const PolyglotWindowScope({
    super.key,
    required this.isWindowFocused,
    required this.glowEnabled,
    required this.fileIconThemeId,
    required this.accentId,
    required super.child,
  });

  /// Whether the Polyglot desktop window currently has OS focus.
  /// Ambient animations pause and icons subtly dim when unfocused.
  final bool isWindowFocused;

  /// Whether the optional independent Glow Layer is enabled by the user.
  final bool glowEnabled;

  /// Selected file icon theme (`catppuccin` or `minimal`).
  final String fileIconThemeId;

  /// Active aerospace accent preset ID (`supernova`, `kapton`, `orbit`, ...).
  final String accentId;

  static PolyglotWindowScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<PolyglotWindowScope>();

  static bool isFocusedOf(BuildContext context) =>
      maybeOf(context)?.isWindowFocused ?? true;

  static bool glowEnabledOf(BuildContext context) =>
      maybeOf(context)?.glowEnabled ?? true;

  static String fileIconThemeIdOf(BuildContext context) =>
      maybeOf(context)?.fileIconThemeId ?? 'catppuccin';

  static String accentIdOf(BuildContext context) =>
      maybeOf(context)?.accentId ?? AccentPreset.all.first.id;

  @override
  bool updateShouldNotify(covariant PolyglotWindowScope oldWidget) =>
      isWindowFocused != oldWidget.isWindowFocused ||
      glowEnabled != oldWidget.glowEnabled ||
      fileIconThemeId != oldWidget.fileIconThemeId ||
      accentId != oldWidget.accentId;
}

/// Optical geometry for [PolyglotGlowLayer].
enum PolyglotGlowStyle {
  /// Delicate outer corona with a dimmed center so negative space inside
  /// hollow/stroked icons (moon phase, shield, bolt, ring) stays razor-sharp.
  rimHalo,

  /// Soft radial starlight / instrument-LED pinpoint bloom for tiny solid marks
  /// (`StatusDot`, `CelestialStarMark`, markdown bullets).
  pinpoint,
}

/// Independent, fail-open, toggleable luminescence layer rendered behind an
/// active icon or control inside an isolated [RepaintBoundary].
///
/// Automatically fades out when:
/// - `glowEnabled` is disabled in Settings
/// - the desktop window is unfocused (`!isWindowFocused`)
/// - [active] is false
final class PolyglotGlowLayer extends StatelessWidget {
  const PolyglotGlowLayer({
    super.key,
    required this.color,
    required this.child,
    this.active = true,
    this.style = PolyglotGlowStyle.rimHalo,
    this.radius = 10,
    this.blurSigma = 4.0,
    this.darkOpacity = 0.18,
    this.lightOpacity = 0.12,
  });

  final Color color;
  final Widget child;
  final bool active;
  final PolyglotGlowStyle style;
  final double radius;
  final double blurSigma;
  final double darkOpacity;
  final double lightOpacity;

  @override
  Widget build(BuildContext context) {
    final enabled = PolyglotWindowScope.glowEnabledOf(context);
    final focused = PolyglotWindowScope.isFocusedOf(context);
    final isDark = context.isDark;
    final showGlow = active && enabled && focused;

    // In Light Mode ("Flight Manual"), blurring dark ink behind hollow/stroked
    // icons (`rimHalo`) reads as a graphite smudge or ink bleed past pill edges
    // rather than luminescence. Keep `rimHalo` strictly dark-mode only, and for
    // `pinpoint` telemetry LEDs in Light Mode lift chromatic hues to a tight,
    // luminous tint (skipping near-neutral grays).
    double targetOpacity = 0.0;
    var effectiveColor = color;
    var effectiveRadius = radius;
    if (showGlow) {
      if (isDark) {
        targetOpacity = darkOpacity;
      } else if (style == PolyglotGlowStyle.pinpoint) {
        final hsl = HSLColor.fromColor(color);
        if (hsl.saturation >= 0.18) {
          effectiveColor = hsl
              .withLightness(hsl.lightness < 0.56 ? 0.56 : hsl.lightness)
              .withSaturation((hsl.saturation * 1.08).clamp(0.0, 1.0))
              .toColor();
          effectiveRadius = radius * 0.78;
          targetOpacity = (lightOpacity * 0.55).clamp(0.0, 0.10);
        }
      }
    }

    return Stack(
      alignment: Alignment.center,
      clipBehavior: Clip.none,
      children: [
        Positioned.fill(
          child: IgnorePointer(
            child: RepaintBoundary(
              child: AnimatedOpacity(
                opacity: targetOpacity,
                duration: PolyglotMotion.normal(context),
                curve: PolyglotMotion.easeOut,
                child: CustomPaint(
                  painter: _SoftGlowPainter(
                    color: effectiveColor,
                    style: style,
                    radius: effectiveRadius,
                  ),
                ),
              ),
            ),
          ),
        ),
        child,
      ],
    );
  }
}

final class _SoftGlowPainter extends CustomPainter {
  const _SoftGlowPainter({
    required this.color,
    required this.style,
    required this.radius,
  });

  final Color color;
  final PolyglotGlowStyle style;
  final double radius;

  @override
  void paint(Canvas canvas, Size size) {
    if (radius <= 0) return;
    final center = Offset(size.width / 2, size.height / 2);
    final outerRadius = style == PolyglotGlowStyle.rimHalo
        ? radius * 2.0
        : radius * 1.95;

    final shader = switch (style) {
      PolyglotGlowStyle.rimHalo => ui.Gradient.radial(
        center,
        outerRadius,
        <Color>[
          color.withValues(alpha: 0.10),
          color.withValues(alpha: 0.22),
          color.withValues(alpha: 1.0),
          color.withValues(alpha: 0.30),
          color.withValues(alpha: 0.0),
        ],
        const <double>[0.0, 0.34, 0.52, 0.78, 1.0],
      ),
      PolyglotGlowStyle.pinpoint => ui.Gradient.radial(
        center,
        outerRadius,
        <Color>[
          color.withValues(alpha: 1.0),
          color.withValues(alpha: 0.45),
          color.withValues(alpha: 0.14),
          color.withValues(alpha: 0.0),
        ],
        const <double>[0.0, 0.36, 0.70, 1.0],
      ),
    };

    canvas.drawCircle(center, outerRadius, Paint()..shader = shader);
  }

  @override
  bool shouldRepaint(covariant _SoftGlowPainter oldDelegate) =>
      color != oldDelegate.color ||
      style != oldDelegate.style ||
      radius != oldDelegate.radius;
}
