import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'theme/yingzao_theme.dart';

/// Astronomical lunar-phase dial (`K04`) using spherical terminator projection.
///
/// `phase` spans `[0.0, 1.0]`:
/// - `0.00`: New moon (earthshine only)
/// - `0.22`: Waxing crescent (`Low`)
/// - `0.50`: First quarter (`Medium`)
/// - `0.78`: Waxing gibbous (`High`)
/// - `1.00`: Full moon (`XHigh`)
///
/// Animates smoothly over 220ms only when [phase] changes, consumes zero idle
/// frames when stationary, and honors system reduce-motion preferences.
class LunarPhaseIcon extends StatelessWidget {
  const LunarPhaseIcon({
    super.key,
    required this.phase,
    this.size = 18,
  });

  final double phase;
  final double size;

  @override
  Widget build(BuildContext context) {
    final palette = YingzaoPalette.of(context);
    final reducedMotion = MediaQuery.disableAnimationsOf(context);
    final clamped = phase.clamp(0.0, 1.0);

    if (reducedMotion) {
      return _buildCanvas(clamped, palette);
    }

    return TweenAnimationBuilder<double>(
      tween: Tween<double>(end: clamped),
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
      builder: (context, value, _) => _buildCanvas(value, palette),
    );
  }

  Widget _buildCanvas(double value, YingzaoPalette palette) {
    return RepaintBoundary(
      child: SizedBox(
        width: size,
        height: size,
        child: CustomPaint(
          painter: _LunarPhasePainter(
            phase: value,
            isDark: palette.isDark,
            accent: palette.accent,
          ),
        ),
      ),
    );
  }
}

class _LunarPhasePainter extends CustomPainter {
  const _LunarPhasePainter({
    required this.phase,
    required this.isDark,
    required this.accent,
  });

  final double phase;
  final bool isDark;
  final Color accent;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = (math.min(size.width, size.height) / 2) - 1.2;
    if (radius <= 0) return;

    final discRect = Rect.fromCircle(center: center, radius: radius);

    // 1. Subtle outer halo in Deep Field when approaching full phase.
    if (isDark && phase > 0.25) {
      final glowAlpha = (0.08 + 0.14 * phase).clamp(0.0, 0.22);
      canvas.drawCircle(
        center,
        radius + 1.0,
        Paint()
          ..color = const Color(0xFFE7DFC8).withValues(alpha: glowAlpha)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 2.2),
      );
    }

    // 2. Dark hemisphere with soft earthshine gradient.
    canvas.save();
    canvas.clipPath(Path()..addOval(discRect));

    final darkBg = isDark
        ? const RadialGradient(
            center: Alignment(-0.25, -0.25),
            radius: 1.05,
            colors: <Color>[Color(0xFF283044), Color(0xFF141824)],
          )
        : const RadialGradient(
            center: Alignment(-0.25, -0.25),
            radius: 1.05,
            colors: <Color>[Color(0xFF565E70), Color(0xFF333947)],
          );
    canvas.drawRect(
      discRect,
      Paint()
        ..shader = darkBg.createShader(discRect)
        ..isAntiAlias = true,
    );

    // 3. Illuminated lunar disc computed via spherical terminator projection:
    //    For waxing phase p in [0, 1], sub-solar terminator x-semi-axis is
    //    r * cos(pi * p):
    //      p = 0.0 -> rx = +r (empty)
    //      p = 0.5 -> rx =  0 (exact vertical first-quarter line)
    //      p = 1.0 -> rx = -r (full disc)
    if (phase > 0.005) {
      final illuminated = Path();
      if (phase >= 0.995) {
        illuminated.addOval(discRect);
      } else {
        final terminatorX = radius * math.cos(math.pi * phase);
        // Right limb arc: top (-pi/2) clockwise to bottom (+pi/2).
        illuminated.moveTo(center.dx, center.dy - radius);
        illuminated.arcTo(discRect, -math.pi / 2, math.pi, false);

        // Return from bottom to top along the projected terminator semi-ellipse.
        const int steps = 28;
        for (var i = 1; i <= steps; i++) {
          final theta = (math.pi / 2) - (math.pi * i / steps);
          final y = center.dy + radius * math.sin(theta);
          final x = center.dx + terminatorX * math.cos(theta);
          illuminated.lineTo(x, y);
        }
        illuminated.close();
      }

      final litGradient = isDark
          ? const RadialGradient(
              center: Alignment(0.30, -0.25),
              radius: 1.15,
              colors: <Color>[
                Color(0xFFFFFBF0),
                Color(0xFFE7DEC9),
                Color(0xFFC2B79E),
              ],
              stops: <double>[0.0, 0.62, 1.0],
            )
          : const RadialGradient(
              center: Alignment(0.30, -0.25),
              radius: 1.15,
              colors: <Color>[
                Color(0xFFFFFDF8),
                Color(0xFFF3ECE0),
                Color(0xFFDCD3C2),
              ],
              stops: <double>[0.0, 0.65, 1.0],
            );

      canvas.drawPath(
        illuminated,
        Paint()
          ..shader = litGradient.createShader(discRect)
          ..style = PaintingStyle.fill
          ..isAntiAlias = true,
      );

      // Subtle mare (lunar sea) stipple texture clipped inside the lit region.
      canvas.save();
      canvas.clipPath(illuminated);
      final marePaint = Paint()
        ..color = (isDark ? const Color(0xFF7D786B) : const Color(0xFF9C9383))
            .withValues(alpha: 0.18)
        ..isAntiAlias = true;
      canvas.drawCircle(
        Offset(center.dx + radius * 0.24, center.dy - radius * 0.22),
        radius * 0.26,
        marePaint,
      );
      canvas.drawCircle(
        Offset(center.dx + radius * 0.08, center.dy + radius * 0.18),
        radius * 0.20,
        marePaint,
      );
      canvas.restore();
    }

    canvas.restore();

    // 4. Crisp observatory hairline bezel around the lunar disc.
    canvas.drawCircle(
      center,
      radius,
      Paint()
        ..color = isDark
            ? const Color(0x52F3EFE6)
            : const Color(0x52181B22)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.9
        ..isAntiAlias = true,
    );
  }

  @override
  bool shouldRepaint(covariant _LunarPhasePainter oldDelegate) =>
      (oldDelegate.phase - phase).abs() > 0.0005 ||
      oldDelegate.isDark != isDark ||
      oldDelegate.accent != accent;
}
